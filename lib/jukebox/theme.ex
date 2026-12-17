defmodule Jukebox.Theme do
  @moduledoc """
  Owner of the kiosk's current accent colours (`Jukebox.Theme.Palette`), so
  that something other than a browser can follow them: the LED strip does
  (`Jukebox.Hardware.Ambience`).

  The colours come from the artwork, and the artwork is sampled in the
  browser. So the palette is decided in two steps:

    * This process follows the playback state and knows which artwork is on
      screen. No artwork means the screen's default colours, and that needs no
      browser at all.
    * For a real artwork, the kiosk page reports the colours it computed
      (`report/3`). A report is only taken for the artwork that is current
      right now, so a late or made-up one changes nothing. Which browser may
      report is decided by the caller (`JukeboxWeb.JukeboxLive` only passes on
      what the kiosk on the jukebox itself sends).

  Two short delays keep the strip from flickering through the defaults:

    * When the artwork disappears (every track change clears it for a moment)
      the previous palette is kept for `fallback_grace_ms` before the defaults
      apply.
    * A new artwork keeps the previous palette until its report arrives; if
      none comes within `report_timeout_ms` (no kiosk connected) the defaults
      apply.

  Changes are broadcast on PubSub as `{:theme_palette, palette}`. Like the
  animation style, this is decoration: `get/1` answers with the defaults when
  the process is not running.
  """

  use GenServer

  alias Jukebox.Playback
  alias Jukebox.Theme.Palette

  @topic "theme"
  @default_fallback_grace_ms 1_500
  @default_report_timeout_ms 10_000

  def topic, do: @topic

  @doc "Subscribes the caller to `{:theme_palette, palette}` messages."
  def subscribe(pubsub \\ Jukebox.PubSub), do: Phoenix.PubSub.subscribe(pubsub, @topic)

  @doc """
  Options:

    * `:name` - registered name (default: this module)
    * `:pubsub` - PubSub server to broadcast on
    * `:playback` - playback server to follow (default
      `Jukebox.Playback.Server`); `nil` follows nothing, and the artwork is
      then set with `set_artwork/2` (tests)
    * `:fallback_grace_ms`, `:report_timeout_ms` - the two delays above
  """
  def start_link(opts \\ []) do
    {name, opts} = Keyword.pop(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @doc "The current palette, or the defaults when the owner is not running."
  @spec get(GenServer.server()) :: Palette.t()
  def get(server \\ __MODULE__) do
    GenServer.call(server, :get)
  catch
    :exit, _reason -> Palette.default()
  end

  @doc """
  Takes the colours a kiosk computed for the artwork `key`. Refused unless
  `key` is the artwork on screen and the colours are well formed (see
  `Jukebox.Theme.Palette.from_report/2`).
  """
  @spec report(GenServer.server(), term(), term()) ::
          :ok | {:error, :stale_key | :not_running | Palette.reason()}
  def report(server \\ __MODULE__, key, colors) do
    # Validated in the caller: a malformed report never reaches the owner.
    with {:ok, palette} <- Palette.from_report(key, colors) do
      GenServer.call(server, {:report, palette})
    end
  catch
    :exit, _reason -> {:error, :not_running}
  end

  @doc "Tells the owner which artwork is on screen (`nil`: none). For tests."
  @spec set_artwork(GenServer.server(), String.t() | nil) :: :ok
  def set_artwork(server \\ __MODULE__, key), do: GenServer.call(server, {:artwork, key})

  # -- callbacks ---------------------------------------------------------------

  @impl true
  def init(opts) do
    pubsub = Keyword.get(opts, :pubsub, Jukebox.PubSub)
    playback = Keyword.get(opts, :playback, Playback.Server)
    if playback, do: Playback.Server.subscribe(pubsub)

    state = %{
      pubsub: pubsub,
      playback: playback,
      fallback_grace_ms: Keyword.get(opts, :fallback_grace_ms, @default_fallback_grace_ms),
      report_timeout_ms: Keyword.get(opts, :report_timeout_ms, @default_report_timeout_ms),
      artwork: nil,
      palette: Palette.default(),
      revert: nil
    }

    {:ok, state, {:continue, :read_playback}}
  end

  @impl true
  def handle_continue(:read_playback, %{playback: nil} = state), do: {:noreply, state}

  def handle_continue(:read_playback, state) do
    {:noreply, artwork_changed(state, artwork_key(read_playback(state.playback)))}
  end

  @impl true
  def handle_call(:get, _from, state), do: {:reply, state.palette, state}

  def handle_call({:report, %Palette{key: key} = palette}, _from, state) do
    if key == state.artwork,
      do: {:reply, :ok, state |> cancel_revert() |> put_palette(palette)},
      else: {:reply, {:error, :stale_key}, state}
  end

  def handle_call({:artwork, key}, _from, state), do: {:reply, :ok, artwork_changed(state, key)}

  @impl true
  def handle_info({:playback_state, playback}, state) do
    {:noreply, artwork_changed(state, artwork_key(playback))}
  end

  def handle_info({:revert, ref}, %{revert: {ref, _timer}} = state) do
    {:noreply, put_palette(%{state | revert: nil}, Palette.default(state.artwork))}
  end

  def handle_info(_message, state), do: {:noreply, state}

  # -- internals ---------------------------------------------------------------

  defp artwork_changed(%{artwork: key} = state, key), do: state

  defp artwork_changed(state, key) do
    state = cancel_revert(%{state | artwork: key})

    cond do
      # Already on the defaults: nothing to wait for when there is no artwork.
      key == nil and state.palette.source == :default -> state
      key == nil -> schedule_revert(state, state.fallback_grace_ms)
      true -> schedule_revert(state, state.report_timeout_ms)
    end
  end

  defp schedule_revert(state, delay) do
    ref = make_ref()
    %{state | revert: {ref, Process.send_after(self(), {:revert, ref}, delay)}}
  end

  defp cancel_revert(%{revert: nil} = state), do: state

  defp cancel_revert(%{revert: {_ref, timer}} = state) do
    Process.cancel_timer(timer)
    %{state | revert: nil}
  end

  # Broadcast only when the colours change: the same artwork reported by two
  # pages, or the defaults confirmed again, is not news.
  defp put_palette(state, palette) do
    if palette.colors != state.palette.colors or palette.source != state.palette.source do
      Phoenix.PubSub.broadcast(state.pubsub, @topic, {:theme_palette, palette})
    end

    %{state | palette: palette}
  end

  defp artwork_key(%Playback.State{artwork: %Playback.Artwork{id: id}}) when is_binary(id), do: id
  defp artwork_key(_other), do: nil

  defp read_playback(server) do
    Playback.Server.get_state(server)
  catch
    :exit, _reason -> nil
  end
end
