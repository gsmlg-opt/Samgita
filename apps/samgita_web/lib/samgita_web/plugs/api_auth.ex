defmodule SamgitaWeb.Plugs.ApiAuth do
  @moduledoc """
  API authentication plug that verifies API keys from the x-api-key header.
  API keys are configured through SecretHub references or SAMGITA_API_KEYS.
  """

  import Plug.Conn

  def init(opts), do: opts

  def call(conn, _opts) do
    case Samgita.Credentials.api_keys() do
      {:ok, []} ->
        conn

      {:ok, keys} ->
        check_api_key(conn, keys)

      :unavailable ->
        conn
        |> put_status(:service_unavailable)
        |> Phoenix.Controller.json(%{error: "Authentication unavailable"})
        |> halt()
    end
  end

  defp check_api_key(conn, valid_keys) do
    case get_req_header(conn, "x-api-key") do
      [key] ->
        valid? =
          Enum.reduce(valid_keys, false, fn valid_key, matched? ->
            Plug.Crypto.secure_compare(key, valid_key) or matched?
          end)

        if valid?, do: conn, else: unauthorized(conn)

      _ ->
        unauthorized(conn)
    end
  end

  defp unauthorized(conn) do
    conn
    |> put_status(:unauthorized)
    |> Phoenix.Controller.json(%{error: "Unauthorized", message: "Invalid or missing API key"})
    |> halt()
  end
end
