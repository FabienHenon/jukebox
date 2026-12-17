defmodule Jukebox.Hardware.Wled.Simulated do
  @moduledoc """
  A stand-in for the WLED controller, for development and tests: no network,
  no strip.

  It answers the same requests as the real one, through the same client
  (`Jukebox.Hardware.Wled`): `plug/1` is given to `Req` in place of the
  network, so everything from the composition of a request to the reading of
  the answer is the production code. It keeps a state shaped like WLED's (on,
  brightness, one segment with its effect, speed, intensity, palette and
  colours), lists every request it received, and can be made to misbehave:

    * `set_mode(:down)` - connection refused
    * `set_mode(:slow)` - answers after `latency_ms` (longer than the client
      waits, by default)
    * `restart/1` - as after a power cut: back to its start-up state, uptime
      zero
    * `manual/2` - a change made by hand in WLED's own interface, for example
      `manual(%{"on" => false})` or `manual(%{"fx" => 9})`
    * `set_reserved/2` - a firmware in which some effect slots are empty

  It only knows what the jukebox uses. It is not a WLED emulator.
  """

  use GenServer

  @log_limit 40
  @leds 120
  @default_latency_ms 4_000

  @palettes [
    "Default",
    "* Random Cycle",
    "* Color 1",
    "* Colors 1&2",
    "* Color Gradient",
    "* Colors Only",
    "Party",
    "Cloud"
  ]

  @known_effects %{
    0 => {"Solid", ""},
    1 => {"Blink", "!,Duty cycle;!,!;!;01"},
    2 => {"Breathe", "!;!,!;!;01"},
    9 => {"Rainbow", "!,Size;;!"},
    54 => {"Chase 3", "!,Size;1,2,3;!"},
    67 => {"Colorwaves", "!,Hue;!;!"},
    68 => {"Bpm", "!;!;!;;sx=64"}
  }
  @effect_count 118

  @doc "Options: `:name` (default: this module)."
  def start_link(opts \\ []) do
    {name, opts} = Keyword.pop(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @doc """
  The function to pass to `Req` as `plug:` (for instance
  `req_options: [plug: Simulated.plug()]`): requests then reach this process
  instead of the network.
  """
  @spec plug(GenServer.server()) :: (Plug.Conn.t() -> Plug.Conn.t())
  def plug(server \\ __MODULE__) do
    fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)

      body =
        case Jason.decode(body) do
          {:ok, decoded} -> decoded
          {:error, _error} -> nil
        end

      case GenServer.call(server, {:request, conn.method, conn.request_path, body}) do
        {:reply, document} ->
          Req.Test.json(conn, document)

        {:reply_after, ms, document} ->
          Process.sleep(ms)
          Req.Test.json(conn, document)

        {:status, status} ->
          Plug.Conn.send_resp(conn, status, "")

        {:transport_error, reason} ->
          Req.Test.transport_error(conn, reason)
      end
    end
  end

  @doc "`:ok`, `:down` (connection refused) or `:slow` (answers after `latency_ms`)."
  def set_mode(server \\ __MODULE__, mode, latency_ms \\ @default_latency_ms)
      when mode in [:ok, :down, :slow],
      do: GenServer.call(server, {:set_mode, mode, latency_ms})

  @doc "Back to the start-up state with an uptime of zero, as after a power cut."
  def restart(server \\ __MODULE__), do: GenServer.call(server, :restart)

  @doc """
  A change made in WLED itself. Keys `"on"` and `"bri"` are global, the others
  (`"fx"`, `"sx"`, `"ix"`, `"pal"`, `"col"`) belong to the segment.
  """
  def manual(server \\ __MODULE__, changes) when is_map(changes),
    do: GenServer.call(server, {:manual, changes})

  @doc "Empties the effect slots `ids`, as a firmware built without them would."
  def set_reserved(server \\ __MODULE__, ids) when is_list(ids),
    do: GenServer.call(server, {:set_reserved, ids})

  @doc "Mode, state document and the requests received, most recent first."
  def snapshot(server \\ __MODULE__), do: GenServer.call(server, :snapshot)

  @doc "Forgets the requests received."
  def clear_log(server \\ __MODULE__), do: GenServer.call(server, :clear_log)

  @doc "Everything as at start: reachable, start-up state, full firmware, empty log."
  def reset(server \\ __MODULE__), do: GenServer.call(server, :reset)

  # -- callbacks ---------------------------------------------------------------

  @impl true
  def init(_opts), do: {:ok, fresh()}

  defp fresh do
    %{
      mode: :ok,
      latency_ms: @default_latency_ms,
      reserved: [],
      booted_at: System.monotonic_time(:millisecond),
      wled: boot_state(),
      log: []
    }
  end

  # What a controller shows after its own start: on, an orange Solid.
  defp boot_state do
    %{
      "on" => true,
      "bri" => 64,
      "seg" => %{
        "id" => 0,
        "start" => 0,
        "stop" => @leds,
        "len" => @leds,
        "on" => true,
        "fx" => 0,
        "sx" => 128,
        "ix" => 128,
        "pal" => 0,
        "col" => [[255, 160, 0, 0], [0, 0, 0, 0], [0, 0, 0, 0]]
      }
    }
  end

  @impl true
  def handle_call({:request, method, path, body}, _from, state) do
    {answer, state} = answer(state, method, path, body)
    entry = %{method: method, path: path, body: body, answer: summary(answer)}
    {:reply, answer, %{state | log: Enum.take([entry | state.log], @log_limit)}}
  end

  def handle_call({:set_mode, mode, latency_ms}, _from, state),
    do: {:reply, :ok, %{state | mode: mode, latency_ms: latency_ms}}

  def handle_call(:restart, _from, state) do
    state = %{state | wled: boot_state(), booted_at: System.monotonic_time(:millisecond)}
    {:reply, :ok, state}
  end

  def handle_call({:manual, changes}, _from, state),
    do: {:reply, :ok, %{state | wled: merge(state.wled, changes)}}

  def handle_call({:set_reserved, ids}, _from, state),
    do: {:reply, :ok, %{state | reserved: ids}}

  def handle_call(:snapshot, _from, state) do
    {:reply, %{mode: state.mode, state: document(state.wled), requests: state.log}, state}
  end

  def handle_call(:clear_log, _from, state), do: {:reply, :ok, %{state | log: []}}
  def handle_call(:reset, _from, _state), do: {:reply, :ok, fresh()}

  # -- answers -----------------------------------------------------------------

  defp answer(%{mode: :down} = state, _method, _path, _body),
    do: {{:transport_error, :econnrefused}, state}

  defp answer(%{mode: :slow} = state, method, path, body) do
    case answer(%{state | mode: :ok}, method, path, body) do
      {{:reply, document}, answered} ->
        {{:reply_after, state.latency_ms, document}, %{answered | mode: :slow}}

      {other, answered} ->
        {other, %{answered | mode: :slow}}
    end
  end

  defp answer(state, "GET", "/json/state", _body), do: {{:reply, document(state.wled)}, state}

  defp answer(state, "GET", "/json/info", _body) do
    uptime = div(System.monotonic_time(:millisecond) - state.booted_at, 1000)

    info = %{
      "ver" => "0.14.4",
      "name" => "Simulated WLED",
      "uptime" => uptime,
      "leds" => %{"count" => @leds, "rgbw" => true},
      "fxcount" => @effect_count,
      "palcount" => length(@palettes)
    }

    {{:reply, info}, state}
  end

  defp answer(state, "GET", "/json/eff", _body) do
    {{:reply, Enum.map(effects(state), fn {name, _data} -> name end)}, state}
  end

  defp answer(state, "GET", "/json/fxdata", _body) do
    {{:reply, Enum.map(effects(state), fn {_name, data} -> data end)}, state}
  end

  defp answer(state, "GET", "/json/pal", _body), do: {{:reply, @palettes}, state}

  defp answer(state, "POST", "/json/state", %{} = body) do
    wled = merge(state.wled, flatten(body, state.wled["seg"]["id"]))
    reply = if body["v"] == true, do: document(wled), else: %{"success" => true}
    {{:reply, reply}, %{state | wled: wled}}
  end

  defp answer(state, "POST", "/json/state", _not_json), do: {{:status, 400}, state}
  defp answer(state, _method, _path, _body), do: {{:status, 404}, state}

  defp effects(state) do
    for id <- 0..(@effect_count - 1) do
      cond do
        id in state.reserved -> {"RSVD", ""}
        is_map_key(@known_effects, id) -> Map.fetch!(@known_effects, id)
        true -> {"Effect #{id}", "!,!;!,!;!"}
      end
    end
  end

  # The global keys of a request, plus the keys of the part that addresses
  # this controller's one segment. A request for another segment id changes
  # nothing, as on the real controller without a start and a stop.
  defp flatten(body, id) do
    segments =
      case body["seg"] do
        list when is_list(list) -> list
        %{} = one -> [one]
        _none -> []
      end

    segment = Enum.find(segments, %{}, &(is_map(&1) and Map.get(&1, "id", id) == id))

    body
    |> Map.take(["on", "bri"])
    |> Map.merge(Map.take(segment, ["fx", "sx", "ix", "pal", "col"]))
  end

  defp merge(wled, changes) do
    {global, segment} = Map.split(changes, ["on", "bri"])
    {colours, segment} = Map.pop(segment, "col")
    seg = Map.merge(wled["seg"], segment)

    # Colours are set slot by slot; a slot that is not given keeps its colour.
    seg =
      if is_list(colours) do
        slots =
          seg["col"]
          |> Enum.with_index()
          |> Enum.map(fn {old, index} -> Enum.at(colours, index) || old end)

        %{seg | "col" => slots}
      else
        seg
      end

    wled |> Map.merge(global) |> Map.put("seg", seg)
  end

  defp document(wled), do: %{wled | "seg" => [wled["seg"]]}

  defp summary({:reply, _document}), do: :ok
  defp summary({:reply_after, ms, _document}), do: {:slow, ms}
  defp summary({:status, status}), do: {:status, status}
  defp summary({:transport_error, reason}), do: {:error, reason}
end
