defmodule PhilomenaWeb.ImportCreditControllerTest do
  use PhilomenaWeb.ConnCase, async: false
  @endpoint PhilomenaWeb.Endpoint

  import Philomena.AttributionFixtures
  import Philomena.ImagesFixtures
  import Philomena.UsersFixtures

  alias Philomena.Archive.{DeveloperKeys, Grants}
  alias Philomena.Images.ImportCredit

  @private_source "https://internal.example.test/brief"
  @credit %ImportCredit{
    provider: "derpibooru",
    post_url: "https://derpibooru.org/images/960000002",
    artists: ["sample", "example & co"],
    sources: ["https://artist.example.test/post?id=55"]
  }

  test "published image pages and public image responses show reviewed credit only", %{conn: conn} do
    image =
      image_fixture(visibility: "public", import_credit: @credit, sources: [@private_source])

    body = html_response(get(conn, "/images/#{image.id}"), 200)
    assert body =~ "Art by sample, example &amp; co"
    assert body =~ ~s(href="#{@credit.post_url}")
    assert body =~ ~s(href="#{hd(@credit.sources)}")
    refute body =~ @private_source

    detail = json_response(get(conn, "/api/v1/json/images/#{image.id}"), 200)["image"]
    [listed] = json_response(get(conn, "/api/v1/json/search/images"), 200)["images"]
    assert_credit(detail)
    assert_credit(listed)

    normal = image_fixture(visibility: "public", sources: [@private_source])
    ordinary = json_response(get(conn, "/api/v1/json/images/#{normal.id}"), 200)["image"]
    refute Map.has_key?(ordinary, "credit")
    refute html_response(get(conn, "/images/#{normal.id}"), 200) =~ "mf-import-credit"
  end

  test "private credits require a current developer grant on the developer API", %{conn: conn} do
    old = Application.get_env(:philomena, :art_access, false)
    Application.put_env(:philomena, :art_access, true)
    on_exit(fn -> Application.put_env(:philomena, :art_access, old) end)

    image = image_fixture(import_credit: @credit, sources: [@private_source])
    path = "/api/developer/images/#{image.id}"
    assert get(conn, path).status == 401
    assert get(conn, "/images/#{image.id}").status == 404
    assert get(conn, "/api/v1/json/images/#{image.id}").status == 404
    assert %{"images" => []} = json_response(get(conn, "/api/v1/json/search/images"), 200)

    Req.Test.stub(Grants, fn request ->
      Req.Test.json(request, %{active: true, version: 1, grants: ["view_private"]})
    end)

    {:ok, key} = DeveloperKeys.create_key(workspace_actor(confirmed_user_fixture()))
    api = put_req_header(conn, "authorization", "Bearer " <> key)
    assert_credit(json_response(get(api, path), 200)["image"])
    [listed] = json_response(get(api, "/api/developer/images"), 200)["images"]
    assert_credit(listed)

    Req.Test.stub(Grants, fn request ->
      Req.Test.json(request, %{active: false, version: 0, grants: []})
    end)

    assert get(api, path).status == 401
  end

  defp assert_credit(image) do
    assert image["credit"] == %{
             "provider" => @credit.provider,
             "post_url" => @credit.post_url,
             "artists" => @credit.artists,
             "sources" => @credit.sources
           }

    refute Map.has_key?(image, "source_url")
    refute Map.has_key?(image, "source_urls")
    refute JSON.encode!(image) =~ @private_source
  end
end
