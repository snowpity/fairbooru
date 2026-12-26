defmodule PhilomenaWeb.WorkspaceController do
  use PhilomenaWeb, :controller

  alias Philomena.{Users, Workspace}
  alias Philomena.Archive.Janny
  alias PhilomenaWeb.UserAuth

  plug :private_response

  def request(%{method: "POST"} = conn, _params) do
    conn = UserAuth.clear_login(conn)

    case Workspace.authorize() do
      {:ok, url, flow} ->
        conn |> put_session(:workspace_flow, flow) |> redirect(external: url)

      {:error, :unavailable} ->
        send_resp(conn, 503, "Workspace sign-in is unavailable.")
    end
  end

  def request(conn, _params),
    do: conn |> put_resp_header("allow", "POST") |> send_resp(405, "")

  def callback(conn, params) do
    flow = get_session(conn, :workspace_flow)
    conn = delete_session(conn, :workspace_flow)

    with {:ok, identity} <- Workspace.authenticate(flow, params),
         {:ok, kind, version} <- workspace_access(identity.subject),
         {:ok, user} <- Users.fetch_or_register_workspace_user(identity) do
      UserAuth.log_in_workspace_user(conn, user, identity, version, kind)
    else
      {:error, :unauthorized} ->
        Workspace.discard_flow(flow)
        send_resp(conn, 403, "Workspace sign-in was not accepted.")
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

  def reference(%{assigns: %{workspace_authenticated?: true, current_user: user}} = conn, _) do
    json(conn, %{issuer: Workspace.issuer(), subject: user.google_subject})
  end

  def reference(conn, _params), do: send_resp(conn, 401, "")

  defp private_response(conn, _opts) do
    conn
    |> put_resp_header("cache-control", "private, no-store")
    |> put_resp_header("referrer-policy", "no-referrer")
  end
end
