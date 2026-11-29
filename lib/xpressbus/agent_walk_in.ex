defmodule Xpressbus.AgentWalkIn do
  @moduledoc """
  Upcoming trips an agent can turn into a walk-in booking QR.

  Only buses belonging to the agent's partner operator are eligible. The
  generated link opens the normal KOMIUTA booking flow, so seats, extras,
  passenger details and payments stay in one place.
  """

  import Ecto.Query

  alias Xpressbus.AgentDashboard
  alias Xpressbus.Agents.AgentApplication
  alias Xpressbus.Bookings.Bus
  alias Xpressbus.Repo

  @limit 60

  def upcoming_buses(%AgentApplication{} = agent) do
    case AgentDashboard.operator_for(agent) do
      nil ->
        []

      operator ->
        today = Date.utc_today()

        from(b in Bus,
          where:
            b.bus_operator_id == ^operator.id and
              b.travel_date >= ^today and
              (is_nil(b.seats) or b.seats != "0 seats left"),
          order_by: [asc: b.travel_date, asc: b.departure],
          limit: @limit,
          preload: [:bus_operator]
        )
        |> maybe_scope_route(agent)
        |> Repo.all()
    end
  end

  def find_bus(%AgentApplication{} = agent, bus_id) do
    case AgentDashboard.operator_for(agent) do
      nil ->
        nil

      operator ->
        Repo.one(
          from(b in Bus,
            where:
              b.id == ^to_integer(bus_id) and
                b.bus_operator_id == ^operator.id and
                b.travel_date >= ^Date.utc_today() and
                (is_nil(b.seats) or b.seats != "0 seats left"),
            preload: [:bus_operator]
          )
        )
    end
  end

  def sign(agent, bus) do
    Xpressbus.AgentWalkIn.Token.sign(agent.id, bus.id)
  end

  def public_url(token) do
    XpressbusWeb.Endpoint.url() <> Xpressbus.AgentWalkIn.Token.path(token)
  end

  defp maybe_scope_route(query, %AgentApplication{booking_scope: "route"} = agent) do
    case {agent.booking_from, agent.booking_to} do
      {from, to} when is_binary(from) and is_binary(to) and from != "" and to != "" ->
        where(query, [b], b.from == ^from and b.to == ^to)

      _ ->
        query
    end
  end

  defp maybe_scope_route(query, _agent), do: query

  defp to_integer(value) when is_integer(value), do: value

  defp to_integer(value) when is_binary(value) do
    case Integer.parse(value) do
      {integer, _} -> integer
      :error -> -1
    end
  end

  defp to_integer(_value), do: -1
end
