defmodule PhilomenaWeb.WorkspaceSessionPlug do
  @moduledoc false

  def init(opts), do: opts

  def call(conn, opts) do
    opts = Keyword.put(opts, :path, PhilomenaWeb.ArchivePaths.cookie_path(conn))
    Plug.Session.call(conn, Plug.Session.init(opts))
  end
end
