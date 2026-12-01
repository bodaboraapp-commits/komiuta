defmodule XpressbusWeb.AgentWalkInTest do
  use XpressbusWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Xpressbus.{AgentWalkIn, Repo}
  alias Xpressbus.AgentWalkIn.Token
  alias Xpressbus.Agents.AgentApplication
  alias Xpressbus.Bookings.Bus
  alias Xpressbus.BusOperators.BusOperator

  defp operator_fixture do
    %BusOperator{}
    |> BusOperator.changeset(%{name: "Walk-in Partner #{System.unique_integer([:positive])}"})
    |> Repo.insert!()
  end

  defp agent_fixture(operator) do
    %AgentApplication{}
    |> AgentApplication.changeset(%{
      reference: "AGT-WALKIN-#{System.unique_integer([:positive])}",
      full_name: "Walk In Agent",
      email: "walkin-#{System.unique_integer([:positive])}@example.com",
      phone: "0712345000",
      business_name: "Walk In Travel",
      city: "Nairobi",
      status: "approved",
      booking_scope: "all",
      bus_operator_id: operator.id
    })
    |> Repo.insert!()
  end

  defp bus_fixture(operator) do
    travel_date = Date.add(Date.utc_today(), 2)

    %Bus{}
    |> Bus.changeset(%{
      company: "Walk In Coach",
      departure: "10:00 AM",
      arrival: "2:00 PM",
      seats: "20 seats left",
      price: "KES 1,800",
      registration: "WIC #{System.unique_integer([:positive])}",
      from: "nairobi",
      to: "mombasa",
      travel_date: travel_date,
      duration: "4h 0m",
      occupied_seats: [],
      total_seats: 40,
      seat_types: ["Normal"],
      source: "buupass_api",
      bus_operator_id: operator.id
    })
    |> Repo.insert!()
  end

  test "agent QR token opens the existing booking flow with the trip preselected", %{conn: conn} do
    operator = operator_fixture()
    agent = agent_fixture(operator)
    bus = bus_fixture(operator)

    token = AgentWalkIn.sign(agent, bus)
    assert String.length(token) <= 80
    assert {:ok, %{"bus_id" => bus_id, "agent_id" => agent_id}} = Token.verify(token)
    assert bus_id == bus.id
    assert agent_id == agent.id

    redirected = get(conn, "/walk-in/#{token}")
    assert redirected.status in [302, 303]
    location = redirected |> get_resp_header("location") |> hd()

    assert location =~ "/buses/nairobi-to-mombasa?"
    assert location =~ "bus_id=#{bus.id}"
    assert location =~ "walkin=#{token}"
    assert location =~ "date=#{bus.travel_date}"

    # Keep the QR URL short so it renders as a low-density, phone-scannable QR.
    qr_url = AgentWalkIn.public_url(token)
    assert String.length(qr_url) <= 110
    assert {:ok, %{version: version}} = Xpressbus.QR.encode(qr_url)
    assert version <= 6

    {:ok, view, _html} = live(conn, location)
    assert has_element?(view, "#seat-picker-title")
    assert render(view) =~ "Walk In Coach"
  end

  test "agent can generate and display a walk-in QR", %{conn: conn} do
    operator = operator_fixture()
    agent = agent_fixture(operator)
    bus = bus_fixture(operator)

    conn = init_test_session(conn, %{"agent_id" => agent.id})
    {:ok, view, html} = live(conn, ~p"/agent/walk-in")

    assert html =~ "Show a QR. Sell a seat."
    assert has_element?(view, "#walk-in-trip-#{bus.id}")

    view |> element("#walk-in-show-#{bus.id}") |> render_click()

    assert has_element?(view, "#walk-in-qr")
    assert has_element?(view, "#walk-in-share-whatsapp")
    assert has_element?(view, "#walk-in-share-email")
    assert has_element?(view, "#walk-in-copy-link")
    refute has_element?(view, "#walk-in-url")
  end

  test "an invalid token does not open a booking", %{conn: conn} do
    redirected = get(conn, "/walk-in/not-a-real-token")
    assert redirected.status in [302, 303]
    assert redirected |> get_resp_header("location") |> hd() == "/"
  end

  test "unauthenticated visitors are redirected to agent login", %{conn: conn} do
    conn = get(conn, "/agent/walk-in")
    assert conn.status in [302, 303]
    assert conn |> get_resp_header("location") |> hd() == "/agent/login"
  end
end
