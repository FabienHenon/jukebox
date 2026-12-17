defmodule Jukebox.Hardware.Ambience.CoreTest do
  use ExUnit.Case, async: true

  alias Jukebox.Hardware.Ambience.Core
  alias Jukebox.Test.AmbienceDriver, as: D
  alias Jukebox.Theme.Palette

  @t0 1_000_000
  @local %{"nn" => true}
  @default_col [[247, 217, 111, 0], [147, 213, 244, 0], [233, 103, 161, 0]]
  @layout_keys ~w(start stop len grp spc of n mi rev frz bri cct set m12 si)

  defp palette(key, hues) do
    names = ["primary", "secondary", "accent", "accent_soft"]
    colors = hues |> Enum.zip(names) |> Map.new(fn {hue, name} -> {name, [hue, 60, 70]} end)
    {:ok, palette} = Palette.from_report(key, colors)
    palette
  end

  defp col(palette),
    do: palette |> Palette.led_colors() |> Enum.map(fn {r, g, b} -> [r, g, b, 0] end)

  defp speeds(driver),
    do:
      for(
        {_at, %{kind: :speed, payload: payload}} <- D.writes(driver),
        do: D.segment(payload)["sx"]
      )

  defp times(driver, kind), do: for({at, %{kind: ^kind}} <- D.writes(driver), do: at)

  # The rules every request must respect, whatever the scenario.
  defp assert_wellformed(driver) do
    for {_at, %{kind: kind, payload: payload}} <- D.writes(driver) do
      refute Map.has_key?(payload, "bri"), inspect(payload)
      refute Map.has_key?(payload, "ps"), inspect(payload)
      refute Map.has_key?(payload, "psave"), inspect(payload)
      refute Map.has_key?(payload, "pl"), inspect(payload)
      assert payload["udpn"] == @local
      assert Map.has_key?(payload, "on") == kind in [:activate, :off]

      for segment <- Map.get(payload, "seg", []) do
        assert segment["id"] == driver.core.config.segment_id
        assert Map.keys(segment) -- (["id", "fx", "sx", "ix", "pal", "col"] -- @layout_keys) == []
        for colour <- Map.get(segment, "col", []), do: assert([_r, _g, _b, 0] = colour)
        for key <- ["fx", "sx", "ix", "pal"], value = segment[key], do: assert(value in 0..255)
      end

      if kind == :speed do
        assert Map.keys(payload) |> Enum.sort() == ["seg", "udpn"]
        assert [segment] = payload["seg"]
        assert Map.keys(segment) |> Enum.sort() == ["id", "sx"]
      end
    end

    driver
  end

  # Four writes a second, two of them at most carrying a speed. The switch-off
  # and the activation go out at once and are not held to this.
  defp assert_paced(driver) do
    ordinary =
      for {at, %{kind: kind}} <- D.writes(driver), kind in [:mode, :palette, :speed], do: at

    for [a, b] <- Enum.chunk_every(ordinary, 2, 1, :discard), do: assert(b - a >= 250)

    with_speed = for {at, %{sets: %{sx: _sx}}} <- D.writes(driver), do: at
    for [a, b] <- Enum.chunk_every(with_speed, 2, 1, :discard), do: assert(b - a >= 500)
    driver
  end

  describe "lighting the strip (the supply is switched by this application)" do
    test "one request: on, with the whole appearance" do
      driver = D.new() |> D.lit(:waves)

      assert D.kinds(driver) == [:activate]

      assert D.last_payload(driver) == %{
               "on" => true,
               "tt" => 15,
               "udpn" => @local,
               "seg" => [
                 %{
                   "id" => 0,
                   "fx" => 67,
                   "pal" => 4,
                   "ix" => 128,
                   "sx" => 45,
                   "col" => @default_col
                 }
               ]
             }

      assert %{sync: :active, applied: %{on: true, fx: 67, sx: 45}} = D.status(driver)
      assert_wellformed(driver)
    end

    test "asks the firmware what it offers before writing anything" do
      driver = D.new() |> D.lit(:party)
      assert [{@t0, %{kind: :probe, payload: nil}}, {@t0, %{kind: :activate}}] = driver.sent

      assert %{version: "0.14.4", name: "Test strip", leds: 120, rgbw?: true} =
               D.status(driver).device
    end

    test "each style selects its effect" do
      for {style, fx, pal, ix, sx} <- [
            {:calm, 0, 0, 128, 40},
            {:waves, 67, 4, 128, 45},
            {:chase, 54, 0, 110, 70},
            {:party, 68, 4, 128, 85}
          ] do
        segment = D.new() |> D.lit(style) |> D.last_payload() |> D.segment()
        assert %{"fx" => ^fx, "pal" => ^pal, "ix" => ^ix, "sx" => ^sx} = segment
      end
    end

    test "the segment and the transition come from the configuration" do
      payload =
        D.new(%{segment_id: 3, transition_ms: 700}, wled: %{segments: [0, 3]})
        |> D.lit()
        |> D.last_payload()

      assert payload["tt"] == 7
      assert D.segment(payload)["id"] == 3

      assert (D.new(%{transition_ms: 0}) |> D.lit() |> D.last_payload())["tt"] == 0
    end

    test "nothing is written while the state of the strip is not known" do
      driver =
        D.new()
        |> D.event({:mode, :party})
        |> D.event({:palette, palette("a", [10, 120, 300])})
        |> D.event({:playback, true, :t1})
        |> D.frames(150, 0.9, 2_000)
        |> D.advance(120_000)

      assert D.writes(driver) == []
      assert %{sync: :suppressed, power: %{state: :unknown}} = D.status(driver)
    end
  end

  describe "colours" do
    test "a new palette sends the colours and nothing else, after the debounce" do
      pink = palette("art-1", [340, 200, 20])
      driver = D.new() |> D.lit(:waves) |> D.clear() |> D.event({:palette, pink})

      assert D.writes(driver) == []
      driver = D.advance(driver, 249)
      assert D.writes(driver) == []
      driver = D.advance(driver, 1)

      assert [{at, %{kind: :palette, payload: payload}}] = D.writes(driver)
      assert at == @t0 + 250

      assert payload == %{
               "tt" => 15,
               "udpn" => @local,
               "seg" => [%{"id" => 0, "col" => col(pink)}]
             }

      assert_wellformed(driver)
    end

    test "white is always zero and the order is primary, secondary, accent" do
      pink = palette("art-1", [340, 200, 20, 100])
      driver = D.new() |> D.lit() |> D.event({:palette, pink}) |> D.advance(300)

      [primary, secondary, accent] = D.segment(D.last_payload(driver))["col"]
      assert primary == Tuple.to_list(pink.colors[:primary]) ++ [0]
      assert secondary == Tuple.to_list(pink.colors[:secondary]) ++ [0]
      assert accent == Tuple.to_list(pink.colors[:accent]) ++ [0]
    end

    test "a palette of one or two colours still fills the three slots" do
      one = palette("a", [340])
      two = palette("b", [340, 200])
      driver = D.new() |> D.lit() |> D.event({:palette, one}) |> D.advance(300)
      [c] = col(one)
      assert D.segment(D.last_payload(driver))["col"] == [c, c, c]

      driver = driver |> D.event({:palette, two}) |> D.advance(300)
      [a, b] = col(two)
      assert D.segment(D.last_payload(driver))["col"] == [a, b, a]
    end

    test "a burst of changes becomes one request with the last colours" do
      palettes = for n <- 1..6, do: palette("art-#{n}", [n * 40, n * 40 + 120, n * 40 + 240])

      driver =
        Enum.reduce(palettes, D.new() |> D.lit() |> D.clear(), fn palette, driver ->
          driver |> D.event({:palette, palette}) |> D.advance(100)
        end)

      assert D.writes(driver) == []
      driver = D.advance(driver, 1_000)

      assert [{at, %{kind: :palette, payload: payload}}] = D.writes(driver)
      assert at == @t0 + 500 + 250
      assert D.segment(payload)["col"] == col(List.last(palettes))
    end

    test "the same colours again are not sent again" do
      pink = palette("art-1", [340, 200, 20])

      driver =
        D.new()
        |> D.lit()
        |> D.event({:palette, pink})
        |> D.advance(300)
        |> D.clear()
        |> D.event({:palette, pink})
        # Another artwork that happens to give the same colours.
        |> D.event({:palette, %{pink | key: "art-2"}})
        |> D.event({:palette, Palette.default()})
        |> D.event({:palette, pink})
        |> D.advance(5_000)

      assert D.writes(driver) == []
    end
  end

  describe "animation style" do
    test "a new style sends effect, palette choice, intensity, speed and colours" do
      driver = D.new() |> D.lit(:waves) |> D.clear() |> D.event({:mode, :chase}) |> D.advance(250)

      assert [{_at, %{kind: :mode, payload: payload}}] = D.writes(driver)

      assert payload == %{
               "tt" => 15,
               "udpn" => @local,
               "seg" => [
                 %{
                   "id" => 0,
                   "fx" => 54,
                   "pal" => 0,
                   "ix" => 110,
                   "sx" => 70,
                   "col" => @default_col
                 }
               ]
             }

      assert_wellformed(driver)
    end

    test "style and colours changing together make one request" do
      pink = palette("art-1", [340, 200, 20])

      driver =
        D.new()
        |> D.lit(:waves)
        |> D.clear()
        |> D.event({:palette, pink})
        |> D.advance(100)
        |> D.event({:mode, :party})
        |> D.advance(1_000)

      assert [{at, %{kind: :mode, payload: payload}}] = D.writes(driver)
      assert at == @t0 + 100 + 250
      assert %{"fx" => 68, "col" => colours} = D.segment(payload)
      assert colours == col(pink)
    end

    test "pressing through the styles sends only where it stops" do
      driver =
        Enum.reduce(
          [:chase, :party, :calm, :waves, :chase],
          D.new() |> D.lit(:waves) |> D.clear(),
          fn style, driver ->
            driver |> D.event({:mode, style}) |> D.advance(120)
          end
        )
        |> D.advance(1_000)

      assert [{_at, %{kind: :mode, payload: payload}}] = D.writes(driver)
      assert D.segment(payload)["fx"] == 54
    end

    test "the style already shown is not sent again" do
      driver =
        D.new() |> D.lit(:waves) |> D.clear() |> D.event({:mode, :waves}) |> D.advance(5_000)

      assert D.writes(driver) == []

      driver = driver |> D.event({:mode, :party}) |> D.event({:mode, :waves}) |> D.advance(5_000)
      assert D.writes(driver) == []
    end

    test "an effect the firmware lacks becomes Solid in the primary colour" do
      effects = for id <- 0..60, do: if(id == 54, do: "RSVD", else: "Effect #{id}")
      driver = D.new(%{}, wled: %{effects: effects}) |> D.lit(:waves)

      assert %{"fx" => 0, "pal" => 0, "sx" => 40, "col" => @default_col} =
               D.segment(D.last_payload(driver))

      assert %{effect: %{fx: 0, name: "Solid", note: note}, tempo: %{status: :static}} =
               D.status(driver)

      assert note =~ "Colorwaves"

      warnings = for {:warning, message} <- driver.logs, do: message
      assert Enum.any?(warnings, &(&1 =~ "style waves"))
      assert Enum.any?(warnings, &(&1 =~ "style chase"))
      assert Enum.any?(warnings, &(&1 =~ "style party"))

      driver = driver |> D.clear() |> D.event({:mode, :chase}) |> D.advance(1_000)
      # Solid is already there: nothing to send, and no tempo to follow.
      assert D.writes(driver) == []
    end

    test "without the palette of segment colours the styles that need it become Solid" do
      driver = D.new(%{}, wled: %{palettes: ["Default", "* Random Cycle"]}) |> D.lit(:party)
      assert D.segment(D.last_payload(driver))["fx"] == 0
      driver = driver |> D.event({:mode, :chase}) |> D.advance(300)
      assert D.segment(D.last_payload(driver))["fx"] == 54
    end
  end

  describe "one request at a time" do
    test "nothing is sent while a request waits for its answer" do
      driver = D.new(%{}, auto?: false) |> D.event({:mode, :waves})
      assert [{_at, %{kind: :probe}}] = driver.sent

      driver =
        driver
        |> D.event({:playback, true, :t1})
        |> D.event({:power, :lit, :awake})
        |> D.event({:palette, palette("a", [1, 2, 3])})
        |> D.advance(5_000)

      assert length(driver.sent) == 1

      driver = D.ack(driver)
      assert Enum.map(driver.sent, fn {_at, r} -> r.kind end) == [:probe, :activate]
      assert %{pending?: true, sync: :pending} = D.status(driver)

      later = palette("b", [100, 200, 300])

      driver =
        driver
        |> D.event({:mode, :party})
        |> D.event({:palette, later})
        |> D.frames(170, 0.9, 3_000)

      assert length(driver.sent) == 2

      # The answer arrives: what goes next is built from the state of now.
      driver = driver |> D.ack() |> D.advance(10)
      assert [_probe, _activate, {_at, %{kind: :mode, payload: payload}}] = driver.sent
      assert %{"fx" => 68, "col" => colours, "sx" => sx} = D.segment(payload)
      assert colours == col(later)
      assert sx > 85

      driver = driver |> D.frames(60, 0.9, 3_000)
      assert length(driver.sent) == 3
    end

    test "an answer to a request that is no longer the current one is ignored" do
      driver = D.new() |> D.lit()
      before = driver.core
      {core, effects} = Core.handle(before, {:result, 999, {:error, :timeout}}, driver.now)
      assert core == before
      assert [{:wake_at, _at}] = effects
    end
  end

  describe "speed following the tempo" do
    test "a speed request holds the speed and nothing else" do
      driver = D.new() |> D.lit(:waves) |> D.clear() |> D.frames(150, 0.9, 1_000)

      assert [{at, %{kind: :speed, payload: payload}}] = D.writes(driver)
      assert at == @t0 + 500
      assert payload == %{"udpn" => @local, "seg" => [%{"id" => 0, "sx" => 60}]}

      assert %{tempo: %{status: :following, filtered_bpm: 150.0, target_sx: 60, applied_sx: 60}} =
               D.status(driver)

      assert_wellformed(driver)
    end

    test "the three moving effects use their own scale" do
      for {style, bpm, sx} <- [
            {:waves, 180, 75},
            {:chase, 90, 53},
            {:chase, 60, 35},
            {:party, 180, 140},
            {:party, 45, 45}
          ] do
        driver = D.new() |> D.lit(style) |> D.frames(bpm, 0.9, 1_500)
        assert List.last(speeds(driver)) == sx, inspect({style, bpm})
      end
    end

    test "a tempo at the baseline changes nothing" do
      driver = D.new() |> D.lit(:waves) |> D.clear() |> D.frames(120, 0.9, 5_000)
      assert D.writes(driver) == []
      assert D.status(driver).tempo.status == :following
    end

    test "speeds are at least half a second apart while the tempo rises" do
      driver = D.new() |> D.lit(:party) |> D.clear()

      driver =
        Enum.reduce(0..199, driver, fn n, driver ->
          driver |> D.event({:frame, 100 + n * 0.4, 0.9}) |> D.advance(50)
        end)

      sent = speeds(driver)
      assert length(sent) >= 8
      assert length(sent) <= 20
      assert sent == Enum.sort(sent)
      assert_paced(driver)
      assert_wellformed(driver)
    end

    test "the update interval is configurable" do
      driver = D.new(%{tempo_interval_ms: 2_000}) |> D.lit(:party) |> D.clear()

      driver =
        Enum.reduce(0..199, driver, fn n, driver ->
          driver |> D.event({:frame, 100 + n * 0.4, 0.9}) |> D.advance(50)
        end)

      for [a, b] <- Enum.chunk_every(times(driver, :speed), 2, 1, :discard),
          do: assert(b - a >= 2_000)

      assert length(speeds(driver)) in 3..5
    end

    test "a change of less than three steps is not sent" do
      # Colorwaves: 150 BPM is 60, 153 BPM is 61.5.
      driver =
        D.new()
        |> D.lit(:waves)
        |> D.frames(150, 0.9, 1_000)
        |> D.clear()
        |> D.frames(153, 0.9, 10_000)

      assert D.writes(driver) == []
      assert %{target_sx: target, applied_sx: 60} = D.status(driver).tempo
      assert target in 61..62

      # 157 BPM is 63.5: three steps away.
      driver = D.frames(driver, 157, 0.9, 10_000)
      assert [sx] = speeds(driver)
      assert sx in 63..64
    end

    test "the step is configurable" do
      driver =
        D.new(%{min_sx_delta: 10})
        |> D.lit(:waves)
        |> D.frames(150, 0.9, 1_000)
        |> D.clear()
        |> D.frames(165, 0.9, 10_000)

      assert D.writes(driver) == []
    end

    test "the result does not depend on the frame rate" do
      finals =
        for rate <- [5, 20, 50] do
          driver =
            D.new()
            |> D.lit(:party)
            |> D.frames(100, 0.9, 1_000, rate)
            |> D.frames(118, 0.9, 6_000, rate)

          {D.status(driver).tempo.applied_sx, length(speeds(driver))}
        end

      assert [{sx, _n1}, {sx, _n2}, {sx, _n3}] = finals
      for {_sx, count} <- finals, do: assert(count <= 14)
    end

    test "an unsure tempo, or none, is not followed" do
      driver =
        D.new()
        |> D.lit(:party)
        |> D.clear()
        |> D.frames(170, 0.44, 3_000)
        |> D.frames(nil, 0.9, 3_000)
        |> D.frames(300, 0.9, 3_000)
        |> D.frames(20, 0.9, 3_000)

      assert D.writes(driver) == []
      assert D.status(driver).tempo.status == :acquiring
    end

    test "a tempo flipping between a value and its half does not shake the strip" do
      driver = D.new() |> D.lit(:party) |> D.frames(120, 0.9, 1_000) |> D.clear()

      driver =
        Enum.reduce(1..200, driver, fn n, driver ->
          bpm = if rem(div(n, 3), 2) == 0, do: 120, else: 60
          driver |> D.event({:frame, bpm, 0.9}) |> D.advance(50)
        end)

      assert D.writes(driver) == []

      # Half the tempo for good: believed after a second, then eased in.
      driver = D.frames(driver, 60, 0.9, 12_000)
      sent = speeds(driver)
      assert length(sent) >= 3
      assert sent == Enum.sort(sent, :desc)
      assert D.status(driver).tempo.applied_sx in 45..47
      assert_paced(driver)
    end

    test "Solid has no speed to follow" do
      driver = D.new() |> D.lit(:calm) |> D.clear() |> D.frames(170, 0.9, 5_000)
      assert D.writes(driver) == []
      assert D.status(driver).tempo.status == :static
    end

    test "an effect the firmware says has no speed setting is left alone" do
      fxdata = List.duplicate("!,!;!,!;!", 118) |> List.replace_at(67, ";!;!")

      driver =
        D.new(%{}, wled: %{fxdata: fxdata})
        |> D.lit(:waves)
        |> D.clear()
        |> D.frames(170, 0.9, 5_000)

      assert D.writes(driver) == []
      assert D.status(driver).tempo.status == :static

      driver = driver |> D.event({:mode, :party}) |> D.frames(170, 0.9, 3_000)
      assert D.status(driver).tempo.status == :following
      assert speeds(driver) != [] or D.segment(D.last_payload(driver))["sx"] > 85
    end

    test "estimates of a source that may not drive the strip are ignored" do
      # The made-up analyser of the simulator, outside development and tests.
      driver =
        D.new(%{tempo_source: :simulated, tempo_usable?: false})
        |> D.lit(:party)
        |> D.clear()
        |> D.frames(170, 0.9, 5_000)

      assert D.writes(driver) == []
      assert %{status: :disabled, source: :simulated, filtered_bpm: nil} = D.status(driver).tempo
    end
  end

  describe "losing the tempo" do
    test "the speed is held two seconds, then eased back to exactly the baseline" do
      driver = D.new() |> D.lit(:waves) |> D.frames(170, 0.9, 2_000)
      last_frame = driver.now - 50
      assert D.status(driver).tempo.applied_sx == 70

      driver = driver |> D.clear() |> D.advance(1_900)
      assert D.writes(driver) == []
      assert D.status(driver).tempo.status == :holding

      driver = D.advance(driver, 8_000)
      sent = speeds(driver)

      assert hd(times(driver, :speed)) >= last_frame + 2_000
      assert List.last(times(driver, :speed)) <= last_frame + 2_000 + 3_000 + 500
      assert length(sent) >= 4
      assert sent == Enum.sort(sent, :desc)
      assert sent == Enum.uniq(sent)
      assert List.last(sent) == 45
      assert %{status: :acquiring, applied_sx: 45, filtered_bpm: nil} = D.status(driver).tempo
      assert_paced(driver)
      assert_wellformed(driver)
    end

    test "the last step is sent even when it is smaller than the deadband" do
      # 123 BPM on Colorwaves is 46.5: the first step, 47, is two from 45.
      driver = D.new(%{min_sx_delta: 1}) |> D.lit(:waves) |> D.frames(126, 0.9, 1_500)
      assert D.status(driver).tempo.applied_sx == 48

      driver =
        D.new(%{min_sx_delta: 5}) |> D.lit(:waves) |> D.frames(140, 0.9, 1_500) |> D.clear()

      assert D.status(driver).tempo.applied_sx == 55
      driver = D.advance(driver, 10_000)
      assert List.last(speeds(driver)) == 45
    end

    test "frames that keep arriving without a tempo do not keep the speed" do
      driver = D.new() |> D.lit(:waves) |> D.frames(170, 0.9, 2_000) |> D.frames(170, 0.1, 8_000)
      assert D.status(driver).tempo.applied_sx == 45
    end

    test "a pause lets go at once, without the hold" do
      driver = D.new() |> D.lit(:waves) |> D.frames(170, 0.9, 2_000) |> D.clear()
      paused_at = driver.now
      driver = D.event(driver, {:playback, false, :track_1})
      assert D.status(driver).tempo.status == :returning_to_baseline

      # The analyser keeps producing estimates from the tail of its buffer.
      driver = D.frames(driver, 170, 0.9, 6_000)
      sent = speeds(driver)
      assert hd(times(driver, :speed)) < paused_at + 1_000
      assert sent == Enum.sort(sent, :desc)
      assert List.last(sent) == 45
      assert List.last(times(driver, :speed)) <= paused_at + 3_500
    end

    test "another track drops the tempo and takes the new one from its first estimate" do
      driver = D.new() |> D.lit(:party) |> D.frames(170, 0.9, 2_000) |> D.clear()
      driver = D.event(driver, {:playback, true, :track_2})
      assert D.status(driver).tempo.status == :returning_to_baseline

      driver = D.frames(driver, 70, 0.9, 1_500)
      assert %{status: :following, filtered_bpm: 70.0} = D.status(driver).tempo
      assert List.last(speeds(driver)) == 52
      assert_paced(driver)
    end

    test "a new style during the return starts from its own baseline" do
      driver =
        D.new()
        |> D.lit(:waves)
        |> D.frames(170, 0.9, 2_000)
        |> D.event({:playback, false, :track_1})
        |> D.advance(400)
        |> D.clear()
        |> D.event({:mode, :chase})
        |> D.advance(5_000)

      assert [{_at, %{kind: :mode, payload: payload}}] = D.writes(driver)
      assert D.segment(payload)["sx"] == 70
    end
  end

  describe "the switches" do
    test "tempo off: the style's own speed, and no speed requests" do
      driver = D.new(%{follow_tempo?: false}) |> D.lit(:party) |> D.frames(170, 0.9, 5_000)
      assert D.kinds(driver) == [:activate]
      assert D.segment(D.last_payload(driver))["sx"] == 85
      assert D.status(driver).tempo.status == :disabled
    end

    test "switching the tempo off while it is followed returns to the baseline once" do
      driver = D.new() |> D.lit(:party) |> D.frames(170, 0.9, 2_000) |> D.clear()
      driver = driver |> D.event({:flags, %{follow_tempo?: false}}) |> D.frames(170, 0.9, 5_000)

      assert [{_at, %{kind: :speed, payload: payload}}] = D.writes(driver)
      assert D.segment(payload)["sx"] == 85

      driver =
        driver
        |> D.clear()
        |> D.event({:flags, %{follow_tempo?: true}})
        |> D.frames(170, 0.9, 2_000)

      assert D.kinds(driver) == [:speed]
    end

    test "theme off: colours and effect are never sent, the speed still follows" do
      # Colorwaves was chosen by hand in WLED.
      driver = D.new(%{follow_theme?: false}, wled: %{fx: 67}) |> D.lit(:party)
      assert D.last_payload(driver) == %{"on" => true, "udpn" => @local}

      driver =
        driver
        |> D.clear()
        |> D.event({:palette, palette("a", [1, 100, 200])})
        |> D.event({:mode, :chase})
        |> D.advance(3_000)

      assert D.writes(driver) == []

      driver = D.frames(driver, 180, 0.9, 2_000)
      assert D.kinds(driver) == [:speed]
      assert D.last_payload(driver) == %{"udpn" => @local, "seg" => [%{"id" => 0, "sx" => 75}]}

      # Tempo lost: back to the speed this effect has without one.
      driver = D.advance(driver, 10_000)
      assert List.last(speeds(driver)) == 45
      assert_wellformed(driver)
    end

    test "theme off and an effect without a mapping: nothing is sent" do
      driver =
        D.new(%{follow_theme?: false}, wled: %{fx: 9})
        |> D.lit(:party)
        |> D.clear()
        |> D.frames(180, 0.9, 5_000)

      assert D.writes(driver) == []
      assert D.status(driver).tempo.status == :unsupported
    end

    test "theme off and no tempo ever followed: the speed set by hand is not touched" do
      driver =
        D.new(%{follow_theme?: false}, wled: %{fx: 68})
        |> D.lit(:party)
        |> D.clear()
        |> D.advance(120_000)

      assert D.writes(driver) == []
    end

    test "both off, or the integration off: nothing at all, not even at standby" do
      for flags <- [%{follow_theme?: false, follow_tempo?: false}, %{enabled?: false}] do
        driver =
          D.new(flags)
          |> D.lit(:party)
          |> D.event({:palette, palette("a", [1, 100, 200])})
          |> D.frames(180, 0.9, 2_000)
          |> D.event({:power, :dark, :standby})
          |> D.event({:power, :lit, :awake})
          |> D.advance(120_000)

        assert driver.sent == []
        refute Core.active?(driver.core)
      end

      assert D.status(D.new(%{enabled?: false})).sync == :disabled
      assert D.status(D.new(%{follow_theme?: false, follow_tempo?: false})).sync == :manual
    end

    test "switching off at run time stops everything; switching on sends the whole appearance" do
      driver = D.new() |> D.lit(:party) |> D.clear() |> D.event({:flags, %{enabled?: false}})

      driver =
        driver
        |> D.event({:palette, palette("a", [1, 100, 200])})
        |> D.event({:mode, :chase})
        |> D.frames(180, 0.9, 2_000)
        |> D.advance(60_000)

      assert driver.sent == []
      assert D.status(driver).sync == :disabled

      driver = D.event(driver, {:flags, %{enabled?: true}})
      assert [:activate] = D.kinds(driver)
      assert %{"fx" => 54, "col" => colours} = D.segment(D.last_payload(driver))
      assert colours == col(palette("a", [1, 100, 200]))
    end

    test "turning the theme off leaves what is on the strip" do
      driver =
        D.new()
        |> D.lit(:party)
        |> D.clear()
        |> D.event({:flags, %{follow_theme?: false}})
        |> D.advance(5_000)

      assert Enum.all?(D.kinds(driver), &(&1 == :activate))
      for {_at, %{payload: payload}} <- D.writes(driver), do: refute(Map.has_key?(payload, "seg"))
    end
  end

  describe "strip off, standby, shutdown" do
    test "the strip going dark sends off, at once, and then nothing" do
      driver =
        D.new()
        |> D.lit(:party)
        |> D.advance(100)
        |> D.clear()
        |> D.event({:power, :dark, :standby})

      assert [{at, %{kind: :off, payload: payload, guard: :none}}] = D.writes(driver)
      assert at == @t0 + 100
      assert payload == %{"on" => false, "udpn" => @local}

      driver =
        driver
        |> D.clear()
        |> D.event({:palette, palette("a", [1, 100, 200])})
        |> D.event({:mode, :chase})
        |> D.event({:playback, true, :track_2})
        |> D.frames(180, 0.9, 5_000)
        |> D.advance(600_000)

      # Not even a look at the controller.
      assert driver.sent == []

      assert %{sync: :suppressed, tempo: %{status: :power_suppressed}, power: %{reason: :standby}} =
               D.status(driver)
    end

    test "waking up sends the current appearance once, not what was missed" do
      latest = palette("c", [50, 150, 250])

      driver =
        D.new()
        |> D.lit(:party)
        |> D.event({:power, :dark, :standby})
        |> D.event({:palette, palette("a", [1, 100, 200])})
        |> D.event({:mode, :chase})
        |> D.advance(10_000)
        |> D.event({:palette, palette("b", [20, 120, 220])})
        |> D.event({:mode, :waves})
        |> D.event({:palette, latest})
        |> D.advance(10_000)
        |> D.clear()
        |> D.event({:power, :lit, :awake})

      assert [{at, %{kind: :activate, payload: payload}}] = D.writes(driver)
      assert at == driver.now
      assert payload["on"] == true
      assert %{"fx" => 67, "sx" => 45, "col" => colours} = D.segment(payload)
      assert colours == col(latest)

      driver = D.advance(driver, 5_000)
      assert D.kinds(driver) == [:activate]
    end

    test "a strip that was never lit gets no off" do
      driver =
        D.new()
        |> D.event({:mode, :party})
        |> D.event({:power, :unknown, :stale})
        |> D.advance(60_000)

      assert D.writes(driver) == []
    end

    test "an unknown state stops the updates and sends neither on nor off" do
      driver = D.new() |> D.lit(:party) |> D.clear() |> D.event({:power, :unknown, :daemon_down})

      driver =
        driver
        |> D.event({:palette, palette("a", [1, 100, 200])})
        |> D.frames(180, 0.9, 3_000)
        |> D.advance(60_000)

      assert driver.sent == []
      assert D.status(driver).sync == :suppressed
    end

    test "a slow on that is overtaken by standby ends dark, whatever became of it" do
      for outcome <- [:skipped, :applied, :lost] do
        driver =
          D.new(%{}, auto?: false)
          |> D.event({:mode, :party})
          |> D.ack()
          |> D.event({:playback, true, :t1})
          |> D.event({:power, :lit, :awake})

        assert {activation, %{kind: :activate, guard: :lit}} = driver.pending

        driver = driver |> D.advance(700) |> D.event({:power, :dark, :standby})
        # Still one request only, and the queued one is called off.
        assert {^activation, _request} = driver.pending
        assert driver.cancelled == [activation]

        driver = D.advance(driver, 300)

        driver =
          case outcome do
            :skipped -> D.skip(driver, :not_lit)
            :applied -> D.ack(driver)
            :lost -> D.fail(driver, :timeout)
          end

        assert {_ref, %{kind: :off, payload: %{"on" => false}}} = driver.pending
        assert {at, %{kind: :off}} = List.last(driver.sent)
        assert at == driver.now

        driver = D.ack(driver)
        assert driver.pending == nil
        assert D.status(driver).applied.on == false
        assert D.advance(driver, 60_000).pending == nil
      end
    end

    test "an off that cannot be delivered is retried a few times, then dropped" do
      driver =
        D.new()
        |> D.lit(:party)
        |> D.clear()
        |> D.wled(fault: :econnrefused)
        |> D.event({:power, :dark, :standby})
        |> D.advance(600_000)

      assert D.kinds(driver) == [:off, :off, :off, :off, :off]
      assert times(driver, :off) |> Enum.map(&(&1 - @t0)) == [0, 1_000, 3_000, 7_000, 15_000]

      # Lit again: the earlier failures do not delay the activation.
      driver = driver |> D.wled(fault: nil) |> D.clear() |> D.event({:power, :lit, :awake})
      assert :activate in D.kinds(driver)
      assert D.status(driver).sync == :active
    end
  end

  describe "the strip switched by WLED itself" do
    test "no request ever says on or off" do
      driver =
        D.new(%{control: :wled})
        |> D.lit(:party)
        |> D.event({:palette, palette("a", [1, 100, 200])})
        |> D.frames(170, 0.9, 2_000)
        |> D.event({:power, :dark, :strip_off})
        |> D.advance(5_000)
        |> D.event({:mode, :chase})
        |> D.event({:power, :lit, :awake})
        |> D.advance(5_000)

      assert Enum.uniq(D.kinds(driver)) -- [:mode, :palette, :speed] == []
      for {_at, %{payload: payload}} <- D.writes(driver), do: refute(Map.has_key?(payload, "on"))
      assert_wellformed(driver)

      # Lit again: the whole appearance, as an ordinary request.
      assert {_at, %{kind: :mode, payload: payload}} = List.last(D.writes(driver))
      assert %{"fx" => 54} = D.segment(payload)
    end
  end

  describe "WLED not answering" do
    test "retries after 1, 2, 4, 8 and 15 seconds, then every 15" do
      driver =
        D.new()
        |> D.lit(:party)
        |> D.clear()
        |> D.wled(fault: :timeout)
        |> D.event({:palette, palette("a", [1, 100, 200])})
        |> D.advance(70_000)

      attempts = Enum.map(driver.sent, fn {at, _request} -> at - @t0 - 250 end)
      assert attempts == [0, 1_000, 3_000, 7_000, 15_000, 30_000, 45_000, 60_000]
      # Only the first attempt is a write: the rest look at the controller first.
      assert D.kinds(driver) == [:palette]

      assert %{sync: :offline, retry_in_ms: retry, last_error: %{reason: :timeout}} =
               D.status(driver)

      assert retry in 1..15_000

      assert [
               {:warning, "WLED request failed (palette: :timeout); retrying"},
               {:warning, "WLED still unreachable (:timeout); retrying every 15 s"}
             ] = driver.logs
    end

    test "on recovery only the newest state is sent" do
      latest = palette("c", [50, 150, 250])

      driver =
        D.new()
        |> D.lit(:party)
        |> D.wled(fault: :timeout)
        |> D.event({:palette, palette("a", [1, 100, 200])})
        |> D.advance(2_000)
        |> D.event({:mode, :chase})
        |> D.advance(2_000)
        |> D.event({:palette, palette("b", [20, 120, 220])})
        |> D.event({:mode, :waves})
        |> D.advance(2_000)
        |> D.event({:palette, latest})
        |> D.frames(180, 0.9, 3_000)
        |> D.clear()
        |> D.wled(fault: nil)
        |> D.frames(180, 0.9, 20_000)

      assert [{_at, %{kind: :mode, payload: payload}} | later] = D.writes(driver)
      assert %{"fx" => 67, "sx" => 75, "col" => colours} = D.segment(payload)
      assert colours == col(latest)
      assert later == []
      assert {:info, "WLED answers again"} in driver.logs
      assert D.status(driver).sync == :active
      assert_wellformed(driver)
    end

    test "a failure is not repeated in the journal on every attempt" do
      driver =
        D.new()
        |> D.lit(:party)
        |> D.clear()
        |> D.wled(fault: :timeout)
        |> D.event({:palette, palette("a", [1, 100, 200])})
        |> D.advance(3_600_000)

      assert length(driver.logs) == 2
      assert length(driver.sent) < 250
    end

    test "the strip going dark during the retries sends off without waiting" do
      driver =
        D.new()
        |> D.lit(:party)
        |> D.wled(fault: :timeout)
        |> D.event({:palette, palette("a", [1, 100, 200])})
        |> D.advance(20_000)

      assert D.status(driver).retry_in_ms > 5_000

      driver = driver |> D.wled(fault: nil) |> D.clear() |> D.event({:power, :dark, :standby})
      assert [{at, %{kind: :off}}] = driver.sent
      assert at == driver.now
      assert D.status(driver).applied.on == false
    end

    test "a request that was not sent because the queue was busy is tried again shortly" do
      driver =
        D.new(%{}, auto?: false)
        |> D.event({:mode, :party})
        |> D.ack()
        |> D.event({:power, :lit, :awake})

      driver = D.skip(driver, {:queue, :full})
      assert driver.pending == nil
      driver = D.advance(driver, 250)
      assert {_ref, %{kind: :activate}} = driver.pending
      assert D.status(driver).counts.skipped == 1
    end
  end

  describe "looking at the controller" do
    test "every thirty seconds while lit, and never faster" do
      driver = D.new() |> D.lit(:party) |> D.clear() |> D.advance(300_000)

      looks = for {at, %{kind: :observe}} <- driver.sent, do: at - @t0
      assert looks == Enum.map(1..10, &(&1 * 30_000))
      assert D.writes(driver) == []
    end

    test "a controller that restarted gets the whole appearance again" do
      pink = palette("a", [340, 200, 20])

      driver =
        D.new() |> D.lit(:party) |> D.event({:palette, pink}) |> D.advance(10_000) |> D.clear()

      driver = driver |> D.restart_wled() |> D.advance(30_000)

      assert [:observe, :probe, :activate] = Enum.map(driver.sent, fn {_at, r} -> r.kind end)
      assert %{"on" => true, "seg" => [%{"fx" => 68, "col" => colours}]} = D.last_payload(driver)
      assert colours == col(pink)
      assert D.status(driver).sync == :active
    end

    test "an effect chosen by hand in WLED is kept until the animation button is pressed" do
      pink = palette("a", [340, 200, 20])
      driver = D.new() |> D.lit(:party) |> D.clear() |> D.wled(fx: 9) |> D.advance(30_000)

      assert D.writes(driver) == []
      assert %{effect: %{manual_fx: 9}, tempo: %{status: :unsupported}} = D.status(driver)

      assert Enum.any?(driver.logs, fn {level, message} ->
               level == :info and message =~ "effect 9"
             end)

      # Colours still follow the screen; effect and speed do not.
      driver =
        driver |> D.event({:palette, pink}) |> D.frames(180, 0.9, 3_000) |> D.advance(60_000)

      assert D.kinds(driver) == [:palette]
      assert D.last_payload(driver)["seg"] == [%{"id" => 0, "col" => col(pink)}]

      driver = driver |> D.clear() |> D.event({:mode, :chase}) |> D.advance(300)
      assert [{_at, %{kind: :mode, payload: payload}}] = D.writes(driver)
      assert %{"fx" => 54, "pal" => 0, "ix" => 110} = D.segment(payload)
      assert D.status(driver).effect.manual_fx == nil
    end

    test "one of the moving effects chosen by hand still follows the tempo" do
      driver = D.new() |> D.lit(:party) |> D.wled(fx: 67) |> D.advance(30_000) |> D.clear()
      driver = D.frames(driver, 180, 0.9, 2_000)
      assert D.kinds(driver) == [:speed]
      assert List.last(speeds(driver)) == 75
    end

    test "lighting the strip again takes the effect back" do
      driver =
        D.new()
        |> D.lit(:party)
        |> D.wled(fx: 9)
        |> D.advance(30_000)
        |> D.event({:power, :dark, :strip_off})
        |> D.clear()
        |> D.event({:power, :lit, :awake})

      assert D.kinds(driver) == [:activate]
      assert D.segment(D.last_payload(driver))["fx"] == 68
    end

    test "WLED switched off by hand is not switched back on" do
      driver = D.new() |> D.lit(:party) |> D.clear() |> D.wled(on: false) |> D.advance(120_000)
      assert D.writes(driver) == []
      assert D.status(driver).observed.on == false

      driver =
        driver
        |> D.event({:palette, palette("a", [1, 100, 200])})
        |> D.event({:playback, true, :t9})
        |> D.advance(5_000)

      for {_at, %{payload: payload}} <- D.writes(driver), do: refute(Map.has_key?(payload, "on"))
    end

    test "a missing segment: the strip is switched on, colours and effects are not sent" do
      driver = D.new(%{segment_id: 2}, wled: %{segments: [0, 1]}) |> D.lit(:party)

      assert D.kinds(driver) == [:activate]
      assert D.last_payload(driver) == %{"on" => true, "udpn" => @local}
      assert %{sync: :segment_missing, segment: %{id: 2, status: :missing}} = D.status(driver)

      assert Enum.any?(driver.logs, fn {level, message} ->
               level == :warning and message =~ "no segment 2"
             end)

      driver =
        driver
        |> D.clear()
        |> D.event({:palette, palette("a", [1, 100, 200])})
        |> D.event({:mode, :chase})
        |> D.frames(180, 0.9, 3_000)
        |> D.advance(60_000)

      assert D.writes(driver) == []

      # The segment was created in WLED; the application is asked to look again.
      driver = driver |> D.wled(segments: [0, 1, 2]) |> D.event(:refresh) |> D.advance(1_000)
      assert [{_at, %{kind: :mode, payload: payload}} | _later] = D.writes(driver)
      assert %{"id" => 2, "fx" => 54} = D.segment(payload)
      assert D.status(driver).sync == :active
    end
  end

  describe "the clock" do
    # System.monotonic_time/1 is negative on most machines.
    test "may be negative: nothing is measured from zero" do
      for control <- [:power, :wled] do
        pink = palette("a", [340, 200, 20])
        start = -576_460_000_000

        driver =
          D.new(%{control: control}, now: start, auto?: false)
          |> D.event({:mode, :waves})
          |> D.event({:playback, true, :t1})
          # Lit while the first look at the firmware is still on its way.
          |> D.event({:power, :lit, :awake})
          |> D.ack()

        assert {_ref, %{kind: kind}} = driver.pending
        assert kind == if(control == :power, do: :activate, else: :mode)
        assert {^start, _request} = List.last(driver.sent)

        driver = %{D.ack(driver) | auto?: true}
        driver = driver |> D.event({:palette, pink}) |> D.advance(250)
        assert {at, %{kind: :palette}} = List.last(D.writes(driver))
        assert at == start + 250

        driver = D.frames(driver, 180, 0.9, 1_000)
        assert List.last(speeds(driver)) == 75
        driver = D.advance(driver, 40_000)
        assert List.last(speeds(driver)) == 45
        assert Enum.any?(driver.sent, fn {_at, request} -> request.kind == :observe end)
        assert_paced(driver)
        assert_wellformed(driver)
      end
    end

    test "the first requests of a strip switched by WLED need no earlier write" do
      driver = D.new(%{control: :wled}, now: -1_000) |> D.lit(:party)
      assert D.kinds(driver) == [:mode]
      assert D.status(driver).sync == :active
    end
  end

  describe "a long, busy evening" do
    test "every request respects the shape and the pace" do
      styles = [:calm, :waves, :chase, :party]

      driver =
        Enum.reduce(1..2_400, D.new() |> D.lit(:waves), fn n, driver ->
          driver =
            cond do
              rem(n, 397) == 0 ->
                D.event(driver, {:power, :dark, :standby})

              rem(n, 397) == 40 ->
                D.event(driver, {:power, :lit, :awake})

              rem(n, 173) == 0 ->
                D.event(driver, {:mode, Enum.at(styles, rem(n, 4))})

              rem(n, 61) == 0 ->
                D.event(driver, {:palette, palette("art-#{n}", [n, n + 120, n + 240])})

              rem(n, 251) == 0 ->
                D.event(driver, {:playback, rem(n, 2) == 0, div(n, 251)})

              rem(n, 500) == 0 ->
                D.event(driver, {:playback, true, n})

              true ->
                driver
            end

          bpm = 60 + rem(n * 7, 140)
          confidence = if rem(n, 9) == 0, do: 0.2, else: 0.8
          driver |> D.event({:frame, bpm, confidence}) |> D.advance(50)
        end)

      assert length(D.writes(driver)) > 20
      assert_wellformed(driver)
      assert_paced(driver)

      # Two minutes: four ordinary writes a second would be 480.
      assert length(D.writes(driver)) < 200
    end
  end

  describe "status/2 and signature/2" do
    test "the status says what was sent, when, and what came of it" do
      driver = D.new() |> D.lit(:party) |> D.advance(1_200)

      assert %{
               sync: :active,
               flags: %{enabled?: true, follow_theme?: true, follow_tempo?: true},
               control: :power,
               power: %{state: :lit, reason: :awake},
               palette: %{source: :default, strip: ["#F7D96F", "#93D5F4", "#E967A1"]},
               mode: :party,
               effect: %{fx: 68, name: "Bpm", pal: 4, note: nil, manual_fx: nil},
               segment: %{id: 0, status: :ok},
               # Not looked at since it was lit: the next look is due within 30 s.
               observed: %{on: nil, fx: nil, age_ms: nil},
               pending?: false,
               retry_in_ms: nil,
               last_sent: %{kind: :activate, age_ms: 1_200},
               last_ack: %{kind: :activate, age_ms: 1_200},
               last_error: nil,
               counts: %{sent: 2, acked: 2, failed: 0, skipped: 0},
               requests: [%{kind: :activate, outcome: :ok}, %{kind: :probe, outcome: :ok}]
             } = D.status(driver)
    end

    test "the journal of requests is bounded" do
      driver = D.new() |> D.lit(:party) |> D.advance(3_600_000)
      assert length(D.status(driver).requests) == 20
    end

    test "the signature moves with what is displayed, not with every frame" do
      driver = D.new() |> D.lit(:waves) |> D.frames(120, 0.9, 1_000)
      before = Core.signature(driver.core, driver.now)
      driver = D.frames(driver, 121, 0.9, 400)
      assert Core.signature(driver.core, driver.now) == before

      driver = D.event(driver, {:mode, :party})
      refute Core.signature(driver.core, driver.now) == before
    end
  end
end
