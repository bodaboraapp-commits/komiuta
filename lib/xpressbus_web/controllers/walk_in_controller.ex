defmodule XpressbusWeb.WalkInController do
  use XpressbusWeb, :controller

  alias Xpressbus.Bookings.Bus
  alias Xpressbus.Repo
  alias Xpressbus.AgentWalkIn.Token

  def open(conn, %{"token" => token}) do
    with {:ok, %{"bus_id" => bus_id}} <- Token.verify(token),
         %Bus{} = bus <- Repo.get(Bus, bus_id),
         true <- fresh_trip?(bus) do
      redirect(conn, to: booking_path(bus, token))
    else
      _ ->
        conn
        |> put_flash(:error, "That walk-in booking link has expired.")
        |> redirect(to: "/")
    end
  end

  def open(conn, _params) do
    redirect(conn, to: "/")
  end

  defp fresh_trip?(bus) do
    Date.compare(bus.travel_date, Date.utc_today()) != :lt and
      (is_nil(bus.seats) or bus.seats != "0 seats left")
  end

  defp booking_path(bus, token) do
    slug = URI.encode(to_string(bus.from)) <> "-to-" <> URI.encode(to_string(bus.to))

    query =
      URI.encode_query(%{
        "from" => bus.from,
        "to" => bus.to,
        "date" => Date.to_string(bus.travel_date),
        "bus_id" => bus.id,
        "walkin" => token
      })

    "/buses/#{slug}?#{query}"
  end
end
