defmodule PhilomenaWeb.Session.TotpController do
  use PhilomenaWeb, :controller

  alias PhilomenaWeb.LayoutView
  alias PhilomenaWeb.UserAuth
  alias Philomena.Users

  plug :require_pending_workspace_factor

  def new(conn, _params) do
    changeset = Users.totp_changeset(conn.assigns.current_user)

    render(conn, "new.html", layout: {LayoutView, "two_factor.html"}, changeset: changeset)
  end

  # Phoenix merges query and form parameters. Credentials must come from the body.
  def create(%{body_params: %{"user" => user_params}} = conn, _params) when is_map(user_params) do
    case Users.create_session_totp(conn.assigns.current_user, conn.body_params) do
      {:ok, user} ->
        UserAuth.totp_auth_user(conn, user, user_params)

      {:error, _changeset} ->
        invalid_token(conn)
    end
  end

  def create(conn, _params), do: invalid_token(conn)

  defp invalid_token(conn) do
    conn
    |> put_flash(:error, "Invalid TOTP token entered. Please sign in again.")
    |> UserAuth.log_out_user()
  end

  defp require_pending_workspace_factor(%{private: %{workspace_auth: true}} = conn, _opts) do
    case conn.assigns do
      %{current_user: %{otp_required_for_login: true}, totp_valid?: false} -> conn
      _ -> conn |> PhilomenaWeb.ArchiveAccessPage.respond(403, "") |> halt()
    end
  end

  defp require_pending_workspace_factor(conn, _opts), do: conn
end
