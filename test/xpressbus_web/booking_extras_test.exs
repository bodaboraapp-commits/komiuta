defmodule XpressbusWeb.BookingExtrasTest do
  use Xpressbus.DataCase, async: false

  alias Xpressbus.Tickets

  test "booking flow exposes optional extras and a separate extras total" do
    template = File.read!("lib/xpressbus_web/live/booking_live.html.heex")

    assert template =~ ~s(id="booking-extras")
    assert template =~ ~s(phx-click="toggle_extra")
    assert template =~ "KES {@extras_total}"
    assert template =~ "PAY KES {@final_price}"
  end

  test "ticket persistence keeps the selected extras" do
    attrs = %{
      ticket_id: "TKT-EXTRA-#{System.unique_integer([:positive])}",
      from: "Nairobi",
      to: "Mombasa",
      travel_date: Date.add(Date.utc_today(), 2),
      departure: "08:00 AM",
      arrival: "02:00 PM",
      company: "Extras Coach",
      price: "KES 2,300",
      seats: ["1"],
      passenger_name: "Extras Passenger",
      passenger_phone: "0712345678",
      status: "pending",
      extras: %{"travel_insurance" => 200, "extra_luggage" => 300}
    }

    assert {:ok, ticket} = Tickets.create_ticket(attrs)
    assert ticket.extras == %{"travel_insurance" => 200, "extra_luggage" => 300}
  end
end
