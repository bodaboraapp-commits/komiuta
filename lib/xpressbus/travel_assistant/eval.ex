defmodule Xpressbus.TravelAssistant.Eval do
  @moduledoc """
  A deterministic accuracy suite for the Chyllz assistant's grounding and
  retrieval layer.

  This suite deliberately uses a canned catalogue and the local engine so it can
  run without an API key or network. It measures whether the assistant selects
  the right destinations, catalogue rows, food guidance, booking/receipt routing
  and fallback behaviour. The live LLM adds wording on top; its factual claims
  are separately constrained by `Xpressbus.TravelAssistant.Verifier`.

  Run it with:

      mix komiuta.assistant_eval
  """

  alias Xpressbus.TravelAssistant

  @target 0.98

  def target, do: @target

  def context do
    today = Date.utc_today()

    %{
      hotels: [
        %{
          name: "Budget Diani Stay",
          location: "Diani",
          price_per_night: Decimal.new(6500),
          rating: Decimal.new("4.5")
        },
        %{
          name: "Luxury Diani Resort",
          location: "Diani",
          price_per_night: Decimal.new(25000),
          rating: Decimal.new("4.9")
        },
        %{
          name: "Mombasa Seafront Hotel",
          location: "Mombasa",
          price_per_night: Decimal.new(9000),
          rating: Decimal.new("4.3")
        }
      ],
      hidden_gems: [
        %{
          title: "Kisite Marine Park",
          location: "Diani",
          description: "Coral gardens, dolphins and snorkelling"
        },
        %{
          title: "Marafa Hell's Kitchen",
          location: "Malindi",
          description: "Sandstone canyon best at sunset"
        }
      ],
      car_hires: [
        %{
          car_name: "Toyota Prado",
          type: "SUV",
          location: "Nairobi",
          price_per_day: Decimal.new(8000)
        }
      ],
      events: [
        %{
          title: "Lamu Cultural Festival",
          location: "Lamu",
          date: Date.add(today, 20)
        }
      ],
      counts: %{hotels: 3, hidden_gems: 2, car_hires: 1, events: 1}
    }
  end

  @doc "Returns `%{total, passed, failed, accuracy, failures}`."
  def run do
    results =
      cases()
      |> Enum.map(fn test_case ->
        reply =
          TravelAssistant.respond(
            test_case.tab,
            test_case.prompt,
            [],
            context(),
            use_ai: false
          )

        text = reply.text |> to_string() |> String.downcase()

        passed =
          Enum.all?(test_case.expect, &String.contains?(text, String.downcase(&1))) and
            Enum.all?(test_case.forbid, &(not String.contains?(text, String.downcase(&1)))) and
            case test_case[:action] do
              nil -> true
              tab -> match?(%{tab: ^tab}, reply.action)
            end

        {test_case, passed, reply}
      end)

    failed = Enum.reject(results, fn {_case, passed, _reply} -> passed end)

    %{
      total: length(results),
      passed: length(results) - length(failed),
      failed: length(failed),
      accuracy: (length(results) - length(failed)) / max(length(results), 1),
      failures:
        Enum.map(failed, fn {test_case, _passed, reply} -> {test_case.name, reply.text} end)
    }
  end

  def cases do
    [
      %{
        name: "greeting",
        tab: "chat",
        prompt: "hello",
        expect: ["Chyllz"],
        forbid: []
      },
      %{
        name: "budget stay in Diani",
        tab: "chat",
        prompt: "Best hotels under KES 8,000 in Diani",
        expect: ["Budget Diani Stay"],
        forbid: ["Luxury Diani Resort"]
      },
      %{
        name: "luxury stay in Diani",
        tab: "chat",
        prompt: "Luxury hotels in Diani",
        expect: ["Luxury Diani Resort"],
        forbid: []
      },
      %{
        name: "hidden gem in Diani",
        tab: "chat",
        prompt: "Hidden gems in Diani",
        expect: ["Kisite Marine Park"],
        forbid: []
      },
      %{
        name: "event in Lamu",
        tab: "chat",
        prompt: "What events are on in Lamu?",
        expect: ["Lamu Cultural Festival", "Lamu"],
        forbid: ["Marafa"]
      },
      %{
        name: "car hire in Nairobi",
        tab: "chat",
        prompt: "I need a car hire in Nairobi",
        expect: ["Toyota Prado", "Nairobi"],
        forbid: []
      },
      %{
        name: "food in Mombasa",
        tab: "food",
        prompt: "Vegetarian food in Mombasa",
        expect: ["Mombasa"],
        forbid: []
      },
      %{
        name: "trip plan",
        tab: "chat",
        prompt: "Plan a 3-day trip to Diani",
        expect: ["Diani"],
        forbid: []
      },
      %{
        name: "receipt routing",
        tab: "chat",
        prompt: "How do I track a receipt?",
        expect: ["Receipt"],
        forbid: [],
        action: "receipt"
      },
      %{
        name: "unknown category stays grounded",
        tab: "chat",
        prompt: "Do you know any good bookshops?",
        expect: ["Stays"],
        forbid: []
      },
      %{
        name: "mid-budget Diani stay",
        tab: "chat",
        prompt: "Diani hotels under KES 10,000",
        expect: ["Budget Diani Stay"],
        forbid: ["Luxury Diani Resort"]
      },
      %{
        name: "snorkelling hidden gem in Diani",
        tab: "chat",
        prompt: "Where can I go snorkelling in Diani?",
        expect: ["Kisite Marine Park"],
        forbid: []
      },
      %{
        name: "Malindi sunset hidden gem",
        tab: "chat",
        prompt: "A sunset spot near Malindi",
        expect: ["Marafa"],
        forbid: []
      },
      %{
        name: "car hire price in Nairobi",
        tab: "chat",
        prompt: "How much is car hire in Nairobi?",
        expect: ["Toyota Prado"],
        forbid: []
      },
      %{
        name: "seafood in Diani",
        tab: "food",
        prompt: "Seafood in Diani",
        expect: ["Diani"],
        forbid: []
      },
      %{
        name: "family trip to Diani",
        tab: "chat",
        prompt: "Family trip to Diani",
        expect: ["Diani"],
        forbid: []
      },
      %{
        name: "Mombasa trip plan",
        tab: "chat",
        prompt: "Plan 2 days in Mombasa",
        expect: ["Mombasa"],
        forbid: []
      },
      %{
        name: "empty prompt greeting fallback",
        tab: "chat",
        prompt: "hi",
        expect: ["Chyllz"],
        forbid: []
      }
    ]
  end
end
