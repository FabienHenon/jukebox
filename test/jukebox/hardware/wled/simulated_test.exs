defmodule Jukebox.Hardware.Wled.SimulatedTest do
  use ExUnit.Case, async: true

  alias Jukebox.Hardware.Wled
  alias Jukebox.Hardware.Wled.Simulated

  @url "http://wled.simulated"

  setup do
    wled = start_supervised!({Simulated, name: :"sim_wled_#{System.unique_integer([:positive])}"})
    {:ok, wled: wled, options: [req_options: [plug: Simulated.plug(wled)]]}
  end

  defp segment(wled), do: hd(Simulated.snapshot(wled).state["seg"])

  test "answers the documents the application reads, through the real client", context do
    assert {:ok,
            %{"ver" => "0.14.4", "uptime" => uptime, "leds" => %{"count" => 120, "rgbw" => true}}} =
             Wled.get_json(@url, "/json/info", context.options)

    assert uptime in 0..2

    assert {:ok, %{"on" => true, "bri" => 64, "seg" => [%{"id" => 0, "fx" => 0, "stop" => 120}]}} =
             Wled.get_json(@url, "/json/state", context.options)

    assert {:ok, effects} = Wled.get_json(@url, "/json/eff", context.options)
    assert length(effects) == 118
    assert Enum.at(effects, 0) == "Solid"
    assert Enum.at(effects, 54) == "Chase 3"
    assert Enum.at(effects, 67) == "Colorwaves"
    assert Enum.at(effects, 68) == "Bpm"

    assert {:ok, palettes} = Wled.get_json(@url, "/json/pal", context.options)
    assert Enum.at(palettes, 4) == "* Color Gradient"

    assert {:ok, fxdata} = Wled.get_json(@url, "/json/fxdata", context.options)
    assert length(fxdata) == 118
    assert Wled.get_on(@url, context.options) == {:ok, true}
  end

  test "a partial state changes only what it names", context do
    payload = %{
      "seg" => [%{"id" => 0, "fx" => 67, "sx" => 45, "col" => [[1, 2, 3, 0], [4, 5, 6, 0]]}],
      "tt" => 15,
      "udpn" => %{"nn" => true}
    }

    assert Wled.post_state(@url, payload, context.options) == :ok

    assert %{
             "fx" => 67,
             "sx" => 45,
             "ix" => 128,
             "pal" => 0,
             "col" => [[1, 2, 3, 0], [4, 5, 6, 0], [0, 0, 0, 0]]
           } =
             segment(context.wled)

    assert %{"on" => true, "bri" => 64} = Simulated.snapshot(context.wled).state

    assert Wled.post_state(@url, %{"seg" => [%{"id" => 0, "sx" => 99}]}, context.options) == :ok
    assert %{"fx" => 67, "sx" => 99} = segment(context.wled)

    # Another segment is not this one.
    assert Wled.post_state(@url, %{"seg" => [%{"id" => 3, "fx" => 9}]}, context.options) == :ok
    assert segment(context.wled)["fx"] == 67

    assert Wled.set_on(@url, false, context.options) == {:ok, false}
    assert Simulated.snapshot(context.wled).state["on"] == false
  end

  test "lists what it was asked, newest first, and forgets on request", context do
    Wled.get_json(@url, "/json/info", context.options)
    Wled.post_state(@url, %{"on" => false}, context.options)

    assert [
             %{method: "POST", path: "/json/state", body: %{"on" => false}, answer: :ok},
             %{method: "GET", path: "/json/info", body: nil, answer: :ok}
           ] = Simulated.snapshot(context.wled).requests

    Simulated.clear_log(context.wled)
    assert Simulated.snapshot(context.wled).requests == []
  end

  test "knows nothing but the JSON API", context do
    plug = Simulated.plug(context.wled)

    for {method, path} <- [
          {:get, "/json/cfg"},
          {:post, "/json/cfg"},
          {:get, "/win"},
          {:post, "/update"},
          {:get, "/"}
        ] do
      assert {:ok, %Req.Response{status: 404}} =
               Req.request(method: method, url: @url <> path, plug: plug, retry: false, json: %{})
    end
  end

  test "can be unreachable, too slow, and back", context do
    Simulated.set_mode(context.wled, :down)
    assert Wled.post_state(@url, %{"on" => false}, context.options) == {:error, :unreachable}
    assert Simulated.snapshot(context.wled).state["on"] == true
    assert [%{answer: {:error, :econnrefused}}] = Simulated.snapshot(context.wled).requests

    Simulated.set_mode(context.wled, :slow, 400)

    assert Wled.get_json(@url, "/json/info", [timeout_ms: 100] ++ context.options) ==
             {:error, :timeout}

    assert %{mode: :slow} = Simulated.snapshot(context.wled)

    Simulated.set_mode(context.wled, :ok)
    assert {:ok, _info} = Wled.get_json(@url, "/json/info", context.options)
  end

  test "a restart brings back its own start-up state", context do
    Wled.post_state(@url, %{"on" => false, "seg" => [%{"id" => 0, "fx" => 68}]}, context.options)
    Simulated.restart(context.wled)

    assert %{"on" => true, "seg" => [%{"fx" => 0, "col" => [[255, 160, 0, 0] | _rest]}]} =
             Simulated.snapshot(context.wled).state

    # The requests it received before are still listed.
    assert [_post] = Simulated.snapshot(context.wled).requests
  end

  test "changes made by hand, and a firmware without some effects", context do
    Simulated.manual(context.wled, %{"on" => false, "fx" => 9, "sx" => 200})

    assert %{"on" => false, "seg" => [%{"fx" => 9, "sx" => 200}]} =
             Simulated.snapshot(context.wled).state

    Simulated.set_reserved(context.wled, [54, 68])
    assert {:ok, effects} = Wled.get_json(@url, "/json/eff", context.options)
    assert Enum.at(effects, 54) == "RSVD"
    assert Enum.at(effects, 68) == "RSVD"
    assert Enum.at(effects, 67) == "Colorwaves"

    Simulated.reset(context.wled)

    assert %{mode: :ok, requests: [], state: %{"on" => true, "seg" => [%{"fx" => 0}]}} =
             Simulated.snapshot(context.wled)

    assert {:ok, effects} = Wled.get_json(@url, "/json/eff", context.options)
    assert Enum.at(effects, 54) == "Chase 3"
  end
end
