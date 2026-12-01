defmodule Xpressbus.AgentWalkIn.Token do
  @moduledoc """
  Compact signed tokens for agent walk-in booking links.

  A full `Phoenix.Token` is about 170 characters, which pushes the customer URL
  into a dense version-10 QR code. That is hard to scan from a bright phone
  screen in a busy terminal. This token packs the same data into 29 bytes plus
  a 16-byte HMAC, producing a much lower-density QR while keeping the link
  tamper-proof and short-lived.
  """

  @salt "komiuta-agent-walk-in-v1"
  @max_age 48 * 60 * 60
  @version 1
  @payload_bytes 29
  @signature_bytes 16

  def sign(agent_id, bus_id) do
    payload =
      <<@version, uuid_bytes!(agent_id)::binary-16, to_integer(bus_id)::unsigned-big-64,
        System.system_time(:second)::unsigned-big-32>>

    signature =
      :crypto.mac(:hmac, :sha256, secret(), payload)
      |> binary_part(0, @signature_bytes)

    Base.url_encode64(payload <> signature, padding: false)
  end

  def verify(token) when is_binary(token) do
    case verify_compact(token) do
      {:ok, _payload} = ok -> ok
      _error -> verify_legacy(token)
    end
  end

  def verify(_token), do: {:error, :invalid}

  def path(token), do: "/walk-in/#{token}"

  defp verify_compact(token) do
    with {:ok, decoded} <- Base.url_decode64(token, padding: false),
         <<@version, agent_uuid::binary-16, bus_id::unsigned-big-64, issued_at::unsigned-big-32,
           signature::binary-16>> <- decoded,
         true <- byte_size(decoded) == @payload_bytes + @signature_bytes,
         true <- secure_compare(signature, signature(decoded)),
         :ok <- fresh?(issued_at),
         {:ok, agent_id} <- Ecto.UUID.load(agent_uuid) do
      {:ok, %{"agent_id" => agent_id, "bus_id" => bus_id}}
    else
      _ -> {:error, :invalid}
    end
  end

  defp verify_legacy(token) do
    Phoenix.Token.verify(XpressbusWeb.Endpoint, @salt, token, max_age: @max_age)
  end

  defp signature(decoded) do
    payload = binary_part(decoded, 0, @payload_bytes)
    :crypto.mac(:hmac, :sha256, secret(), payload) |> binary_part(0, @signature_bytes)
  end

  defp fresh?(issued_at) do
    age = System.system_time(:second) - issued_at

    if age >= 0 and age <= @max_age, do: :ok, else: {:error, :expired}
  end

  defp secure_compare(a, b) when byte_size(a) == byte_size(b),
    do: Plug.Crypto.secure_compare(a, b)

  defp secure_compare(_a, _b), do: false

  defp secret do
    XpressbusWeb.Endpoint.config(:secret_key_base) ||
      Application.get_env(:xpressbus, :secret_key_base) ||
      raise "secret_key_base is required for walk-in tokens"
  end

  defp uuid_bytes!(uuid) when is_binary(uuid) do
    case Ecto.UUID.dump(uuid) do
      {:ok, bytes} -> bytes
      :error -> raise ArgumentError, "invalid agent UUID"
    end
  end

  defp uuid_bytes!(_uuid), do: raise(ArgumentError, "invalid agent UUID")

  defp to_integer(value) when is_integer(value), do: value

  defp to_integer(value) when is_binary(value) do
    case Integer.parse(value) do
      {integer, _rest} -> integer
      :error -> 0
    end
  end

  defp to_integer(_value), do: 0
end
