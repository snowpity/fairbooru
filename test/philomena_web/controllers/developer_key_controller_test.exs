defmodule PhilomenaWeb.DeveloperKeyControllerTest do
  use PhilomenaWeb.ConnCase, async: false
  @endpoint PhilomenaWeb.Endpoint

  import Philomena.AttributionFixtures
  import Philomena.UsersFixtures

  alias Philomena.Archive.{DeveloperKeys, Grants}
  alias Philomena.Users

  @path "/account/developer"

  setup do
    old = Application.get_env(:philomena, :art_access, false)
    Application.put_env(:philomena, :art_access, true)
    on_exit(fn -> Application.put_env(:philomena, :art_access, old) end)
    %{actor: workspace_actor(confirmed_user_fixture())}
  end

  test "developer navigation keeps the key link and uses tag search for visibility", %{
    conn: conn,
    actor: actor
  } do
    developer_access(91)
    body = session(conn, actor, :developer) |> get("/images") |> html_response(200)
    refute body =~ "Unpublished"
    assert body =~ "Tags or private"
    assert body =~ ~s(href="/account/developer")
    assert body =~ "Developer portal"
    refute body =~ "Include private"
    refute body =~ ~s(href="/images/new")
    refute body =~ ~s(href="/archive/actions")
  end

  test "an Art lead searches by visibility tag and can edit ordinary tags on the image", %{
    conn: conn,
    actor: actor
  } do
    Req.Test.stub(Grants, fn conn ->
      all = ~w(view_private create_asset edit_tags publish_asset delete_asset)
      Req.Test.json(conn, %{active: true, version: 91, grants: all})
    end)

    lead = session(conn, actor, :workspace)
    image = Philomena.ImagesFixtures.image_fixture(tags: "poster, safe, moon")
    body = get(lead, "/search", %{"q" => "[private], poster"}) |> html_response(200)
    assert body =~ ~s(href="/images/#{image.id}")
    assert body =~ ~s(data-visibility="private")
    assert body =~ ~s(href="/images/new")
    refute body =~ ~s(href="/account/developer")
    refute body =~ "Include private"
    refute body =~ "mf-scope"

    detail = get(lead, "/images/#{image.id}") |> html_response(200)
    assert detail =~ ~s(href="/search?q=private&amp;scope=all")
    refute detail =~ "[private]"
    assert detail =~ ~s(href="/search?q=poster&amp;scope=all")
    assert detail =~ ~s(action="/images/#{image.id}/tags")
    assert detail =~ ~s(name="image[old_tag_input]")
    assert detail =~ ~s(name="image[tag_input]")
    assert detail =~ "Save tags"

    published = get(lead, "/images", %{"q" => "[public], poster"}) |> html_response(200)
    refute published =~ ~s(href="/images/#{image.id}")
  end

  test "authenticated developers can issue, replace and revoke their own key", %{
    conn: conn,
    actor: actor
  } do
    signed = session(conn, actor, :developer)
    developer_access(91)
    assert html_response(get(signed, @path), 200) =~ "Generate API key"
    issued = post(signed, @path, %{"user_id" => "999"})
    assert get_resp_header(issued, "cache-control") == ["private, no-store"]
    html = html_response(issued, 200)
    assert html =~ "/api/developer/images"
    [[token]] = Regex.scan(~r/fbdev_[a-zA-Z0-9_-]{43}/, html)
    assert html =~ ~s(value="#{token}")
    assert {:ok, developer, 91} = DeveloperKeys.authenticate(token)
    assert developer.id == actor.user.id
    status = html_response(get(signed, @path), 200)
    refute status =~ token
    assert status =~ "Replace key"
    assert status =~ "Revoke key"
    replacement = html_response(post(signed, @path), 200)
    [new_token] = Regex.run(~r/fbdev_[a-zA-Z0-9_-]{43}/, replacement)
    assert :error = DeveloperKeys.authenticate(token)
    assert {:ok, _, 91} = DeveloperKeys.authenticate(new_token)
    assert redirected_to(delete(signed, @path)) == @path
    assert :error = DeveloperKeys.authenticate(new_token)
    assert html_response(get(signed, @path), 200) =~ "Generate API key"
  end

  test "the portal documents the mounted APIs without trusting the request host", %{
    conn: conn,
    actor: actor
  } do
    developer_access(91)
    signed = session(conn, actor, :developer)
    page = get(%{signed | host: "example.org"}, @path) |> html_response(200)
    assert page =~ "<title>Developer portal | Fairbooru</title>"
    assert page =~ ~s(data-root="https://dev.fairbooru.org")
    refute page =~ "https://example.org/api/"

    for section <- ~w(developer-key-panel quick-start endpoints examples responses errors) do
      assert page =~ ~s(href="##{section}")
      assert page =~ ~s(id="#{section}")
    end

    for path <- ~w(/api/developer/images /api/developer/images/{id}/download
                   /api/developer/assets/{reference} /api/v1/json/search/images
                   /api/v1/json/images/{id} /api/v1/assets/{reference}/download
                   /api/developer/assets/210/download?v=2) do
      assert page =~ path
    end

    for example <- ~w(preview.mjs publish.mts batch.mjs FAIRBOORU_API_KEY Retry-After) do
      assert page =~ example
    end
  end

  test "My account surfaces the portal for a developer signed in through Art", %{
    conn: conn,
    actor: actor
  } do
    Req.Test.stub(Grants, fn conn ->
      case conn.request_path do
        "/internal/fairbooru/v2/grants/resolve" ->
          Req.Test.json(conn, %{
            active: true,
            version: 91,
            grants: ~w(view_private create_asset edit_tags)
          })

        "/internal/fairbooru/v2/developers/resolve" ->
          Req.Test.json(conn, %{active: true, version: 52, grants: ["view_private"]})
      end
    end)

    signed = session(conn, actor, :workspace)
    assert html_response(get(signed, "/account"), 200) =~ ~s(href="/account/developer")
    assert html_response(get(signed, @path), 200) =~ "Generate API key"
  end

  test "both key writes require CSRF protection", %{conn: conn, actor: actor} do
    signed = session(conn, actor, :developer) |> put_private(:plug_skip_csrf_protection, false)
    assert_error_sent 403, fn -> post(signed, @path) end
    assert_error_sent 403, fn -> delete(signed, @path) end
  end

  test "anonymous visitors, old sessions and Art leads without a grant cannot manage keys", %{
    conn: conn,
    actor: actor
  } do
    developer_access(92)

    for denied <- [conn, session(conn, actor, :developer)] do
      assert get(denied, @path).status == 403
      assert post(denied, @path).status == 403
      assert delete(denied, @path).status == 403
    end

    Req.Test.stub(Grants, fn conn ->
      case conn.request_path do
        "/internal/fairbooru/v2/grants/resolve" ->
          all = ~w(view_private create_asset edit_tags publish_asset delete_asset)
          Req.Test.json(conn, %{active: true, version: 91, grants: all})

        "/internal/fairbooru/v2/developers/resolve" ->
          Req.Test.json(conn, %{active: false, version: 0, grants: []})
      end
    end)

    lead = session(conn, actor, :workspace)
    refute html_response(get(lead, "/account"), 200) =~ ~s(href="/account/developer")
    assert get(lead, @path).status == 403
    assert post(lead, @path).status == 403
    assert delete(lead, @path).status == 403
  end

  test "a developer must complete any required second factor before issuing a key", %{conn: conn} do
    developer_access(91)
    signed = session(conn, workspace_actor(totp_user_fixture()), :developer)
    assert redirected_to(post(signed, @path)) == "/sessions/totp/new"
  end

  defp developer_access(version) do
    Req.Test.stub(Grants, fn conn ->
      assert conn.request_path == "/internal/fairbooru/v2/developers/resolve"
      Req.Test.json(conn, %{active: true, version: version, grants: ["view_private"]})
    end)
  end

  defp session(conn, actor, kind) do
    init_test_session(conn, %{
      workspace_session: %{
        token: Users.generate_workspace_session_token(actor.user),
        subject: actor.workspace_subject,
        domain: "workspace.example.test",
        expires_at: System.system_time(:second) + 600,
        kind: kind,
        version: 91
      }
    })
  end
end
