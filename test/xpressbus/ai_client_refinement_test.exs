defmodule Xpressbus.AIClientRefinementTest do
  use Xpressbus.DataCase, async: false

  import Plug.Conn

  alias Xpressbus.AI

  setup do
    previous = Application.get_env(:xpressbus, :ai)

    on_exit(fn ->
      if previous == nil do
        Application.delete_env(:xpressbus, :ai)
      else
        Application.put_env(:xpressbus, :ai, previous)
      end
    end)

    :ok
  end

  test "sends JSON response format and OpenRouter attribution headers" do
    configure(
      api_key: "test-key",
      base_url: "https://openrouter.ai/api/v1",
      req_options: [plug: {Req.Test, __MODULE__}]
    )

    Req.Test.stub(__MODULE__, fn conn ->
      {:ok, body, conn} = read_body(conn)
      send(self(), {:request, conn, Jason.decode!(body)})
      Req.Test.json(conn, %{"choices" => [%{"message" => %{"content" => "OK"}}]})
    end)

    assert {:ok, "OK"} =
             AI.chat([%{"role" => "user", "content" => "hi"}],
               response_format: %{"type" => "json_object"},
               top_p: 0.9
             )

    assert_receive {:request, conn, body}
    assert body["response_format"] == %{"type" => "json_object"}
    assert body["top_p"] == 0.9
    assert get_req_header(conn, "http-referer") == ["https://www.komiuta.com"]
    assert get_req_header(conn, "x-title") == ["Chyllz AI by KOMIUTA"]
  end

  test "retries transient provider failures when max_attempts allows it" do
    configure(api_key: "test-key", req_options: [plug: {Req.Test, __MODULE__}])
    calls = :counters.new(1, [:atomics])

    Req.Test.stub(__MODULE__, fn conn ->
      :counters.add(calls, 1, 1)

      if :counters.get(calls, 1) == 1 do
        conn
        |> put_status(503)
        |> Req.Test.json(%{"error" => "temporarily unavailable"})
      else
        Req.Test.json(conn, %{"choices" => [%{"message" => %{"content" => "recovered"}}]})
      end
    end)

    assert {:ok, "recovered"} =
             AI.chat([%{"role" => "user", "content" => "hi"}], max_attempts: 2)

    assert :counters.get(calls, 1) == 2
  end

  test "chat_json parses fenced JSON" do
    configure(api_key: "test-key", req_options: [plug: {Req.Test, __MODULE__}])

    Req.Test.stub(__MODULE__, fn conn ->
      Req.Test.json(conn, %{
        "choices" => [
          %{
            "message" => %{
              "content" => "```json\n{\"answer\":\"hello\",\"confidence\":0.9}\n```"
            }
          }
        ]
      })
    end)

    assert {:ok, %{"answer" => "hello"}} =
             AI.chat_json([%{"role" => "user", "content" => "hi"}])
  end

  defp configure(overrides) do
    config =
      Application.get_env(:xpressbus, :ai, %{})
      |> Map.merge(%{enabled: true, base_url: "https://api.test/v1"})
      |> Map.merge(Map.new(overrides))

    Application.put_env(:xpressbus, :ai, config)
  end
end
