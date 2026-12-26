defmodule PhilomenaWeb.DeveloperTokenPlug do
  @moduledoc "Authenticate only a personal developer bearer key. Never use a session or URL key."
  import Plug.Conn
  alias Philomena.Archive.DeveloperKeys

  def init(opts), do: opts

  def call(conn, _opts) do
    with false <- Map.has_key?(conn.params, "key"),
         [<<scheme::binary-size(6), " ", token::binary>>] <- get_req_header(conn, "authorization"),
         "bearer" <- String.downcase(scheme, :ascii),
         {:ok, user, _version} <- DeveloperKeys.authenticate(token) do
      conn
      |> assign(:current_user, user)
      |> assign(:archive_access, %{
        kind: :developer_key,
        user_id: user.id,
        subject: user.google_subject,
        grants: [:view_private]
      })
    else
      _ ->
        conn
        |> put_resp_header("www-authenticate", ~s(Bearer realm="Fairbooru"))
        |> send_resp(401, "")
        |> halt()
    end
  end
end
