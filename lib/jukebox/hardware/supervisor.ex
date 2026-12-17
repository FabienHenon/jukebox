defmodule Jukebox.Hardware.Supervisor do
  @moduledoc """
  Supervises everything behind the physical controls, in dependency order:

      desired brightness  ->  power state  ->  queues  ->  lights, brightness
                                                      ->  buttons  ->  input adapter
                                                      ->  strip ambience (WLED)

  The strategy is `:rest_for_one`: when a process stops, the ones after it
  are restarted with it. In particular the input adapter restarts whenever the
  dispatcher does, so the dispatcher always learns again which keys are held
  instead of assuming none. The desired brightness comes first for the
  opposite reason: nothing that restarts after it can reset it.

  The configuration (`Jukebox.Hardware.Config`) is read here, once, when the
  supervisor starts. A subsystem whose configuration is wrong still gets its
  process, in a disabled state that explains itself in
  `Jukebox.Hardware.status/0`; only the input adapter is left out when the
  buttons are disabled.

  The strip ambience (`Jukebox.Hardware.Ambience`) comes last: it depends on
  everything before it and nothing depends on it, so a fault there restarts
  nothing else. It shares one queue with the strip button's WLED calls
  (`Jukebox.Hardware.Lane.Wled`), which is what keeps the requests to the
  controller one at a time.
  """

  use Supervisor

  require Logger

  alias Jukebox.Hardware.{Ambience, Brightness, Buttons, Config, Lane, Lights, Wled}
  alias Jukebox.Hardware.Power

  @transport_lane Jukebox.Hardware.Lane.Transport
  @local_lane Jukebox.Hardware.Lane.Local
  @wled_lane Jukebox.Hardware.Lane.Wled

  def start_link(opts \\ []) do
    Supervisor.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @impl true
  def init(opts) do
    config = Keyword.get_lazy(opts, :config, &Config.load/0)
    settings = Application.get_env(:jukebox, Jukebox.Hardware, [])
    # :network (the controller at JUKEBOX_WLED_URL) or :simulated.
    wled = Keyword.get_lazy(opts, :wled, fn -> Keyword.get(settings, :wled, :network) end)
    req_options = if wled == :simulated, do: [plug: Wled.Simulated.plug()], else: []
    report(config)

    children =
      [{Brightness.Desired, default: config.brightness.default}] ++
        power(config) ++
        [
          # Music commands: short queue, and a command that waited too long is
          # dropped rather than sent late.
          Supervisor.child_spec({Lane, name: @transport_lane, max_queue: 3, ttl_ms: 1_500},
            id: @transport_lane
          ),
          # Everything answered inside the application (animation style,
          # requests to the lights and brightness workers).
          Supervisor.child_spec({Lane, name: @local_lane, max_queue: 8, ttl_ms: 1_500},
            id: @local_lane
          ),
          # Every request to the WLED controller, whoever makes it: one at a
          # time. A request holds it for a few seconds at the very most.
          Supervisor.child_spec({Lane, name: @wled_lane, max_queue: 6, job_timeout_ms: 10_000},
            id: @wled_lane
          )
        ] ++
        if(wled == :simulated, do: [Wled.Simulated], else: []) ++
        [
          {Lights,
           strip: config.strip,
           power_command: power_command(config),
           wled_lane: @wled_lane,
           wled_req_options: req_options,
           clear_wled_on_standby: config.ambience.status == :enabled}
        ] ++
        brightness(config) ++
        [
          {Buttons,
           config: config.buttons, transport_lane: @transport_lane, local_lane: @local_lane}
        ] ++
        input(config.buttons) ++
        [
          {Ambience,
           config: config.ambience,
           lane: @wled_lane,
           req_options: req_options,
           allow_simulated_tempo: Keyword.get(settings, :allow_simulated, false)}
        ]

    Supervisor.init(children, strategy: :rest_for_one, max_restarts: 10, max_seconds: 60)
  end

  defp power(%{power: %{source: :simulated}}) do
    [Power.Simulated, {Power.Monitor, reader: &Power.Simulated.read/0}]
  end

  defp power(%{power: %{status: :enabled, state_file: path}}) do
    [{Power.Monitor, reader: fn -> Power.StateFile.read(path) end}]
  end

  defp power(_misconfigured) do
    [{Power.Monitor, reader: fn -> {:error, :configuration_error} end, poll_ms: nil}]
  end

  defp power_command(%{power: %{source: :simulated}}), do: &Power.Simulated.command/1

  defp power_command(%{power: %{status: :enabled, client: client}}),
    do: &Power.Client.command(&1, executable: client)

  defp power_command(_misconfigured), do: fn _args -> {:error, :client_missing} end

  defp brightness(%{brightness: %{backend: :simulated, status: :enabled} = config}),
    do: [Brightness.Simulated, {Brightness, config: config}]

  defp brightness(%{brightness: config}), do: [{Brightness, config: config}]

  defp input(%{status: :enabled, source: :evdev, device: device}),
    do: [Jukebox.Inputs.Evdev.child_spec(device: device)]

  defp input(%{status: :enabled, source: :simulated, mapping: mapping}),
    do: [Jukebox.Inputs.Simulated.child_spec(keys: Map.keys(mapping))]

  defp input(_disabled), do: []

  # Said once at start-up: what is off because of its configuration, and why.
  defp report(config) do
    for error <- Config.errors(config) do
      Logger.error("[hardware] configuration error, subsystem disabled - #{error}")
    end

    for notice <- config.brightness.notices do
      Logger.warning("[hardware] brightness: #{notice}")
    end

    if config.buttons.status == :enabled and config.buttons.mapping == %{} do
      Logger.warning("[hardware] buttons are enabled but no JUKEBOX_BUTTON_* code is assigned")
    end

    :ok
  end
end
