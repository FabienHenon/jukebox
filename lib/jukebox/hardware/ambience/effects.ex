defmodule Jukebox.Hardware.Ambience.Effects do
  @moduledoc """
  Which WLED effect each animation style selects on the strip, and how fast
  it runs for a given tempo. This is the one place to tune either.

  | Style | Effect | `fx` | `pal` | `sx` without tempo | `ix` |
  | --- | --- | ---: | ---: | ---: | ---: |
  | `:calm` | Solid | 0 | 0 | 40 | 128 |
  | `:waves` | Colorwaves | 67 | 4 | 45 | 128 |
  | `:chase` | Chase 3 | 54 | 0 | 70 | 110 |
  | `:party` | Bpm | 68 | 4 | 85 | 128 |

  Palette 4 ("* Color Gradient") is built from the segment's own colours, so
  every style shows the colours of the screen. No style uses a fixed palette
  such as Rainbow.

  ## Speed and tempo

  WLED's `sx` is a number from 0 to 255 whose meaning depends on the effect.
  It is *not* a tempo: "Bpm" is the name of an effect that pulses on its own
  clock, and nothing here locks an effect to the beats of the music. What
  this module provides is "a faster song moves the strip faster":

  | Effect | `sx` at 60 BPM | at 120 BPM | at 180 BPM |
  | --- | ---: | ---: | ---: |
  | Colorwaves | 25 | 45 | 75 |
  | Chase 3 | 35 | 70 | 120 |
  | Bpm | 45 | 85 | 140 |

  Between two columns the speed is interpolated in a straight line; below
  60 BPM and above 180 BPM it stays at the end value. Solid has no motion and
  never gets a speed update. The numbers are a first tuning by eye, not a
  measurement: adjust them here after watching the strip.
  """

  @solid %{name: "Solid", fx: 0, pal: 0, ix: 128, baseline: 40, anchors: nil}

  @modes %{
    calm: @solid,
    waves: %{
      name: "Colorwaves",
      fx: 67,
      pal: 4,
      ix: 128,
      baseline: 45,
      anchors: [{60, 25}, {120, 45}, {180, 75}]
    },
    chase: %{
      name: "Chase 3",
      fx: 54,
      pal: 0,
      ix: 110,
      baseline: 70,
      anchors: [{60, 35}, {120, 70}, {180, 120}]
    },
    party: %{
      name: "Bpm",
      fx: 68,
      pal: 4,
      ix: 128,
      baseline: 85,
      anchors: [{60, 45}, {120, 85}, {180, 140}]
    }
  }

  # Names a firmware gives to a slot that holds no effect.
  @reserved ["RSVD", "-", ""]

  @type effect :: %{
          name: String.t(),
          fx: non_neg_integer(),
          pal: non_neg_integer(),
          ix: 0..255,
          baseline: 0..255,
          anchors: [{pos_integer(), 0..255}] | nil
        }

  @typedoc """
  What a controller said about itself: the names of its effects and palettes
  (`/json/eff`, `/json/pal`) and, when the firmware has it, the effect
  metadata (`/json/fxdata`).
  """
  @type device :: %{
          :effects => [String.t()],
          :palettes => [String.t()],
          optional(:fxdata) => [String.t()] | nil
        }

  @doc "The effect of an animation style, as designed (see the first table)."
  @spec for_mode(Jukebox.Animation.style()) :: effect()
  def for_mode(mode) when is_map_key(@modes, mode), do: Map.fetch!(@modes, mode)

  @doc "The static effect used when the wanted one is missing."
  @spec solid() :: effect()
  def solid, do: @solid

  @doc """
  The moving effect with this WLED id, if it is one of ours. Used when the
  strip's effect was chosen by hand and only the speed follows the music.
  """
  @spec by_fx(term()) :: effect() | nil
  def by_fx(fx) do
    Enum.find_value(@modes, fn {_mode, effect} ->
      if effect.fx == fx and effect.anchors != nil, do: effect
    end)
  end

  @doc """
  The effect to use for `mode` on this controller.

  Returns `{effect, note}`. When the controller does not have the effect (its
  slot is beyond the list or reserved) or lacks the palette built from the
  segment colours, the effect is Solid, shown in the primary colour, and
  `note` says why. The firmware is never changed to make an effect appear.
  """
  @spec resolve(Jukebox.Animation.style(), device()) :: {effect(), String.t() | nil}
  def resolve(mode, device) do
    effect = for_mode(mode)

    cond do
      not available?(device.effects, effect.fx) ->
        {@solid, "effect #{effect.fx} (#{effect.name}) is not in this firmware; using Solid"}

      not available?(device.palettes, effect.pal) ->
        {@solid, "palette #{effect.pal} is not in this firmware; using Solid"}

      true ->
        {effect, nil}
    end
  end

  @doc "Whether the list a controller returned has a real entry at `index`."
  @spec available?(term(), non_neg_integer()) :: boolean()
  def available?(names, index) when is_list(names) do
    case Enum.at(names, index) do
      name when is_binary(name) -> String.trim(name) not in @reserved
      _missing -> false
    end
  end

  def available?(_names, _index), do: false

  @doc """
  Whether the speed of `effect` may follow the tempo on this controller: it
  must be a moving effect, and the firmware's metadata, when there is any,
  must not say that the effect has no speed setting.
  """
  @spec tempo?(effect(), device() | nil) :: boolean()
  def tempo?(%{anchors: nil}, _device), do: false
  def tempo?(effect, device), do: speed_slider?(device, effect.fx) != false

  @doc """
  What `/json/fxdata` says about the speed setting of effect `fx`: `true`,
  `false`, or `nil` when the firmware does not say (older versions have no
  such document).

  An entry looks like `"!,Hue;!;!"`: the part before the first `;` lists the
  sliders, speed first, and an empty name means "not used".
  """
  @spec speed_slider?(device() | nil, non_neg_integer()) :: boolean() | nil
  def speed_slider?(%{fxdata: fxdata}, fx) when is_list(fxdata) do
    case Enum.at(fxdata, fx) do
      entry when is_binary(entry) and entry != "" ->
        entry |> String.split(";") |> hd() |> String.split(",") |> hd() |> String.trim() != ""

      _missing_or_empty ->
        nil
    end
  end

  def speed_slider?(_device, _fx), do: nil

  @doc """
  The speed of `effect` for a tempo in beats per minute, as a float (the
  caller rounds). For Solid this is its fixed value.
  """
  @spec speed(effect(), number()) :: float()
  def speed(%{anchors: nil, baseline: baseline}, _bpm), do: baseline * 1.0

  def speed(%{anchors: [{first_bpm, first_sx} | _rest] = anchors}, bpm) when is_number(bpm) do
    {last_bpm, last_sx} = List.last(anchors)

    cond do
      bpm <= first_bpm -> first_sx * 1.0
      bpm >= last_bpm -> last_sx * 1.0
      true -> interpolate(anchors, bpm)
    end
  end

  defp interpolate([{bpm_a, sx_a}, {bpm_b, sx_b} | _rest], bpm) when bpm <= bpm_b do
    sx_a + (sx_b - sx_a) * (bpm - bpm_a) / (bpm_b - bpm_a)
  end

  defp interpolate([_passed | rest], bpm), do: interpolate(rest, bpm)
end
