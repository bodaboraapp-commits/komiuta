defmodule Xpressbus.TravelAssistant.Knowledge do
  @moduledoc """
  Builds the site-grounded knowledge used by the Chyllz AI answer pipeline.

  The assistant previously sent only a compact catalogue digest to the model.
  That made it good at Chyllz venues but weak on booking rules, support,
  insurance, routes and other facts already on the website. This module turns
  the live database and the public site's facts into numbered, bounded sources
  (`S1`, `S2`, ...) that the model must cite.

  Site sources are always authoritative for prices, availability, policies and
  booking instructions. They are never merged with guesses from the model.
  """

  alias Xpressbus.{Brand, Insurance, Routes}
  alias Xpressbus.TravelAssistant.{Local, Money}

  @max_locations 24
  @max_plans 6
  @max_faqs 6

  @doc """
  Returns `%{sources: [...], text: "...", location: ..., generated_at: DateTime}`.

  `catalogue` is the map returned by `Xpressbus.TravelAssistant.context/0`.
  """
  def site_context(prompt, catalogue, opts \\ []) do
    history = Keyword.get(opts, :history, [])
    location = find_location(prompt, catalogue, history)

    sources =
      [
        catalogue_source(catalogue),
        booking_source(),
        support_source()
      ] ++
        route_sources(prompt) ++
        insurance_sources(prompt)

    %{
      sources: sources,
      text: format_sources(sources),
      location: location,
      generated_at: DateTime.utc_now()
    }
  rescue
    # A database or template issue must never take the assistant down; the
    # catalogue-only prompt and the local guide still work.
    _exception ->
      sources = [catalogue_source(catalogue), booking_source(), support_source()]

      %{
        sources: sources,
        text: format_sources(sources),
        location: nil,
        generated_at: DateTime.utc_now()
      }
  end

  @doc "The traveller's destination if one can be extracted from the prompt or history."
  def find_location(prompt, catalogue, history \\ []) do
    Local.find_location(prompt, catalogue, history)
  rescue
    _exception -> nil
  end

  @doc "Maps a source id such as `\"S1\"` back to its metadata."
  def source(sources, id) when is_list(sources) do
    Enum.find(sources, &(&1.id == id))
  end

  def source(_sources, _id), do: nil

  @doc "All source text, used by the verifier to check prices and citations."
  def corpus(sources) when is_list(sources) do
    sources
    |> Enum.map(& &1.text)
    |> Enum.join("\n")
  end

  def corpus(_sources), do: ""

  defp catalogue_source(catalogue) do
    hotels =
      Enum.map(take(catalogue[:hotels], 8), fn hotel ->
        rating = if hotel.rating, do: " rating #{rating(hotel.rating)}/5", else: ""

        "#{hotel.name} — #{hotel.location || "East Africa"} — KES " <>
          "#{Money.format(hotel.price_per_night)}/night#{rating}"
      end)

    gems =
      Enum.map(take(catalogue[:hidden_gems], 6), fn gem ->
        "#{gem.title} — #{gem.location}"
      end)

    cars =
      Enum.map(take(catalogue[:car_hires], 6), fn car ->
        "#{car.car_name} (#{car.type}) — #{car.location || "Kenya"} — KES " <>
          "#{Money.format(car.price_per_day)}/day"
      end)

    events =
      Enum.map(take(catalogue[:events], 6), fn event ->
        date = if event.date, do: " on #{event.date}", else: ""
        "#{event.title} — #{event.location}#{date}"
      end)

    counts = catalogue[:counts] || %{}

    text = """
    Live Chyllz catalogue. Prices are quoted in Kenyan shillings (KES) and
    only active listings are shown.
    Hotels and stays:
    #{bullets(hotels)}
    Hidden gems:
    #{bullets(gems)}
    Car hire:
    #{bullets(cars)}
    Upcoming events:
    #{bullets(events)}
    Catalogue size: #{counts[:hotels] || 0} stays, #{counts[:hidden_gems] || 0} gems,
    #{counts[:car_hires] || 0} vehicles, #{counts[:events] || 0} events.
    """

    %{
      id: "S1",
      kind: :site,
      title: "Live Chyllz catalogue",
      url: "/tour-packages",
      text: String.trim(text)
    }
  end

  defp booking_source do
    text = """
    Booking and payment rules:
    - Search buses on the homepage by From city, To city and travel date. Add a
      return date for a round trip when needed.
    - Choose a bus and seat, enter passenger details, then pay. A booking is
      confirmed only after the payment provider confirms payment and a valid
      e-ticket has been issued.
    - Pay with M-PESA, Airtel Money, card or mobile money through regulated
      partners. M-PESA, Flutterwave or Paystack are used depending on
      availability. KOMIUTA never stores your M-PESA PIN or full card details.
    - Tickets are delivered by SMS and email and can be tracked securely at
      /tickets with the ticket number and booking phone number. A PDF boarding
      pass with QR code and barcode can be downloaded.
    - Once seats are paid for they cannot be changed. Tickets are non-refundable
      except when the operating bus company cancels the trip or the law requires
      a refund. Contact support with the ticket number for operator cancellations.
    - Fares, fees and cancellation rules are shown before payment. Coupon
      discounts apply before payment under the coupon's conditions.
    """

    %{
      id: "S2",
      kind: :site,
      title: "Booking, payment and refund rules",
      url: "/terms",
      text: String.trim(text)
    }
  end

  defp support_source do
    text = """
    Support: hello@komiuta.com · #{Brand.phone()} · daily 8:00 AM to 10:00 PM.
    Website: #{Brand.website_label()}. Chyllz pages: stays /tour-packages/hotels,
    hidden gems /our-packages/hidden-gems, car hire /tour-packages/car, events
    /tour-packages/events, travel insurance /tour-packages/insurance.
    KOMIUTA is a bus-booking and travel platform for Kenya, Uganda and Tanzania.
    """

    %{
      id: "S3",
      kind: :site,
      title: "Support and Chyllz links",
      url: "/contact",
      text: String.trim(text)
    }
  end

  defp route_sources(prompt) do
    if mentions?(
         prompt,
         ~r/\b(bus|buses|route|routes|travel|trip|ticket|tickets|from|to|destination|safari)\b/i
       ) do
      locations = Routes.list_active_route_locations() |> Enum.take(@max_locations)
      count = Routes.count_routes()

      text = """
      Live route coverage: #{count} active routes. Cities currently served include
      #{Enum.join(locations, ", ")}.
      For a specific journey, ask the traveller to search From and To on the
      homepage so live fares, departure times and seats can be shown.
      """

      [
        %{
          id: "S4",
          kind: :site,
          title: "Live bus route coverage",
          url: "/",
          text: String.trim(text)
        }
      ]
    else
      []
    end
  rescue
    _exception -> []
  end

  defp insurance_sources(prompt) do
    if mentions?(
         prompt,
         ~r/\b(insurance|insure|cover|coverage|medical|claim|plan|plans|protection)\b/i
       ) do
      plans = Insurance.list_active_plans() |> Enum.take(@max_plans)
      faqs = Insurance.list_active_faqs() |> Enum.take(@max_faqs)

      plan_lines =
        Enum.map(plans, fn plan ->
          features = plan.features |> List.wrap() |> Enum.take(4) |> Enum.join("; ")

          "#{plan.name}: KES #{Money.format(plan.price)} per #{plan.period}. " <>
            "#{plan.tagline || ""}#{if features == "", do: "", else: " Includes: " <> features}."
        end)

      faq_lines =
        Enum.map(faqs, fn faq -> "Q: #{faq.question}\nA: #{faq.answer}" end)

      text = """
      Live InSURE travel-insurance catalogue:
      #{bullets(plan_lines)}
      Frequently asked insurance questions:
      #{bullets(faq_lines)}
      """

      [
        %{
          id: "S5",
          kind: :site,
          title: "Live InSURE plans and FAQs",
          url: "/tour-packages/insurance",
          text: String.trim(text)
        }
      ]
    else
      []
    end
  rescue
    _exception -> []
  end

  defp format_sources(sources) do
    sources
    |> Enum.map(fn source ->
      "[#{source.id}] #{source.title} (#{source.url})\n#{source.text}"
    end)
    |> Enum.join("\n\n")
  end

  defp mentions?(text, regex), do: is_binary(text) and Regex.match?(regex, text)

  defp bullets([]), do: "(none listed)"
  defp bullets(lines), do: Enum.map_join(lines, "\n", &"• #{&1}")

  defp take(list, limit), do: list |> List.wrap() |> Enum.take(limit)

  defp rating(value) do
    value
    |> Money.to_decimal()
    |> Decimal.round(1)
    |> Decimal.to_string(:normal)
  end
end
