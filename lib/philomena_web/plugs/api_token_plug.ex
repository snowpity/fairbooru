defmodule PhilomenaWeb.ApiTokenPlug do
  alias Philomena.Users
  alias Plug.Conn

  def init([]), do: []

  def call(conn, _opts) do
    # Never fall back to a different identity when an Authorization header is
    # present. Existing feed readers may send a single legacy query key.
    case {Conn.get_req_header(conn, "authorization"), Map.fetch(conn.params, "key")} do
      {[], :error} ->
        Conn.assign(conn, :current_user, nil)

      {[], {:ok, key}} when is_binary(key) ->
        if duplicate_key?(conn.query_string), do: deny(conn), else: authenticate(conn, key)

      {[<<scheme::binary-size(6), " ", key::binary>>], :error} ->
        if String.downcase(scheme, :ascii) == "bearer",
          do: authenticate(conn, key),
          else: deny(conn)

      _ ->
        deny(conn)
    end
  end

  defp duplicate_key?(query) do
    Enum.count(URI.query_decoder(query), fn {name, _} ->
      name == "key" or String.starts_with?(name, "key[")
    end) > 1
  end

  # Do not send a developer secret to the legacy plaintext token query.
  defp authenticate(conn, <<"fbdev_", _::binary-size(43)>>), do: deny(conn)

  defp authenticate(conn, key) when byte_size(key) in 1..255 do
    with true <- Regex.match?(~r/\A[A-Za-z0-9._~+\/-]+=*\z/, key),
         %{} = user <- Users.get_user_by_authentication_token(key) do
      Conn.assign(conn, :current_user, user)
    else
      _ -> deny(conn)
    end
  end

  defp authenticate(conn, _key), do: deny(conn)

  defp deny(conn) do
    conn
    |> Conn.send_resp(403, "")
    |> Conn.halt()
  end
end
