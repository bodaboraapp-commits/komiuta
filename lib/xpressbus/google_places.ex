defmodule Xpressbus.GooglePlaces do
  @moduledoc """
  Fetch top-rated hotels, stays and restaurants from Google Maps Platform.

  The builder asks for real recommendations ranked by Google user ratings rather
  than hard-coded cards. Credentials come from the Google Maps integration saved
  on the admin Integration page, so operators can replace or restrict the key
  without a code change.

  Calls are cached in ETS for a few hours because Places API usage is billed.
  Every public function degrades to `{:error, reason}` instead of raising, so the
  itinerary page can fall back to curated content when the key is missing or a
  specific Google API is not enabled for the project.
  """

  require Logger

  @endpoint "https://places.googleapis.com/v1/places:searchText"
  @cache :xpressbus_google_places_cache
  @cache_ttl :timer.hours(6)
  @field_mask "places.displayName,places.formattedAddress,places.rating,places.userRatingCount,places.googleMapsUri,places.photos,places.location,places.types,places.primaryType"
  @lookup_field_mask "places.id,places.displayName,places.formattedAddress,places.rating,places.userRatingCount,places.googleMapsUri,places.photos,places.websiteUri,places.location"
  @fallback_images [
    "https://images.unsplash.com/photo-1517248135467-4c7edcad34c4?auto=format&fit=crop&w=600&q=80",
    "https://images.unsplash.com/photo-1559339352-11d035aa65de?auto=format&fit=crop&w=600&q=80",
    "https://images.unsplash.com/photo-1565299624946-b28f40a0ae38?auto=format&fit=crop&w=600&q=80",
    "https://images.unsplash.com/photo-1568901346375-23c9450c58cd?auto=format&fit=crop&w=600&q=80",
    "https://images.unsplash.com/photo-1552566626-52f8b828add9?auto=format&fit=crop&w=600&q=80",
    "https://images.unsplash.com/photo-1559314809-0d155014e29e?auto=format&fit=crop&w=600&q=80",
    "https://images.unsplash.com/photo-1579871494447-9811cf80d66c?auto=format&fit=crop&w=600&q=80",
    "https://images.unsplash.com/photo-1414235077428-338989a2e8c0?auto=format&fit=crop&w=600&q=80"
  ]

  @included_types %{
    hotels: "lodging",
    restaurants: "restaurant",
    attractions: "tourist_attraction"
  }

  @hotel_types ~w(lodging hotel resort_hotel guest_house motel bed_and_breakfast inn extended_stay_hotel campground hostel cottage farmstay)

  @restaurant_types ~w(restaurant cafe bar bakery meal_takeaway meal_delivery coffee_shop food_court ice_cream_shop sandwich_shop)

  @attraction_types ~w(
    tourist_attraction museum park beach hiking_area historical_landmark historical_place
    observation_deck zoo aquarium art_gallery amusement_park national_park nature_preserve
    scenic_spot wildlife_park botanical_garden garden monument cultural_center marina
    water_park castle tour_agency adventure_sports_center
  )

  @doc """
  Returns up to `limit` places ranked by Google rating and review volume.

  `category` is `:hotels` or `:restaurants`. Each result is a display-ready map:

      %{name, address, rating, reviews, image, maps_url}
  """
  def recommendations(city, category, limit \\ 8, opts \\ [])

  def recommendations(city, category, limit, opts) when not is_binary(city) or city == "" do
    _ = category
    _ = limit
    _ = opts
    {:error, :missing_destination}
  end

  def recommendations(city, category, limit, opts)
      when category in [:hotels, :restaurants, :attractions] do
    latitude = Keyword.get(opts, :latitude)
    longitude = Keyword.get(opts, :longitude)
    cache_key = {category, String.downcase(city), latitude, longitude}

    cached(cache_key, fn -> fetch_recommendations(city, category, limit, opts) end)
  end

  def recommendations(_city, _category, _limit, _opts), do: {:error, :unsupported_category}

  @doc """
  A Google Static Maps image URL for the destination, or nil when the integration
  is not configured. Static Maps is used instead of the JS SDK so the itinerary
  page stays server-rendered and works without a browser key prompt.
  """
  def static_map(city) do
    with key when is_binary(key) and key != "" <- api_key() do
      query = URI.encode_www_form(city)

      "https://maps.googleapis.com/maps/api/staticmap?center=#{query}&zoom=12" <>
        "&size=640x640&scale=2&maptype=roadmap" <>
        "&markers=color:0xFF4C00%7C#{query}&key=#{key}"
    else
      _ -> nil
    end
  end

  @doc "A Google Maps search URL for hotels or restaurants in the destination."
  def search_url(city, category) do
    query =
      case category do
        :hotels -> "best hotels and accommodation in #{city}"
        :restaurants -> "best restaurants in #{city}"
        :attractions -> "top attractions and things to do in #{city}"
      end

    "https://www.google.com/maps/search/?api=1&query=" <> URI.encode_www_form(query)
  end

  defp fetch_recommendations(city, category, limit, opts) do
    with key when is_binary(key) and key != "" <- api_key(),
         {:ok, body} <- search_text(key, query(city, category), category, opts) do
      places =
        body
        |> Map.get("places", [])
        |> Enum.map(&parse_place(&1, key))
        |> Enum.reject(&is_nil/1)
        |> Enum.filter(&type_matches?(&1, category))
        |> Enum.filter(&within_radius?(&1, opts))
        |> Enum.sort_by(&score/1, :desc)
        |> Enum.take(limit)

      if places == [] do
        {:error, :no_nearby_results}
      else
        {:ok, places}
      end
    else
      {:error, :not_configured} = error -> error
      nil -> {:error, :not_configured}
      {:error, reason} -> {:error, reason}
      _other -> {:error, :unexpected_response}
    end
  end

  defp query(city, :hotels), do: "best hotels and accommodation in #{city}"
  defp query(city, :restaurants), do: "best restaurants in #{city}"

  defp query(city, :attractions),
    do: "top attractions and things to do in #{city} including tours and local experiences"

  defp search_text(key, text_query, category, opts) do
    request_body =
      %{
        textQuery: text_query,
        maxResultCount: 10,
        languageCode: "en"
      }
      |> maybe_put_type_filter(category)
      |> put_location_bias(opts)

    request = [
      json: request_body,
      headers: [{"X-Goog-Api-Key", key}, {"X-Goog-FieldMask", @field_mask}],
      receive_timeout: 3_500,
      retry: false
    ]

    case Req.post(@endpoint, request) do
      {:ok, %Req.Response{status: 200, body: body}} when is_map(body) ->
        {:ok, body}

      {:ok, %Req.Response{status: 200, body: body}} when is_binary(body) ->
        case Jason.decode(body) do
          {:ok, decoded} -> {:ok, decoded}
          {:error, _} -> {:error, :invalid_json}
        end

      {:ok, %Req.Response{status: status, body: body}} ->
        Logger.warning("Google Places request failed with HTTP #{status}: #{inspect(body)}")
        {:error, {:http_status, status}}

      {:error, reason} ->
        Logger.warning("Google Places request failed: #{inspect(reason)}")
        {:error, reason}
    end
  end

  defp maybe_put_type_filter(body, :attractions), do: body

  defp maybe_put_type_filter(body, category) do
    Map.merge(body, %{
      includedType: Map.fetch!(@included_types, category),
      strictTypeFiltering: true
    })
  end

  defp put_location_bias(body, opts) do
    latitude = Keyword.get(opts, :latitude)
    longitude = Keyword.get(opts, :longitude)

    if is_number(latitude) and is_number(longitude) do
      Map.put(body, :locationBias, %{
        circle: %{
          center: %{latitude: latitude, longitude: longitude},
          radius: Keyword.get(opts, :radius, 25_000)
        }
      })
    else
      body
    end
  end

  defp type_matches?(place, category) do
    types = Map.get(place, :types, [])

    allowed =
      case category do
        :hotels -> @hotel_types
        :restaurants -> @restaurant_types
        :attractions -> @attraction_types
      end

    types == [] or Enum.any?(types, &(&1 in allowed))
  end

  defp within_radius?(place, opts) do
    latitude = Keyword.get(opts, :latitude)
    longitude = Keyword.get(opts, :longitude)
    radius = Keyword.get(opts, :radius, 25_000)

    if is_number(latitude) and is_number(longitude) and is_number(place.latitude) and
         is_number(place.longitude) do
      haversine_meters(place.latitude, place.longitude, latitude, longitude) <= radius
    else
      true
    end
  end

  defp haversine_meters(latitude1, longitude1, latitude2, longitude2) do
    earth_radius = 6_371_000
    lat1 = latitude1 * :math.pi() / 180
    lat2 = latitude2 * :math.pi() / 180

    delta_lat = (latitude2 - latitude1) * :math.pi() / 180
    delta_lon = (longitude2 - longitude1) * :math.pi() / 180

    a =
      :math.sin(delta_lat / 2) ** 2 +
        :math.cos(lat1) * :math.cos(lat2) * :math.sin(delta_lon / 2) ** 2

    2 * earth_radius * :math.asin(:math.sqrt(a))
  end

  defp parse_place(place, key) when is_map(place) do
    name = get_in(place, ["displayName", "text"])

    if is_binary(name) and name != "" do
      ref = photo_ref(place)

      %{
        id: place["id"],
        name: name,
        address: place["formattedAddress"] || "",
        rating: normalize_rating(place["rating"]),
        reviews: place["userRatingCount"] || 0,
        types: place["types"] || [],
        primary_type: place["primaryType"],
        latitude: get_in(place, ["location", "latitude"]),
        longitude: get_in(place, ["location", "longitude"]),
        image: photo_url(place, key),
        photo_ref: ref,
        image_proxy: if(is_binary(ref), do: photo_proxy_path(ref), else: nil),
        website: place["websiteUri"],
        maps_url:
          place["googleMapsUri"] ||
            "https://www.google.com/maps/search/?api=1&query=#{URI.encode_www_form(name)}"
      }
    end
  end

  defp parse_place(_place, _key), do: nil

  defp normalize_rating(nil), do: nil
  defp normalize_rating(rating) when is_number(rating), do: Float.round(rating / 1, 1)
  defp normalize_rating(_rating), do: nil

  defp photo_url(%{"photos" => [%{"name" => name} | _]}, key) when is_binary(name) do
    "https://places.googleapis.com/v1/#{name}/media?maxWidthPx=600&key=#{key}"
  end

  defp photo_url(_place, _key), do: nil

  defp score(%{rating: nil, reviews: reviews}), do: reviews

  defp score(%{rating: rating, reviews: reviews}),
    do: rating * 1000 + :math.log10(reviews + 1) * 10

  defp api_key do
    if Application.get_env(:xpressbus, :google_places_enabled, true) do
      # Places, photos and Static Maps run from the application server, so they
      # must use the unrestricted/IP-restricted key, never the browser key.
      Xpressbus.Integrations.google_maps_server_key()
    end
  rescue
    _error -> nil
  end

  defp cached(key, fun) do
    now = System.monotonic_time(:millisecond)
    cache_key = {@cache, key}

    case :persistent_term.get(cache_key, nil) do
      {value, inserted_at} when now - inserted_at < @cache_ttl ->
        value

      _other ->
        value = fun.()
        :persistent_term.put(cache_key, {value, now})
        value
    end
  end

  @doc """
  Looks up a single real hotel on Google Places by name and location.

  Only a confident name match is returned; otherwise `{:error, :no_confident_match}`
  is returned so the caller can keep its curated fallback image and rating.
  """
  def lookup_place(name, location) do
    query =
      [name, location]
      |> Enum.reject(&(is_nil(&1) or to_string(&1) == ""))
      |> Enum.join(" ")

    with true <- query != "",
         key when is_binary(key) and key != "" <- api_key(),
         {:ok, body} <- search_hotel_places(key, query) do
      places =
        body
        |> Map.get("places", [])
        |> Enum.map(&parse_place(&1, key))
        |> Enum.reject(&is_nil/1)

      best_match(name, places)
    else
      _other -> {:error, :not_configured}
    end
  end

  @doc "Backwards-compatible wrapper for hotel lookups."
  def lookup_hotel(name, location), do: lookup_place(name, location)

  defp search_hotel_places(key, query) do
    request = [
      json: %{textQuery: query, maxResultCount: 5, languageCode: "en"},
      headers: [{"X-Goog-Api-Key", key}, {"X-Goog-FieldMask", @lookup_field_mask}],
      receive_timeout: 3_500,
      retry: false
    ]

    case Req.post(@endpoint, request) do
      {:ok, %Req.Response{status: 200, body: body}} when is_map(body) ->
        {:ok, body}

      {:ok, %Req.Response{status: 200, body: body}} when is_binary(body) ->
        Jason.decode(body)

      {:ok, %Req.Response{status: status}} ->
        {:error, {:http_status, status}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp best_match(_name, []), do: {:error, :no_nearby_results}

  defp best_match(name, places) do
    target = normalize_name(name)

    {place, score} =
      places
      |> Enum.map(fn place ->
        {place, String.jaro_distance(target, normalize_name(place.name))}
      end)
      |> Enum.max_by(&elem(&1, 1))

    if score >= 0.7, do: {:ok, place}, else: {:error, :no_confident_match}
  end

  defp normalize_name(value) do
    value
    |> to_string()
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9\s]/, " ")
    |> String.split()
    |> Enum.join(" ")
  end

  @doc "A same-origin path that proxies a Google photo without exposing the key."
  def photo_proxy_path(ref) when is_binary(ref) do
    "/places/photo?ref=" <> URI.encode_www_form(ref)
  end

  @doc """
  Fetches a Google Places photo through the server API key.

  Only the `places/.../photos/...` references Google returns are accepted, so the
  endpoint cannot be used as an open image proxy.
  """
  def fetch_photo(ref) when is_binary(ref) do
    case Application.get_env(:xpressbus, :place_photo_override) do
      fun when is_function(fun, 1) -> fun.(ref)
      _other -> fetch_photo_live(ref)
    end
  end

  def fetch_photo(_ref), do: {:error, :invalid_ref}

  defp fetch_photo_live(ref) do
    with true <- valid_photo_ref?(ref),
         key when is_binary(key) and key != "" <- api_key(),
         url = "https://places.googleapis.com/v1/#{ref}/media?maxWidthPx=1200&key=#{key}",
         {:ok, %Req.Response{status: 200, body: body, headers: headers}} <-
           Req.get(url, decode_body: false, retry: false, receive_timeout: 6_000) do
      {:ok, body, content_type(headers)}
    else
      {:ok, %Req.Response{status: status}} -> {:error, {:http_status, status}}
      {:error, reason} -> {:error, reason}
      _other -> {:error, :not_configured}
    end
  end

  defp valid_photo_ref?(ref) do
    String.starts_with?(ref, "places/") and String.contains?(ref, "/photos/") and
      not String.contains?(ref, "..")
  end

  defp content_type(headers) do
    headers
    |> Enum.find_value("image/jpeg", fn {key, values} ->
      if String.downcase(key) == "content-type", do: List.first(values)
    end)
  end

  defp photo_ref(%{"photos" => [%{"name" => name} | _]}) when is_binary(name), do: name
  defp photo_ref(_place), do: nil

  @doc false
  def fallback_image(index), do: Enum.at(@fallback_images, rem(index, length(@fallback_images)))
end
