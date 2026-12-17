defmodule Jukebox.Hardware.Wled do
  @moduledoc """
  The calls the jukebox makes to a WLED controller on the local network,
  through its JSON API:

    * `get_on/2` and `set_on/3` - read whether the strip is on, and set it on
      or off (the strip button in WLED mode, `Jukebox.Hardware.Lights`)
    * `post_state/3` - send a partial state to `/json/state`: colours, effect,
      speed (`Jukebox.Hardware.Ambience`)
    * `get_json/3` - read one of the read-only documents (`/json/info`,
      `/json/state`, `/json/eff`, `/json/pal`, `/json/fxdata`)

  On/off is always an explicit boolean, never WLED's own toggle (`"t"`), so
  sending the same request twice cannot undo it. Nothing here writes WLED's
  configuration (`/json/cfg`), saves a preset or touches the firmware.
  Requests are short-lived and never retried here; the caller decides what a
  failure means.
  """

  @connect_timeout_ms 1_500
  @receive_timeout_ms 2_500
  @documents ["/json/info", "/json/state", "/json/eff", "/json/pal", "/json/fxdata"]

  @type error :: :timeout | :unreachable | {:http_status, integer()} | :malformed_reply

  @doc "The read-only documents `get_json/3` may fetch."
  def documents, do: @documents

  @doc "Whether the strip is on, as WLED reports it."
  @spec get_on(String.t(), keyword()) :: {:ok, boolean()} | {:error, error()}
  def get_on(base_url, opts \\ []) do
    case request(:get, base_url, "/json/state", opts) do
      {:ok, %{"on" => on}} when is_boolean(on) -> {:ok, on}
      {:ok, _body} -> {:error, :malformed_reply}
      {:error, _reason} = error -> error
    end
  end

  @doc """
  Sets the strip on or off. `"v": true` asks WLED to answer with its state,
  which is returned as the value it now reports.
  """
  @spec set_on(String.t(), boolean(), keyword()) :: {:ok, boolean()} | {:error, error()}
  def set_on(base_url, on, opts \\ []) when is_boolean(on) do
    case request(:post, base_url, "/json/state", Keyword.put(opts, :json, %{on: on, v: true})) do
      {:ok, %{"on" => reported}} when is_boolean(reported) -> {:ok, reported}
      {:ok, _body} -> {:error, :malformed_reply}
      {:error, _reason} = error -> error
    end
  end

  @doc """
  Sends a partial state. Only what is in `payload` changes on the controller.
  `:ok` means WLED answered the request with a success.

  Options: `:timeout_ms`, the longest the whole request may take, and
  `:req_options` (tests, the simulated controller).
  """
  @spec post_state(String.t(), map(), keyword()) :: :ok | {:error, error()}
  def post_state(base_url, payload, opts \\ []) when is_map(payload) do
    case request(:post, base_url, "/json/state", Keyword.put(opts, :json, payload)) do
      {:ok, %{"success" => false}} -> {:error, :malformed_reply}
      {:ok, %{"error" => _code}} -> {:error, :malformed_reply}
      {:ok, %{}} -> :ok
      {:ok, _body} -> {:error, :malformed_reply}
      {:error, _reason} = error -> error
    end
  end

  @doc """
  Reads one of the documents of `documents/0` and returns it decoded (an
  object or a list). Same options as `post_state/3`.
  """
  @spec get_json(String.t(), String.t(), keyword()) :: {:ok, map() | list()} | {:error, error()}
  def get_json(base_url, path, opts \\ []) when path in @documents do
    case request(:get, base_url, path, opts) do
      {:ok, body} when is_map(body) or is_list(body) -> {:ok, body}
      {:ok, _body} -> {:error, :malformed_reply}
      {:error, _reason} = error -> error
    end
  end

  defp request(method, base_url, path, opts) do
    {req_options, opts} = Keyword.pop(opts, :req_options, [])
    deadline = Keyword.get(opts, :timeout_ms)

    options =
      [
        method: method,
        url: base_url <> path,
        retry: false,
        redirect: false,
        connect_options: [timeout: deadline || @connect_timeout_ms],
        receive_timeout: deadline || @receive_timeout_ms
      ]
      |> Keyword.merge(Keyword.take(opts, [:json]))
      |> Keyword.merge(req_options)

    within(deadline, fn -> perform(options) end)
  end

  defp perform(options) do
    case Req.request(options) do
      {:ok, %Req.Response{status: 200, body: body}} when is_map(body) or is_list(body) ->
        {:ok, body}

      {:ok, %Req.Response{status: 200}} ->
        {:error, :malformed_reply}

      {:ok, %Req.Response{status: status}} ->
        {:error, {:http_status, status}}

      {:error, %{reason: :timeout}} ->
        {:error, :timeout}

      {:error, _exception} ->
        {:error, :unreachable}
    end
  rescue
    _exception -> {:error, :unreachable}
  end

  # Req has a time limit for connecting and one between two packets, but none
  # for the request as a whole. With a deadline the request runs in a process
  # of its own, which is stopped when the time is up.
  defp within(nil, fun), do: fun.()

  defp within(deadline, fun) do
    task = Task.async(fun)

    case Task.yield(task, deadline) || Task.shutdown(task, :brutal_kill) do
      {:ok, result} -> result
      {:exit, _reason} -> {:error, :unreachable}
      nil -> {:error, :timeout}
    end
  end
end
