defmodule PhilomenaWeb.ForwardedPrefixPlug do
  @moduledoc """
  Restores the trusted external path prefix after the inner Caddy proxy strips it.
  """

  import Plug.Conn

  def init(opts), do: opts

  def call(conn, opts) do
    base_path =
      Keyword.get(opts, :base_path, Application.get_env(:philomena, :fairbooru_base_path, ""))

    trusted_proxy_ip =
      Keyword.get(
        opts,
        :trusted_proxy_ip,
        Application.get_env(:philomena, :fairbooru_trusted_proxy_ip)
      )

    case get_req_header(conn, "x-forwarded-prefix") do
      [^base_path]
      when base_path != "" and conn.remote_ip == trusted_proxy_ip and conn.script_name == [] ->
        if already_prefixed?(conn.request_path, base_path) do
          not_found(conn)
        else
          %{conn | script_name: String.split(base_path, "/", trim: true)}
        end

      [] when base_path == "" ->
        conn

      _ ->
        not_found(conn)
    end
  end

  defp already_prefixed?(path, prefix),
    do: path == prefix or String.starts_with?(path, prefix <> "/")

  defp not_found(conn) do
    conn
    |> put_resp_header("cache-control", "private, no-store")
    |> send_resp(404, "")
    |> halt()
  end
end
