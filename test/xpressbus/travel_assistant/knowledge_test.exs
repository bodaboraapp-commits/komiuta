defmodule Xpressbus.TravelAssistant.KnowledgeTest do
  use Xpressbus.DataCase, async: false

  import Xpressbus.CatalogueFixtures

  alias Xpressbus.{Insurance, Routes}
  alias Xpressbus.TravelAssistant
  alias Xpressbus.TravelAssistant.{ExternalSources, Knowledge}

  setup do
    hotel =
      hotel_fixture(%{
        name: "Knowledge Test Lodge",
        location: "Diani",
        price_per_night: "12500",
        rating: "4.8"
      })

    previous_weather = Application.get_env(:xpressbus, :weather_forecast_override)

    on_exit(fn ->
      if previous_weather == nil do
        Application.delete_env(:xpressbus, :weather_forecast_override)
      else
        Application.put_env(:xpressbus, :weather_forecast_override, previous_weather)
      end
    end)

    %{hotel: hotel, catalogue: TravelAssistant.context()}
  end

  test "always grounds answers in the live catalogue, booking rules and support", %{
    hotel: hotel,
    catalogue: catalogue
  } do
    site = Knowledge.site_context("Tell me about stays and booking", catalogue)

    assert [%{id: "S1"}, %{id: "S2"}, %{id: "S3"} | _] = site.sources
    assert site.text =~ hotel.name
    assert site.text =~ "KES 12,500"
    assert site.text =~ "hello@komiuta.com"
    assert site.text =~ "payment provider confirms payment"
  end

  test "adds live route coverage for bus questions", %{catalogue: catalogue} do
    {:ok, _route} = Routes.ensure_route("Knowledge Origin", "Knowledge Destination")

    site =
      Knowledge.site_context(
        "I need a bus from Knowledge Origin to Knowledge Destination",
        catalogue
      )

    assert source = Knowledge.source(site.sources, "S4")
    assert source.text =~ "Knowledge Origin"
    assert source.text =~ "Knowledge Destination"
  end

  test "adds current insurance plans and FAQs for cover questions", %{catalogue: catalogue} do
    Insurance.ensure_defaults()

    site = Knowledge.site_context("Do you offer travel insurance and medical cover?", catalogue)

    assert source = Knowledge.source(site.sources, "S5")
    assert source.text =~ "InSURE"
    assert source.text =~ "KES"
  end

  test "uses live weather for a weather question", %{catalogue: catalogue} do
    Application.put_env(
      :xpressbus,
      :weather_forecast_override,
      fn query ->
        assert query == "Diani"

        {:ok,
         %{
           location: %{name: "Diani", country: "Kenya"},
           temperature: 28,
           feels_like: 29,
           condition: "Sunny",
           icon: :clear,
           is_day: true,
           high: 31,
           low: 24,
           humidity: 60,
           wind: 12,
           hourly: [],
           daily: [],
           timezone: "Africa/Nairobi",
           fetched_at: DateTime.utc_now()
         }}
      end
    )

    external = ExternalSources.load("What is the weather in Diani?", catalogue)

    assert source = Enum.find(external.sources, &(&1.id == "E1"))
    assert source.text =~ "28°C"
    assert source.text =~ "Sunny"
    assert external.unavailable == []
  end

  test "records unavailable external sources instead of inventing them", %{catalogue: catalogue} do
    Application.put_env(:xpressbus, :weather, enabled: false)
    on_exit(fn -> Application.put_env(:xpressbus, :weather, enabled: true) end)

    external = ExternalSources.load("What is the forecast in Diani?", catalogue)

    assert Enum.any?(external.unavailable, &(&1.kind == :weather))
  end

  test "external loading can be disabled entirely", %{catalogue: catalogue} do
    external = ExternalSources.load("weather and hotels in Diani", catalogue, enabled: false)

    assert external.sources == []
    assert external.unavailable == []
  end
end
