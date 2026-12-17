defmodule Jukebox.Hardware.AmbienceTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog
  import Jukebox.Test.HardwareHelpers

  alias Jukebox.{Animation, AudioAnalysis, Theme}
  alias Jukebox.AudioAnalysis.Frame
  alias Jukebox.Hardware.{Ambience, Events, Lane, Lights, Wled}
  alias Jukebox.Hardware.Power.Simulated, as: Power
  alias Jukebox.Hardware.Wled.Simulated, as: PretendWled
  alias Jukebox.Playback.Server, as: Playback
  alias Jukebox.Theme.Palette

  @config %{
    status: :enabled,
    wled_url: "http://wled.test",
    control: :power,
    follow_theme: true,
    follow_tempo: true,
    segment_id: 0,
    transition_ms: 1_500,
    debounce_ms: 20,
    timeout_ms: 1_500,
    tempo_interval_ms: 500,
    tempo_smoothing_ms: 2_000,
    tempo_hold_ms: 2_000,
    tempo_fallback_ms: 3_000,
    tempo_min_sx_delta: 3,
    errors: []
  }

  # The production rules with shorter waits.
  @fast [tempo_interval_ms: 40, write_spacing_ms: 10, observe_ms: 60_000, backoff_ms: [40, 80]]
  @native %{source: :native, threshold: 0.45, stale_ms: 500}
  @pink %{"primary" => [340, 60, 78], "secondary" => [200, 55, 78], "accent" => [340, 65, 56]}
  @default_col [[247, 217, 111, 0], [147, 213, 244, 0], [233, 103, 161, 0]]

  defp start(opts \\ []) do
    id = System.unique_integer([:positive])

    power =
      Keyword.get_lazy(opts, :power, fn -> start_power(Keyword.get(opts, :mode, :awake)) end)

    pubsub = power.pubsub

    child = fn spec, name -> start_supervised!(Supervisor.child_spec(spec, id: name)) end

    animation =
      child.(
        {Animation, name: :"amb_animation_#{id}", style: :waves, state_file: nil, pubsub: pubsub},
        {:animation, id}
      )

    theme = child.({Theme, name: :"amb_theme_#{id}", pubsub: pubsub, playback: nil}, {:theme, id})

    playback =
      child.(
        {Playback, name: :"amb_playback_#{id}", pubsub: pubsub, coalesce_ms: 0},
        {:playback, id}
      )

    wled = child.({PretendWled, name: :"amb_wled_#{id}"}, {:wled, id})

    lane =
      child.({Lane, name: :"amb_lane_#{id}", max_queue: 6, job_timeout_ms: 10_000}, {:lane, id})

    plug = Keyword.get(opts, :plug, &PretendWled.plug/1).(wled)

    context = %{
      power: power,
      pubsub: pubsub,
      animation: animation,
      theme: theme,
      playback: playback,
      wled: wled,
      lane: lane,
      req_options: [plug: plug],
      id: id
    }

    if before = opts[:before], do: before.(context)

    ambience =
      child.(
        {Ambience,
         [
           name: :"ambience_#{id}",
           config: Map.merge(@config, Map.new(Keyword.get(opts, :config, []))),
           lane: lane,
           monitor: power.monitor,
           pubsub: pubsub,
           animation: animation,
           theme: theme,
           playback: playback,
           req_options: [plug: plug],
           audio: Keyword.get(opts, :audio, @native),
           allow_simulated_tempo: Keyword.get(opts, :allow_simulated_tempo, false),
           core: Keyword.merge(@fast, Keyword.get(opts, :core, []))
         ] ++ Keyword.take(opts, [:strip_status])},
        {:ambience, id}
      )

    Map.put(context, :ambience, ambience)
  end

  defp settled(context) do
    eventually(fn ->
      match?(
        %{sync: sync, pending?: false} when sync != :pending,
        Ambience.status(context.ambience)
      )
    end)

    context
  end

  defp segment(context), do: hd(PretendWled.snapshot(context.wled).state["seg"])
  defp on?(context), do: PretendWled.snapshot(context.wled).state["on"]
  defp requests(context), do: Enum.reverse(PretendWled.snapshot(context.wled).requests)
  defp posts(context), do: for(%{method: "POST", body: body} <- requests(context), do: body)

  defp report(context, key, colors) do
    Theme.set_artwork(context.theme, key)
    :ok = Theme.report(context.theme, key, colors)
    {:ok, palette} = Palette.from_report(key, colors)
    palette |> Palette.led_colors() |> Enum.map(fn {r, g, b} -> [r, g, b, 0] end)
  end

  defp play(context, track \\ "Song") do
    Playback.notify(context.playback, {:session_started, %{}})

    Playback.notify(
      context.playback,
      {:track_changed, %{title: track, artist: "Band", track_id: track}}
    )

    Playback.notify(context.playback, {:playback_changed, :playing})
    Playback.sync(context.playback)
  end

  defp frames(context, bpm, confidence, count) do
    for _n <- 1..count do
      AudioAnalysis.publish(context.pubsub, %Frame{
        level: 0.5,
        bass: 0.5,
        onset: 0.0,
        beat_id: 1,
        bpm: bpm,
        confidence: confidence
      })

      Process.sleep(10)
    end
  end

  defp subscribers(pubsub, topic), do: Registry.count_match(pubsub, topic, :_)

  describe "a lit strip" do
    test "gets the screen's appearance in one request, after a look at the firmware" do
      context = start() |> settled()

      assert [%{"on" => true, "tt" => 15, "udpn" => %{"nn" => true}, "seg" => [segment]}] =
               posts(context)

      assert segment == %{
               "id" => 0,
               "fx" => 67,
               "pal" => 4,
               "ix" => 128,
               "sx" => 45,
               "col" => @default_col
             }

      assert %{"fx" => 67, "pal" => 4, "sx" => 45, "col" => @default_col} = segment(context)
      assert on?(context)

      assert %{
               sync: :active,
               configuration: :enabled,
               errors: [],
               mode: :waves,
               device: %{name: "Simulated WLED", version: "0.14.4"},
               tempo: %{source: :native}
             } = Ambience.status(context.ambience)
    end

    test "only reads the five documents and only writes the state: no configuration, no preset" do
      context = start() |> settled()
      report(context, "art-1", @pink)
      Animation.set(context.animation, :party)
      eventually(fn -> segment(context)["fx"] == 68 end)

      for %{method: method, path: path} <- requests(context) do
        assert path in Wled.documents()
        assert method == "GET" or path == "/json/state"
        refute path =~ "cfg"
      end

      for body <- posts(context) do
        refute Map.has_key?(body, "ps")
        refute Map.has_key?(body, "psave")
        refute Map.has_key?(body, "bri")
      end

      # And it has no way to the power controller.
      assert Power.commands(context.power.power) == []
      assert PretendWled.snapshot(context.wled).state["bri"] == 64
    end

    test "follows the palette of the screen" do
      context = start() |> settled()
      PretendWled.clear_log(context.wled)

      colours = report(context, "art-1", @pink)
      eventually(fn -> segment(context)["col"] == colours end)
      settled(context)

      assert posts(context) == [
               %{"tt" => 15, "udpn" => %{"nn" => true}, "seg" => [%{"id" => 0, "col" => colours}]}
             ]

      assert %{palette: %{source: :artwork, key: "art-1"}} = Ambience.status(context.ambience)

      # The artwork goes away: back to the default colours of the screen.
      Theme.set_artwork(context.theme, "art-2")
      :ok = Theme.report(context.theme, "art-2", nil)
      eventually(fn -> segment(context)["col"] == @default_col end)
    end

    test "follows the animation button" do
      context = start() |> settled()
      PretendWled.clear_log(context.wled)

      assert Animation.cycle(context.animation) == :chase
      eventually(fn -> segment(context)["fx"] == 54 end)
      settled(context)

      assert [%{"seg" => [%{"fx" => 54, "pal" => 0, "ix" => 110, "sx" => 70}]} = body] =
               posts(context)

      refute Map.has_key?(body, "on")
    end

    test "follows the tempo with requests that hold the speed only" do
      context = start(config: [tempo_min_sx_delta: 3]) |> settled()
      Animation.set(context.animation, :party)
      eventually(fn -> segment(context)["fx"] == 68 end)
      play(context)
      PretendWled.clear_log(context.wled)

      frames(context, 180, 0.9, 12)
      eventually(fn -> segment(context)["sx"] == 140 end)

      assert posts(context) == [
               %{"udpn" => %{"nn" => true}, "seg" => [%{"id" => 0, "sx" => 140}]}
             ]

      assert %{tempo: %{status: status, filtered_bpm: 180.0, applied_sx: 140, raw_bpm: 180.0}} =
               Ambience.status(context.ambience)

      assert status in [:following, :holding]
    end

    test "does not follow a tempo while nothing plays, or one the analyser is unsure of" do
      context = start() |> settled()
      Animation.set(context.animation, :party)
      eventually(fn -> segment(context)["fx"] == 68 end)
      settled(context)
      PretendWled.clear_log(context.wled)

      frames(context, 180, 0.9, 8)
      play(context)
      frames(context, 180, 0.3, 8)

      assert posts(context) == []
      assert Ambience.status(context.ambience).tempo.status == :acquiring
    end

    test "tells the simulator when something worth showing changed" do
      context = start() |> settled()
      Events.subscribe(context.pubsub)
      Animation.set(context.animation, :party)
      assert_receive {:hardware_changed, :ambience}
    end
  end

  describe "a strip that is not lit" do
    test "standby switches WLED off, sends nothing more, and the wake-up restores the current look" do
      context = start() |> settled()

      set_mode(context.power, :standby)
      eventually(fn -> on?(context) == false end)
      settled(context)
      assert List.last(posts(context)) == %{"on" => false, "udpn" => %{"nn" => true}}

      PretendWled.clear_log(context.wled)
      colours = report(context, "art-1", @pink)
      Animation.set(context.animation, :party)
      play(context)
      frames(context, 180, 0.9, 10)
      Process.sleep(100)

      assert requests(context) == []

      assert %{
               sync: :suppressed,
               power: %{state: :dark, reason: :standby},
               tempo: %{status: :power_suppressed}
             } =
               Ambience.status(context.ambience)

      set_mode(context.power, :awake)
      eventually(fn -> on?(context) end)
      settled(context)

      assert [%{"on" => true, "seg" => [%{"fx" => 68, "col" => ^colours}]} | _speed] =
               posts(context)

      assert Enum.count(posts(context), &Map.has_key?(&1, "on")) == 1
    end

    test "started during a standby: the firmware is read, nothing is written" do
      context = start(mode: :standby) |> settled()
      eventually(fn -> Ambience.status(context.ambience).device != nil end)
      Process.sleep(50)

      for body <- posts(context), do: assert(body == %{"on" => false, "udpn" => %{"nn" => true}})
      refute Enum.any?(posts(context), &(&1["on"] == true))
    end

    test "the strip button (power mode) switching the supply off does the same" do
      context = start() |> settled()

      {:ok, _ack} = Power.command(context.power.power, ["strip", "off"])
      refresh(context.power)
      eventually(fn -> on?(context) == false end)
      assert Ambience.status(context.ambience).power == %{state: :dark, reason: :strip_off}

      {:ok, _ack} = Power.command(context.power.power, ["strip", "on"])
      refresh(context.power)
      eventually(fn -> on?(context) end)
    end

    test "an unreadable power controller stops everything, without switching anything" do
      context = start() |> settled()
      PretendWled.clear_log(context.wled)

      Power.set_available(context.power.power, false)
      capture_log(fn -> refresh(context.power) end)
      report(context, "art-1", @pink)
      Animation.set(context.animation, :party)
      Process.sleep(100)

      assert requests(context) == []
      assert %{sync: :suppressed, power: %{state: :unknown}} = Ambience.status(context.ambience)
      assert on?(context)
    end

    test "an on that is still on its way when standby begins does not leave the strip on" do
      context = start(mode: :standby, config: [timeout_ms: 2_000])
      eventually(fn -> Ambience.status(context.ambience).device != nil end)
      settled(context)

      PretendWled.set_mode(context.wled, :slow, 250)
      set_mode(context.power, :awake)
      eventually(fn -> Ambience.status(context.ambience).pending? end)
      set_mode(context.power, :standby)
      PretendWled.set_mode(context.wled, :ok)

      eventually(fn ->
        List.last(posts(context)) == %{"on" => false, "udpn" => %{"nn" => true}}
      end)

      settled(context)
      Process.sleep(300)
      assert on?(context) == false
    end

    test "a request still waiting in the queue when standby begins is never started" do
      context = start(mode: :standby)
      eventually(fn -> Ambience.status(context.ambience).device != nil end)
      settled(context)
      PretendWled.clear_log(context.wled)

      test = self()

      Lane.submit(context.lane, fn ->
        send(test, :lane_busy)
        Process.sleep(200)
      end)

      assert_receive :lane_busy

      set_mode(context.power, :awake)
      eventually(fn -> Ambience.status(context.ambience).pending? end)
      set_mode(context.power, :standby)

      settled(context)
      Process.sleep(300)

      refute Enum.any?(posts(context), &(&1["on"] == true))
      assert Enum.all?(posts(context), &(&1 == %{"on" => false, "udpn" => %{"nn" => true}}))
      assert on?(context) != nil
      assert Ambience.status(context.ambience).counts.skipped >= 1
    end
  end

  describe "WLED in trouble" do
    test "unreachable: marked offline, retried, and brought up to date when it is back" do
      context = start() |> settled()
      PretendWled.set_mode(context.wled, :down)

      log =
        capture_log(fn ->
          report(context, "art-1", @pink)
          eventually(fn -> Ambience.status(context.ambience).sync == :offline end)
          assert %{last_error: %{reason: :unreachable}} = Ambience.status(context.ambience)

          report(context, "art-2", %{"primary" => [20, 60, 70]})
          Animation.set(context.animation, :party)
          Process.sleep(150)
        end)

      assert log =~ "[ambience] WLED request failed"
      refute log =~ "wled.test"

      PretendWled.clear_log(context.wled)
      PretendWled.set_mode(context.wled, :ok)
      eventually(fn -> Ambience.status(context.ambience).sync == :active end)

      [colour] =
        Palette.from_report("k", %{"primary" => [20, 60, 70]}) |> elem(1) |> Palette.led_colors()

      slot = Tuple.to_list(colour) ++ [0]
      assert %{"fx" => 68, "col" => [^slot, ^slot, ^slot]} = segment(context)
      # One request brought it up to date, not one per change that was missed.
      assert length(posts(context)) == 1
    end

    test "slower than the time limit: a timeout, and the caller is not held up" do
      context = start(config: [timeout_ms: 200]) |> settled()
      PretendWled.set_mode(context.wled, :slow, 1_000)

      capture_log(fn ->
        started = System.monotonic_time(:millisecond)
        report(context, "art-1", @pink)

        eventually(fn ->
          match?(%{last_error: %{reason: :timeout}}, Ambience.status(context.ambience))
        end)

        assert System.monotonic_time(:millisecond) - started < 800
        # The process itself stays responsive.
        assert %{sync: :offline} = Ambience.status(context.ambience)
      end)
    end

    test "a strip going dark while WLED is slow still gets its off first" do
      context = start(core: [backoff_ms: [5_000]]) |> settled()
      PretendWled.set_mode(context.wled, :down)

      capture_log(fn ->
        report(context, "art-1", @pink)
        eventually(fn -> Ambience.status(context.ambience).sync == :offline end)
      end)

      assert Ambience.status(context.ambience).retry_in_ms > 3_000

      PretendWled.set_mode(context.wled, :ok)
      set_mode(context.power, :standby)
      eventually(fn -> on?(context) == false end)
    end

    test "a firmware without an effect: Solid, and a look again on request" do
      context = start(before: fn context -> PretendWled.set_reserved(context.wled, [67]) end)

      capture_log(fn -> settled(context) end)
      assert %{"fx" => 0, "pal" => 0} = segment(context)
      assert %{effect: %{name: "Solid", note: note}} = Ambience.status(context.ambience)
      assert note =~ "Colorwaves"

      PretendWled.set_reserved(context.wled, [])
      Ambience.refresh(context.ambience)
      eventually(fn -> segment(context)["fx"] == 67 end)
      assert Ambience.status(context.ambience).effect.note == nil
    end

    test "a controller that restarted gets the appearance again; an effect chosen by hand is kept" do
      context = start(core: [observe_ms: 60]) |> settled()

      PretendWled.manual(context.wled, %{"fx" => 9})

      capture_log(fn ->
        eventually(fn -> Ambience.status(context.ambience).effect.manual_fx == 9 end)
      end)

      Process.sleep(150)
      assert segment(context)["fx"] == 9

      Animation.set(context.animation, :chase)
      eventually(fn -> segment(context)["fx"] == 54 end)
    end
  end

  describe "the switches" do
    test "off in the configuration: a process that does nothing and listens to nothing" do
      context = start(config: [status: :disabled])
      Process.sleep(50)

      assert Ambience.status(context.ambience) == %{
               sync: :disabled,
               configuration: :disabled,
               errors: []
             }

      assert Ambience.set(context.ambience, :enabled, true) == {:error, :unavailable}
      assert Ambience.refresh(context.ambience) == :ok

      Animation.set(context.animation, :party)
      report(context, "art-1", @pink)
      set_mode(context.power, :standby)
      Process.sleep(50)

      assert requests(context) == []

      for topic <- [AudioAnalysis.topic(), Animation.topic(), "theme"],
          do: assert(subscribers(context.pubsub, topic) == 0)
    end

    test "a configuration with errors is reported and nothing is sent" do
      errors = ["JUKEBOX_WLED_AMBIENCE_ENABLED=true needs JUKEBOX_WLED_URL"]
      context = start(config: [status: :invalid, wled_url: nil, errors: errors])
      Process.sleep(50)

      assert Ambience.status(context.ambience) == %{
               sync: :disabled,
               configuration: :invalid,
               errors: errors
             }

      assert requests(context) == []
    end

    test "can be changed while running" do
      context = start() |> settled()
      Animation.set(context.animation, :party)
      eventually(fn -> segment(context)["fx"] == 68 end)
      play(context)
      frames(context, 180, 0.9, 12)
      eventually(fn -> segment(context)["sx"] == 140 end)

      assert Ambience.set(context.ambience, :follow_tempo, false) == :ok
      eventually(fn -> segment(context)["sx"] == 85 end)
      assert Ambience.status(context.ambience).tempo.status == :disabled

      assert Ambience.set(context.ambience, :enabled, false) == :ok
      settled(context)
      PretendWled.clear_log(context.wled)
      report(context, "art-1", @pink)
      Animation.set(context.animation, :calm)
      set_mode(context.power, :standby)
      Process.sleep(100)

      assert requests(context) == []
      assert Ambience.status(context.ambience).sync == :disabled
    end

    test "theme off in the configuration: colours and effect are left to WLED" do
      context = start(config: [follow_theme: false]) |> settled()
      report(context, "art-1", @pink)
      Animation.set(context.animation, :party)
      Process.sleep(100)

      assert posts(context) == [%{"on" => true, "udpn" => %{"nn" => true}}]
      assert %{"fx" => 0, "col" => [[255, 160, 0, 0] | _rest]} = segment(context)
    end
  end

  describe "where the tempo comes from" do
    test "the analysis is listened to once, and only when its tempo may be used" do
      native = start()
      assert subscribers(native.pubsub, AudioAnalysis.topic()) == 1

      off = start(audio: %{source: :disabled, threshold: 0.45, stale_ms: 500}) |> settled()
      assert subscribers(off.pubsub, AudioAnalysis.topic()) == 0
      assert %{status: :disabled, source: :disabled} = Ambience.status(off.ambience).tempo
    end

    test "made-up music never drives the strip unless that was allowed (development)" do
      simulated = %{source: :simulated, threshold: 0.45, stale_ms: 500}

      production = start(audio: simulated) |> settled()
      assert subscribers(production.pubsub, AudioAnalysis.topic()) == 0
      Animation.set(production.animation, :party)
      eventually(fn -> segment(production)["fx"] == 68 end)
      play(production)
      PretendWled.clear_log(production.wled)
      frames(production, 180, 0.9, 10)
      assert posts(production) == []
      assert %{status: :disabled, source: :simulated} = Ambience.status(production.ambience).tempo

      development = start(audio: simulated, allow_simulated_tempo: true) |> settled()
      assert subscribers(development.pubsub, AudioAnalysis.topic()) == 1
      assert %{source: :simulated, status: status} = Ambience.status(development.ambience).tempo
      assert status != :disabled
    end
  end

  describe "the strip switched through WLED (JUKEBOX_STRIP_CONTROL=wled)" do
    # The strip button's process and this one, on the same queue, in front of
    # a controller that counts the requests it is serving at the same moment.
    defp start_wled_mode do
      power = start_power(:awake)
      test = self()
      lights = :"amb_lights_#{System.unique_integer([:positive])}"
      busy = :counters.new(2, [])

      counting = fn wled ->
        inner = PretendWled.plug(wled)

        fn conn ->
          :counters.add(busy, 1, 1)
          if :counters.get(busy, 1) > 1, do: :counters.add(busy, 2, 1)
          Process.sleep(3)
          conn = inner.(conn)
          :counters.sub(busy, 1, 1)
          conn
        end
      end

      start_lights = fn context ->
        start_supervised!(
          {Lights,
           name: lights,
           strip: %{status: :enabled, control: :wled, wled_url: "http://wled.test", errors: []},
           power_command: fn args -> Power.command(power.power, args) end,
           monitor: power.monitor,
           pubsub: power.pubsub,
           report: fn command, result -> send(test, {:report, command, result}) end,
           confirm_ms: 150,
           wled_sync_ms: 10,
           wled_lane: context.lane,
           wled_req_options: context.req_options,
           clear_wled_on_standby: true}
        )

        eventually(fn -> Lights.status(lights).strip.confirmed == true end)
      end

      context =
        start(
          power: power,
          plug: counting,
          config: [control: :wled],
          before: start_lights,
          strip_status: fn -> Lights.status(lights).strip end
        )

      context
      |> Map.merge(%{lights: lights, overlaps: fn -> :counters.get(busy, 2) end})
      |> settled()
    end

    defp ambience_posts(context), do: Enum.reject(posts(context), &(&1["v"] == true))

    test "the appearance is sent without ever saying on or off" do
      context = start_wled_mode()

      assert [%{"seg" => [%{"fx" => 67, "col" => @default_col}]} = body] = ambience_posts(context)
      refute Map.has_key?(body, "on")
      assert Ambience.status(context.ambience).control == :wled
    end

    test "one queue with the strip button: never two requests at the controller at once" do
      context = start_wled_mode()
      play(context)

      for n <- 1..4 do
        report(context, "art-#{n}", %{"primary" => [n * 60, 60, 70]})
        Animation.cycle(context.animation)
        Lights.toggle(context.lights, :strip)
        frames(context, 100 + n * 20, 0.9, 6)
      end

      eventually(fn -> Lights.status(context.lights).strip.pending == 0 end)
      settled(context)

      assert length(requests(context)) > 10
      assert context.overlaps.() == 0
      for body <- ambience_posts(context), do: refute(Map.has_key?(body, "on"))
      assert Power.commands(context.power.power) -- [["strip", "on"]] == []
    end

    test "the strip button off: nothing is sent, not even an off; on again: the current look" do
      context = start_wled_mode()

      assert Lights.toggle(context.lights, :strip) == {:ok, :accepted}
      assert_receive {:report, :toggle_strip, {:ok, {:light, :strip, false}}}

      eventually(fn ->
        Ambience.status(context.ambience).power == %{state: :dark, reason: :strip_off}
      end)

      settled(context)
      PretendWled.clear_log(context.wled)

      colours = report(context, "art-1", @pink)
      Animation.set(context.animation, :party)
      Process.sleep(100)
      assert posts(context) == []
      assert on?(context) == false

      assert Lights.toggle(context.lights, :strip) == {:ok, :accepted}
      assert_receive {:report, :toggle_strip, {:ok, {:light, :strip, true}}}
      eventually(fn -> segment(context)["fx"] == 68 end)
      settled(context)

      assert [%{"seg" => [%{"fx" => 68, "col" => ^colours}]} = body] = ambience_posts(context)
      refute Map.has_key?(body, "on")
    end

    test "standby: the strip button's process switches WLED off and back on; this one only follows" do
      context = start_wled_mode()
      PretendWled.clear_log(context.wled)

      set_mode(context.power, :standby)
      eventually(fn -> on?(context) == false end)
      eventually(fn -> Ambience.status(context.ambience).sync == :suppressed end)
      colours = report(context, "art-1", @pink)
      Process.sleep(100)
      assert ambience_posts(context) == []

      set_mode(context.power, :awake)
      eventually(fn -> on?(context) end)
      eventually(fn -> segment(context)["col"] == colours end)
      settled(context)

      assert Enum.filter(posts(context), &Map.has_key?(&1, "on")) == [
               %{"on" => false, "v" => true},
               %{"on" => true, "v" => true}
             ]

      for body <- ambience_posts(context), do: refute(Map.has_key?(body, "on"))
      refute ["strip", "toggle"] in Power.commands(context.power.power)
    end

    test "a strip that was off in WLED stays off through a standby" do
      context = start_wled_mode()
      Lights.toggle(context.lights, :strip)
      assert_receive {:report, :toggle_strip, {:ok, {:light, :strip, false}}}

      set_mode(context.power, :standby)
      set_mode(context.power, :awake)
      Process.sleep(200)
      settled(context)

      assert on?(context) == false
      assert Ambience.status(context.ambience).sync == :suppressed
    end

    test "without news from the strip button's process the state is unknown, and nothing is sent" do
      context =
        start(config: [control: :wled], strip_status: fn -> exit(:noproc) end)
        |> settled()

      report(context, "art-1", @pink)
      Process.sleep(100)

      assert posts(context) == []

      assert %{sync: :suppressed, power: %{state: :unknown, reason: :lights_unavailable}} =
               Ambience.status(context.ambience)
    end
  end
end
