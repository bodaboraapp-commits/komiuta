defmodule XpressbusWeb.TravelAssistantGroundedTest do
  use Xpressbus.DataCase, async: false

  alias Xpressbus.TravelAssistant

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

  test "returns a verified structured reply with citations" do
    configure_ai()

    Req.Test.stub(__MODULE__, fn conn ->
      Req.Test.json(conn, %{
        "choices" => [
          %{
            "message" => %{
              "content" =>
                ~s({"answer":"Track your ticket at /tickets and pay with M-PESA. Support is hello@komiuta.com [S2][S3].","confidence":0.94,"sources":["S2","S3"]})
            }
          }
        ]
      })
    end)

    reply =
      TravelAssistant.respond(
        "chat",
        "How do I book and track a ticket?",
        [],
        TravelAssistant.context()
      )

    assert reply.source == :ai
    assert reply.text =~ "/tickets"
    assert reply.confidence == 0.94
    assert reply.citations == ["S2", "S3"]
  end

  test "rejects an invented price and falls back to the local guide" do
    configure_ai()

    Req.Test.stub(__MODULE__, fn conn ->
      Req.Test.json(conn, %{
        "choices" => [
          %{
            "message" => %{
              "content" =>
                ~s({"answer":"A suite costs KES 99,999 per night [S1].","confidence":0.99,"sources":["S1"]})
            }
          }
        ]
      })
    end)

    reply =
      TravelAssistant.respond(
        "chat",
        "How much is a stay?",
        [],
        TravelAssistant.context()
      )

    assert reply.source == :local
    refute reply.text =~ "99,999"
  end

  test "repairs one rejected answer instead of showing an ungrounded one" do
    configure_ai()
    calls = :counters.new(1, [:atomics])

    Req.Test.stub(__MODULE__, fn conn ->
      :counters.add(calls, 1, 1)

      content =
        if :counters.get(calls, 1) == 1 do
          ~s({"answer":"A suite costs KES 99,999 per night [S1].","confidence":0.99,"sources":["S1"]})
        else
          ~s({"answer":"Track your ticket at /tickets and support is hello@komiuta.com [S3].","confidence":0.9,"sources":["S3"]})
        end

      Req.Test.json(conn, %{"choices" => [%{"message" => %{"content" => content}}]})
    end)

    reply =
      TravelAssistant.respond(
        "chat",
        "How do I track my ticket?",
        [],
        TravelAssistant.context()
      )

    assert reply.source == :ai
    assert reply.text =~ "/tickets"
    assert :counters.get(calls, 1) == 2
  end

  defp configure_ai do
    Application.put_env(
      :xpressbus,
      :ai,
      Application.get_env(:xpressbus, :ai, %{})
      |> Map.merge(%{
        enabled: true,
        api_key: "test-key",
        base_url: "https://api.test/v1",
        model: "test-model",
        req_options: [plug: {Req.Test, __MODULE__}]
      })
    )
  end
end
