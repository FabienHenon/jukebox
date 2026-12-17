defmodule Jukebox.ThemeTest do
  use ExUnit.Case, async: true

  alias Jukebox.Playback.{Artwork, Server}
  alias Jukebox.Theme
  alias Jukebox.Theme.Palette

  @colors %{"primary" => [340, 60, 78], "secondary" => [200, 55, 78], "accent" => [340, 65, 56]}

  defp start_theme(opts \\ []) do
    id = System.unique_integer([:positive])
    pubsub = :"theme_pubsub_#{id}"
    start_supervised!({Phoenix.PubSub, name: pubsub})

    opts =
      Keyword.merge(
        [
          name: :"theme_#{id}",
          pubsub: pubsub,
          playback: nil,
          fallback_grace_ms: 40,
          report_timeout_ms: 80
        ],
        opts
      )

    theme = start_supervised!({Theme, opts})
    Theme.subscribe(pubsub)
    %{theme: theme, pubsub: pubsub}
  end

  test "starts on the defaults, and answers with them when it is not running" do
    %{theme: theme} = start_theme()
    assert Theme.get(theme) == Palette.default()
    assert Theme.get(:no_such_theme) == Palette.default()
    assert Theme.report(:no_such_theme, "k", @colors) == {:error, :not_running}
  end

  test "takes a report for the artwork on screen and broadcasts it once" do
    %{theme: theme} = start_theme()
    Theme.set_artwork(theme, "art-1")

    assert Theme.report(theme, "art-1", @colors) == :ok
    assert_receive {:theme_palette, %Palette{source: :artwork, key: "art-1"} = palette}
    assert Theme.get(theme) == palette

    # A second page reporting the same thing is not news.
    assert Theme.report(theme, "art-1", @colors) == :ok
    refute_receive {:theme_palette, _palette}, 30
    # And the report was in time: the defaults do not come back.
    refute_receive {:theme_palette, _palette}, 120
  end

  test "a report for another artwork, or a malformed one, changes nothing" do
    %{theme: theme} = start_theme()
    Theme.set_artwork(theme, "art-1")

    assert Theme.report(theme, "art-0", @colors) == {:error, :stale_key}
    assert Theme.report(theme, "art-1", %{"primary" => "red"}) == {:error, :invalid_colors}
    assert Theme.report(theme, nil, @colors) == {:error, :invalid_key}
    assert Theme.get(theme) == Palette.default()
    refute_receive {:theme_palette, _palette}, 30
  end

  test "an artwork without usable colour gives the defaults" do
    %{theme: theme} = start_theme()
    Theme.set_artwork(theme, "art-1")
    Theme.report(theme, "art-1", @colors)
    assert_receive {:theme_palette, %Palette{source: :artwork}}

    Theme.set_artwork(theme, "art-2")
    assert Theme.report(theme, "art-2", nil) == :ok
    assert_receive {:theme_palette, %Palette{source: :default, key: "art-2"}}
  end

  test "the palette survives the moment without artwork between two tracks" do
    %{theme: theme} = start_theme(fallback_grace_ms: 150)
    Theme.set_artwork(theme, "art-1")
    Theme.report(theme, "art-1", @colors)
    assert_receive {:theme_palette, %Palette{key: "art-1"}}

    Theme.set_artwork(theme, nil)
    Theme.set_artwork(theme, "art-2")
    assert Theme.get(theme).key == "art-1"
    Theme.report(theme, "art-2", %{"primary" => [20, 60, 78]})
    assert_receive {:theme_palette, %Palette{key: "art-2", source: :artwork}}
    refute_receive {:theme_palette, %Palette{source: :default}}, 200
  end

  test "with the artwork gone for good the defaults apply after the grace period" do
    %{theme: theme} = start_theme()
    Theme.set_artwork(theme, "art-1")
    Theme.report(theme, "art-1", @colors)
    assert_receive {:theme_palette, %Palette{source: :artwork}}

    Theme.set_artwork(theme, nil)
    assert_receive {:theme_palette, %Palette{source: :default, key: nil}}, 500
  end

  test "an artwork nobody reports on falls back to the defaults" do
    %{theme: theme} = start_theme()
    Theme.set_artwork(theme, "art-1")
    Theme.report(theme, "art-1", @colors)
    assert_receive {:theme_palette, %Palette{source: :artwork}}

    Theme.set_artwork(theme, "art-2")
    assert_receive {:theme_palette, %Palette{source: :default, key: "art-2"}}, 500
  end

  test "follows the playback state for the artwork on screen" do
    id = System.unique_integer([:positive])
    pubsub = :"theme_pubsub_#{id}"
    start_supervised!({Phoenix.PubSub, name: pubsub})

    playback =
      start_supervised!({Server, name: :"theme_playback_#{id}", pubsub: pubsub, coalesce_ms: 0})

    theme = start_supervised!({Theme, name: :"theme_#{id}", pubsub: pubsub, playback: playback})
    Theme.subscribe(pubsub)

    artwork = Artwork.demo(1)
    Server.notify(playback, {:session_started, %{}})
    Server.notify(playback, {:track_changed, %{title: "Song", track_id: "t1"}})
    Server.notify(playback, {:artwork_changed, artwork, track_id: "t1"})
    Server.sync(playback)

    assert Theme.report(theme, "something-else", @colors) == {:error, :stale_key}
    assert Theme.report(theme, artwork.id, @colors) == :ok
    assert_receive {:theme_palette, %Palette{source: :artwork}}

    # Progress updates of the same track are not a new artwork.
    Server.notify(playback, {:progress_changed, %{position_ms: 5_000, duration_ms: 100_000}})
    Server.sync(playback)
    assert Theme.report(theme, artwork.id, @colors) == :ok
  end
end
