defmodule Xpressbus.TravelAssistant.VerifierTest do
  use ExUnit.Case, async: true

  alias Xpressbus.TravelAssistant.Verifier

  defp grounding do
    %{
      site: %{
        sources: [
          %{
            id: "S1",
            kind: :site,
            title: "Catalogue",
            url: "/tour-packages",
            text: "Deluxe Suite — Nairobi — KES 12,500/night. Budget Room — KES 4,000/night."
          },
          %{
            id: "S3",
            kind: :site,
            title: "Support",
            url: "/contact",
            text: "Support: hello@komiuta.com · 0800 211 211 · daily 8:00 AM to 10:00 PM."
          }
        ]
      },
      external: %{
        sources: [
          %{
            id: "E1",
            kind: :weather,
            title: "Live weather",
            url: "https://open-meteo.com/",
            text: "Live weather for Diani: Now 28°C, sunny; humidity 60%."
          }
        ]
      }
    }
  end

  test "accepts a grounded structured answer" do
    raw =
      ~s({"answer":"The Deluxe Suite is KES 12,500 per night [S1].","confidence":0.94,"sources":["S1"]})

    assert {:ok, verified} = Verifier.verify(raw, grounding())
    assert verified.text =~ "Deluxe Suite"
    assert verified.confidence == 0.94
    assert verified.sources == ["S1"]
    refute verified.external?
  end

  test "accepts a cited external weather answer" do
    raw =
      ~s({"answer":"Diani is currently 28°C and sunny [E1].","confidence":0.9,"sources":["E1"]})

    assert {:ok, verified} = Verifier.verify(raw, grounding())
    assert verified.external?
  end

  test "rejects an invented price even when the model is confident" do
    raw =
      ~s({"answer":"The suite is KES 99,000 per night [S1].","confidence":0.99,"sources":["S1"]})

    assert {:error, {:ungrounded_price, "99,000"}} = Verifier.verify(raw, grounding())
  end

  test "rejects low-confidence answers" do
    raw = ~s({"answer":"Maybe somewhere in Nairobi.","confidence":0.4,"sources":[]})

    assert {:error, :low_confidence} = Verifier.verify(raw, grounding())
  end

  test "rejects citations to sources that do not exist" do
    raw =
      ~s({"answer":"The suite is KES 12,500 per night [S9].","confidence":0.9,"sources":["S9"]})

    assert {:error, :unknown_citation} = Verifier.verify(raw, grounding())
  end

  test "requires an external citation for a live claim when external sources exist" do
    raw =
      ~s({"answer":"Diani is currently 28°C and sunny [S1].","confidence":0.9,"sources":["S1"]})

    assert {:error, :missing_external_citation} = Verifier.verify(raw, grounding())

    cited =
      ~s({"answer":"Diani is currently 28°C and sunny [E1].","confidence":0.9,"sources":["E1"]})

    assert {:ok, _verified} = Verifier.verify(cited, grounding())
  end

  test "accepts legacy plain text for provider compatibility" do
    assert {:ok, verified} = Verifier.verify("Karibu! Try Diani.", grounding())
    assert verified.text == "Karibu! Try Diani."
    assert verified.confidence == 0.9
  end

  test "parses JSON inside a fenced block" do
    raw = "```json\n{\"answer\":\"Hello\",\"confidence\":0.9,\"sources\":[]}\n```"

    assert %{"answer" => "Hello"} = Verifier.parse_json(raw)
  end
end
