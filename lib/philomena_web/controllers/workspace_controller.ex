defmodule PhilomenaWeb.WorkspaceController do
  use PhilomenaWeb, :controller

  alias Philomena.{Users, Workspace}
  alias Philomena.Archive.Janny
  alias PhilomenaWeb.{ArchiveAccessPage, ArchivePaths, UserAuth}

  plug :private_response

  def request(%{method: "POST"} = conn, _params) do
    conn = UserAuth.clear_login(conn)
    next = ArchivePaths.valid_next(Map.get(conn.body_params, "next"))

    case Workspace.authorize() do
      {:ok, url, flow} ->
        conn
        |> put_session(:workspace_flow, flow)
        |> put_session(:archive_next, next)
        |> redirect(external: url)

      {:error, :unavailable} ->
        conn
        |> assign(:archive_next, next)
        |> ArchiveAccessPage.respond(503, "Workspace sign-in is unavailable.", :offline)
    end
  end

  def request(conn, _params),
    do: conn |> put_resp_header("allow", "POST") |> send_resp(405, "")

  def callback(conn, params) do
    flow = get_session(conn, :workspace_flow)

    conn =
      conn
      |> assign(:archive_next, get_session(conn, :archive_next))
      |> delete_session(:archive_next)
      |> delete_session(:workspace_flow)

    with {:ok, identity} <- Workspace.authenticate(flow, params),
         {:ok, kind, version} <- workspace_access(identity.subject),
         {:ok, user} <- Users.fetch_or_register_workspace_user(identity) do
      UserAuth.log_in_workspace_user(conn, user, identity, version, kind)
    else
      {:error, :unauthorized} ->
        Workspace.discard_flow(flow)
        ArchiveAccessPage.respond(conn, 403, "Workspace sign-in was not accepted.", :workspace)
    end
  end

  defp workspace_access(subject) do
    if Janny.lead_required?() do
      case Janny.resolve(:workspace, subject) do
        {:ok, %{active: true, version: version}} -> {:ok, :workspace, version}
        {:ok, %{active: false, version: 0}} -> developer_access(subject)
        _ -> {:error, :unauthorized}
      end
    else
      {:ok, :workspace, nil}
    end
  end

  defp developer_access(subject) do
    case Janny.resolve(:developer, subject) do
      {:ok, %{active: true, version: version}} -> {:ok, :developer, version}
      _ -> {:error, :unauthorized}
    end
  end

  def reference(conn, _) do
    cond do
      ArchiveAccessPage.html?(conn) ->
        redirect(conn, to: ArchivePaths.path(conn, "/account"))

      conn.assigns[:workspace_authenticated?] ->
        json(conn, %{
          issuer: Workspace.issuer(),
          subject: conn.assigns.current_user.google_subject
        })

      true ->
        send_resp(conn, 401, "")
    end
  end

  defp private_response(conn, _opts) do
    conn
    |> put_resp_header("cache-control", "private, no-store")
    |> put_resp_header("referrer-policy", "no-referrer")
  end
end
