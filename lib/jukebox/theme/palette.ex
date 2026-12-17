defmodule Jukebox.Theme.Palette do
  @moduledoc """
  The accent colours of the kiosk, as plain RGB values.

  The screen has a fixed base (pink shell, cream window, dark text) and four
  accents that follow the artwork (see `assets/js/hooks/artwork_palette.js`):

    * `:primary` - the plate behind the artwork (`--plate-a`)
    * `:secondary` - the second plate (`--plate-b`)
    * `:accent` - the progress fill and the first wave (`--accent`)
    * `:accent_soft` - the lighter end of the progress fill (`--accent-soft`)

  Without artwork, or with artwork that has no usable colour, the screen uses
  the defaults of `assets/css/jukebox.css`, which are repeated in `default/0`
  (a test keeps the two in step).

  The artwork is sampled in the browser, so an artwork palette reaches the
  server as a report from the kiosk (`from_report/2`): the hue, saturation and
  lightness the page itself uses, validated and converted here. Nothing that
  arrives from a browser is trusted beyond "three numbers per colour".

  All four colours are kept. `led_colors/1` picks the ones sent to the LED
  strip: at most three, always `:primary`, `:secondary`, `:accent` in that
  order (`:accent_soft` is a lighter shade of `:accent` and would add nothing
  on a strip). The dark background and text colours are never part of a
  palette.
  """

  @names [:primary, :secondary, :accent, :accent_soft]
  @led_names [:primary, :secondary, :accent]

  # assets/css/jukebox.css: var(--plate-a, var(--lemon)), var(--plate-b,
  # var(--sky)), var(--accent, var(--rose)), var(--accent-soft, #f08bb6).
  @default [
    primary: {0xF7, 0xD9, 0x6F},
    secondary: {0x93, 0xD5, 0xF4},
    accent: {0xE9, 0x67, 0xA1},
    accent_soft: {0xF0, 0x8B, 0xB6}
  ]

  @max_key_bytes 128

  @enforce_keys [:source, :colors]
  defstruct [:source, :key, :colors]

  @type rgb :: {0..255, 0..255, 0..255}
  @type name :: :primary | :secondary | :accent | :accent_soft

  @type t :: %__MODULE__{
          source: :default | :artwork,
          key: String.t() | nil,
          colors: [{name(), rgb()}]
        }

  @type reason :: :invalid_key | :invalid_colors

  @doc "The names a palette may carry, in order of importance."
  @spec names() :: [name()]
  def names, do: @names

  @doc "The screen's own accents, used whenever the artwork gives none."
  @spec default(String.t() | nil) :: t()
  def default(key \\ nil), do: %__MODULE__{source: :default, key: key, colors: @default}

  @doc """
  Builds a palette from what the kiosk reports for the artwork `key`.

  `colors` is `nil` when the page found no usable colour (it then shows its
  defaults, and so does this palette), or a map of colour name to
  `[hue, saturation, lightness]` with the hue in degrees and the other two in
  percent. `"primary"` is required. Unknown names are ignored, values are
  clamped to their range, and anything that is not three numbers is refused.
  """
  @spec from_report(term(), term()) :: {:ok, t()} | {:error, reason()}
  def from_report(key, colors)

  def from_report(key, _colors)
      when not is_binary(key) or key == "" or byte_size(key) > @max_key_bytes,
      do: {:error, :invalid_key}

  def from_report(key, nil), do: {:ok, default(key)}

  def from_report(key, colors) when is_map(colors) and map_size(colors) <= 8 do
    parsed =
      Enum.reduce_while(@names, [], fn name, acc ->
        case fetch(colors, name) do
          :error -> {:cont, acc}
          {:ok, value} -> rgb_or_halt(name, value, acc)
        end
      end)

    case parsed do
      :error ->
        {:error, :invalid_colors}

      colors ->
        colors = Enum.reverse(colors)

        if Keyword.has_key?(colors, :primary),
          do: {:ok, %__MODULE__{source: :artwork, key: key, colors: colors}},
          else: {:error, :invalid_colors}
    end
  end

  def from_report(_key, _colors), do: {:error, :invalid_colors}

  @doc """
  The colours for the LED strip: `:primary`, `:secondary` and `:accent`, in
  that order, leaving out the ones the palette does not have. One to three
  colours.
  """
  @spec led_colors(t()) :: [rgb()]
  def led_colors(%__MODULE__{colors: colors}) do
    for name <- @led_names, rgb = Keyword.get(colors, name), do: rgb
  end

  @doc "`{255, 159, 199}` as `\"#FF9FC7\"`."
  @spec hex(rgb()) :: String.t()
  def hex({r, g, b}) do
    "#" <> Base.encode16(<<r, g, b>>)
  end

  @doc "Converts hue (degrees), saturation and lightness (`0.0..1.0`) to RGB."
  @spec hsl_to_rgb(number(), number(), number()) :: rgb()
  def hsl_to_rgb(h, s, l) do
    chroma = (1 - abs(2 * l - 1)) * s
    sector = h / 60
    x = chroma * (1 - abs(:math.fmod(sector, 2) - 1))

    {r, g, b} =
      cond do
        sector < 1 -> {chroma, x, 0.0}
        sector < 2 -> {x, chroma, 0.0}
        sector < 3 -> {0.0, chroma, x}
        sector < 4 -> {0.0, x, chroma}
        sector < 5 -> {x, 0.0, chroma}
        true -> {chroma, 0.0, x}
      end

    m = l - chroma / 2
    {channel(r + m), channel(g + m), channel(b + m)}
  end

  defp channel(value), do: value |> Kernel.*(255) |> round() |> max(0) |> min(255)

  defp rgb_or_halt(name, [h, s, l], acc) when is_number(h) and is_number(s) and is_number(l) do
    # A hue beyond anything a page computes is a malformed report, not a colour.
    if abs(h) <= 3_600 do
      hue = h |> Kernel.*(1.0) |> :math.fmod(360.0)
      hue = if hue < 0, do: hue + 360, else: hue
      {:cont, [{name, hsl_to_rgb(hue, percent(s), percent(l))} | acc]}
    else
      {:halt, :error}
    end
  end

  defp rgb_or_halt(_name, _value, _acc), do: {:halt, :error}

  defp percent(value), do: (value |> max(0) |> min(100)) / 100

  defp fetch(map, name) do
    with :error <- Map.fetch(map, Atom.to_string(name)), do: Map.fetch(map, name)
  end
end
