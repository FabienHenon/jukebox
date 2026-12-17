defmodule Jukebox.Hardware.Ambience do
  @moduledoc """
  Makes the LED strip follow the screen through WLED: the same colour family,
  an effect per animation style, and a pace that follows the tempo of the
  music. See `docs/wled-ambience.md`.

  It is off unless `JUKEBOX_WLED_AMBIENCE_ENABLED=true`, and it is one
  coordinator: the palette, the style and the tempo all end up in the same
  place, where each request to WLED is composed from all of them
  (`Jukebox.Hardware.Ambience.Core`, which holds every rule and no process).
  This module is the process around it. It owns nothing but that composition:

  | What | Owner | Reaches this process as |
  | --- | --- | --- |
  | animation style | `Jukebox.Animation` | `{:animation_style, style}` |
  | palette | `Jukebox.Theme` | `{:theme_palette, palette}` |
  | is the strip lit | the power controller, read by `Jukebox.Hardware.Power.Monitor`; in WLED mode also `Jukebox.Hardware.Lights` | `{:power_state, snapshot}`, `{:hardware_changed, :lights}` |
  | tempo | `Jukebox.AudioAnalysis` | `{:audio_frame, frame}` |
  | playing, which track | `Jukebox.Playback.Server` | `{:playback_state, state}` |
  | brightness | WLED itself | never sent |

  ## When anything is sent

  Only while the strip is lit, and "lit" is never deduced from WLED answering
  on the network (its controller stays powered when the strip's supply is
  cut):

    * `JUKEBOX_STRIP_CONTROL=power` - the power controller's state is fresh,
      the mode is `awake`, and the strip output is applied. When the strip
      goes dark (button, standby, shutdown) WLED is told `{"on": false}`, and
      when it is lit again, `"on": true` with the whole appearance.
    * `JUKEBOX_STRIP_CONTROL=wled` - as above, and `Jukebox.Hardware.Lights`
      has confirmed that WLED is on. On and off belong to the strip button;
      nothing here ever sends `"on"`.

  This process never talks to the power controller and cannot switch the
  strip's supply.

  ## One request at a time

  Requests go through the same queue as the strip button's WLED calls
  (`:lane`), so at most one request to the controller is in flight, whoever
  asks. This process never has more than one of its own waiting or running:
  the next one is only composed, from the state of that moment, when the
  previous one has answered. A request that is still waiting when the strip
  goes dark is not started.
  """

  use GenServer

  require Logger

  alias Jukebox.{Animation, AudioAnalysis, Playback, Theme}
  alias Jukebox.AudioAnalysis.Frame
  alias Jukebox.Hardware.Ambience.Core
  alias Jukebox.Hardware.{Events, Lane, Lights, Wled}
  alias Jukebox.Hardware.Power.Monitor

  @type flag :: :enabled | :follow_theme | :follow_tempo

  @doc """
  Options:

    * `:name` - registered name (default: this module)
    * `:config` - the ambience section of `Jukebox.Hardware.Config`
    * `:lane` - the queue shared with the strip button's WLED calls
    * `:monitor`, `:pubsub`, `:animation`, `:theme`, `:playback` - the
      processes to follow (default: the application's)
    * `:strip_status` - zero-arity function returning the strip part of
      `Jukebox.Hardware.Lights.status/1` (WLED mode)
    * `:req_options` - extra `Req` options (tests, the simulated controller)
    * `:audio` - `%{source: kind, threshold: float, stale_ms: integer}`
      (default: what `Jukebox.AudioAnalysis` is configured with)
    * `:allow_simulated_tempo` - whether the simulated analyser may drive the
      strip (development and tests only)
    * `:core` - overrides for `Jukebox.Hardware.Ambience.Core.new/1` (tests)
  """
  def start_link(opts) do
    {name, opts} = Keyword.pop(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @doc """
  What the strip is being asked to show and why, as plain data without
  credentials:

    * `:sync` - `:disabled`, `:manual` (both follow switches off),
      `:suppressed` (the strip is not lit: nothing is sent), `:pending`,
      `:active`, `:offline` (WLED does not answer) or `:segment_missing`
    * `:palette` - where the colours come from and their values; `:strip` is
      what is sent
    * `:mode`, `:effect` - the animation style and the WLED effect it maps to
      (`note` says when the firmware lacks it and Solid is used instead)
    * `:segment`, `:power`, `:device`, `:observed`, `:applied`
    * `:tempo` - `status` (`:disabled`, `:acquiring`, `:following`,
      `:holding`, `:returning_to_baseline`, `:static`, `:unsupported`,
      `:power_suppressed`), `source` (`:native` or `:simulated`), the raw and
      the filtered tempo, the confidence, the ages of the last frame and of
      the last accepted estimate, and the wanted and the applied speed
    * `:last_sent`, `:last_ack`, `:last_error`, `:requests` (the most recent
      ones, newest first), `:counts`
  """
  @spec status(GenServer.server()) :: map()
  def status(server \\ __MODULE__), do: GenServer.call(server, :status)

  @doc """
  Changes a switch while running, for example
  `set(:follow_tempo, false)` to stop following the tempo and let the strip
  return to its baseline speed. Kept in memory only: the environment file
  decides again at the next start.
  """
  @spec set(GenServer.server(), flag(), boolean()) :: :ok | {:error, :unavailable}
  def set(server \\ __MODULE__, flag, value)
      when flag in [:enabled, :follow_theme, :follow_tempo] and is_boolean(value) do
    GenServer.call(server, {:set, flag, value})
  end

  @doc """
  Asks the controller again what its firmware offers (effects, palettes,
  segments), for instance after something was changed in WLED itself. This
  reads; it changes nothing on the controller.
  """
  @spec refresh(GenServer.server()) :: :ok
  def refresh(server \\ __MODULE__), do: GenServer.cast(server, :refresh)

  # -- callbacks ---------------------------------------------------------------

  @impl true
  def init(opts) do
    config = Keyword.fetch!(opts, :config)
    pubsub = Keyword.get(opts, :pubsub, Jukebox.PubSub)

    state = %{
      config: config,
      usable?: config.status == :enabled,
      pubsub: pubsub,
      monitor: Keyword.get(opts, :monitor, Monitor),
      lane: Keyword.get(opts, :lane),
      strip_status: Keyword.get(opts, :strip_status, &default_strip_status/0),
      req_options: Keyword.get(opts, :req_options, []),
      animation: Keyword.get(opts, :animation, Animation),
      theme: Keyword.get(opts, :theme, Theme),
      playback: Keyword.get(opts, :playback, Playback.Server),
      # The request allowed to start; a waiting job that finds another number
      # here does nothing.
      gate: :atomics.new(1, signed: false),
      timer: nil,
      signature: nil,
      core: nil
    }

    if state.usable? do
      audio = Keyword.get_lazy(opts, :audio, &audio_settings/0)
      allow_simulated? = Keyword.get(opts, :allow_simulated_tempo, false)

      core =
        config
        |> core_config(audio, allow_simulated?)
        |> Map.merge(Map.new(Keyword.get(opts, :core, [])))
        |> Core.new()

      Monitor.subscribe(pubsub)
      Animation.subscribe(pubsub)
      Theme.subscribe(pubsub)
      Playback.Server.subscribe(pubsub)
      if config.control == :wled, do: Events.subscribe(pubsub)
      # One subscription to the analysis, and only when its tempo may be
      # used: with the analysis off there is nothing to listen to.
      if core.config.tempo_usable?, do: AudioAnalysis.subscribe(pubsub)

      {:ok, %{state | core: core}, {:continue, :start}}
    else
      {:ok, state}
    end
  end

  # Nothing is replayed after a restart: everything is read again.
  @impl true
  def handle_continue(:start, state) do
    {power, reason} = strip_power(state)

    state =
      state
      |> event({:mode, Animation.get(state.animation)})
      |> event({:palette, Theme.get(state.theme)})
      |> event(playback_event(read_playback(state.playback)))
      |> event({:power, power, reason})

    {:noreply, state}
  end

  @impl true
  def handle_call(:status, _from, %{usable?: false} = state) do
    status = %{sync: :disabled, configuration: state.config.status, errors: state.config.errors}
    {:reply, status, state}
  end

  def handle_call(:status, _from, state) do
    status =
      state.core
      |> Core.status(now())
      |> Map.put(:configuration, :enabled)
      |> Map.put(:errors, [])

    {:reply, status, state}
  end

  def handle_call({:set, _flag, _value}, _from, %{usable?: false} = state),
    do: {:reply, {:error, :unavailable}, state}

  def handle_call({:set, flag, value}, _from, state) do
    key = %{enabled: :enabled?, follow_theme: :follow_theme?, follow_tempo: :follow_tempo?}[flag]
    {:reply, :ok, event(state, {:flags, %{key => value}})}
  end

  @impl true
  def handle_cast(:refresh, %{usable?: false} = state), do: {:noreply, state}
  def handle_cast(:refresh, state), do: {:noreply, event(state, :refresh)}

  @impl true
  def handle_info(_message, %{usable?: false} = state), do: {:noreply, state}

  def handle_info({:power_state, _snapshot}, state), do: {:noreply, power_changed(state)}
  def handle_info({:hardware_changed, :lights}, state), do: {:noreply, power_changed(state)}

  def handle_info({:animation_style, style}, state), do: {:noreply, event(state, {:mode, style})}

  def handle_info({:theme_palette, palette}, state),
    do: {:noreply, event(state, {:palette, palette})}

  def handle_info({:audio_frame, %Frame{bpm: bpm, confidence: confidence}}, state),
    do: {:noreply, event(state, {:frame, bpm, confidence})}

  def handle_info({:playback_state, playback}, state),
    do: {:noreply, event(state, playback_event(playback))}

  def handle_info({{:ambience, ref}, outcome}, state) do
    result =
      case outcome do
        {:done, result} -> result
        {:dropped, reason} -> {:skipped, {:queue, reason}}
        {:failed, reason} -> {:error, {:failed, reason}}
      end

    {:noreply, event(state, {:result, ref, result})}
  end

  def handle_info({:wake, token}, %{timer: {token, _timer}} = state),
    do: {:noreply, event(%{state | timer: nil}, :wake)}

  def handle_info(_message, state), do: {:noreply, state}

  # -- the core and its effects ------------------------------------------------

  defp event(state, event) do
    now = now()
    {core, effects} = Core.handle(state.core, event, now)
    state = Enum.reduce(effects, %{state | core: core}, &effect(&1, &2, now))
    announce(state, now)
  end

  defp effect({:send, ref, request}, state, _now) do
    :atomics.put(state.gate, 1, ref)
    Lane.submit(state.lane, job(state, ref, request), reply_to: {self(), {:ambience, ref}})
    state
  end

  defp effect({:cancel, _ref}, state, _now) do
    :atomics.put(state.gate, 1, 0)
    state
  end

  defp effect({:wake_at, at}, state, now) do
    state = cancel_timer(state)

    if at do
      token = make_ref()
      timer = Process.send_after(self(), {:wake, token}, max(at - now, 1))
      %{state | timer: {token, timer}}
    else
      state
    end
  end

  defp effect({:log, level, message}, state, _now) do
    Logger.log(level, "[ambience] " <> message)
    state
  end

  defp cancel_timer(%{timer: nil} = state), do: state

  defp cancel_timer(%{timer: {_token, timer}} = state) do
    Process.cancel_timer(timer)
    %{state | timer: nil}
  end

  # The simulator shows the status; it is told when something worth a look
  # changed, not on every analysis frame.
  defp announce(state, now) do
    signature = Core.signature(state.core, now)

    if signature != state.signature do
      Events.changed(state.pubsub, :ambience)
      %{state | signature: signature}
    else
      state
    end
  end

  # What runs when the request's turn comes in the queue. The two checks are
  # made then, not when it was queued: a request that waited while the jukebox
  # went to standby must not light anything.
  defp job(state, ref, request) do
    %{gate: gate, monitor: monitor, config: config, req_options: req_options} = state
    options = [timeout_ms: config.timeout_ms, req_options: req_options]
    url = config.wled_url

    fn ->
      cond do
        :atomics.get(gate, 1) != ref ->
          {:skipped, :cancelled}

        request.guard == :lit and not supply_on?(Monitor.snapshot(monitor)) ->
          {:skipped, :not_lit}

        true ->
          perform(request, url, options)
      end
    end
  end

  defp perform(%{kind: :probe}, url, options) do
    with {:ok, info} <- Wled.get_json(url, "/json/info", options),
         {:ok, wled} <- Wled.get_json(url, "/json/state", options),
         {:ok, effects} when is_list(effects) <- Wled.get_json(url, "/json/eff", options),
         {:ok, palettes} when is_list(palettes) <- Wled.get_json(url, "/json/pal", options) do
      # Effect metadata exists from WLED 0.14 on; its absence is not an error.
      fxdata =
        case Wled.get_json(url, "/json/fxdata", options) do
          {:ok, list} when is_list(list) -> list
          _absent -> nil
        end

      {:ok, %{info: info, state: wled, effects: effects, palettes: palettes, fxdata: fxdata}}
    else
      {:ok, _unexpected} -> {:error, :malformed_reply}
      {:error, _reason} = error -> error
    end
  end

  defp perform(%{kind: :observe}, url, options) do
    with {:ok, info} when is_map(info) <- Wled.get_json(url, "/json/info", options),
         {:ok, wled} when is_map(wled) <- Wled.get_json(url, "/json/state", options) do
      {:ok, %{info: info, state: wled}}
    else
      {:ok, _unexpected} -> {:error, :malformed_reply}
      {:error, _reason} = error -> error
    end
  end

  defp perform(%{payload: payload}, url, options) do
    with :ok <- Wled.post_state(url, payload, options), do: {:ok, :written}
  end

  # -- is the strip lit --------------------------------------------------------

  defp power_changed(state) do
    {power, reason} = strip_power(state)
    event(state, {:power, power, reason})
  end

  defp strip_power(state) do
    snapshot = Monitor.snapshot(state.monitor)

    cond do
      not snapshot.fresh? -> {:unknown, snapshot.reason}
      snapshot.mode != :awake -> {:dark, snapshot.mode}
      not supply_on?(snapshot) -> {:dark, :strip_off}
      state.config.control == :wled -> wled_power(state)
      true -> {:lit, :awake}
    end
  end

  # In WLED mode the strip button decides, and only a state WLED confirmed
  # counts.
  defp wled_power(state) do
    case safe_strip_status(state) do
      %{backend: :wled, confirmed: true} -> {:lit, :awake}
      %{backend: :wled, confirmed: false} -> {:dark, :strip_off}
      %{backend: :wled} -> {:dark, :waiting_for_wled}
      _other -> {:unknown, :lights_unavailable}
    end
  end

  defp supply_on?(%{fresh?: true, mode: :awake, outputs: %{strip: %{applied: true}}}), do: true
  defp supply_on?(_snapshot), do: false

  defp safe_strip_status(state) do
    state.strip_status.()
  catch
    :exit, _reason -> nil
  end

  defp default_strip_status, do: Lights.status().strip

  # -- the other owners --------------------------------------------------------

  # The same rule as the screen's beat (`JukeboxWeb.Presenter.beating?/1`):
  # music counts as playing in a live session that reports "playing". The
  # track is what the screen shows as one (title and artist), so the progress
  # and artwork updates of a track do not look like a new one.
  defp playback_event(%Playback.State{} = playback) do
    playing? = playback.session_status == :active and playback.playback_status == :playing

    track =
      if playback.title || playback.artist,
        do: {playback.title, playback.artist},
        else: playback.track_id

    {:playback, playing?, {Playback.State.session_live?(playback), track}}
  end

  defp playback_event(_unavailable), do: {:playback, false, nil}

  defp read_playback(server) do
    Playback.Server.get_state(server)
  catch
    :exit, _reason -> nil
  end

  defp audio_settings do
    %{
      source: AudioAnalysis.source_kind(),
      threshold: AudioAnalysis.settings().beat_confidence_threshold,
      stale_ms: AudioAnalysis.stale_ms()
    }
  end

  defp core_config(config, audio, allow_simulated?) do
    # Made-up music may drive the strip on a development machine, where it is
    # labelled as simulated; on the jukebox only the analyser's tempo counts.
    usable? =
      case audio.source do
        :native -> true
        :custom -> true
        :simulated -> allow_simulated?
        _disabled -> false
      end

    %{
      enabled?: true,
      follow_theme?: config.follow_theme,
      follow_tempo?: config.follow_tempo,
      control: config.control,
      segment_id: config.segment_id,
      transition_ms: config.transition_ms,
      debounce_ms: config.debounce_ms,
      tempo_interval_ms: config.tempo_interval_ms,
      min_sx_delta: config.tempo_min_sx_delta,
      tempo_source: audio.source,
      tempo_usable?: usable?,
      tempo: %{
        threshold: audio.threshold,
        stale_ms: audio.stale_ms,
        smoothing_ms: config.tempo_smoothing_ms,
        hold_ms: config.tempo_hold_ms,
        fallback_ms: config.tempo_fallback_ms
      }
    }
  end

  defp now, do: System.monotonic_time(:millisecond)
end
