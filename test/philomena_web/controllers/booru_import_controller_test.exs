defmodule PhilomenaWeb.BooruImportControllerTest do
  use PhilomenaWeb.ConnCase, async: false
  @endpoint PhilomenaWeb.Endpoint

  import Philomena.AsyncUpload
  import Philomena.AttributionFixtures
  import Philomena.UsersFixtures

  alias Philomena.Archive.Grants
  alias Philomena.Images.Image
  alias Philomena.Volunteers.Account
  alias Philomena.{Repo, Users}
  alias PhilomenaProxy.Http

  @png File.read!("test/support/fixtures/files/upload-test.png")
  @url "https://derpibooru.org/images/42"
  @preview "/images/import/preview"
  @confirm "/images/import"

  setup %{conn: conn} do
    previous = Application.get_env(:philomena, :art_access, false)
    Application.put_env(:philomena, :art_access, true)
    on_exit(fn -> Application.put_env(:philomena, :art_access, previous) end)
    {signed, user} = sign_in(conn)
    allow(["create_asset"])
    %{signed: signed, user: user}
  end

  defp sign_in(conn) do
    user = confirmed_user_fixture()

    account =
      Repo.insert!(%Account{
        subject: Ecto.UUID.generate(),
        email: user.email,
        user_id: user.id,
        version: 1
      })

    for action <- [:booru_preview, :booru_download, :image_create],
        do: track_rate_limit(actor(user), action)

    session = %{
      subject: account.subject,
      version: 1,
      token: Users.generate_volunteer_session_token(user),
      expires_at: System.system_time(:second) + 600
    }

    {init_test_session(conn, %{volunteer_session: session}), user}
  end

  defp allow(grants) do
    Req.Test.stub(Grants, &Req.Test.json(&1, %{active: true, version: 1, grants: grants}))
  end

  defp source(overrides \\ %{}) do
    image =
      Map.merge(
        %{
          id: 42,
          format: "png",
          processed: true,
          thumbnails_generated: true,
          spoilered: false,
          hidden_from_users: false,
          width: 100,
          height: 100,
          tags: ["safe", "oc:example", "artist:sample", "[public]", "poster", "poster"],
          source_urls: ["https://example.org/post"],
          description: "<em>Moon</em>",
          representations: %{
            full: "https://derpicdn.net/img/view/2026/1/1/42.png",
            thumb: "https://derpicdn.net/img/2026/1/1/42/thumb.png"
          }
        },
        overrides
      )

    owner = self()

    Req.Test.stub(Http, fn conn ->
      send(owner, {:source, conn.request_path})

      case conn.request_path do
        "/api/v1/json/images/42" ->
          Req.Test.json(conn, %{image: image})

        path when path in ["/img/view/2026/1/1/42.png", "/img/2026/1/1/42/thumb.png"] ->
          conn |> put_resp_content_type("image/png") |> send_resp(200, @png)
      end
    end)
  end

  defp preview(conn, publisher? \\ false) do
    source()
    result = post(conn, @preview, %{"import" => %{"url" => @url <> "?q=unrelated"}})
    html = html_response(result, 200)
    assert html =~ "data:image/png;base64,"
    assert html =~ "artist:sample"
    assert html =~ "oc:example"
    assert html =~ "https://example.org/post"
    assert html =~ "https://derpibooru.org/images/42"
    assert html =~ "&lt;em&gt;Moon&lt;/em&gt;"
    assert html =~ "I have permission"
    assert html =~ "Submit privately"

    if publisher? do
      assert html =~ ~s(name="import[submission_visibility]")
      assert html =~ ~s(name="import[confirm_public]")
      assert html =~ ~r/<input(?=[^>]*value="private")[^>]*\bchecked\b/
      refute html =~ ~r/<input(?=[^>]*value="public")[^>]*\bchecked\b/
    else
      refute html =~ ~s(name="import[confirm_public]")
      refute html =~ ~s(name="import[submission_visibility]")
    end

    refute html =~ "[public]"
    refute html =~ "unrelated"
    assert_received {:source, "/api/v1/json/images/42"}
    assert_received {:source, "/img/2026/1/1/42/thumb.png"}
    refute_received {:source, _}
    result.assigns.data.token
  end

  defp submit(conn, token, edits \\ %{}) do
    fields = %{
      "token" => token,
      "permission" => "true",
      "tag_input" => "safe, artist:sample, oc:example, moon",
      "description" => "Revised caption",
      "visibility" => "public",
      "sources" => [%{"source" => "https://private.example.test/"}],
      "import_credit" => %{"artists" => ["forged"]},
      "full_url" => "https://untrusted.example.test/"
    }

    post(conn, @confirm, %{"import" => Map.merge(fields, edits)})
  end

  test "the mounted volunteer flow confirms reviewed data and stores one private file", %{
    signed: conn,
    user: user
  } do
    allow_async_uploads()
    assert html_response(get(conn, "/images/new"), 200) =~ "Upload a file"
    assert html_response(get(conn, "/images/new?from=booru"), 200) =~ "Fetch artwork"
    token = preview(conn)
    assert Repo.aggregate(Image, :count) == 0
    receipt = html_response(submit(conn, token), 200)
    assert receipt =~ "Submission received."
    refute receipt =~ "Revised caption"
    assert_received {:source, "/api/v1/json/images/42"}
    assert_received {:source, "/img/view/2026/1/1/42.png"}
    await_async_upload()

    [image] = Repo.all(Image) |> Repo.preload([:tags, :sources])
    assert image.user_id == user.id
    assert image.visibility == "private"
    assert image.description == "Revised caption"
    assert image.sources == []
    assert image.import_credit.artists == ["sample"]
    assert image.import_credit.sources == ["https://example.org/post"]
    assert image.import_credit.post_url == @url

    assert Enum.sort(Enum.map(image.tags, & &1.name)) == [
             "artist:sample",
             "moon",
             "oc:example",
             "safe"
           ]

    assert get(conn, "/images/#{image.id}").status == 404
    response = html_response(submit(conn, token), 422)
    refute response =~ "/images/#{image.id}\""
    assert Repo.aggregate(Image, :count) == 1
  end

  test "a publisher can confirm a reviewed import and open the public image immediately", %{
    signed: conn,
    conn: guest
  } do
    allow_async_uploads()
    allow(["create_asset", "publish_asset"])
    token = preview(conn, true)
    attrs = %{"submission_visibility" => "public", "confirm_public" => "true"}

    response = submit(conn, token, attrs)
    await_async_upload()
    image = Repo.one!(Image)
    assert redirected_to(response, 303) == "/images/#{image.id}"
    assert image.visibility == "public"
    assert image.import_credit.post_url == @url
    assert image.import_credit.artists == ["sample"]
    assert_received {:source, "/api/v1/json/images/42"}
    assert_received {:source, "/img/view/2026/1/1/42.png"}
    refute_received {:source, _}
    assert html_response(get(guest, "/images/#{image.id}"), 200) =~ "Revised caption"
  end

  test "publishing a reviewed import requires current permission and both confirmations", %{
    signed: conn
  } do
    allow(["create_asset", "publish_asset"])
    token = preview(conn, true)
    public = %{"submission_visibility" => "public"}
    confirmed = Map.put(public, "confirm_public", "true")

    assert submit(conn, token, public).status == 422
    assert submit(conn, token, Map.put(confirmed, "permission", "false")).status == 422
    allow(["create_asset"])
    assert submit(conn, token, confirmed).status == 403
    refute_received {:source, _}
    refute Repo.exists?(Image)
  end

  test "no outbound calls without the grant, including when revoked after review", %{
    conn: guest,
    signed: conn
  } do
    assert post(guest, @preview, %{"import" => %{"url" => @url}}).status == 403
    token = preview(conn)
    allow(["view_private"])
    assert post(conn, @preview, %{"import" => %{"url" => @url}}).status == 403
    assert submit(conn, token).status == 403
    refute_received {:source, _}
    assert Repo.aggregate(Image, :count) == 0
  end

  test "consent, tags, invalid tokens and other accounts cannot trigger a download", %{
    signed: conn,
    conn: guest
  } do
    token = preview(conn)
    {other, _} = sign_in(guest)

    for {who, value, edits, hint} <- [
          {conn, token, %{"permission" => "false"}, "Confirm that"},
          {conn, token, %{"tag_input" => "poster, moon, draft"}, "valid rating"},
          {conn, token, %{"tag_input" => "safe, poster, [private]"}, "visibility labels"},
          {conn, token, %{"tag_input" => "safe, poster, moon"}, "original artist tags"},
          {conn, token <> "x", %{}, "no longer valid"},
          {other, token, %{}, "no longer valid"}
        ] do
      html = html_response(submit(who, value, edits), 422)
      assert html =~ hint
      assert html =~ "Revised caption"
    end

    refute_received {:source, _}
    assert Repo.aggregate(Image, :count) == 0
  end

  test "oversized review fields are rejected without rendering a draft", %{signed: conn} do
    token = preview(conn)
    fields = %{"tag_input" => String.duplicate("extra,", 6000) <> "last"}
    assert html_response(submit(conn, token, fields), 422) =~ "too long"
    html = html_response(submit(conn, token <> "x", fields), 422)
    refute html =~ "extra,extra,"
    refute_received {:source, _}
  end

  test "review cannot remove the edit tag used for artist restrictions", %{signed: conn} do
    source(%{tags: ["artist:sample", "safe", "edit", "moon"]})
    response = post(conn, @preview, %{"import" => %{"url" => @url}})
    assert_received {:source, "/api/v1/json/images/42"}
    assert_received {:source, "/img/2026/1/1/42/thumb.png"}
    assert html_response(submit(conn, response.assigns.data.token), 422) =~ "edit tag"
    refute_received {:source, _}
  end

  test "a changed or hidden post never reaches file intake", %{signed: conn} do
    token = preview(conn)
    source(%{tags: ["safe", "moon", "different"]})
    assert html_response(submit(conn, token), 422) =~ "source changed"
    source(%{hidden_from_users: true})
    assert html_response(submit(conn, token), 422) =~ "unavailable"
    refute_received {:source, "/img/view/2026/1/1/42.png"}
    assert Repo.aggregate(Image, :count) == 0
  end

  test "invalid links and busy importers display a usable retry form", %{signed: conn, user: user} do
    assert html_response(
             post(conn, @preview, %{"import" => %{"url" => "https://example.org/42"}}),
             422
           ) =~ "Paste a Derpibooru"

    exceed_rate_limit(actor(user), :booru_preview)

    assert html_response(post(conn, @preview, %{"import" => %{"url" => @url}}), 429) =~
             "Too many requests"
  end
end
