defmodule PhilomenaWeb.ArchiveAccessPageTest do
  use PhilomenaWeb.ConnCase, async: false
  @endpoint PhilomenaWeb.Endpoint

  import Philomena.AttributionFixtures
  import Philomena.ImagesFixtures
  import Philomena.UsersFixtures

  alias Philomena.Archive.Grants
  alias Philomena.{Users, Workspace}

  setup %{conn: conn} do
    configure(:art_access, true)
    %{browser: put_req_header(conn, "accept", "text/html,application/xhtml+xml,*/*;q=0.8")}
  end

  test "a protected browser destination offers the corresponding sign-in link", %{
    browser: browser
  } do
    for {path, destination} <- [
          {"/account/developer", "developer"},
          {"/images/new", "upload"},
          {"/images/new?from=booru", "import"},
          {"/archive/actions", "actions"}
        ] do
      result = get(browser, path)
      page = html_response(result, 403)
      assert page =~ ~s(href="/sessions/new?next=#{destination}")
      assert page =~ ~s(href="/images")
      assert get_resp_header(result, "cache-control") == ["private, no-store"]
      assert get_resp_header(result, "referrer-policy") == ["no-referrer"]
    end
  end

  test "programmatic requests keep their status and plain response", %{conn: conn} do
    for accept <- ["*/*", "application/json", "application/json, text/html;q=0.0"] do
      client = put_req_header(conn, "accept", accept)
      assert text_response(get(client, "/account/developer"), 403) == "Developer access required."
      assert response(get(client, "/account/binding"), 401) == ""
    end
  end

  test "expired key actions send a browser back to the read-only page after sign-in", %{
    browser: browser
  } do
    for conn <- [post(browser, "/account/developer"), delete(browser, "/account/developer")] do
      assert html_response(conn, 403) =~ ~s(href="/sessions/new?next=developer")
    end

    page =
      get(browser, "/sessions/new", %{
        "next" => "developer",
        "q" => %{"nested" => "value"},
        "scope" => ["all"]
      })

    assert html_response(page, 200) =~ "Developer sign-in"
  end

  test "the developer prompt never forwards query credentials or arbitrary destinations", %{
    browser: browser
  } do
    page =
      browser
      |> get("/account/developer", %{
        "key" => "synthetic-key",
        "next" => "https://outside.example.test/",
        "code" => "synthetic-code"
      })
      |> html_response(403)

    assert page =~ "Sign in to manage your API key"
    assert page =~ ~s(href="/sessions/new?next=developer")
    refute page =~ "synthetic-key"
    refute page =~ "synthetic-code"
    refute page =~ "outside.example.test"
    refute page =~ "Generate API key"
  end

  test "account links prompt guests and render an account for signed-in Workspace staff", %{
    browser: browser
  } do
    actor = workspace_actor(confirmed_user_fixture())
    signed = session(browser, actor)
    staff_access()

    for path <- ["/account", "/profile"] do
      assert html_response(get(browser, path), 401) =~ "/sessions/new"
      result = get(signed, path)
      assert html_response(result, 200) =~ "My account"
      assert get_resp_header(result, "cache-control") == ["private, no-store"]
    end

    assert redirected_to(get(signed, "/account/binding")) == "/account"

    json = put_req_header(signed, "accept", "application/json")
    reference = get(json, "/account/binding", %{"subject" => "someone-else"})

    assert json_response(reference, 200) == %{
             "issuer" => Workspace.issuer(),
             "subject" => actor.workspace_subject
           }

    assert response(
             get(put_req_header(browser, "accept", "application/json"), "/account/binding"),
             401
           ) == ""
  end

  test "Art staff without developer access get guidance instead of key controls", %{
    browser: browser
  } do
    actor = workspace_actor(confirmed_user_fixture())
    staff_access()
    signed = session(browser, actor)
    page = html_response(get(signed, "/account/developer"), 403)
    refute page =~ "Sign in to manage your API key"
    refute page =~ "Generate API key"
    refute page =~ actor.workspace_subject
    assert page =~ ~s(href="/images")
  end

  test "an expired appointment cannot render an account and pending TOTP still gates access", %{
    browser: browser
  } do
    actor = workspace_actor(totp_user_fixture())
    staff_access()
    assert redirected_to(get(session(browser, actor), "/account")) == "/sessions/totp/new"
    expired = session(browser, actor, 3)
    page = html_response(get(expired, "/account"), 401)
    refute page =~ actor.workspace_subject
    refute page =~ actor.user.email
  end

  test "denied and missing images share a generic recovery page", %{browser: browser} do
    private = image_fixture(description: "Unreleased artwork", tags: "secret-only, safe")

    hidden =
      image_fixture(visibility: "public", hidden_from_users: true, description: "Hidden art")

    for id <- [private.id, hidden.id, 2_147_483_647, "not-an-id"] do
      page = html_response(get(browser, "/images/#{id}"), 404)
      assert page =~ "Page unavailable"
      assert page =~ "/sessions/new"
      if is_integer(id), do: assert(page =~ ~s(href="/sessions/new?next=image-#{id}"))
      refute page =~ "Unreleased artwork"
      refute page =~ "Hidden art"
      refute page =~ "secret-only"
      refute page =~ "Make public"
    end
  end

  test "unknown pages, invalid rules and malformed searches have usable HTML", %{browser: browser} do
    for path <- ["/rules/not-a-rule", "/missing/shared/link"] do
      assert html_response(get(browser, path), 404) =~ ~s(href="/images")
    end

    for query <- [
          %{"q" => "file_name:staff.png"},
          %{"q" => %{"nested" => "value"}},
          %{"scope" => ["all"]}
        ] do
      assert html_response(get(browser, "/search", query), 400) =~ ~s(href="/images")
    end
  end

  test "browser Accept headers do not turn API errors, theme JSON or media into pages", %{
    browser: browser
  } do
    private = image_fixture()

    assert %{"error" => "Not found"} =
             json_response(get(browser, "/api/v1/json/images/#{private.id}"), 404)

    assert is_map(json_response(get(browser, "/themes"), 200))
    denied = get(browser, "/api/developer/images")
    assert response(denied, 401) == ""
    assert get_resp_header(denied, "www-authenticate") == [~s(Bearer realm="Fairbooru")]
    assert response(get(browser, "/img/view/2026/1/1/#{private.id}.png"), 404) == ""
    assert response(get(browser, "/api/unknown/path"), 404) == ""
    assert response(post(browser, "/api/v1/json/images", %{}), 404) == ""
  end

  test "links include a trusted external mount once and reject an untrusted prefix", %{
    browser: browser
  } do
    proxy = {172, 29, 244, 2}
    configure(:fairbooru_base_path, "/fairbooru")
    configure(:fairbooru_trusted_proxy_ip, proxy)
    untrusted = put_req_header(browser, "x-forwarded-prefix", "/fairbooru")
    assert response(get(untrusted, "/account/developer"), 404) == ""
    trusted = %{untrusted | remote_ip: proxy}
    page = html_response(get(trusted, "/account/developer"), 403)
    assert page =~ ~s(href="/fairbooru/sessions/new?next=developer")
    assert page =~ ~s(href="/fairbooru/images")
    refute page =~ "/fairbooru/fairbooru/"
  end

  defp session(conn, actor, version \\ 4) do
    init_test_session(conn, %{
      workspace_session: %{
        token: Users.generate_workspace_session_token(actor.user),
        subject: actor.workspace_subject,
        domain: "workspace.example.test",
        expires_at: System.system_time(:second) + 600,
        kind: :workspace,
        version: version
      }
    })
  end

  defp staff_access do
    Req.Test.stub(Grants, fn conn ->
      case conn.request_path do
        "/internal/fairbooru/v2/grants/resolve" ->
          Req.Test.json(conn, %{
            active: true,
            version: 4,
            grants: ~w(view_private create_asset edit_tags)
          })

        "/internal/fairbooru/v2/developers/resolve" ->
          Req.Test.json(conn, %{active: false, version: 0, grants: []})
      end
    end)
  end

  defp configure(key, value) do
    old = Application.fetch_env(:philomena, key)
    Application.put_env(:philomena, key, value)

    on_exit(fn ->
      case old do
        {:ok, old_value} -> Application.put_env(:philomena, key, old_value)
        :error -> Application.delete_env(:philomena, key)
      end
    end)
  end
end
