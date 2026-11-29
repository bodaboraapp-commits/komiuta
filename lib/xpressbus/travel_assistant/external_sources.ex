defmodule Xpressbus.TravelAssistant.ExternalSources do
  @moduledoc """
  Loads live external context for the Chyllz AI answer pipeline.

  External sources are deliberately narrow and verifiable:

    * **Weather** — Open-Meteo or the admin-configured WeatherAPI integration.
    * **Google Maps places** — live hotels or restaurants with ratings and
      Google Maps links, through the existing Google Places integration.

  We do not scrape arbitrary news or blog pages. Every external call is
  optional, bounded and failure-tolerant; if a provider is unavailable the
  assistant is told that no live source was available rather than inventing one.
  """

  alias Xpressbus.GooglePlaces
  alias Xpressbus.TravelAssistant.Knowledge
  alias Xpressbus.Weather

  @max_places 6

  @weather_intent ~r/\b(weather|forecast|rain|raining|temperature|hot|cold|climate|conditions?|humidity|wind)\b/i

  @stay_intent ~r/\b(hotel|hotels|stay|stays|accommodation|where to stay|lodge|resort)\b/i
  @food_intent ~r/\b(restaurant|restaurants|eat|eating|food|dining|where to eat|cafe|coffee)\b/i

  @doc """
  Returns `%{sources: [...], unavailable: [...], location: ...}`.

  `catalogue` is the Chyllz catalogue snapshot. Options:

    * `:history` — the current thread, used to recover an earlier destination.
    * `:enabled` — set to `false` to skip all live calls (tests/offline).
  """
  def load(prompt, catalogue, opts \\ []) do
    history = Keyword.get(opts, :history, [])
    location = Knowledge.find_location(prompt, catalogue, history)

    %{
      sources: [],
      unavailable: [],
      location: location
    }
    |> add_weather(prompt, location, opts)
    |> add_places(prompt, location, opts)
  end

  @doc "Formats external sources for the model prompt."
  def format_sources(sources) when is_list(sources) do
    sources
    |> Enum.map(fn source ->
      "[#{source.id}] #{source.title} (#{source.url})\n#{source.text}"
    end)
    |> Enum.join("\n\n")
  end

  def format_sources(_sources), do: ""

  @doc "All external source text, used by the verifier."
  def corpus(sources) when is_list(sources) do
    sources
    |> Enum.map(& &1.text)
    |> Enum.join("\n")
  end

  def corpus(_sources), do: ""

  defp add_weather(context, prompt, location, opts) do
    cond do
      Keyword.get(opts, :enabled, true) == false ->
        context

      not mentions?(prompt, @weather_intent) ->
        context

      true ->
        query =
          if is_binary(location) and location != "",
            do: location,
            else: default_weather_location()

        case Weather.load(query) do
          {:ok, forecast} ->
            source = weather_source(forecast, query)
            %{context | sources: context.sources ++ [source]}

          {:error, reason} ->
            %{
              context
              | unavailable:
                  context.unavailable ++ [%{kind: :weather, reason: reason, location: query}]
            }
        end
    end
  rescue
    exception ->
      %{
        context
        | unavailable: context.unavailable ++ [%{kind: :weather, reason: {:exception, exception}}]
      }
  end

  defp add_places(context, prompt, location, opts) do
    cond do
      Keyword.get(opts, :enabled, true) == false ->
        context

      not is_binary(location) or String.trim(location) == "" ->
        context

      not (mentions?(prompt, @stay_intent) or mentions?(prompt, @food_intent)) ->
        context

      true ->
        categories =
          []
          |> maybe_add(mentions?(prompt, @stay_intent), :hotels)
          |> maybe_add(mentions?(prompt, @food_intent), :restaurants)

        Enum.reduce(categories, context, fn category, acc ->
          case GooglePlaces.recommendations(location, category, @max_places) do
            {:ok, places} when places != [] ->
              source = places_source(category, location, places)
              %{acc | sources: acc.sources ++ [source]}

            {:error, reason} ->
              %{
                acc
                | unavailable:
                    acc.unavailable ++ [%{kind: category, reason: reason, location: location}]
              }

            _other ->
              acc
          end
        end)
    end
  rescue
    exception ->
      %{
        context
        | unavailable: context.unavailable ++ [%{kind: :places, reason: {:exception, exception}}]
      }
  end

  defp weather_source(forecast, query) do
    location = Map.get(forecast, :location) || %{}
    name = Map.get(location, :name) || query
    country = Map.get(location, :country)
    label = if country in [nil, ""], do: name, else: "#{name}, #{country}"

    daily =
      forecast
      |> Map.get(:daily, [])
      |> List.wrap()
      |> Enum.take(2)
      |> Enum.map(fn day ->
        "#{day.label}: #{day.condition}, high #{day.high}°C, low #{day.low}°C"
      end)

    text = """
    Live weather for #{label}:
    Now #{forecast.temperature}°C (feels like #{forecast.feels_like}°C), #{forecast.condition};
    today high #{forecast.high}°C, low #{forecast.low}°C, humidity #{forecast.humidity}%,
    wind #{forecast.wind} km/h.
    #{Enum.join(daily, "\n")}
    Fetched at #{DateTime.to_iso8601(forecast.fetched_at)}.
    """

    %{
      id: "E1",
      kind: :weather,
      title: "Live weather",
      url: weather_url(),
      text: String.trim(text)
    }
  end

  defp places_source(category, location, places) do
    label =
      if category == :hotels, do: "Live Google Maps stays", else: "Live Google Maps restaurants"

    lines =
      Enum.map(places, fn place ->
        rating =
          case place.rating do
            nil -> "rating not shown"
            value -> "rating #{value}/5 from #{place.reviews || 0} reviews"
          end

        "#{place.name} — #{place.address} — #{rating} — #{place.maps_url}"
      end)

    %{
      id: if(category == :hotels, do: "E2", else: "E3"),
      kind: category,
      title: "#{label} in #{location}",
      url: GooglePlaces.search_url(location, category),
      text:
        String.trim("""
        #{label} in #{location}. Ratings and review counts are live from Google Maps.
        #{Enum.map_join(lines, "\n", &"• #{&1}")}
        These are external Google Maps places, not Chyllz catalogue inventory;
        check availability and price on Google Maps before recommending them as booked inventory.
        """)
    }
  end

  defp weather_url do
    case Weather.provider() do
      :weatherapi -> "https://www.weatherapi.com/"
      _other -> "https://open-meteo.com/"
    end
  rescue
    _exception -> "https://open-meteo.com/"
  end

  defp default_weather_location do
    Weather.default_location() |> Map.get(:name, "Nairobi")
  rescue
    _exception -> "Nairobi"
  end

  defp maybe_add(list, true, value), do: list ++ [value]
  defp maybe_add(list, _false, _value), do: list

  defp mentions?(text, regex), do: is_binary(text) and Regex.match?(regex, text)
end
