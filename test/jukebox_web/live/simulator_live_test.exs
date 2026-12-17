defmodule JukeboxWeb.SimulatorLiveTest do
  # The simulator is compiled in test (config :jukebox, simulator: true) but,
  # exactly like production, it is not routed, so it is mounted in isolation.
  use JukeboxWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Jukebox.Test.HardwareHelpers, only: [eventually: 1]

  alias Jukebox.Animation
  alias Jukebox.AudioAnalysis.SimulatedSource
  alias Jukebox.MetadataSources.Demo
  alias Jukebox.Playback.Server
  alias Jukebox.RemoteControls

  setup do
    reset_world()
    on_exit(&reset_world/0)
    :ok
  end

  defp reset_world do
    Demo.reset()
    RemoteControls.Demo.clear()
    Server.reset()
    Animation.set(:waves)
    Jukebox.Hardware.Power.Simulated.set_available(true)
    Jukebox.Hardware.Power.Simulated.set_mode(:awake)
    Jukebox.Hardware.Brightness.Simulated.set_available(true)
    Jukebox.Hardware.Brightness.Desired.update(fn _current -> 1000 end)
  end

  test "drives a complete session from the controls", %{conn: conn} do
    {:ok, view, html} = live_isolated(conn, JukeboxWeb.SimulatorLive)
    assert html =~ "Kiosk preview"
    assert has_element?(view, "#kiosk-preview[src='/']")

    view |> element("button", "Start session") |> render_click()
    Server.sync()
    assert %{session_status: :active, title: "Neon Milkshake"} = Server.get_state()
    assert render(view) =~ "Neon Milkshake"

    view |> element("button", "Paused") |> render_click()
    Server.sync()
    assert %{playback_status: :paused} = Server.get_state()

    view |> element("button", "2. Paper Moon Parade") |> render_click()
    Server.sync()
    assert %{title: "Paper Moon Parade"} = Server.get_state()

    view |> element("button", "No artwork") |> render_click()
    Server.sync()
    assert %{artwork: nil} = Server.get_state()

    view
    |> form("#track-form", track: %{title: "Edited title", artist: "", album: "LP"})
    |> render_submit()

    Server.sync()
    assert %{title: "Edited title", artist: nil, album: "LP"} = Server.get_state()

    view
    |> form("#progress-form", progress: %{position: "30", duration: "120"})
    |> render_submit()

    Server.sync()
    assert %{position_ms: 30_000, duration_ms: 120_000} = Server.get_state()

    view |> element("button", "Disconnect metadata") |> render_click()
    Server.sync()
    assert %{metadata_connected?: false} = Server.get_state()
    view |> element("button", "Reconnect metadata") |> render_click()
    Server.sync()
    assert %{metadata_connected?: true} = Server.get_state()

    view |> element("button", "Remote unavailable") |> render_click()
    Server.sync()
    assert %{remote_control: :unavailable} = Server.get_state()

    view |> element("button", "End session") |> render_click()
    Server.sync()
    assert %{session_status: :ending} = Server.get_state()
  end

  test "physical button presses go through the fake input and are logged", %{conn: conn} do
    {:ok, view, _} = live_isolated(conn, JukeboxWeb.SimulatorLive)
    view |> element("button", "Start session") |> render_click()
    view |> element("button", "⏭ Next") |> render_click()
    assert RemoteControls.Demo.last_command() == :next_track
    assert has_element?(view, "#command-log code", "next_track")
    Server.sync()
    assert %{title: "Paper Moon Parade"} = Server.get_state()
  end

  test "the animation button cycles the style through the fake input", %{conn: conn} do
    {:ok, view, _} = live_isolated(conn, JukeboxWeb.SimulatorLive)
    assert has_element?(view, "#animation-styles .is-active[data-style=waves]")

    view |> element("#animation-button") |> render_click()
    assert Animation.get() == :chase
    assert has_element?(view, "#animation-styles .is-active[data-style=chase]")
    assert has_element?(view, "#command-log code", "cycle_animation")

    # A second press inside the debounce window would be swallowed, exactly
    # like switch bounce on the real button.
    Process.sleep(100)
    view |> element("#animation-button") |> render_click()
    assert Animation.get() == :party
    assert has_element?(view, "#animation-styles .is-active[data-style=party]")

    view |> element("button", "Reset everything") |> render_click()
    assert Animation.get() == :chase
    assert has_element?(view, "#animation-styles .is-active[data-style=chase]")
  end

  describe "physical controls card" do
    setup do
      # The pretend encoder is shared by these tests: stay clear of the
      # debounce window of a key the previous test has just released.
      Process.sleep(100)
    end

    test "a raw key press goes through the real dispatcher, once", %{conn: conn} do
      {:ok, view, _} = live_isolated(conn, JukeboxWeb.SimulatorLive)
      assert has_element?(view, "#hardware-power-mode", "awake")
      assert has_element?(view, "#hardware-connection", "Simulated button encoder")

      view |> element("#hardware-tap-animation_next") |> render_click()

      eventually(fn -> Animation.get() == :chase end)
      eventually(fn -> has_element?(view, "#hardware-last-accepted", "animation_next") end)
      assert has_element?(view, "#animation-styles .is-active[data-style=chase]")
      assert has_element?(view, "#command-log code", "cycle_animation")
    end

    test "lights and software dimming show what was confirmed", %{conn: conn} do
      {:ok, view, _} = live_isolated(conn, JukeboxWeb.SimulatorLive)
      before = Jukebox.Hardware.status().lights.disco.confirmed

      view |> element("#hardware-tap-disco_toggle") |> render_click()
      eventually(fn -> Jukebox.Hardware.status().lights.disco.confirmed == not before end)
      state = if before, do: "off", else: "on"
      eventually(fn -> has_element?(view, "#hardware-light-disco", state) end)
      eventually(fn -> has_element?(view, "#command-log code", "toggle_disco") end)

      # Software dimming starts at the neutral 1.0: one press down is 0.9.
      view |> element("#hardware-tap-brightness_down") |> render_click()
      eventually(fn -> Jukebox.Hardware.status().brightness.applied_coefficient == 0.9 end)
      eventually(fn -> has_element?(view, "#hardware-brightness", "0.9 applied") end)
      assert has_element?(view, "#hardware-brightness", "0.9 desired")
      eventually(fn -> has_element?(view, "#command-log code", "brightness_down") end)
    end

    test "the pretend X server can go away and come back", %{conn: conn} do
      {:ok, view, _} = live_isolated(conn, JukeboxWeb.SimulatorLive)
      eventually(fn -> Jukebox.Hardware.status().brightness.x11_ready? end)

      ExUnit.CaptureLog.capture_log(fn ->
        view |> element("#hardware-display-down") |> render_click()
        view |> element("#hardware-tap-brightness_down") |> render_click()

        # The press is taken (the desired value moves) but nothing is applied.
        eventually(fn -> has_element?(view, "#hardware-brightness", "x11_unavailable") end)
        assert has_element?(view, "#hardware-brightness", "0.9 desired")

        view |> element("#hardware-display-up") |> render_click()
        eventually(fn -> has_element?(view, "#hardware-brightness", "0.9 applied") end)
      end)
    end

    test "in standby, or without the controller, the keys do nothing", %{conn: conn} do
      {:ok, view, _} = live_isolated(conn, JukeboxWeb.SimulatorLive)

      view |> element("#hardware-power-standby") |> render_click()
      assert has_element?(view, "#hardware-power-mode", "standby")
      assert has_element?(view, "#hardware-power-standby.is-active")

      discarded = Jukebox.Hardware.status().buttons.counts.discarded_not_awake
      view |> element("#hardware-tap-animation_next") |> render_click()

      eventually(fn ->
        Jukebox.Hardware.status().buttons.counts.discarded_not_awake == discarded + 1
      end)

      assert Animation.get() == :waves

      ExUnit.CaptureLog.capture_log(fn ->
        view |> element("#hardware-power-down") |> render_click()
        assert has_element?(view, "#hardware-power-mode", "unknown")
        assert has_element?(view, "#hardware-errors", "missing")

        # A different key: the previous one was released moments ago, and a
        # press that close to it would be taken for contact bounce.
        view |> element("#hardware-tap-next") |> render_click()

        eventually(fn ->
          Jukebox.Hardware.status().buttons.counts.discarded_not_awake == discarded + 2
        end)
      end)

      view |> element("button", "Reset everything") |> render_click()
      assert has_element?(view, "#hardware-power-mode", "awake")
      assert Animation.get() == :chase
    end
  end

  describe "LED strip card" do
    alias Jukebox.Hardware.Ambience
    alias Jukebox.Hardware.Wled.Simulated, as: PretendWled

    setup do
      reset_strip()
      on_exit(&reset_strip/0)
      :ok
    end

    defp reset_strip do
      Jukebox.Hardware.Power.Simulated.set_mode(:awake)
      Jukebox.Hardware.Power.Monitor.snapshot()
      PretendWled.reset()
      for flag <- [:enabled, :follow_theme, :follow_tempo], do: Ambience.set(flag, true)
      Ambience.refresh()
      eventually(fn -> Ambience.status().sync == :active end)
    end

    defp refresh_card(view) do
      send(view.pid, :refresh_strip)
      render(view)
    end

    test "shows what the strip is asked to show, and the requests that said so", %{conn: conn} do
      {:ok, view, _} = live_isolated(conn, JukeboxWeb.SimulatorLive)

      assert has_element?(view, "#strip-card #strip-sync", "active")
      assert has_element?(view, "#strip-power", "lit")
      assert has_element?(view, "#strip-power", "on/off by power")
      assert has_element?(view, "#strip-palette", "default")
      assert has_element?(view, "#strip-palette .sim-swatch--sent", "#F7D96F")
      assert has_element?(view, "#strip-effect", "waves → Colorwaves (fx 67, pal 4)")
      assert has_element?(view, "#strip-segment", "0 (ok)")
      assert has_element?(view, "#strip-tempo", "source disabled")
      assert has_element?(view, "#strip-tempo", "(needs 0.45)")
      # No button relies on a "value" attribute, which a browser overwrites.
      refute has_element?(view, "#strip-card [phx-value-value]")
      assert has_element?(view, "#strip-device", "Simulated WLED")
      assert has_element?(view, "#strip-last", "acknowledged")
      assert has_element?(view, "#strip-requests li code")
      refute has_element?(view, "#strip-off")
    end

    test "the animation button changes the effect on the pretend controller", %{conn: conn} do
      {:ok, view, _} = live_isolated(conn, JukeboxWeb.SimulatorLive)

      Animation.set(:party)
      eventually(fn -> hd(PretendWled.snapshot().state["seg"])["fx"] == 68 end)
      eventually(fn -> has_element?(view, "#strip-effect", "party → Bpm (fx 68, pal 4)") end)
      assert has_element?(view, "#strip-requests li code", "mode")
    end

    test "the switches are the ones of the running application", %{conn: conn} do
      {:ok, view, _} = live_isolated(conn, JukeboxWeb.SimulatorLive)
      assert has_element?(view, "#strip-flag-follow_tempo.is-active", "on")

      view |> element("#strip-flag-follow_tempo") |> render_click()
      assert %{follow_tempo?: false, follow_theme?: true} = Ambience.status().flags
      assert has_element?(view, "#strip-flag-follow_tempo:not(.is-active)", "off")

      view |> element("#strip-flag-enabled") |> render_click()
      assert Ambience.status().sync == :disabled
      assert has_element?(view, "#strip-sync", "disabled")

      # Values the page never offers are ignored.
      render_hook(view, "strip_flag", %{"flag" => "wled_url", "to" => "on"})
      render_hook(view, "strip_flag", %{"flag" => "enabled", "to" => "http://elsewhere.test"})
      assert Ambience.status().sync == :disabled

      # What a browser really sends for a click on a button: its attributes,
      # plus the button's own (empty) value.
      render_hook(view, "strip_flag", %{"flag" => "enabled", "to" => "on", "value" => ""})
      assert Ambience.status().flags.enabled?
      render_hook(view, "strip_flag", %{"flag" => "enabled", "to" => "off", "value" => ""})
      assert Ambience.status().sync == :disabled

      view |> element("button", "Reset everything") |> render_click()
      assert %{enabled?: true, follow_theme?: true, follow_tempo?: true} = Ambience.status().flags
    end

    test "standby is shown as suppressed, with WLED switched off", %{conn: conn} do
      {:ok, view, _} = live_isolated(conn, JukeboxWeb.SimulatorLive)

      Jukebox.Hardware.Power.Simulated.set_mode(:standby)
      Jukebox.Hardware.Power.Monitor.snapshot()
      eventually(fn -> PretendWled.snapshot().state["on"] == false end)

      eventually(fn -> has_element?(view, "#strip-sync", "suppressed") end)
      assert has_element?(view, "#strip-power", "dark (:standby)")
      assert has_element?(view, "#strip-requests li code", "off")
    end

    test "the pretend controller can be unreachable, restarted and changed by hand", %{conn: conn} do
      {:ok, view, _} = live_isolated(conn, JukeboxWeb.SimulatorLive)
      assert has_element?(view, "#wled-ok.is-active")

      ExUnit.CaptureLog.capture_log(fn ->
        view |> element("#wled-down") |> render_click()
        assert %{mode: :down} = PretendWled.snapshot()
        assert has_element?(view, "#wled-down.is-active")

        Animation.set(:chase)
        eventually(fn -> Ambience.status().sync == :offline end)
        assert refresh_card(view) =~ "next try in"
        assert has_element?(view, "#strip-sync", "offline")
        assert has_element?(view, "#strip-last", "last error :unreachable")
      end)

      view |> element("#wled-ok") |> render_click()
      eventually(fn -> Ambience.status().sync == :active end)

      view |> element("#wled-manual_off") |> render_click()
      assert PretendWled.snapshot().state["on"] == false
      view |> element("#wled-manual_rainbow") |> render_click()
      assert hd(PretendWled.snapshot().state["seg"])["fx"] == 9
      view |> element("#wled-restart") |> render_click()
      assert %{"on" => true, "seg" => [%{"fx" => 0}]} = PretendWled.snapshot().state

      ExUnit.CaptureLog.capture_log(fn ->
        view |> element("#wled-firmware_no_chase") |> render_click()
        eventually(fn -> refresh_card(view) =~ "Chase 3) is not in this firmware" end)
      end)

      view |> element("#wled-firmware_full") |> render_click()
      eventually(fn -> Ambience.status().effect.name == "Chase 3" end)

      # An action the page never offers does nothing.
      render_hook(view, "wled", %{"action" => "upload_firmware"})
      assert %{mode: :ok} = PretendWled.snapshot()
    end
  end

  test "without the simulated analyser the audio card only names the source", %{conn: conn} do
    {:ok, view, _} = live_isolated(conn, JukeboxWeb.SimulatorLive)
    assert has_element?(view, "#audio-card #audio-source code", "disabled")
    refute has_element?(view, "#audio-profiles")
  end

  test "the audio card drives the simulated analyser", %{conn: conn} do
    start_supervised!({SimulatedSource, tick_ms: nil})
    {:ok, view, _} = live_isolated(conn, JukeboxWeb.SimulatorLive)

    assert has_element?(view, "#audio-profile-steady.is-active")
    assert has_element?(view, "#audio-bpm-112.is-active")

    view |> element("#audio-profile-free_tempo") |> render_click()
    assert %{profile: :free_tempo} = SimulatedSource.snapshot()
    assert has_element?(view, "#audio-profile-free_tempo.is-active")
    refute has_element?(view, "#audio-profile-steady.is-active")

    view |> element("#audio-profile-down") |> render_click()
    assert %{profile: :down} = SimulatedSource.snapshot()

    view |> element("#audio-bpm-150") |> render_click()
    assert %{bpm: 150} = SimulatedSource.snapshot()
    assert has_element?(view, "#audio-bpm-150.is-active")

    # Values the page never offers are ignored.
    render_hook(view, "audio_profile", %{"profile" => "disco"})
    render_hook(view, "audio_bpm", %{"bpm" => "9000"})
    assert %{profile: :down, bpm: 150} = SimulatedSource.snapshot()

    view |> element("button", "Reset everything") |> render_click()
    assert %{profile: :steady, bpm: 112, index: 0} = SimulatedSource.snapshot()
    assert has_element?(view, "#audio-profile-steady.is-active")
  end

  test "edge-case presets and preview sizes", %{conn: conn} do
    {:ok, view, _} = live_isolated(conn, JukeboxWeb.SimulatorLive)
    view |> element("button", "Start session") |> render_click()
    view |> element("button[phx-value-key=emoji]") |> render_click()
    Server.sync()
    assert %{title: "Rocket Summer 🚀☀️🌈"} = Server.get_state()

    view |> element("button", "1024x600") |> render_click()
    assert has_element?(view, "#kiosk-preview[style*='width:1024px']")
  end

  test "reset clears everything", %{conn: conn} do
    {:ok, view, _} = live_isolated(conn, JukeboxWeb.SimulatorLive)
    view |> element("button", "Start session") |> render_click()
    view |> element("button", "Reset everything") |> render_click()
    Server.sync()
    assert %{session_status: :inactive, title: nil} = Server.get_state()
  end
end
