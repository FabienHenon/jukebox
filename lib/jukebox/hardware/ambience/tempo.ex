defmodule Jukebox.Hardware.Ambience.Tempo do
  @moduledoc """
  Decides which tempo, if any, the strip may follow right now.

  The analyser's tempo is an estimate: it can be missing, unsure, half or
  double the real one, or left over from the previous track. This module turns
  the stream of estimates into one steady value and says how far it can be
  trusted. It is pure: every function takes the time (milliseconds of a
  monotonic clock), nothing here reads a clock or sets a timer, so the rules
  below can be tested exactly.

  ## Rules

    * **Accepting.** An estimate counts when music is playing, it is a number
      from `min_bpm` to `max_bpm` (40 to 240), and the analyser's confidence
      is at least `threshold` (the application's existing beat confidence
      threshold).
    * **Smoothing.** Accepted estimates are averaged over time:
      `alpha = 1 - exp(-dt / smoothing)`, `dt` being the time since the
      previous accepted estimate. The result does not depend on how many
      frames per second arrive. The first estimate is taken as it is.
    * **Jumps.** An estimate more than `jump_ratio` (25 %) away from the last
      accepted one is not believed at once: it must be repeated, within
      `jump_band` (10 %), for `jump_ms` (one second) without an unusable frame
      in between. This is what keeps a tracker that flips between a tempo and
      its half from shaking the strip, while a real change gets through a
      second later.
    * **Losing the tempo.** The value is kept for `hold_ms` after the last
      *accepted* estimate, then handed back over `fallback_ms`. Frames that
      keep arriving without a usable tempo do not extend that.
    * **Gaps.** After `stale_ms` without any frame the next estimate starts
      afresh instead of being averaged with what came before the gap.
    * **New music.** `reset/2` (pause, stop, another track, another session)
      drops the tempo at once, without the hold, and the next estimate is
      taken as the first one.

  `phase/2` is the outcome: `{:following, bpm}`, `{:holding, bpm}`,
  `{:returning, bpm, fraction, since}` (the tempo that was lost, how far the
  return to no-tempo has gone, and when it started), `:acquiring` (frames are
  arriving, none usable yet) or `:idle`.
  """

  @enforce_keys [:opts]
  defstruct opts: nil,
            playing?: false,
            filtered: nil,
            reference: nil,
            accepted_at: nil,
            released_at: nil,
            fresh_start?: true,
            candidate: nil,
            last_frame_at: nil,
            raw_bpm: nil,
            raw_confidence: nil

  @type phase ::
          :idle
          | :acquiring
          | {:following, float()}
          | {:holding, float()}
          | {:returning, float(), float(), integer()}

  @type t :: %__MODULE__{}

  @defaults %{
    min_bpm: 40,
    max_bpm: 240,
    threshold: 0.45,
    stale_ms: 500,
    smoothing_ms: 2_000,
    hold_ms: 2_000,
    fallback_ms: 3_000,
    jump_ratio: 0.25,
    jump_band: 0.10,
    jump_ms: 1_000
  }

  @doc "Options: any key of the defaults (see the module documentation)."
  @spec new(keyword() | map()) :: t()
  def new(opts \\ []) do
    %__MODULE__{opts: Map.merge(@defaults, Map.take(Map.new(opts), Map.keys(@defaults)))}
  end

  @doc "The defaults, for documentation and diagnostics."
  def defaults, do: @defaults

  @doc """
  Says whether music is playing. Estimates are only accepted while it is;
  when it stops the tempo is dropped as by `reset/2`.
  """
  @spec set_playing(t(), boolean(), integer()) :: t()
  def set_playing(%__MODULE__{playing?: playing?} = tempo, playing?, _now), do: tempo
  def set_playing(tempo, true, _now), do: %{tempo | playing?: true}
  def set_playing(tempo, false, now), do: reset(%{tempo | playing?: false}, now)

  @doc """
  Forgets the current tempo: another track or session began. A tempo that was
  being followed starts its return at once, without the hold.
  """
  @spec reset(t(), integer()) :: t()
  def reset(%__MODULE__{} = tempo, now) do
    tempo = %{tempo | candidate: nil, fresh_start?: true}

    case phase(tempo, now) do
      {live, _bpm} when live in [:following, :holding] -> %{tempo | released_at: now}
      _released_or_none -> tempo
    end
  end

  @doc """
  Takes one analysis frame: `bpm` (a number or `nil`) and `confidence`.
  Anything else in their place is simply an unusable frame.
  """
  @spec observe(t(), term(), term(), integer()) :: t()
  def observe(%__MODULE__{opts: opts} = tempo, bpm, confidence, now) do
    gap? = tempo.last_frame_at == nil or now - tempo.last_frame_at > opts.stale_ms

    tempo = %{
      tempo
      | last_frame_at: now,
        raw_bpm: if(is_number(bpm), do: bpm * 1.0),
        raw_confidence: if(is_number(confidence), do: confidence * 1.0)
    }

    # A gap is a discontinuity: what follows is not averaged with what came
    # before it, and a jump that was being checked has to start again.
    tempo = if gap?, do: %{tempo | candidate: nil, fresh_start?: true}, else: tempo

    if usable?(tempo, bpm, confidence),
      do: estimate(tempo, bpm * 1.0, now),
      else: %{tempo | candidate: nil}
  end

  @doc "What the strip may do with the tempo at `now` (see the module documentation)."
  @spec phase(t(), integer()) :: phase()
  def phase(%__MODULE__{filtered: nil} = tempo, now) do
    if tempo.playing? and fresh?(tempo, now), do: :acquiring, else: :idle
  end

  def phase(%__MODULE__{opts: opts, filtered: bpm} = tempo, now) do
    age = now - tempo.accepted_at
    release = tempo.released_at || tempo.accepted_at + opts.hold_ms

    cond do
      now < release and age <= opts.stale_ms ->
        {:following, bpm}

      now < release ->
        {:holding, bpm}

      now < release + opts.fallback_ms ->
        {:returning, bpm, (now - release) / opts.fallback_ms, release}

      tempo.playing? and fresh?(tempo, now) ->
        :acquiring

      true ->
        :idle
    end
  end

  @doc """
  The next moment at which `phase/2` changes without a new frame (the hold
  runs out, the return ends, the frames go stale), or `nil`.
  """
  @spec next_change(t(), integer()) :: integer() | nil
  def next_change(%__MODULE__{opts: opts} = tempo, now) do
    case phase(tempo, now) do
      {:following, _bpm} ->
        min(tempo.accepted_at + opts.stale_ms + 1, release_at(tempo))

      {:holding, _bpm} ->
        release_at(tempo)

      {:returning, _bpm, _fraction, since} ->
        since + opts.fallback_ms

      :acquiring ->
        tempo.last_frame_at + opts.stale_ms + 1

      :idle ->
        nil
    end
  end

  @doc "Numbers for diagnostics. Ages are in milliseconds; `nil` means never."
  @spec info(t(), integer()) :: map()
  def info(%__MODULE__{} = tempo, now) do
    %{
      raw_bpm: tempo.raw_bpm,
      confidence: tempo.raw_confidence,
      threshold: tempo.opts.threshold,
      filtered_bpm: filtered(tempo, now),
      accepted_age_ms: tempo.accepted_at && now - tempo.accepted_at,
      frame_age_ms: tempo.last_frame_at && now - tempo.last_frame_at,
      frames_stale?: not fresh?(tempo, now),
      playing?: tempo.playing?,
      jump_candidate_bpm: tempo.candidate && tempo.candidate.bpm
    }
  end

  # -- internals ---------------------------------------------------------------

  defp filtered(tempo, now) do
    case phase(tempo, now) do
      {live, bpm} when live in [:following, :holding] -> bpm
      _other -> nil
    end
  end

  defp release_at(%{opts: opts} = tempo),
    do: tempo.released_at || tempo.accepted_at + opts.hold_ms

  defp fresh?(%{last_frame_at: nil}, _now), do: false
  defp fresh?(%{last_frame_at: at, opts: opts}, now), do: now - at <= opts.stale_ms

  # Elixir floats are always finite, so "a number" already excludes NaN and
  # infinity; what could arrive in their place (nil, an atom, a string) is not
  # a number.
  defp usable?(%{playing?: playing?, opts: opts}, bpm, confidence) do
    playing? and is_number(bpm) and is_number(confidence) and bpm >= opts.min_bpm and
      bpm <= opts.max_bpm and confidence >= opts.threshold and confidence <= 1
  end

  defp estimate(tempo, bpm, now) do
    live? = match?({phase, _bpm} when phase in [:following, :holding], phase(tempo, now))

    cond do
      # Nothing to compare with: the first estimate, or the first one after
      # the previous tempo was given up.
      not live? -> accept(%{tempo | fresh_start?: true}, bpm, now)
      near?(bpm, tempo.reference, tempo.opts.jump_ratio) -> accept(tempo, bpm, now)
      true -> jump(tempo, bpm, now)
    end
  end

  defp jump(%{candidate: %{bpm: center, since: since}, opts: opts} = tempo, bpm, now) do
    cond do
      not near?(bpm, center, opts.jump_band) -> %{tempo | candidate: %{bpm: bpm, since: now}}
      now - since >= opts.jump_ms -> accept(tempo, bpm, now)
      true -> tempo
    end
  end

  defp jump(tempo, bpm, now), do: %{tempo | candidate: %{bpm: bpm, since: now}}

  defp accept(%{opts: opts} = tempo, bpm, now) do
    filtered =
      if tempo.fresh_start? or tempo.filtered == nil do
        bpm
      else
        dt = max(now - tempo.accepted_at, 0)
        alpha = 1 - :math.exp(-dt / opts.smoothing_ms)
        tempo.filtered + alpha * (bpm - tempo.filtered)
      end

    %{
      tempo
      | filtered: filtered,
        reference: bpm,
        accepted_at: now,
        released_at: nil,
        fresh_start?: false,
        candidate: nil
    }
  end

  defp near?(bpm, reference, ratio), do: abs(bpm - reference) <= reference * ratio
end
