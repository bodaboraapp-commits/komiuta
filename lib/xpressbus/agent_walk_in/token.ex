defmodule Xpressbus.AgentWalkIn.Token do
  @moduledoc """
  Short-lived signed tokens for agent walk-in booking links.

  A token carries only the bus and agent IDs. It does not expose passenger or
  payment data, and expires after 48 hours so an old counter QR cannot be
  reused indefinitely.
  """

  @salt "komiuta-agent-walk-in-v1"
  @max_age 48 * 60 * 60

  def sign(agent_id, bus_id) do
    Phoenix.Token.sign(
      XpressbusWeb.Endpoint,
      @salt,
      %{"agent_id" => to_string(agent_id), "bus_id" => bus_id}
    )
  end

  def verify(token) when is_binary(token) do
    Phoenix.Token.verify(XpressbusWeb.Endpoint, @salt, token, max_age: @max_age)
  end

  def verify(_token), do: {:error, :invalid}

  def path(token), do: "/walk-in/#{token}"
end
