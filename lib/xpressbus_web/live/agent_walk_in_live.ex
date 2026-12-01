defmodule XpressbusWeb.AgentWalkInLive do
  use XpressbusWeb, :live_view

  alias Xpressbus.{AgentDashboard, AgentWalkIn, Agents}
  alias XpressbusWeb.QRCode

  def mount(_params, session, socket) do
    if is_nil(session["agent_id"]) do
      {:ok, redirect(socket, to: "/agent/login")}
    else
      mount_agent(session["agent_id"], socket)
    end
  end

  defp mount_agent(agent_id, socket) do
    case Agents.get_application_with_bus_operator(agent_id) do
      %{status: "approved"} = agent ->
        operator = AgentDashboard.operator_for(agent)
        buses = AgentWalkIn.upcoming_buses(agent)

        {:ok,
         socket
         |> assign(:page_title, "KOMIUTA Agent — Walk-in booking QR")
         |> assign(:page_robots, "noindex,nofollow")
         |> assign(:agent, agent)
         |> assign(:operator, operator)
         |> assign(:buses, buses)
         |> assign(:selected_bus, nil)
         |> assign(:qr_fullscreen, false)
         |> assign(:walkin_url, nil)
         |> assign(:walkin_qr, nil)
         |> assign(:qr_error, false)
         |> assign(:qr_error, false)
         |> assign(:expires_at, nil)}

      _ ->
        {:ok, redirect(socket, to: "/agent/login")}
    end
  end

  def handle_event("select_trip", %{"id" => bus_id}, socket) do
    case AgentWalkIn.find_bus(socket.assigns.agent, bus_id) do
      nil ->
        {:noreply, put_flash(socket, :error, "That trip is no longer available.")}

      bus ->
        token = AgentWalkIn.sign(socket.assigns.agent, bus)
        url = AgentWalkIn.public_url(token)

        {:noreply,
         socket
         |> assign(:selected_bus, bus)
         |> assign(:qr_fullscreen, false)
         |> assign(:walkin_url, url)
         |> assign(
           :walkin_qr,
           QRCode.svg(url, aria_label: "Walk-in booking QR", size: nil, quiet_zone: 6)
         )
         |> assign(:expires_at, DateTime.add(DateTime.utc_now(), 48, :hour))}
    end
  end

  def handle_event("toggle_qr_fullscreen", _params, socket) do
    {:noreply, assign(socket, :qr_fullscreen, !socket.assigns.qr_fullscreen)}
  end

  def handle_event("close_qr", _params, socket) do
    {:noreply,
     socket
     |> assign(:selected_bus, nil)
     |> assign(:qr_fullscreen, false)
     |> assign(:walkin_url, nil)
     |> assign(:walkin_qr, nil)
     |> assign(:qr_error, false)
     |> assign(:expires_at, nil)}
  end

  defp share_message(bus, url) do
    "Book a seat on #{bus.from} to #{bus.to} (#{format_date(bus.travel_date)}, #{bus.departure}) with KOMIUTA: #{url}"
  end

  defp whatsapp_url(bus, url) do
    "https://wa.me/?text=" <> URI.encode_www_form(share_message(bus, url))
  end

  defp email_url(bus, url) do
    subject = URI.encode_www_form("KOMIUTA booking — #{bus.from} to #{bus.to}")
    body = URI.encode_www_form(share_message(bus, url))
    "mailto:?subject=#{subject}&body=#{body}"
  end

  defp money(nil), do: "—"
  defp money(value), do: to_string(value)

  defp seats_left(%{seats: nil}), do: "Available"
  defp seats_left(%{seats: seats}), do: to_string(seats)

  defp format_date(%Date{} = date), do: Calendar.strftime(date, "%a, %d %b")
  defp format_date(value), do: to_string(value)
end
