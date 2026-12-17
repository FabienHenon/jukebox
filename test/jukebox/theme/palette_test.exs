defmodule Jukebox.Theme.PaletteTest do
  use ExUnit.Case, async: true

  alias Jukebox.Theme.Palette

  @report %{
    "primary" => [340, 60, 78],
    "secondary" => [200, 55, 78],
    "accent" => [340, 65, 56],
    "accent_soft" => [340, 60, 70]
  }

  describe "default/1" do
    test "repeats the fallbacks written in jukebox.css" do
      css = File.read!("assets/css/jukebox.css")

      variable = fn name ->
        [_all, hex] = Regex.run(~r/^\s*--#{name}:\s*(#[0-9a-fA-F]{6});/m, css)
        String.upcase(hex)
      end

      colors = Map.new(Palette.default().colors, fn {name, rgb} -> {name, Palette.hex(rgb)} end)

      # var(--plate-a, var(--lemon)), var(--plate-b, var(--sky)),
      # var(--accent, var(--rose)), var(--accent-soft, #f08bb6)
      assert css =~ "var(--plate-a, var(--lemon))"
      assert css =~ "var(--plate-b, var(--sky))"
      assert css =~ "var(--accent, var(--rose))"
      assert css =~ "var(--accent-soft, #f08bb6)"

      assert colors == %{
               primary: variable.("lemon"),
               secondary: variable.("sky"),
               accent: variable.("rose"),
               accent_soft: "#F08BB6"
             }
    end

    test "is not the pastel example of the specification, and has no dark colour" do
      assert %Palette{source: :default, key: nil} = Palette.default()

      for {_name, {r, g, b}} <- Palette.default().colors do
        assert r + g + b > 300
      end
    end
  end

  describe "from_report/2" do
    test "converts the hue, saturation and lightness the page uses" do
      assert {:ok, %Palette{source: :artwork, key: "art-1", colors: colors}} =
               Palette.from_report("art-1", @report)

      assert Keyword.keys(colors) == [:primary, :secondary, :accent, :accent_soft]
      # hsl(340 60% 78%) is a light pink.
      assert {r, g, b} = colors[:primary]
      assert r > g and r > b and b > g
      assert Enum.all?([r, g, b], &(&1 in 0..255))
    end

    test "no colours from the page means the defaults, for that artwork" do
      assert {:ok, %Palette{source: :default, key: "art-1"} = palette} =
               Palette.from_report("art-1", nil)

      assert palette.colors == Palette.default().colors
    end

    test "a single colour is a palette" do
      assert {:ok, palette} = Palette.from_report("art-1", %{"primary" => [10, 50, 50]})
      assert Palette.led_colors(palette) == [Palette.hsl_to_rgb(10, 0.5, 0.5)]
    end

    test "values are clamped, the hue wraps, unknown names are ignored" do
      assert {:ok, palette} =
               Palette.from_report("k", %{
                 "primary" => [725, 150, -20],
                 "bogus" => [1, 2, 3],
                 "secondary" => [-30, 50.5, 50]
               })

      assert Keyword.keys(palette.colors) == [:primary, :secondary]
      assert palette.colors[:primary] == Palette.hsl_to_rgb(5, 1.0, 0.0)
      assert palette.colors[:secondary] == Palette.hsl_to_rgb(330, 0.505, 0.5)
    end

    test "malformed and oversized reports are refused" do
      for colors <- [
            %{},
            %{"secondary" => [1, 2, 3]},
            %{"primary" => [1, 2]},
            %{"primary" => [1, 2, 3, 4]},
            %{"primary" => ["1", 2, 3]},
            %{"primary" => [nil, 2, 3]},
            %{"primary" => "hsl(1 2% 3%)"},
            %{"primary" => [1.0e9, 50, 50]},
            %{"primary" => [1, 2, 3], "accent" => %{"h" => 1}},
            Map.new(1..9, &{"name#{&1}", [1, 2, 3]}),
            [1, 2, 3],
            "primary",
            42
          ] do
        assert Palette.from_report("k", colors) == {:error, :invalid_colors}, inspect(colors)
      end

      for key <- [nil, "", 12, String.duplicate("k", 129), %{}] do
        assert Palette.from_report(key, @report) == {:error, :invalid_key}
      end
    end
  end

  describe "led_colors/1" do
    test "primary, secondary and accent, in that order: three of the four" do
      {:ok, palette} = Palette.from_report("k", @report)

      assert Palette.led_colors(palette) ==
               [palette.colors[:primary], palette.colors[:secondary], palette.colors[:accent]]

      assert length(Palette.led_colors(Palette.default())) == 3
      # The fourth one is kept in the palette, just not sent.
      assert palette.colors[:accent_soft]
    end

    test "two colours stay two" do
      {:ok, palette} = Palette.from_report("k", Map.take(@report, ["primary", "accent"]))
      assert Palette.led_colors(palette) == [palette.colors[:primary], palette.colors[:accent]]
    end
  end

  test "hsl_to_rgb/3 and hex/1" do
    assert Palette.hsl_to_rgb(0, 1.0, 0.5) == {255, 0, 0}
    assert Palette.hsl_to_rgb(120, 1.0, 0.5) == {0, 255, 0}
    assert Palette.hsl_to_rgb(240, 1.0, 0.5) == {0, 0, 255}
    assert Palette.hsl_to_rgb(0, 0.0, 1.0) == {255, 255, 255}
    assert Palette.hsl_to_rgb(300, 1.0, 0.5) == {255, 0, 255}
    assert Palette.hex({255, 159, 199}) == "#FF9FC7"
  end
end
