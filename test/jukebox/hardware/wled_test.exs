defmodule Jukebox.Hardware.WledTest do
  use ExUnit.Case, async: true

  alias Jukebox.Hardware.Wled

  @url "http://wled.test"

  # A controller made of a function: answers with `reply.(conn, body)` and
  # tells the test what it was asked.
  defp options(reply) do
    test = self()

    plug = fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      body = if body == "", do: nil, else: Jason.decode!(body)
      send(test, {:request, conn.method, conn.request_path, body})
      reply.(conn, body)
    end

    [req_options: [plug: plug]]
  end

  defp json(document), do: fn conn, _body -> Req.Test.json(conn, document) end

  describe "post_state/3" do
    test "posts the payload, and nothing more, to /json/state" do
      payload = %{"seg" => [%{"id" => 0, "sx" => 60}], "udpn" => %{"nn" => true}}

      assert Wled.post_state(@url, payload, options(json(%{"success" => true}))) == :ok
      assert_received {:request, "POST", "/json/state", ^payload}
      refute_received {:request, _method, _path, _body}
    end

    test "a state document as an answer is a success too" do
      assert Wled.post_state(
               @url,
               %{"on" => false},
               options(json(%{"on" => false, "bri" => 128}))
             ) == :ok
    end

    test "an answer that says no, or is not what WLED sends, is an error" do
      for document <- [%{"success" => false}, %{"error" => 9}, [1, 2], "ok"] do
        assert Wled.post_state(@url, %{"on" => false}, options(json(document))) ==
                 {:error, :malformed_reply}
      end

      text = fn conn, _body -> Plug.Conn.send_resp(conn, 200, "<html>captive portal</html>") end
      assert Wled.post_state(@url, %{"on" => false}, options(text)) == {:error, :malformed_reply}
    end

    test "an error status, a refused connection and a timeout are told apart" do
      status = fn conn, _body -> Plug.Conn.send_resp(conn, 503, "busy") end
      assert Wled.post_state(@url, %{}, options(status)) == {:error, {:http_status, 503}}

      refused = fn conn, _body -> Req.Test.transport_error(conn, :econnrefused) end
      assert Wled.post_state(@url, %{}, options(refused)) == {:error, :unreachable}

      timeout = fn conn, _body -> Req.Test.transport_error(conn, :timeout) end
      assert Wled.post_state(@url, %{}, options(timeout)) == {:error, :timeout}
    end

    test "is not retried and does not follow a redirect" do
      redirect = fn conn, _body ->
        conn
        |> Plug.Conn.put_resp_header("location", "http://elsewhere.test/")
        |> Plug.Conn.send_resp(302, "")
      end

      assert Wled.post_state(@url, %{"on" => true}, options(redirect)) ==
               {:error, {:http_status, 302}}

      assert_received {:request, "POST", "/json/state", _body}
      refute_received {:request, _method, _path, _body}

      status = fn conn, _body -> Plug.Conn.send_resp(conn, 500, "") end

      assert Wled.post_state(@url, %{"on" => true}, options(status)) ==
               {:error, {:http_status, 500}}

      assert_received {:request, "POST", "/json/state", _body}
      refute_received {:request, _method, _path, _body}
    end

    test "the whole request is bounded by :timeout_ms, however slowly the answer drips in" do
      slow = fn conn, _body ->
        Process.sleep(2_000)
        Req.Test.json(conn, %{"success" => true})
      end

      started = System.monotonic_time(:millisecond)

      assert Wled.post_state(@url, %{"on" => false}, [timeout_ms: 150] ++ options(slow)) ==
               {:error, :timeout}

      assert System.monotonic_time(:millisecond) - started < 1_000
    end

    test "a client that blows up is an unreachable controller, not a crash" do
      crash = fn _conn, _body -> raise "boom" end
      assert Wled.post_state(@url, %{}, options(crash)) == {:error, :unreachable}

      assert Wled.post_state(@url, %{}, [timeout_ms: 500] ++ options(crash)) ==
               {:error, :unreachable}

      assert Wled.post_state("not a url", %{}, []) == {:error, :unreachable}
    end
  end

  describe "get_json/3" do
    test "reads the five read-only documents" do
      assert Wled.documents() == [
               "/json/info",
               "/json/state",
               "/json/eff",
               "/json/pal",
               "/json/fxdata"
             ]

      assert Wled.get_json(@url, "/json/info", options(json(%{"ver" => "0.14.4"}))) ==
               {:ok, %{"ver" => "0.14.4"}}

      assert_received {:request, "GET", "/json/info", nil}

      assert Wled.get_json(@url, "/json/eff", options(json(["Solid", "Blink"]))) ==
               {:ok, ["Solid", "Blink"]}

      assert_received {:request, "GET", "/json/eff", nil}
    end

    test "nothing else can be asked for: not the configuration, not a file" do
      for path <- [
            "/json/cfg",
            "/json",
            "/json/state/../cfg",
            "/edit",
            "/update",
            "/settings/wifi",
            "/win&T=1"
          ] do
        assert_raise FunctionClauseError, fn -> Wled.get_json(@url, path, options(json(%{}))) end
      end

      refute_received {:request, _method, _path, _body}
    end

    test "a missing document and a body of the wrong kind are errors" do
      missing = fn conn, _body -> Plug.Conn.send_resp(conn, 404, "") end

      assert Wled.get_json(@url, "/json/fxdata", options(missing)) ==
               {:error, {:http_status, 404}}

      assert Wled.get_json(@url, "/json/eff", options(json("nope"))) == {:error, :malformed_reply}
    end
  end

  describe "on and off, for the strip button" do
    test "set_on/3 sends an explicit boolean and returns what WLED reports" do
      echo = fn conn, body -> Req.Test.json(conn, %{"on" => body["on"]}) end
      assert Wled.set_on(@url, true, options(echo)) == {:ok, true}
      assert_received {:request, "POST", "/json/state", %{"on" => true, "v" => true}}
      assert Wled.set_on(@url, false, options(echo)) == {:ok, false}
    end

    test "get_on/2 reads it" do
      assert Wled.get_on(@url, options(json(%{"on" => true}))) == {:ok, true}
      assert Wled.get_on(@url, options(json(%{"state" => "on"}))) == {:error, :malformed_reply}
    end
  end
end
