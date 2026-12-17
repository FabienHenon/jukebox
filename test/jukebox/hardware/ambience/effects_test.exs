defmodule Jukebox.Hardware.Ambience.EffectsTest do
  use ExUnit.Case, async: true

  alias Jukebox.Hardware.Ambience.Effects

  @effects for id <- 0..117, do: "Effect #{id}"
  @palettes ["Default", "* Random Cycle", "* Color 1", "* Colors 1&2", "* Color Gradient"]
  @device %{effects: @effects, palettes: @palettes, fxdata: nil}

  test "every animation style has its effect" do
    assert Jukebox.Animation.styles() |> Enum.sort() == [:calm, :chase, :party, :waves]

    assert %{name: "Solid", fx: 0, pal: 0, ix: 128, baseline: 40} = Effects.for_mode(:calm)
    assert %{name: "Colorwaves", fx: 67, pal: 4, ix: 128, baseline: 45} = Effects.for_mode(:waves)
    assert %{name: "Chase 3", fx: 54, pal: 0, ix: 110, baseline: 70} = Effects.for_mode(:chase)
    assert %{name: "Bpm", fx: 68, pal: 4, ix: 128, baseline: 85} = Effects.for_mode(:party)
    assert Effects.solid() == Effects.for_mode(:calm)
  end

  test "no style uses a fixed colour palette" do
    # 0 is the effect's own colours, 4 the gradient of the segment colours.
    for style <- Jukebox.Animation.styles() do
      assert Effects.for_mode(style).pal in [0, 4]
    end
  end

  describe "speed/2" do
    test "the documented values at 60, 120 and 180 BPM" do
      assert for(bpm <- [60, 120, 180], do: Effects.speed(Effects.for_mode(:waves), bpm)) ==
               [25.0, 45.0, 75.0]

      assert for(bpm <- [60, 120, 180], do: Effects.speed(Effects.for_mode(:chase), bpm)) ==
               [35.0, 70.0, 120.0]

      assert for(bpm <- [60, 120, 180], do: Effects.speed(Effects.for_mode(:party), bpm)) ==
               [45.0, 85.0, 140.0]
    end

    test "is a straight line between them and flat outside" do
      waves = Effects.for_mode(:waves)
      assert Effects.speed(waves, 90) == 35.0
      assert Effects.speed(waves, 150) == 60.0
      assert Effects.speed(waves, 40) == 25.0
      assert Effects.speed(waves, 240) == 75.0
      assert Effects.speed(waves, 100.5) == 25 + 20 * 40.5 / 60
    end

    test "never leaves 0..255 and never decreases with the tempo" do
      for style <- [:waves, :chase, :party] do
        effect = Effects.for_mode(style)
        speeds = for bpm <- 20..300, do: Effects.speed(effect, bpm)
        assert Enum.all?(speeds, &(&1 >= 0 and &1 <= 255))
        assert speeds == Enum.sort(speeds)
      end
    end

    test "the speed at 120 BPM is the speed without tempo" do
      for style <- [:waves, :chase, :party] do
        effect = Effects.for_mode(style)
        assert Effects.speed(effect, 120) == effect.baseline * 1.0
      end
    end

    test "Solid has one speed" do
      assert Effects.speed(Effects.solid(), 60) == 40.0
      assert Effects.speed(Effects.solid(), 180) == 40.0
    end
  end

  describe "resolve/2" do
    test "the designed effect when the controller has it" do
      for style <- Jukebox.Animation.styles() do
        assert Effects.resolve(style, @device) == {Effects.for_mode(style), nil}
      end
    end

    test "Solid when the effect is beyond the firmware's list" do
      device = %{@device | effects: Enum.take(@effects, 60)}
      assert {%{fx: 0, pal: 0, anchors: nil}, note} = Effects.resolve(:waves, device)
      assert note =~ "effect 67 (Colorwaves)"
      assert {%{fx: 54}, nil} = Effects.resolve(:chase, device)
    end

    test "Solid when the slot is reserved" do
      for name <- ["RSVD", "-", "", " RSVD "] do
        device = %{@device | effects: List.replace_at(@effects, 54, name)}
        assert {%{fx: 0}, note} = Effects.resolve(:chase, device)
        assert note =~ "Chase 3"
      end
    end

    test "Solid when the palette of segment colours is missing" do
      device = %{@device | palettes: Enum.take(@palettes, 3)}
      assert {%{fx: 0}, note} = Effects.resolve(:party, device)
      assert note =~ "palette 4"
      # Chase uses the effect's own colours and does not need it.
      assert {%{fx: 54}, nil} = Effects.resolve(:chase, device)
    end

    test "Solid when the lists are not lists" do
      assert {%{fx: 0}, _note} = Effects.resolve(:waves, %{effects: nil, palettes: %{}})
      refute Effects.available?(["a", nil], 1)
      refute Effects.available?(["a"], 5)
    end
  end

  describe "what the firmware says about the speed setting" do
    test "the first slider of the entry, when there is an entry" do
      fxdata =
        List.duplicate("!,!;!,!;!", 118) |> List.replace_at(67, ";!;!") |> List.replace_at(54, "")

      device = %{@device | fxdata: fxdata}

      assert Effects.speed_slider?(device, 68) == true
      assert Effects.speed_slider?(device, 67) == false
      assert Effects.speed_slider?(device, 54) == nil
      assert Effects.speed_slider?(device, 400) == nil
      assert Effects.speed_slider?(@device, 68) == nil
      assert Effects.speed_slider?(nil, 68) == nil
    end

    test "the tempo drives a moving effect unless the firmware says it has no speed" do
      fxdata = List.duplicate("!,!;!,!;!", 118) |> List.replace_at(67, ",Hue;!;!")
      device = %{@device | fxdata: fxdata}

      assert Effects.tempo?(Effects.for_mode(:party), device)
      refute Effects.tempo?(Effects.for_mode(:waves), device)
      assert Effects.tempo?(Effects.for_mode(:waves), @device)
      assert Effects.tempo?(Effects.for_mode(:waves), nil)
      refute Effects.tempo?(Effects.solid(), @device)
    end
  end

  test "by_fx/1 finds the moving effects only" do
    assert Effects.by_fx(67).name == "Colorwaves"
    assert Effects.by_fx(54).name == "Chase 3"
    assert Effects.by_fx(68).name == "Bpm"
    assert Effects.by_fx(0) == nil
    assert Effects.by_fx(9) == nil
    assert Effects.by_fx(nil) == nil
  end
end
