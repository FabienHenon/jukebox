defmodule Jukebox.Hardware.Ambience.TempoTest do
  use ExUnit.Case, async: true

  alias Jukebox.Hardware.Ambience.Tempo

  # Frames every `step` ms from `from` (exclusive) to `to` (inclusive).
  defp feed(tempo, bpm, confidence, from, to, step \\ 50) do
    Enum.reduce((from + step)..to//step, tempo, &Tempo.observe(&2, bpm, confidence, &1))
  end

  defp playing(opts \\ []), do: opts |> Tempo.new() |> Tempo.set_playing(true, 0)

  describe "accepting an estimate" do
    test "the first usable one is taken as it is" do
      tempo = Tempo.observe(playing(), 128, 0.9, 0)
      assert Tempo.phase(tempo, 0) == {:following, 128.0}
    end

    test "uses the application's thresholds by default" do
      assert %{min_bpm: 40, max_bpm: 240, threshold: 0.45, stale_ms: 500} = Tempo.defaults()
      assert Tempo.defaults().stale_ms == Jukebox.AudioAnalysis.default_stale_ms()
    end

    test "missing, out of range, unsure or malformed estimates are not used" do
      for {bpm, confidence} <- [
            {nil, 0.9},
            {39.9, 0.9},
            {240.1, 0.9},
            {0, 0.9},
            {-120, 0.9},
            {120, 0.44},
            {120, nil},
            {120, 1.5},
            {"120", 0.9},
            {:nan, 0.9},
            {120, "0.9"}
          ] do
        tempo = Tempo.observe(playing(), bpm, confidence, 0)
        assert Tempo.phase(tempo, 0) == :acquiring, inspect({bpm, confidence})
      end

      for bpm <- [40, 240], confidence <- [0.45, 1] do
        tempo = Tempo.observe(playing(), bpm, confidence, 0)
        assert {:following, _bpm} = Tempo.phase(tempo, 0)
      end
    end

    test "nothing is accepted while no music plays" do
      tempo = Tempo.new() |> Tempo.observe(120, 0.9, 0)
      assert Tempo.phase(tempo, 0) == :idle
    end
  end

  describe "smoothing" do
    test "moves towards a new value over the smoothing time" do
      tempo = playing() |> Tempo.observe(100, 0.9, 0) |> feed(120, 0.9, 0, 2_000)
      assert {:following, bpm} = Tempo.phase(tempo, 2_000)
      # One time constant: 63 % of the way.
      assert_in_delta bpm, 120 - 20 * :math.exp(-1), 0.001
    end

    test "does not depend on how many frames arrive per second" do
      results =
        for step <- [20, 50, 100, 250] do
          tempo = playing() |> Tempo.observe(100, 0.9, 0) |> feed(120, 0.9, 0, 3_000, step)
          {:following, bpm} = Tempo.phase(tempo, 3_000)
          bpm
        end

      for bpm <- results, do: assert_in_delta(bpm, hd(results), 0.001)
    end

    test "the smoothing time is configurable" do
      tempo = playing(smoothing_ms: 500) |> Tempo.observe(100, 0.9, 0) |> feed(120, 0.9, 0, 500)
      assert {:following, bpm} = Tempo.phase(tempo, 500)
      assert_in_delta bpm, 120 - 20 * :math.exp(-1), 0.001
    end
  end

  describe "jumps" do
    test "a tempo flipping to its half and back never moves the value" do
      tempo = playing() |> Tempo.observe(120, 0.9, 0)

      tempo =
        Enum.reduce(1..100, tempo, fn n, tempo ->
          bpm = if rem(div(n, 4), 2) == 0, do: 120, else: 60
          Tempo.observe(tempo, bpm, 0.9, n * 50)
        end)

      assert Tempo.phase(tempo, 5_000) == {:following, 120.0}
    end

    test "a doubled tempo that does not last a second is ignored" do
      tempo =
        playing()
        |> Tempo.observe(90, 0.9, 0)
        |> feed(180, 0.9, 0, 900)
        |> Tempo.observe(90, 0.9, 950)

      assert Tempo.phase(tempo, 950) == {:following, 90.0}
      assert Tempo.info(tempo, 950).jump_candidate_bpm == nil
    end

    test "a change that lasts is accepted after a second, and then glides" do
      tempo = playing() |> Tempo.observe(120, 0.9, 0) |> feed(80, 0.9, 0, 1_000)
      # Not believed yet: the old value is held.
      assert Tempo.phase(tempo, 1_000) == {:holding, 120.0}
      assert Tempo.info(tempo, 1_000).jump_candidate_bpm == 80.0

      tempo = Tempo.observe(tempo, 80, 0.9, 1_050)
      assert {:following, bpm} = Tempo.phase(tempo, 1_050)
      assert bpm < 120 and bpm > 80

      tempo = feed(tempo, 80, 0.9, 1_050, 12_000)
      assert {:following, bpm} = Tempo.phase(tempo, 12_000)
      assert_in_delta bpm, 80, 0.5
    end

    test "a wandering candidate starts its second again" do
      tempo =
        playing()
        |> Tempo.observe(120, 0.9, 0)
        |> feed(60, 0.9, 0, 800)
        |> feed(170, 0.9, 800, 1_600)

      assert Tempo.phase(tempo, 1_600) == {:holding, 120.0}
      assert Tempo.info(tempo, 1_600).jump_candidate_bpm == 170.0
    end

    test "an unusable frame interrupts the second" do
      tempo =
        playing()
        |> Tempo.observe(120, 0.9, 0)
        |> feed(60, 0.9, 0, 800)
        |> Tempo.observe(60, 0.1, 850)
        |> feed(60, 0.9, 850, 1_700)

      assert Tempo.phase(tempo, 1_700) == {:holding, 120.0}
    end

    test "a change of less than a quarter is followed at once" do
      tempo = playing() |> Tempo.observe(100, 0.9, 0) |> Tempo.observe(124, 0.9, 50)
      assert {:following, bpm} = Tempo.phase(tempo, 50)
      assert bpm > 100
    end
  end

  describe "losing the tempo" do
    test "follows, holds for the hold time, then returns over the fallback time" do
      tempo = playing() |> Tempo.observe(150, 0.9, 0)

      assert Tempo.phase(tempo, 500) == {:following, 150.0}
      assert Tempo.phase(tempo, 501) == {:holding, 150.0}
      assert Tempo.phase(tempo, 1_999) == {:holding, 150.0}
      assert Tempo.phase(tempo, 2_000) == {:returning, 150.0, 0.0, 2_000}
      assert Tempo.phase(tempo, 3_500) == {:returning, 150.0, 0.5, 2_000}
      assert Tempo.phase(tempo, 5_000) == :idle
    end

    test "frames without a usable tempo do not extend the hold" do
      tempo = playing() |> Tempo.observe(150, 0.9, 0) |> feed(150, 0.2, 0, 2_500)

      assert {:returning, 150.0, fraction, 2_000} = Tempo.phase(tempo, 2_500)
      assert_in_delta fraction, 1 / 6, 0.001
      tempo = feed(tempo, nil, 0.0, 2_500, 5_000)
      assert Tempo.phase(tempo, 5_000) == :acquiring
    end

    test "the hold and the fallback are configurable" do
      tempo = playing(hold_ms: 0, fallback_ms: 1_000) |> Tempo.observe(150, 0.9, 0)
      assert Tempo.phase(tempo, 250) == {:returning, 150.0, 0.25, 0}
      assert Tempo.phase(tempo, 1_000) == :idle
    end

    test "a tempo found again during the return is taken as it is" do
      tempo = playing() |> Tempo.observe(150, 0.9, 0) |> Tempo.observe(90, 0.9, 3_000)
      assert Tempo.phase(tempo, 3_000) == {:following, 90.0}
    end

    test "after a gap in the frames the next estimate is not averaged with the old ones" do
      tempo =
        playing()
        |> Tempo.observe(100, 0.9, 0)
        |> feed(120, 0.9, 0, 400)
        |> Tempo.observe(110, 0.9, 1_500)

      assert Tempo.phase(tempo, 1_500) == {:following, 110.0}
    end
  end

  describe "pause and new music" do
    test "a pause drops the tempo at once, without the hold" do
      tempo = playing() |> Tempo.observe(150, 0.9, 0) |> Tempo.set_playing(false, 100)
      assert Tempo.phase(tempo, 100) == {:returning, 150.0, 0.0, 100}
      assert Tempo.phase(tempo, 3_100) == :idle

      # Frames that still arrive while paused are not a tempo.
      tempo = Tempo.observe(tempo, 150, 0.9, 200)
      assert {:returning, 150.0, _fraction, 100} = Tempo.phase(tempo, 200)
    end

    test "another track starts from its own first estimate, however different" do
      tempo =
        playing()
        |> Tempo.observe(150, 0.9, 0)
        |> Tempo.reset(100)
        |> Tempo.observe(70, 0.9, 150)

      assert Tempo.phase(tempo, 150) == {:following, 70.0}
    end

    test "resetting twice, or with no tempo, changes nothing more" do
      tempo = playing() |> Tempo.observe(150, 0.9, 0) |> Tempo.reset(100)
      assert Tempo.reset(tempo, 400) == tempo
      assert Tempo.phase(Tempo.reset(playing(), 0), 0) == :idle
    end
  end

  describe "next_change/2" do
    test "names the next moment the phase changes by itself" do
      tempo = playing() |> Tempo.observe(150, 0.9, 0)

      assert Tempo.next_change(tempo, 0) == 501
      assert Tempo.next_change(tempo, 600) == 2_000
      assert Tempo.next_change(tempo, 2_500) == 5_000
      assert Tempo.next_change(tempo, 6_000) == nil

      acquiring = Tempo.observe(playing(), nil, 0.0, 1_000)
      assert Tempo.next_change(acquiring, 1_000) == 1_501
      assert Tempo.phase(acquiring, 1_501) == :idle
    end

    test "every announced moment is a real change of phase" do
      tempo = playing() |> Tempo.observe(150, 0.9, 0)
      label = fn phase -> if is_tuple(phase), do: elem(phase, 0), else: phase end

      Enum.reduce_while(1..10, 0, fn _n, now ->
        case Tempo.next_change(tempo, now) do
          nil ->
            {:halt, now}

          at ->
            assert at > now
            assert label.(Tempo.phase(tempo, at)) != label.(Tempo.phase(tempo, at - 1))
            {:cont, at}
        end
      end)
    end
  end

  test "info/2 gives the numbers for diagnostics" do
    tempo = playing() |> Tempo.observe(150, 0.9, 0) |> Tempo.observe(nil, 0.1, 100)

    assert %{
             raw_bpm: nil,
             confidence: 0.1,
             threshold: 0.45,
             filtered_bpm: 150.0,
             accepted_age_ms: 200,
             frame_age_ms: 100,
             frames_stale?: false,
             playing?: true,
             jump_candidate_bpm: nil
           } = Tempo.info(tempo, 200)

    assert %{filtered_bpm: nil, frames_stale?: true, accepted_age_ms: nil, frame_age_ms: nil} =
             Tempo.info(Tempo.new(), 0)
  end
end
