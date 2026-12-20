defmodule PhilomenaWeb.Session.TotpControllerTest do
  use PhilomenaWeb.ConnCase, async: true
  @endpoint PhilomenaWeb.Endpoint

  import Philomena.UsersFixtures
  import Philomena.TotpHelpers

  alias Philomena.Users
  alias Philomena.Users.User
  alias Philomena.Repo
  alias Phoenix.Flash

  # A TOTP-enabled user with a known set of plaintext backup codes (the
  # fixture's own codes are hashed and discarded).
  defp totp_user_with_backup_codes do
    codes = User.random_backup_codes()
    hashed = Enum.map(codes, &Users.Password.hash_pwd_salt/1)

    user =
      confirmed_user_fixture()
      |> User.create_totp_secret_changeset()
      |> Ecto.Changeset.change(otp_required_for_login: true, otp_backup_codes: hashed)
      |> Repo.update!()

    {user, codes}
  end

  defp workspace_login(conn, user) do
    subject = "synthetic-totp-#{user.id}"
    {:ok, user} = Users.bind_workspace_subject(user.id, subject)

    session = %{
      token: Users.generate_workspace_session_token(user),
      subject: subject,
      domain: "workspace.example.test",
      expires_at: System.system_time(:second) + 600
    }

    Phoenix.ConnTest.init_test_session(conn, %{workspace_session: session})
  end

  describe "GET /sessions/totp/new" do
    test "rejects anonymous users", %{conn: conn} do
      conn = get(conn, ~p"/sessions/totp/new")
      assert conn.status == 401
    end

    test "renders the second-factor form for a logged-in TOTP user", %{conn: conn} do
      user = totp_user_fixture()
      conn = conn |> workspace_login(user) |> get(~p"/sessions/totp/new")
      assert html_response(conn, 200) =~ "Two Factor Authentication"
    end

    test "does not expose the second-factor form to a user without TOTP enabled", %{conn: conn} do
      user = confirmed_user_fixture()
      conn = conn |> workspace_login(user) |> get(~p"/sessions/totp/new")
      assert response(conn, 403) == ""
    end
  end

  describe "POST /sessions/totp" do
    test "rejects anonymous users", %{conn: conn} do
      conn = post(conn, ~p"/sessions/totp", %{"user" => %{"twofactor_token" => "000000"}})
      assert conn.status == 401
    end

    test "accepts a valid TOTP code and marks the session TOTP-authenticated", %{conn: conn} do
      user = totp_user_fixture()
      step = div(System.system_time(:second), 30)
      token = valid_totp_code(user)

      conn =
        conn
        |> workspace_login(user)
        |> post(~p"/sessions/totp", %{"user" => %{"twofactor_token" => token}})

      assert redirected_to(conn) == "/"
      assert get_session(conn, :totp_token)
      consumed = Users.fetch_user_for_worker!(user.id).consumed_timestep
      assert consumed in step..(div(System.system_time(:second), 30) + 1)
      assert NimbleTOTP.valid?(User.binary_totp_secret(user), token, time: consumed * 30)

      binding = get(conn, "/account/binding")

      assert json_response(binding, 200)["subject"] ==
               binding.assigns.current_user.google_subject

      assert binding.assigns.workspace_authenticated?
    end

    test "rejects a valid code supplied only in the URL", %{conn: conn} do
      user = totp_user_fixture()
      query = Plug.Conn.Query.encode(%{"user" => %{"twofactor_token" => valid_totp_code(user)}})

      rejected = conn |> workspace_login(user) |> post("/sessions/totp?" <> query, %{})

      assert redirected_to(rejected) == "/"
      assert Flash.get(rejected.assigns.flash, :error) =~ "Invalid TOTP token entered"
      refute get_session(rejected, :workspace_session)
      refute get_session(rejected, :totp_token)
      refute Users.fetch_user_for_worker!(user.id).consumed_timestep
    end

    test "does not persist a TOTP cookie for a Workspace session", %{conn: conn} do
      user = totp_user_fixture()

      conn =
        conn
        |> workspace_login(user)
        |> post(~p"/sessions/totp", %{
          "user" => %{"twofactor_token" => valid_totp_code(user), "remember_me" => "true"}
        })

      assert redirected_to(conn) == "/"
      assert get_session(conn, :totp_token)
      refute conn.resp_cookies["user_totp_auth"]
    end

    test "accepts a backup code and consumes it", %{conn: conn} do
      {user, [code | _rest]} = totp_user_with_backup_codes()

      conn =
        conn
        |> workspace_login(user)
        |> post(~p"/sessions/totp", %{"user" => %{"twofactor_token" => code}})

      assert redirected_to(conn) == "/"
      assert get_session(conn, :totp_token)
      assert length(Users.fetch_user_for_worker!(user.id).otp_backup_codes) == 9
    end

    test "rejects an invalid token and logs the user out", %{conn: conn} do
      user = totp_user_fixture()

      conn =
        conn
        |> workspace_login(user)
        |> post(~p"/sessions/totp", %{"user" => %{"twofactor_token" => "not a code"}})

      assert redirected_to(conn) == "/"
      assert Flash.get(conn.assigns.flash, :error) =~ "Invalid TOTP token entered"
      refute get_session(conn, :user_token)
      refute get_session(conn, :totp_token)
      refute get_session(conn, :workspace_session)
    end

    test "a numeric token from a user without TOTP enabled is rejected", %{conn: conn} do
      user = confirmed_user_fixture()

      conn =
        conn
        |> workspace_login(user)
        |> post(~p"/sessions/totp", %{"user" => %{"twofactor_token" => "123456"}})

      assert response(conn, 403) == ""
      assert get_session(conn, :workspace_session)
      refute get_session(conn, :totp_token)
    end

    test "a request without a user param is rejected", %{conn: conn} do
      # NOTE: a missing "user" key now takes the fallback create/2 clause and the
      # invalid-token branch, rather than raising MatchError.
      user = totp_user_fixture()

      conn = conn |> workspace_login(user) |> post(~p"/sessions/totp", %{})

      assert redirected_to(conn) == "/"
      assert Flash.get(conn.assigns.flash, :error) =~ "Invalid TOTP token entered"
      refute get_session(conn, :user_token)
      refute get_session(conn, :totp_token)
      refute get_session(conn, :workspace_session)
    end
  end
end
