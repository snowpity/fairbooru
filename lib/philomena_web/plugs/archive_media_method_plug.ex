defmodule PhilomenaWeb.ArchiveMediaMethodPlug do
  @moduledoc """
  Preserve the wire method before Plug.MethodOverride and Plug.Head. Apply the
  cache policy even if a later authentication plug halts before the controller.
  """
  import Plug.Conn

  def init(opts), do: opts

  def call(%{path_info: ["img" | _]} = conn, _opts), do: protect(conn)
  def call(%{path_info: ["api", "developer" | _]} = conn, _opts), do: protect(conn)
  def call(%{path_info: ["api", "v1", "assets" | _]} = conn, _opts), do: protect(conn)
  def call(conn, _opts), do: conn

  defp protect(conn) do
    conn
    |> put_private(:archive_media_method, conn.method)
    |> register_before_send(&put_resp_header(&1, "cache-control", "private, no-store"))
  end
end
