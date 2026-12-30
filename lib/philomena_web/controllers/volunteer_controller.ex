defmodule PhilomenaWeb.VolunteerController do
  use PhilomenaWeb, :controller

  alias Philomena.Archive.Janny
  alias Philomena.Volunteers
  alias PhilomenaWeb.{ArchiveAccessPage, ArchivePaths, UserAuth}

  plug :enabled
  plug :throttle

  defp enabled(conn, _opts) do
    if Janny.enabled?(),
      do: conn,
      else: conn |> ArchiveAccessPage.respond(404, "", :missing) |> halt()
  end

  def invitation(conn, _params), do: page(conn, :invitation)
  def forgot(conn, _params), do: page(conn, :forgot)
  def password(conn, _params), do: page(conn, :password)

  def login(conn, _params) do
    attrs = credentials(conn)

    case Volunteers.authenticate(attrs["email"], attrs["password"]) do
      {:ok, user, subject, version} ->
        conn
        |> UserAuth.clear_login()
        |> assign(:archive_next, ArchivePaths.valid_next(Map.get(conn.body_params, "next")))
        |> UserAuth.log_in_volunteer(user, subject, version)

      :error ->
        conn
        |> put_flash(
          :error,
          "Sign-in failed. Check your email and password or ask your art lead for help."
        )
        |> put_status(401)
        |> page(:login)
    end
  end

  def request_reset(conn, _params) do
    Volunteers.request_reset(credentials(conn)["email"])

    conn
    |> put_flash(
      :info,
      "If you have an active volunteer account, check your email for a link to reset your password."
    )
    |> redirect(to: ArchivePaths.path(conn, "/sessions/new"))
  end

  def accept(conn, _params) do
    attrs = credentials(conn)
    finish(conn, :invitation, attrs["token"], Volunteers.accept(attrs["token"], attrs))
  end

  def reset(conn, _params) do
    attrs = credentials(conn)
    finish(conn, :password, attrs["token"], Volunteers.reset(attrs["token"], attrs))
  end

  defp finish(conn, section, _token, {:ok, _user}) do
    message = if section == :invitation, do: "Invitation accepted.", else: "Password updated."

    conn
    |> UserAuth.clear_login()
    |> put_flash(:info, message <> " Sign in with your email and password.")
    |> redirect(to: ArchivePaths.path(conn, "/sessions/new"))
  end

  defp finish(conn, section, token, {:error, reason})
       when reason in [
              :invalid_password,
              :password_mismatch,
              :compromised_password,
              :invalid_name,
              :unavailable
            ] do
    message =
      case reason do
        :invalid_name ->
          "Choose a different display name."

        :invalid_password ->
          "Use at least 12 characters and no more than 72 bytes. Some characters take more than one byte."

        :password_mismatch ->
          "The passwords do not match. Enter the same password in both fields."

        :compromised_password ->
          "This password has appeared in a data breach. Choose a different password you haven’t used elsewhere."

        :unavailable ->
          "We couldn’t reach the art team directory. Please try again."
      end

    conn
    |> assign(:volunteer_error, message)
    |> put_status(if(reason == :unavailable, do: 503, else: 422))
    |> page(section, token)
  end

  defp finish(conn, section, _token, _) do
    message =
      if section == :invitation,
        do: "Ask your art lead for a new invitation.",
        else: "Request another password reset."

    conn
    |> put_flash(:error, "This link is no longer valid. " <> message)
    |> redirect(to: ArchivePaths.path(conn, "/sessions/new"))
  end

  defp page(conn, section, token \\ "") do
    conn
    |> put_view(PhilomenaWeb.ArchiveView)
    |> render("page.html",
      section: section,
      data: %{token: token},
      layout: {PhilomenaWeb.LayoutView, "archive.html"}
    )
  end

  # Never accept credentials or recovery secrets in a query string.
  defp credentials(%{body_params: %{"volunteer" => attrs}}) when is_map(attrs), do: attrs
  defp credentials(_), do: %{}

  defp throttle(%{method: "POST"} = conn, _opts) do
    action = action_name(conn)
    email = credentials(conn)["email"]

    if reserve(action, :ip, :inet.ntoa(conn.remote_ip), 30) and
         email_allowed?(action, email) do
      conn
    else
      conn |> ArchiveAccessPage.respond(429, "Please try again later.", :limited) |> halt()
    end
  end

  defp throttle(conn, _opts), do: conn

  defp email_allowed?(action, email)
       when action in [:login, :request_reset] and is_binary(email) do
    reserve(
      action,
      :email,
      email |> String.trim() |> String.downcase(),
      if(action == :login, do: 10, else: 3)
    )
  end

  defp email_allowed?(_, _), do: true

  @increment """
  local n = redis.call('INCR', KEYS[1])
  if n == 1 then redis.call('EXPIRE', KEYS[1], 900) end
  return n
  """

  defp reserve(action, kind, value, limit) do
    digest = :sha256 |> :crypto.hash(value) |> Base.encode16()
    key = "rl:volunteer:#{action}:#{kind}:#{digest}"

    case Redix.command(:redix, ["EVAL", @increment, "1", key]) do
      {:ok, count} when is_integer(count) -> count <= limit
      _ -> false
    end
  catch
    :exit, _ -> false
  end
end
