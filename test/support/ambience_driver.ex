defmodule Jukebox.Test.AmbienceDriver do
  @moduledoc """
  Runs `Jukebox.Hardware.Ambience.Core` against a made-up clock and a made-up
  WLED controller, so its timing rules can be tested exactly and without
  waiting.

  Time only moves with `advance/2` (which also fires the wake-ups that fall
  due on the way). Requests are answered at once by the pretend controller
  unless `auto?: false`, in which case the test answers with `ack/1`,
  `fail/2` or `skip/2`.
  """

  alias Jukebox.Hardware.Ambience.Core

  defstruct core: nil,
            now: 1_000_000,
            wake_at: nil,
            sent: [],
            pending: nil,
            cancelled: [],
            logs: [],
            auto?: true,
            wled: nil

  @effects (for id <- 0..117 do
              case id do
                0 -> "Solid"
                54 -> "Chase 3"
                67 -> "Colorwaves"
                68 -> "Bpm"
                _other -> "Effect #{id}"
              end
            end)

  @doc """
  `config` goes to `Core.new/1` (a native tempo source by default). Options:
  `:auto?`, `:now` (where the clock starts), and `:wled`, changes to the pretend controller (`:effects`,
  `:palettes`, `:fxdata`, `:segments`, `:fx`, `:on`, `:fault`).
  """
  def new(config \\ %{}, opts \\ []) do
    config = Map.merge(%{tempo_source: :native, tempo_usable?: true}, Map.new(config))

    wled =
      Map.merge(
        %{
          effects: @effects,
          palettes: ["Default", "* Random Cycle", "* Color 1", "* Colors 1&2", "* Color Gradient"],
          fxdata: nil,
          segments: [0],
          on: true,
          fx: 0,
          booted_at: 0,
          fault: nil
        },
        Map.new(Keyword.get(opts, :wled, %{}))
      )

    %__MODULE__{
      core: Core.new(config),
      now: Keyword.get(opts, :now, 1_000_000),
      auto?: Keyword.get(opts, :auto?, true),
      wled: %{wled | booted_at: Keyword.get(opts, :now, 1_000_000) - 1_000_000}
    }
  end

  @doc "The usual start: a style, the default palette, music playing, strip lit."
  def lit(driver, mode \\ :waves) do
    driver
    |> event({:mode, mode})
    |> event({:playback, true, :track_1})
    |> event({:power, :lit, :awake})
  end

  def event(%__MODULE__{} = driver, event) do
    {core, effects} = Core.handle(driver.core, event, driver.now)
    driver = Enum.reduce(effects, %{driver | core: core}, &effect/2)

    case driver do
      %{auto?: true, pending: {_ref, request}} -> answer(driver, respond(driver, request))
      _waiting -> driver
    end
  end

  defp effect({:send, ref, request}, driver),
    do: %{driver | pending: {ref, request}, sent: driver.sent ++ [{driver.now, request}]}

  defp effect({:cancel, ref}, driver), do: %{driver | cancelled: [ref | driver.cancelled]}
  defp effect({:wake_at, at}, driver), do: %{driver | wake_at: at}

  defp effect({:log, level, message}, driver),
    do: %{driver | logs: driver.logs ++ [{level, message}]}

  @doc "Moves the clock forward by `ms`, firing every wake-up that falls due."
  def advance(%__MODULE__{} = driver, ms), do: advance_to(driver, driver.now + ms)

  defp advance_to(%{wake_at: at} = driver, target) when is_integer(at) and at <= target do
    %{driver | now: max(at, driver.now), wake_at: nil} |> event(:wake) |> advance_to(target)
  end

  defp advance_to(%{wake_at: at} = driver, target) when is_float(at) and at <= target do
    advance_to(%{driver | wake_at: ceil(at)}, target)
  end

  defp advance_to(driver, target), do: %{driver | now: target}

  @doc "Analysis frames at `rate` per second for `ms`, all with the same values."
  def frames(driver, bpm, confidence, ms, rate \\ 20) do
    step = div(1000, rate)

    Enum.reduce(1..div(ms, step)//1, driver, fn _n, driver ->
      driver |> event({:frame, bpm, confidence}) |> advance(step)
    end)
  end

  @doc "Answers the waiting request as the pretend controller would."
  def ack(%__MODULE__{pending: {_ref, request}} = driver),
    do: answer(driver, respond(%{driver | wled: %{driver.wled | fault: nil}}, request))

  def fail(%__MODULE__{} = driver, reason \\ :timeout), do: answer(driver, {:error, reason})
  def skip(%__MODULE__{} = driver, reason \\ :cancelled), do: answer(driver, {:skipped, reason})

  defp answer(%{pending: {ref, request}} = driver, outcome) do
    wled =
      if match?({:ok, _reply}, outcome), do: apply_sets(driver.wled, request), else: driver.wled

    event(%{driver | pending: nil, wled: wled}, {:result, ref, outcome})
  end

  defp respond(%{wled: %{fault: reason}}, _request) when reason != nil, do: {:error, reason}

  defp respond(driver, %{kind: :probe}) do
    wled = driver.wled

    {:ok,
     %{
       info: info(driver),
       state: state(wled),
       effects: wled.effects,
       palettes: wled.palettes,
       fxdata: wled.fxdata
     }}
  end

  defp respond(driver, %{kind: :observe}),
    do: {:ok, %{info: info(driver), state: state(driver.wled)}}

  defp respond(_driver, _write), do: {:ok, :written}

  defp info(driver) do
    %{
      "ver" => "0.14.4",
      "name" => "Test strip",
      "uptime" => div(driver.now - driver.wled.booted_at, 1000),
      "leds" => %{"count" => 120, "rgbw" => true}
    }
  end

  defp state(wled) do
    %{
      "on" => wled.on,
      "seg" =>
        for(id <- wled.segments, do: %{"id" => id, "start" => 0, "stop" => 120, "fx" => wled.fx})
    }
  end

  defp apply_sets(wled, %{sets: sets}) do
    wled
    |> Map.merge(Map.take(sets, [:on]))
    |> Map.merge(Map.take(sets, [:fx]))
  end

  @doc "Changes the pretend controller (`fx: 9`, `on: false`, `fault: :timeout`, ...)."
  def wled(%__MODULE__{} = driver, changes),
    do: %{driver | wled: Map.merge(driver.wled, Map.new(changes))}

  @doc "The pretend controller lost power and started again."
  def restart_wled(%__MODULE__{} = driver),
    do: %{driver | wled: %{driver.wled | booted_at: driver.now, fx: 0, on: true}}

  @doc "Requests that change something on the controller, oldest first: `{time, request}`."
  def writes(%__MODULE__{sent: sent}),
    do: Enum.reject(sent, fn {_at, request} -> request.kind in [:probe, :observe] end)

  def kinds(%__MODULE__{} = driver),
    do: Enum.map(writes(driver), fn {_at, request} -> request.kind end)

  @doc "The payload of the last write."
  def last_payload(%__MODULE__{} = driver) do
    {_at, request} = List.last(writes(driver))
    request.payload
  end

  @doc "The one segment of a payload."
  def segment(%{"seg" => [segment]}), do: segment

  @doc "Forgets what was sent so far."
  def clear(%__MODULE__{} = driver), do: %{driver | sent: [], logs: []}

  def status(%__MODULE__{} = driver), do: Core.status(driver.core, driver.now)
end
