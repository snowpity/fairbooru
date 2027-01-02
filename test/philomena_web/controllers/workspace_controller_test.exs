defmodule PhilomenaWeb.WorkspaceControllerTest do
  use PhilomenaWeb.ConnCase, async: false

  import Ecto.Query
  import Philomena.UsersFixtures

  alias Philomena.{Repo, Users, Workspace}
  alias Philomena.Users.{User, UserToken}
  alias PhilomenaWeb.{UserAuth, WorkspaceController}

  @endpoint PhilomenaWeb.Endpoint
  @issuer "https://accounts.google.com"
  @subject "synthetic-google-subject"
  @domain "workspace.example.test"
  @email "synthetic-member@alias.example.test"

  setup_all do
    %{key: :public_key.generate_key({:rsa, 2048, 65_537})}
  end

  test "Mare Fair developers need both a verified hosted domain and a live grant", ctx do
    settings = Application.fetch_env!(:philomena, Workspace)
    access = Application.get_env(:philomena, :art_access, false)
    domains = ~w(snowpity.org marefair.org)
    Application.put_env(:philomena, Workspace, Keyword.put(settings, :hosted_domains, domains))
    Application.put_env(:philomena, :art_access, true)

    on_exit(fn ->
      Application.put_env(:philomena, Workspace, settings)
      Application.put_env(:philomena, :art_access, access)
    end)

    sign_in = fn changes ->
      {session, params} = start_flow(ctx.key)
      claims = %{"hd" => "marefair.org", "email" => "synthetic-developer@marefair.org"}
      stub_callback(ctx.key, session, Map.merge(claims, changes))
      ctx.conn |> init_test_session(session) |> get("/auth/google/callback", params)
    end

    for invalid <- [
          %{"hd" => nil},
          %{"hd" => "sub.marefair.org"},
          %{"hd" => "marefair.org.example.test"},
          %{"email_verified" => false}
        ] do
      assert sign_in.(invalid).status == 403
    end

    expect_lead(false, [], 0)
    expect_developer(false, [], 0)
    assert sign_in.(%{}).status == 403
    refute Repo.get_by(User, google_subject: @subject)

    expect_lead(false, [], 0)
    expect_developer(true, ["view_private"], 7)
    signed = sign_in.(%{})
    assert redirected_to(signed) == "/"
    assert %{domain: "marefair.org", kind: :developer} = get_session(signed, :workspace_session)

    expect_developer(true, ["view_private"], 7)
    assert get(signed, "/account/binding").status == 200
    expect_developer(false, [], 0)
    assert get(signed, "/account/binding").status == 401
    Req.Test.verify!(Philomena.Archive.Grants)
  end

  test "verified Workspace developers can read private art without Art privileges", ctx do
    old = Application.get_env(:philomena, :art_access, false)
    Application.put_env(:philomena, :art_access, true)
    on_exit(fn -> Application.put_env(:philomena, :art_access, old) end)

    {session, params} = start_flow(ctx.key)
    stub_callback(ctx.key, session, %{})
    expect_lead(false, [], 0)

    Req.Test.stub(Philomena.Archive.Grants, fn conn ->
      assert conn.request_path == "/internal/fairbooru/v2/developers/resolve"
      {:ok, body, conn} = read_body(conn)
      assert JSON.decode!(body) == %{"issuer" => @issuer, "subject" => @subject}
      Req.Test.json(conn, %{active: true, version: 33, grants: ["view_private"]})
    end)

    signed = ctx.conn |> init_test_session(session) |> get("/auth/google/callback", params)
    assert redirected_to(signed) == "/"
    assert %{kind: :developer, version: 33} = get_session(signed, :workspace_session)
    image = Philomena.ImagesFixtures.image_fixture(visibility: "private")
    path = "/images/#{image.id}"
    body = html_response(get(signed, "/images"), 200)
    assert body =~ "/account/developer"
    assert body =~ path
    assert get(signed, path).status == 200
    assert get(signed, "/images/new").status == 403
    assert get(signed, "/archive/actions").status == 403
    assert get(signed, "/search", %{"q" => "file_name:staff.png"}).status == 400

    assert post(signed, "/archive/actions", %{"action" => "publish", "id" => image.id}).status ==
             403

    Req.Test.stub(
      Philomena.Archive.Grants,
      &Req.Test.json(&1, %{active: false, version: 0, grants: []})
    )

    assert get(signed, path).status == 404
    assert get(signed, "/account/developer").status == 403
    Req.Test.verify!(Philomena.Archive.Grants)
  end

  test "Art mode requires a current appointment before creating a Workspace user and on every request",
       ctx do
    old = Application.get_env(:philomena, :art_access, false)
    Application.put_env(:philomena, :art_access, true)
    on_exit(fn -> Application.put_env(:philomena, :art_access, old) end)
    all = ~w(view_private create_asset edit_tags publish_asset delete_asset)

    for {active, grants} <- [{false, []}, {true, ["create_asset"]}] do
      {session, params} = start_flow(ctx.key)
      stub_callback(ctx.key, session, %{})
      expect_lead(active, grants, 1)
      rejected = ctx.conn |> init_test_session(session) |> get("/auth/google/callback", params)
      assert rejected.status == 403
      refute get_session(rejected, :workspace_session)
      refute Repo.get_by(User, google_subject: @subject)
    end

    {session, params} = start_flow(ctx.key)
    stub_callback(ctx.key, session, %{})
    expect_lead(true, all, 7)
    signed = ctx.conn |> init_test_session(session) |> get("/auth/google/callback", params)
    assert redirected_to(signed) == "/"
    assert get_session(signed, :workspace_session).version == 7
    expect_lead(true, all, 7)
    assert html_response(get(signed, "/archive/actions"), 200) =~ "Publish"
    expect_lead(true, all, 8)
    assert get(signed, "/account/binding").status == 401
    expect_lead(false, [], 0)
    assert get(signed, "/images/new").status == 403
    Req.Test.verify!(Philomena.Archive.Grants)
  end

  test "a verified Janny Admin can publish until the grant changes", ctx do
    old = Application.get_env(:philomena, :art_access, false)
    Application.put_env(:philomena, :art_access, true)
    on_exit(fn -> Application.put_env(:philomena, :art_access, old) end)

    assert html_response(get(ctx.conn, "/sessions/new"), 200) =~ "Admin, Art or developer"
    grants = ~w(view_private create_asset edit_tags publish_asset delete_asset)
    version = 4_503_599_627_370_497
    {session, params} = start_flow(ctx.key)
    stub_callback(ctx.key, session, %{})
    expect_lead(true, grants, version)
    signed = ctx.conn |> init_test_session(session) |> get("/auth/google/callback", params)
    assert redirected_to(signed) == "/"

    Req.Test.stub(Philomena.Archive.Grants, fn conn ->
      assert conn.request_path == "/internal/fairbooru/v2/grants/resolve"
      Req.Test.json(conn, %{active: true, grants: grants, version: version})
    end)

    assert html_response(get(signed, "/images/new"), 200) =~ "image[submission_visibility]"
    image = Philomena.ImagesFixtures.image_fixture(visibility: "private")
    path = "/images/#{image.id}"
    target = path <> "/visibility"
    detail = html_response(get(signed, path), 200)
    assert detail =~ "Make public"
    assert detail =~ "Confirm publication"
    public = %{"visibility" => "public", "confirm_public" => "true"}
    assert redirected_to(patch(signed, target, public), 303) == path
    assert Repo.reload!(image).visibility == "public"
    assert redirected_to(patch(signed, target, %{"visibility" => "private"}), 303) == path

    expect_lead(true, ~w(view_private create_asset edit_tags), 42)
    assert patch(signed, target, public).status == 403
    assert Repo.reload!(image).visibility == "private"
    Req.Test.verify!(Philomena.Archive.Grants)
  end

  test "Art staff can upload and tag but cannot publish or delete", ctx do
    old = Application.get_env(:philomena, :art_access, false)
    Application.put_env(:philomena, :art_access, true)
    on_exit(fn -> Application.put_env(:philomena, :art_access, old) end)

    grants = ~w(view_private create_asset edit_tags)
    {session, params} = start_flow(ctx.key)
    stub_callback(ctx.key, session, %{})
    expect_lead(true, grants, 42)
    signed = ctx.conn |> init_test_session(session) |> get("/auth/google/callback", params)
    assert redirected_to(signed) == "/"
    expect_lead(true, grants, 42)
    upload = html_response(get(signed, "/images/new"), 200)
    assert upload =~ "Submit privately"
    refute upload =~ "image[submission_visibility]"
    refute upload =~ "Publish artwork"

    image = Philomena.ImagesFixtures.image_fixture(visibility: "private")
    path = "/images/#{image.id}"
    expect_lead(true, grants, 42)
    detail = html_response(get(signed, path), 200)
    assert detail =~ "Edit tags"
    refute detail =~ "Make public"
    expect_lead(true, grants, 42)
    public = %{"visibility" => "public", "confirm_public" => "true"}
    assert patch(signed, path <> "/visibility", public).status == 403
    assert Repo.reload!(image).visibility == "private"

    expect_lead(true, grants, 42)
    form = html_response(get(signed, "/archive/actions"), 200)
    assert form =~ "Edit ordinary tags"
    refute form =~ ~s(<option value="publish")
    refute form =~ ~s(<option value="delete")

    for action <- ~w(publish unpublish delete restore) do
      expect_lead(true, grants, 42)
      denied = post(signed, "/archive/actions", %{"id" => "1", "action" => action})
      assert denied.status in [403, 404]
    end

    expect_lead(true, grants ++ ["publish_asset"], 42)
    assert get(signed, "/account/binding").status == 401
    expect_lead(true, grants, 43)
    assert get(signed, "/account/binding").status == 401
    Req.Test.verify!(Philomena.Archive.Grants)
  end

  test "a direct Workspace assignment signs in without a password and grants only the selected actions",
       ctx do
    old = Application.get_env(:philomena, :art_access, false)
    Application.put_env(:philomena, :art_access, true)
    on_exit(fn -> Application.put_env(:philomena, :art_access, old) end)

    grants = ~w(view_private edit_tags)
    {session, params} = start_flow(ctx.key)
    stub_callback(ctx.key, session, %{})
    expect_direct(grants, 37)
    signed = ctx.conn |> init_test_session(session) |> get("/auth/google/callback", params)
    assert redirected_to(signed) == "/"
    assert %{kind: :workspace, version: 37} = get_session(signed, :workspace_session)
    refute get_session(signed, :volunteer_session)

    assert %User{encrypted_password: "", role: "user"} =
             Repo.get_by(User, google_subject: @subject)

    refute_received {:email, _}

    image = Philomena.ImagesFixtures.image_fixture(visibility: "private")
    path = "/images/#{image.id}"
    expect_direct(grants, 37)
    detail = get(signed, path)
    assert detail.assigns.actor.archive_access.grants == [:view_private, :edit_tags]
    assert html_response(detail, 200) =~ "Edit tags"
    expect_direct(grants, 37)
    assert get(signed, "/images/new").status == 403
    expect_direct(grants, 37)

    assert patch(signed, path <> "/visibility", %{
             "visibility" => "public",
             "confirm_public" => "true"
           }).status == 403

    assert Repo.reload!(image).visibility == "private"

    expect_direct(grants, 37)
    expect_developer(false, [], 0)
    assert post(signed, "/account/developer").status == 403
    expect_direct(grants, 37)
    expect_developer(true, ["view_private"], 31)
    assert get(signed, "/account/developer").status == 200

    expect_lead(false, [], 0)
    assert get(signed, path).status == 404
    expect_direct(grants, 38)
    assert get(signed, path).status == 404
    Req.Test.verify!(Philomena.Archive.Grants)
  end

  test "both Azure sites require active leads while volunteer sign-in remains closed", ctx do
    for {key, value} <- [art_access: false, art_leads: true] do
      old = Application.fetch_env(:philomena, key)
      Application.put_env(:philomena, key, value)

      on_exit(fn ->
        case old do
          {:ok, previous} -> Application.put_env(:philomena, key, previous)
          :error -> Application.delete_env(:philomena, key)
        end
      end)
    end

    {session, params} = start_flow(ctx.key)
    stub_callback(ctx.key, session, %{})
    expect_lead(false, [], 0)
    denied = ctx.conn |> init_test_session(session) |> get("/auth/google/callback", params)
    assert denied.status == 403
    refute Repo.get_by(User, google_subject: @subject)
    assert get(ctx.conn, "/invitations/accept").status == 404

    all = ~w(view_private create_asset edit_tags publish_asset delete_asset)
    {session, params} = start_flow(ctx.key)
    stub_callback(ctx.key, session, %{})
    expect_lead(true, all, 3)
    lead = ctx.conn |> init_test_session(session) |> get("/auth/google/callback", params)
    assert get_session(lead, :workspace_session).version == 3
    expect_lead(true, all, 3)
    assert html_response(get(lead, "/archive/actions"), 200) =~ "Publish"
    expect_lead(false, [], 0)
    assert get(lead, "/account/binding").status == 401
    Req.Test.expect(Philomena.Archive.Grants, &send_resp(&1, 503, ""))
    assert get(lead, "/account/binding").status == 401
    Req.Test.verify!(Philomena.Archive.Grants)
  end

  test "a missing appointment cannot sign in and a reappointment needs a fresh login",
       ctx do
    Application.put_env(:philomena, :art_leads, true)
    on_exit(fn -> Application.delete_env(:philomena, :art_leads) end)
    all = ~w(view_private create_asset edit_tags publish_asset delete_asset)

    {session, params} = start_flow(ctx.key)
    stub_callback(ctx.key, session, %{})
    expect_lead(false, [], 0)
    member = ctx.conn |> init_test_session(session) |> get("/auth/google/callback", params)
    assert member.status == 403
    refute get_session(member, :workspace_session)
    assert get(member, "/account/binding").status == 401
    assert get(member, "/images/new").status == 403
    assert get(member, "/invitations/accept").status == 404

    {session, params} = start_flow(ctx.key)
    stub_callback(ctx.key, session, %{})
    expect_lead(true, all, 3)
    lead = ctx.conn |> init_test_session(session) |> get("/auth/google/callback", params)
    assert get_session(lead, :workspace_session).version == 3
    expect_lead(true, all, 3)
    assert html_response(get(lead, "/archive/actions"), 200) =~ "Publish"
    expect_lead(false, [], 0)
    assert get(lead, "/images/new").status == 403
    expect_lead(true, all, 4)
    assert get(lead, "/account/binding").status == 401
    Req.Test.expect(Philomena.Archive.Grants, &send_resp(&1, 503, ""))
    assert get(lead, "/images/new").status == 403
    Req.Test.verify!(Philomena.Archive.Grants)
  end

  defp expect_lead(active, grants, version) do
    expect_grant("grants", %{active: active, grants: grants, version: version})
  end

  defp expect_direct(grants, version) do
    expect_grant("grants", %{
      kind: "workspace_grant",
      active: true,
      grants: grants,
      version: version
    })
  end

  defp expect_developer(active, grants, version) do
    expect_grant("developers", %{active: active, grants: grants, version: version})
  end

  defp expect_grant(resource, decision) do
    Req.Test.expect(Philomena.Archive.Grants, fn conn ->
      assert conn.request_path == "/internal/fairbooru/v2/#{resource}/resolve"
      {:ok, body, conn} = read_body(conn)
      assert JSON.decode!(body) == %{"issuer" => @issuer, "subject" => @subject}
      Req.Test.json(conn, decision)
    end)
  end

  test "mounted archive routes enforce CSRF, authenticate the actor and revoke copied sessions",
       ctx do
    stub_provider(ctx.key, nil, nil)

    Req.Test.stub(Philomena.Archive.Grants, fn _ ->
      flunk("sign-in and self-service binding must never contact Janny")
    end)

    assert html_response(get(ctx.conn, "/sessions/new"), 200) =~ "/auth/google"

    assert_error_sent 403, fn ->
      ctx.conn |> put_private(:plug_skip_csrf_protection, false) |> post("/auth/google")
    end

    assert response(get(ctx.conn, "/auth/google"), 404) == ""
    assert response(post(ctx.conn, "/sessions", %{"user" => %{}}), 404) == ""
    started = post(ctx.conn, "/auth/google")
    session = get_session(started)
    stub_callback(ctx.key, session, %{})

    signed_in =
      get(started, "/auth/google/callback", %{
        "state" => session["workspace_flow"].state,
        "code" => "synthetic-code"
      })

    assert redirected_to(signed_in) == "/"
    reference = get(signed_in, "/account/binding", %{"subject" => "other"})
    assert json_response(reference, 200) == %{"issuer" => @issuer, "subject" => @subject}
    assert reference.assigns.actor.workspace_subject == @subject
    assert reference.assigns.actor.user.id == reference.assigns.current_user.id
    assert redirected_to(delete(reference, "/sessions")) == "/"
    assert response(get(signed_in, "/account/binding"), 401) == ""
  end

  test "Google sign-in returns only to the screen selected before the redirect", ctx do
    stub_provider(ctx.key, nil, nil)
    browser = put_req_header(ctx.conn, "accept", "text/html")
    page = html_response(get(browser, "/sessions/new?next=developer"), 200)
    assert page =~ "Developer sign-in"
    assert page =~ ~s(name="next")
    assert page =~ ~s(value="developer")
    refute page =~ "/auth/volunteer"

    started = post(browser, "/auth/google", %{"next" => "developer"})
    session = get_session(started)
    assert session["archive_next"] == "developer"
    stub_callback(ctx.key, session, %{})

    signed =
      get(started, "/auth/google/callback", %{
        "state" => session["workspace_flow"].state,
        "code" => "synthetic-code",
        "next" => "https://outside.example.test"
      })

    assert redirected_to(signed) == "/account/developer"
    refute get_session(signed, :archive_next)
  end

  test "an unavailable Google sign-in keeps a safe return link without starting a session", ctx do
    settings = Application.fetch_env!(:philomena, Workspace)
    on_exit(fn -> Application.put_env(:philomena, Workspace, settings) end)
    Application.put_env(:philomena, Workspace, [])

    retry =
      ctx.conn
      |> put_req_header("accept", "text/html")
      |> post("/auth/google", %{"next" => "developer"})

    assert html_response(retry, 503) =~ ~s(href="/sessions/new?next=developer")
    refute get_session(retry, :workspace_flow)
    refute get_session(retry, :archive_next)
  end

  test "browser sign-in failure offers a clean retry without reflecting callback credentials",
       ctx do
    stub_provider(ctx.key, nil, nil)
    started = post(ctx.conn, "/auth/google", %{"next" => "developer"})

    denied =
      started
      |> recycle()
      |> put_req_header("accept", "text/html")
      |> get("/auth/google/callback", %{
        "error" => "access_denied",
        "code" => "synthetic-code",
        "state" => "wrong-state"
      })

    page = html_response(denied, 403)
    assert page =~ "Try signing in again"
    assert page =~ "/sessions/new?next=developer"
    refute page =~ "synthetic-code"
    refute page =~ "wrong-state"
    refute get_session(denied, :archive_next)
    refute get_session(denied, :workspace_flow)
  end

  test "post-sign-in redirect remains under the configured prefix" do
    user =
      confirmed_user_fixture()
      |> Ecto.Changeset.change(google_subject: @subject)
      |> Repo.update!()

    identity = %Workspace.Identity{
      subject: @subject,
      email: @email,
      domain: @domain,
      expires_at: System.system_time(:second) + 600
    }

    conn =
      plain_browser(:get, %{})
      |> Map.replace!(:script_name, ["fairbooru"])
      |> UserAuth.log_in_workspace_user(user, identity)

    assert redirected_to(conn) == "/fairbooru/"

    for {key, target} <- [
          {"image-42", "/images/42"},
          {"import", "/images/new?from=booru"},
          {"https://outside.example.test", "/"},
          {"//outside.example.test", "/"},
          {"image-42?key=secret", "/"},
          {%{"developer" => "true"}, "/"}
        ] do
      result =
        plain_browser(:get, %{})
        |> Map.replace!(:script_name, ["fairbooru"])
        |> assign(:archive_next, key)
        |> UserAuth.log_in_workspace_user(user, identity)

      assert redirected_to(result) == "/fairbooru" <> target
    end
  end

  test "an unrostered member gets the same local ID and only their own binding reference", ctx do
    {session, params} = start_flow(ctx.key)
    stub_callback(ctx.key, session, %{})
    signed_in = action(:callback, :get, params, session)
    assert redirected_to(signed_in) == "/"
    refute get_session(signed_in, :user_token)
    refute get_session(signed_in, :workspace_flow)

    conn = browser(:get, get_session(signed_in))
    user = conn.assigns.current_user
    assert conn.assigns.workspace_authenticated?
    assert user.google_subject == @subject and user.role == "user"
    assert user.confirmed_at
    assert user.email == @email

    reference =
      action(
        :reference,
        :get,
        %{"subject" => "someone-else", "id" => "42"},
        get_session(signed_in)
      )

    assert json_response(reference, 200) == %{"issuer" => @issuer, "subject" => @subject}
    assert ["private, no-store"] == get_resp_header(reference, "cache-control")
    assert response(action(:reference, :get, %{}, %{}), 401) == ""

    # Even replaying the old encrypted cookie alongside a valid provider response fails.
    assert response(action(:callback, :get, params, session), 403)
    assert Repo.aggregate(from(t in UserToken, where: t.context == "workspace"), :count) == 1

    {new_session, new_params} = start_flow(ctx.key)
    stub_callback(ctx.key, new_session, %{"email" => "renamed@alias.example.test"})
    again = action(:callback, :get, new_params, new_session)
    assert browser(:get, get_session(again)).assigns.current_user.id == user.id

    UserAuth.log_out_user(conn)
    refute browser(:get, get_session(signed_in)).assigns.current_user
  end

  test "request requires POST and creates independent state, nonce and S256 challenges", ctx do
    assert response(action(:request, :get, %{}, %{}), 405) == ""
    {first, _params} = start_flow(ctx.key)
    {second, _params} = start_flow(ctx.key)
    assert first["workspace_flow"].state != second["workspace_flow"].state
    assert first["workspace_flow"].nonce != second["workspace_flow"].nonce
    assert first["workspace_flow"].code_verifier != second["workspace_flow"].code_verifier
  end

  test "missing, mismatched and expired challenges cannot exchange a code", ctx do
    {session, params} = start_flow(ctx.key)
    assert response(action(:callback, :get, params, %{}), 403)
    assert response(action(:callback, :get, %{params | "state" => "other"}, session), 403)
    assert response(action(:callback, :get, params, session), 403)

    {session, params} = start_flow(ctx.key)
    Repo.update_all(Workspace.LoginState, set: [expires_at: System.system_time(:second) - 1])
    assert response(action(:callback, :get, params, session), 403)
    refute Repo.get_by(User, google_subject: @subject)
  end

  test "untrusted tokens and unmanaged identities cannot create a user or session", ctx do
    now = System.system_time(:second)

    for {changes, sign?} <- [
          {%{}, false},
          {%{"iss" => "https://issuer.example.test"}, true},
          {%{"aud" => "another-client"}, true},
          {%{"azp" => "another-client"}, true},
          {%{"exp" => now - 1}, true},
          {%{"exp" => "not a timestamp"}, true},
          {%{"iat" => now - 600}, true},
          {%{"nonce" => "another-nonce"}, true},
          {%{"nonce" => nil}, true},
          {%{"email_verified" => false}, true},
          {%{"email" => "allowed@#{@domain}", "hd" => nil}, true},
          {%{"email" => "allowed@#{@domain}", "hd" => "sub.#{@domain}"}, true},
          {%{"hd" => "#{@domain}.elsewhere.test"}, true}
        ] do
      {session, params} = start_flow(ctx.key)
      stub_callback(ctx.key, session, changes, sign?)
      conn = action(:callback, :get, params, session)
      assert response(conn, 403)
      refute get_session(conn, :workspace_session)
      refute get_session(conn, :workspace_flow)
    end

    refute Repo.get_by(User, google_subject: @subject)
  end

  test "only an explicit operator binding can claim a legacy administrator", ctx do
    legacy = admin_user_fixture(%{email: @email})
    {session, params} = start_flow(ctx.key)
    stub_callback(ctx.key, session, %{})
    assert response(action(:callback, :get, params, session), 403)
    refute Repo.reload!(legacy).google_subject

    assert {:ok, _} = Users.bind_workspace_subject(legacy.id, @subject)
    assert {:error, %Ecto.Changeset{}} = Users.bind_workspace_subject(legacy.id, "someone-else")
    other = confirmed_user_fixture()
    assert {:error, %Ecto.Changeset{}} = Users.bind_workspace_subject(other.id, @subject)

    {session, params} = start_flow(ctx.key)
    stub_callback(ctx.key, session, %{"email" => "new-alias@example.test"})
    conn = action(:callback, :get, params, session)
    assert browser(:get, get_session(conn)).assigns.current_user.id == legacy.id
  end

  test "local account state is checked before issuing a session and on subsequent requests",
       ctx do
    for field <- [:deleted_at, :locked_at, :confirmed_at] do
      user = confirmed_user_fixture()
      sub = "synthetic-#{field}"
      assert {:ok, _} = Users.bind_workspace_subject(user.id, sub)
      {session, params} = start_flow(ctx.key)
      stub_callback(ctx.key, session, %{"sub" => sub})
      conn = action(:callback, :get, params, session)
      assert browser(:get, get_session(conn)).assigns.current_user.id == user.id

      disabled = if field == :confirmed_at, do: nil, else: DateTime.utc_now(:second)
      user |> Ecto.Changeset.change([{field, disabled}]) |> Repo.update!()
      refute browser(:get, get_session(conn)).assigns.current_user
      {session, params} = start_flow(ctx.key)
      stub_callback(ctx.key, session, %{"sub" => sub})
      assert response(action(:callback, :get, params, session), 403)
    end
  end

  test "neither activity nor legacy credentials extend expired Workspace membership", ctx do
    user = confirmed_user_fixture()
    old = UserAuth.log_in_user(plain_browser(:post, %{}), user, %{"remember_me" => "true"})
    cookie = old.resp_cookies["user_remember_me"].value

    conn =
      plain_browser(:get, get_session(old))
      |> put_req_cookie("user_remember_me", cookie)
      |> UserAuth.fetch_current_user(:workspace)

    refute conn.assigns.current_user
    refute conn.assigns.workspace_authenticated?
    assert UserAuth.log_in_user(conn, user).status == 403

    remembered_only =
      plain_browser(:get, %{})
      |> put_req_cookie("user_remember_me", cookie)
      |> UserAuth.fetch_current_user(:workspace)

    refute remembered_only.assigns.current_user

    {session, params} = start_flow(ctx.key)
    stub_callback(ctx.key, session, %{})
    conn = action(:callback, :get, params, session)
    signed = get_session(conn)
    expires_at = System.system_time(:second) - 1
    stale = put_in(signed, ["workspace_session", :expires_at], expires_at)
    refute browser(:get, stale).assigns.workspace_authenticated?

    too_old = DateTime.add(DateTime.utc_now(:second), -2, :hour)

    Repo.update_all(from(t in UserToken, where: t.context == "workspace"),
      set: [created_at: too_old]
    )

    refute browser(:get, signed).assigns.workspace_authenticated?
  end

  test "a pre-bound TOTP account requires a fresh second factor, not a remembered device", ctx do
    user = totp_user_fixture()
    assert {:ok, _} = Users.bind_workspace_subject(user.id, @subject)
    old = UserAuth.totp_auth_user(plain_browser(:post, %{}), user, %{"remember_me" => "true"})
    {session, params} = start_flow(ctx.key, %{totp_token: Users.generate_user_totp_token(user)})
    refute session["totp_token"]
    assert Users.user_totp_token_valid?(user, get_session(old, :totp_token))
    stub_callback(ctx.key, session, %{})
    conn = action(:callback, :get, params, session)
    assert redirected_to(conn) == "/sessions/totp/new"
    pending = get_session(conn)

    conn =
      plain_browser(:post, Map.put(pending, "archive_next", "account"))
      |> put_req_cookie("user_totp_auth", old.resp_cookies["user_totp_auth"].value)
      |> UserAuth.fetch_current_user(:workspace)

    assert conn.assigns.current_user.id == user.id
    refute conn.assigns.workspace_authenticated?
    assert response(action(:reference, :get, %{}, pending), 401) == ""

    params = %{
      "user" => %{
        "twofactor_token" => Philomena.TotpHelpers.valid_totp_code(user),
        "remember_me" => "true"
      }
    }

    done =
      conn
      |> Map.replace!(:body_params, params)
      |> Map.replace!(:params, params)
      |> PhilomenaWeb.Session.TotpController.call(:create)

    refute done.resp_cookies["user_totp_auth"]
    assert redirected_to(done) == "/account"
    refute get_session(done, :archive_next)
    assert browser(:get, get_session(done)).assigns.workspace_authenticated?
    reference = action(:reference, :get, %{}, get_session(done))
    assert json_response(reference, 200)["subject"] == @subject

    malformed = %{"user" => %{"twofactor_token" => %{"malformed" => true}}}

    failed =
      browser(:post, pending)
      |> fetch_flash()
      |> Map.replace!(:body_params, malformed)
      |> Map.replace!(:params, malformed)
      |> PhilomenaWeb.Session.TotpController.call(:create)

    assert redirected_to(failed) == "/"
    refute get_session(failed, :workspace_session)
    refute browser(:get, get_session(done)).assigns.workspace_authenticated?
  end

  defp plain_browser(method, session) do
    build_conn(method, "/")
    |> Map.replace!(:secret_key_base, @endpoint.config(:secret_key_base))
    |> put_private(:phoenix_endpoint, @endpoint)
    |> assign(:fingerprint, "d0123456789abcd")
    |> init_test_session(session)
  end

  defp browser(method, session),
    do: method |> plain_browser(session) |> UserAuth.fetch_current_user(:workspace)

  defp action(action, method, params, session) do
    method
    |> browser(session)
    |> Map.replace!(:params, params)
    |> WorkspaceController.call(action)
  end

  defp start_flow(key, session \\ %{}) do
    stub_provider(key, nil, nil)
    conn = action(:request, :post, %{}, session)
    uri = conn |> redirected_to() |> URI.parse()
    assert uri.host == "accounts.google.com"
    query = URI.decode_query(uri.query)
    flow = get_session(conn, :workspace_flow)
    assert query["scope"] == "openid email"
    assert query["redirect_uri"] == "https://marefairdev.org/fairbooru/auth/google/callback"
    assert query["code_challenge_method"] == "S256"
    assert query["state"] == flow.state and query["nonce"] == flow.nonce

    assert query["code_challenge"] ==
             Base.url_encode64(:crypto.hash(:sha256, flow.code_verifier), padding: false)

    {get_session(conn), %{"code" => "synthetic-code", "state" => flow.state}}
  end

  defp stub_callback(key, session, changes, valid_signature? \\ true) do
    flow = session["workspace_flow"]
    now = System.system_time(:second)

    claims =
      Map.merge(
        %{
          "iss" => @issuer,
          "aud" => "synthetic-client",
          "sub" => @subject,
          "email" => @email,
          "email_verified" => true,
          "hd" => @domain,
          "nonce" => flow.nonce,
          "iat" => now,
          "exp" => now + 2400
        },
        changes
      )

    header = encode(%{"alg" => "RS256", "kid" => "test"})
    signed = header <> "." <> encode(claims)
    signature = if valid_signature?, do: :public_key.sign(signed, :sha256, key), else: <<0::2048>>
    jwt = signed <> "." <> Base.url_encode64(signature, padding: false)
    stub_provider(key, jwt, flow.code_verifier)
  end

  defp encode(data), do: data |> JSON.encode!() |> Base.url_encode64(padding: false)

  defp stub_provider(key, jwt, verifier) do
    Req.Test.stub(Workspace, fn conn ->
      case {conn.method, conn.host, conn.request_path} do
        {"GET", "accounts.google.com", "/.well-known/openid-configuration"} ->
          Req.Test.json(conn, %{
            issuer: @issuer,
            authorization_endpoint: @issuer <> "/authorize",
            token_endpoint: "https://provider.example.test/token",
            jwks_uri: "https://provider.example.test/keys"
          })

        {"POST", "provider.example.test", "/token"} when not is_nil(jwt) ->
          {:ok, body, conn} = Plug.Conn.read_body(conn)
          assert URI.decode_query(body)["code_verifier"] == verifier
          Req.Test.json(conn, %{access_token: "unused", id_token: jwt})

        {"GET", "provider.example.test", "/keys"} when not is_nil(jwt) ->
          n = key |> elem(2) |> :binary.encode_unsigned() |> Base.url_encode64(padding: false)
          e = key |> elem(3) |> :binary.encode_unsigned() |> Base.url_encode64(padding: false)
          Req.Test.json(conn, %{keys: [%{kty: "RSA", kid: "test", n: n, e: e}]})
      end
    end)
  end
end
