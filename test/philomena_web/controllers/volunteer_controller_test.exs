defmodule PhilomenaWeb.VolunteerControllerTest do
  use PhilomenaWeb.ConnCase, async: false
  @endpoint PhilomenaWeb.Endpoint

  import Philomena.UsersFixtures
  import Philomena.ImagesFixtures

  alias Philomena.Archive.Grants
  alias Philomena.Volunteers.Account
  alias Philomena.{Repo, Users}
  alias PhilomenaMedia.ArchiveObject
  alias PhilomenaWeb.ImageView

  setup %{conn: conn} do
    old = Application.get_env(:philomena, :art_access, false)
    Application.put_env(:philomena, :art_access, true)
    on_exit(fn -> Application.put_env(:philomena, :art_access, old) end)
    # Isolate the IP quota from other requests and repeated test runs.
    <<x, y, z>> = :crypto.strong_rand_bytes(3)
    %{conn: %{conn | remote_ip: {10, x, y, z}}}
  end

  test "the staged release keeps existing login and recovery closed until activation", %{
    conn: conn
  } do
    Application.put_env(:philomena, :art_access, false)
    html = html_response(get(conn, "/sessions/new"), 200)
    assert html =~ "/auth/google"
    refute html =~ "/auth/volunteer"
    assert post(conn, "/auth/volunteer", %{}).status == 404

    for path <- ~w(/invitations/accept /password/forgot /password/reset) do
      assert get(conn, path).status == 404
      assert post(conn, path, %{}).status == 404
    end
  end

  test "invitation and reset pages take tokens only in CSRF-protected forms", %{conn: conn} do
    html = html_response(get(conn, "/sessions/new"), 200)
    assert html =~ "/auth/google"
    assert html =~ "/auth/volunteer"
    assert html =~ "/password/forgot"
    refute html =~ "registrations"

    for path <- ~w(/invitations/accept /password/reset) do
      page = get(conn, path, %{"volunteer" => %{"token" => "query-secret"}})
      html = html_response(page, 200)
      assert html =~ ~s(id="volunteer_token")
      refute html =~ "query-secret"
      assert get_resp_header(page, "referrer-policy") == ["no-referrer"]
      assert get_resp_header(page, "cache-control") == ["private, no-store"]
    end

    for path <- ~w(/auth/volunteer /invitations/accept /password/reset /password/forgot) do
      assert_error_sent 403, fn ->
        conn |> put_private(:plug_skip_csrf_protection, false) |> post(path, %{})
      end
    end
  end

  test "only invited accounts can authenticate and a submission grant gives no private read", %{
    conn: conn
  } do
    user = confirmed_user_fixture(email: Ecto.UUID.generate() <> "@example.test")
    attrs = %{"volunteer" => %{"email" => user.email, "password" => valid_user_password()}}
    assert post(conn, "/auth/volunteer", attrs).status == 401
    account = account(user)
    decide(account, ["create_asset"])
    signed = post(conn, "/auth/volunteer", attrs)
    assert redirected_to(signed) == "/"
    session = get_session(signed, :volunteer_session)
    assert session.subject == account.subject
    refute Map.has_key?(session, :grants)
    refute Users.get_user_by_session_token(session.token)
    refute get_session(signed, :workspace_session)

    decide(account, ["create_asset"])
    upload = get(signed, "/images/new")
    assert html_response(upload, 200) =~ "Submit a private asset"
    refute upload.resp_body =~ "/archive/actions"
    refute upload.resp_body =~ "/account/binding"
    assert upload.assigns.archive_authenticated?
    refute upload.assigns.workspace_authenticated?

    image = image_fixture(visibility: "private", tags: "safe, poster")
    decide(account, ["create_asset"])
    assert get(signed, "/images/#{image.id}").status == 404
    decide(account, ["view_private"])
    assert get(signed, "/images/#{image.id}").status == 200
    decide(account, ["edit_tags"])
    tools = html_response(get(signed, "/archive/actions"), 200)
    assert tools =~ "Edit ordinary tags"
    refute tools =~ "Publish"
    refute tools =~ "Reversibly delete"
    refute tools =~ "/images/new"
    decide(account, ["edit_tags"])
    assert get(signed, "/account/binding").status == 401
    Req.Test.verify!(Grants)
  end

  test "disabled, replaced and unreachable memberships have no access on the next request", %{
    conn: conn
  } do
    user = confirmed_user_fixture()
    account = account(user)

    session = %{
      subject: account.subject,
      version: 1,
      token: Users.generate_volunteer_session_token(user),
      expires_at: System.system_time(:second) + 300
    }

    signed = init_test_session(conn, %{volunteer_session: session})
    decide(account, ["create_asset"], 2)
    assert get(signed, "/images/new").status == 403
    decide(account, [], 0)
    refute get(signed, "/").assigns.current_user

    Req.Test.expect(Grants, fn conn -> send_resp(conn, 503, "") end)
    assert get(signed, "/images/new").status == 403
    Req.Test.expect(Grants, fn conn -> send_resp(conn, 503, "") end)
    assert get(signed, "/images").status == 200

    for invalid <- [
          %{session | subject: Ecto.UUID.generate()},
          %{session | expires_at: 0},
          %{session | token: Users.generate_user_session_token(user)}
        ] do
      refute conn
             |> init_test_session(%{volunteer_session: invalid})
             |> get("/")
             |> Map.fetch!(:assigns)
             |> Map.fetch!(:current_user)
    end

    decide(account, ["create_asset"])
    assert redirected_to(delete(signed, "/sessions")) == "/"
    refute get(signed, "/").assigns.current_user
    Req.Test.verify!(Grants)
  end

  test "losing private access blocks existing media links and API reads stay public", %{
    conn: conn
  } do
    user = confirmed_user_fixture()
    account = account(user)

    image =
      image_fixture(
        visibility: "private",
        tags: "safe, poster",
        image_width: 800,
        image_height: 600
      )

    signed =
      init_test_session(conn, %{
        volunteer_session: %{
          subject: account.subject,
          version: 1,
          token: Users.generate_volunteer_session_token(user),
          expires_at: System.system_time(:second) + 300
        }
      })

    path = ImageView.pretty_url(image, true, false)
    decide(account, ["view_private"])

    Req.Test.expect(ArchiveObject, fn request ->
      assert request.method == "HEAD"

      request
      |> put_resp_header("content-length", "12")
      |> put_resp_header("etag", ~s("v1"))
      |> send_resp(200, "")
    end)

    assert head(signed, path).status == 200

    # Even an active website session cannot contribute grants to API calls.
    assert get(signed, "/api/v1/json/images/#{image.id}").status == 404
    assert get(signed, "/api/v1/rss/watched").status == 403
    api = put_req_header(signed, "authorization", "Bearer " <> user.authentication_token)
    assert get(api, "/api/v1/json/images/#{image.id}").status == 404
    assert get(api, "/api/v1/json/oembed", %{"url" => "/images/#{image.id}"}).status == 404

    Req.Test.stub(ArchiveObject, fn _ -> flunk("revoked access reached storage") end)

    for url <- [
          path,
          ImageView.pretty_url(image, false, true),
          ImageView.thumb_url(image, false, :thumb)
        ] do
      decide(account, ["create_asset"])
      assert head(signed, url).status == 404
      decide(account, [], 0)
      assert signed |> put_req_header("range", "bytes=0-3") |> get(url) |> response(404) == ""
    end

    Req.Test.verify!(Grants)
  end

  test "a volunteer with a pending second factor cannot view media or submit", %{conn: conn} do
    user =
      confirmed_user_fixture(email: Ecto.UUID.generate() <> "@example.test")
      |> Ecto.Changeset.change(otp_required_for_login: true)
      |> Repo.update!()

    account = account(user)
    decide(account, ["create_asset"])

    signed =
      post(conn, "/auth/volunteer", %{
        "volunteer" => %{"email" => user.email, "password" => valid_user_password()}
      })

    assert redirected_to(signed) == "/sessions/totp/new"
    decide(account, ["create_asset"])
    assert redirected_to(get(signed, "/images/new")) == "/sessions/totp/new"
    decide(account, ["view_private"])
    media = get(signed, "/img/synthetic.png")
    assert media.status == 404
    refute media.assigns.archive_access
  end

  test "recovery has a uniform response and limits repeated requests to an address", %{conn: conn} do
    email = Ecto.UUID.generate() <> "@example.test"
    attrs = %{"volunteer" => %{"email" => email}}

    for _ <- 1..3,
        do: assert(redirected_to(post(conn, "/password/forgot", attrs)) == "/sessions/new")

    assert post(conn, "/password/forgot", %{"volunteer" => %{"email" => String.upcase(email)}}).status ==
             429
  end

  defp account(user) do
    Repo.insert!(%Account{
      subject: Ecto.UUID.generate(),
      email: user.email,
      user_id: user.id,
      version: 1
    })
  end

  defp decide(account, grants, version \\ 1) do
    Req.Test.expect(Grants, fn conn ->
      assert conn.request_path == "/internal/fairbooru/v2/grants/resolve"
      {:ok, body, conn} = read_body(conn)

      assert JSON.decode!(body) == %{
               "issuer" => "https://dev.fairbooru.org",
               "subject" => account.subject
             }

      Req.Test.json(conn, %{active: version > 0, version: version, grants: grants})
    end)
  end
end
