defmodule Xpressbus.TripItineraryTest do
  use ExUnit.Case, async: true

  alias Xpressbus.TripItinerary

  defp trip(overrides \\ %{}) do
    Map.merge(
      %{
        destination: "Moscow",
        country: "Russia",
        latitude: 55.7558,
        longitude: 37.6173,
        start_date: ~D[2026-12-10],
        end_date: ~D[2026-12-14],
        travel_party: "couple",
        budget: "luxury",
        preferences: ["Cultural Exploration"],
        pets: false
      },
      overrides
    )
  end

  test "builds the itinerary title from the traveller's preferences" do
    itinerary = TripItinerary.generate(trip(), live_places: false)

    assert itinerary.title == "Moscow: A Cultural Luxury Escape"
    refute itinerary.title =~ "Grandeur"
    refute itinerary.overview =~ ~r/grandeur/i
  end

  test "changes the title when the brief changes" do
    beach =
      TripItinerary.generate(trip(%{preferences: ["Beach Vacations"], budget: "balanced"}),
        live_places: false
      )

    food =
      TripItinerary.generate(trip(%{preferences: ["Food Tourism"], budget: "cheap"}),
        live_places: false
      )

    assert beach.title == "Moscow: A Beach Balanced Escape"
    assert food.title == "Moscow: A Food & Culture Budget Escape"
    assert beach.title != food.title
  end

  test "uses the travel party when no preferences were selected" do
    family =
      TripItinerary.generate(trip(%{preferences: [], travel_party: "family"}), live_places: false)

    friends =
      TripItinerary.generate(trip(%{preferences: [], travel_party: "friends"}),
        live_places: false
      )

    assert family.title == "Moscow: A Family Luxury Escape"
    assert friends.title == "Moscow: A Group Luxury Escape"
  end

  test "deadline fallback never touches live places and marks recommendations retryable" do
    itinerary = TripItinerary.generate(trip(), live_places: false)

    assert itinerary.hotel_source == :curated
    assert itinerary.restaurant_source == :curated

    assert itinerary.recommendation_errors == %{
             hotels: :generation_deadline,
             restaurants: :generation_deadline,
             attractions: :generation_deadline
           }
  end

  test "refreshing recommendations keeps the generated plan intact" do
    itinerary = TripItinerary.generate(trip(), live_places: false)
    refreshed = TripItinerary.refresh_recommendations(trip(), itinerary)

    assert refreshed.title == itinerary.title
    assert refreshed.days == itinerary.days
    assert refreshed.notes == itinerary.notes
    assert refreshed.map_embed_url == itinerary.map_embed_url
    assert refreshed.hotel_source == :curated
    assert refreshed.restaurant_source == :curated
  end

  test "refreshing recommendations upgrades pre-existing saved itineraries" do
    itinerary =
      trip()
      |> TripItinerary.generate(live_places: false)
      |> Map.drop([:recommendation_errors])

    refreshed = TripItinerary.refresh_recommendations(trip(), itinerary)

    assert refreshed.title == itinerary.title
    assert refreshed.hotel_source == :curated

    assert refreshed.recommendation_errors == %{
             hotels: :not_configured,
             restaurants: :not_configured,
             attractions: :not_configured
           }
  end

  test "localises the write-up and day plan with Google attractions" do
    attractions =
      for {name, rating, reviews} <- [
            {"Watamu Marine National Park", 4.5, 2346},
            {"Mida Creek", 4.5, 99},
            {"Gede Ruins", 4.5, 1358},
            {"Watamu Snake Farm", 4.5, 420},
            {"Blue Bay Beach Watamu", 4.4, 91},
            {"Captain Sammy Dhow Boat", 4.9, 39}
          ] do
        %{
          name: name,
          address: "#{name}, Watamu, Kenya",
          rating: rating,
          reviews: reviews,
          image: nil,
          image_proxy: "/places/photo?ref=#{URI.encode_www_form(name)}",
          maps_url: "https://www.google.com/maps/search/?api=1&query=#{URI.encode_www_form(name)}"
        }
      end

    recommendations = %{
      hotels: [
        %{
          name: "Hemingways Watamu",
          address: "Watamu, Kenya",
          rating: 4.6,
          reviews: 1428,
          image: nil,
          maps_url: "https://www.google.com/maps"
        }
      ],
      hotel_source: :google_maps,
      restaurants: [
        %{
          name: "Nakupenda Italian Restaurant",
          address: "Watamu Beach Road, Watamu",
          rating: 4.8,
          reviews: 201,
          image: nil,
          maps_url: "https://www.google.com/maps"
        }
      ],
      restaurant_source: :google_maps,
      attractions: attractions,
      attraction_source: :google_maps,
      errors: %{}
    }

    trip =
      trip(%{
        destination: "Watamu",
        country: "Kenya",
        latitude: 3.3667,
        longitude: 40.0167,
        start_date: ~D[2026-12-01],
        end_date: ~D[2026-12-03],
        preferences: ["Adventure Travel", "Beach Vacations"],
        budget: "balanced"
      })

    itinerary =
      TripItinerary.generate(trip,
        live_places: false,
        recommendations_override: recommendations
      )

    assert itinerary.attractions == attractions
    assert itinerary.overview =~ "Watamu Marine National Park"
    assert itinerary.hotel =~ "Watamu Marine National Park"
    assert itinerary.food =~ "Nakupenda Italian Restaurant"
    assert itinerary.days != []
    assert Enum.any?(itinerary.days, &(&1.morning =~ "Watamu Marine National Park"))
    assert Enum.any?(itinerary.days, &(&1.lunch =~ "Nakupenda Italian Restaurant"))
    assert Enum.any?(itinerary.days, &(&1.afternoon =~ "Mida Creek"))
  end
end
