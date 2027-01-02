defmodule PhilomenaWeb.DeveloperImageControllerTest do
  use PhilomenaWeb.ConnCase, async: false
  @endpoint PhilomenaWeb.Endpoint

  import Ecto.Changeset, only: [change: 2]
  import Philomena.AttributionFixtures
  import Philomena.ImagesFixtures
  import Philomena.UsersFixtures
  alias Philomena.Archive.{DeveloperKeys, Grants}
  alias Philomena.ImageHides.ImageHide
  alias Philomena.Images.Asset
  alias Philomena.Repo
  alias PhilomenaMedia.ArchiveObject

  @path "/api/developer/images"

  setup %{conn: conn} do
    old = Application.get_env(:philomena, :art_access, false)
    Application.put_env(:philomena, :art_access, true)
    on_exit(fn -> Application.put_env(:philomena, :art_access, old) end)
    actor = workspace_actor(confirmed_user_fixture())
    image = image_fixture(visibility: "private", image_name: "staff.png")
    decision(true, 90, ["view_private"])
    {:ok, token} = DeveloperKeys.create_key(actor)
    %{key: token, api: bearer(conn, token), actor: actor, image: image}
  end

  test "existing and new eligible artwork is listed without private submission metadata", ctx do
    %{image: image, api: api, actor: actor} = ctx
    image_fixture(approved: false)
    image_fixture(hidden_from_users: true)
    image_fixture(archive_deleted_at: DateTime.utc_now(:second))
    image_fixture(duplicate_id: image.id)
    hidden = image_fixture()
    Repo.insert!(%ImageHide{user_id: actor.user.id, image_id: hidden.id})
    listing = get(api, @path)
    assert get_resp_header(listing, "cache-control") == ["private, no-store"]
    assert %{"images" => [data], "total" => 1} = json_response(listing, 200)
    assert data["id"] == image.id
    assert data["visibility"] == "private"
    assert data["download"] == "#{@path}/#{image.id}/download"
    assert Enum.sort(Map.keys(data)) == ~w(download height id mime_type tags visibility width)
    assert %{"image" => ^data} = json_response(get(api, "#{@path}/#{image.id}"), 200)
    new = image_fixture(visibility: "private")

    assert %{"images" => [latest], "total" => 2} =
             json_response(get(api, @path, %{"per_page" => "1", "q" => "[private]"}), 200)

    assert latest["id"] == new.id
    assert get(api, "#{@path}/#{hidden.id}").status == 404
    assert get(api, "#{@path}/#{hidden.id}/download").status == 404
    assert get(api, @path, %{"q" => "safe, -file_name:staff.png"}).status == 400
    assert get(api, @path, %{"per_page" => "101"}).status == 400
  end

  test "only the developer bearer key grants access and it cannot write or upgrade the public API",
       ctx do
    %{conn: conn, key: key, api: api, actor: actor, image: image} = ctx
    assert get(conn, @path).status == 401
    assert get(conn, @path, %{"key" => key}).status == 401
    assert get(api, @path, %{"key" => "other"}).status == 401
    assert get(bearer(conn, actor.user.authentication_token), @path).status == 401
    assert get(api, "/api/v1/json/images/#{image.id}").status == 403
    assert get(api, "/images/#{image.id}").status == 404
    assert get(api, PhilomenaWeb.ImageView.pretty_url(image, true, true)).status == 404
    assert post(api, @path).status == 404

    assert patch(api, "/images/#{image.id}/tags", %{"image" => %{"tag_input" => "poster"}}).status ==
             403
  end

  test "a direct download uses the private file path and rechecks every grant", %{
    api: api,
    image: image
  } do
    path = "#{@path}/#{image.id}/download"

    Req.Test.stub(ArchiveObject, fn conn ->
      assert String.ends_with?(conn.request_path, "/#{image.id}/full.png")
      conn = put_resp_header(conn, "etag", ~s("test-object"))

      case conn.method do
        "HEAD" ->
          conn |> put_resp_header("content-length", "3") |> send_resp(200, "")

        "GET" ->
          assert ["bytes=0-2"] == get_req_header(conn, "range")
          conn |> put_resp_header("content-range", "bytes 0-2/3") |> send_resp(206, "abc")
      end
    end)

    result = get(api, path)
    assert response(result, 200) == "abc"
    assert get_resp_header(result, "content-disposition") == ["attachment"]
    assert get_resp_header(result, "cache-control") == ["private, no-store"]
    assert head(api, path).status == 200
    Req.Test.stub(ArchiveObject, fn _ -> flunk("denied requests must not contact storage") end)

    for {active, version, grants} <- [
          {false, 0, []},
          {true, 91, ["view_private"]},
          {true, 90, ["view_private", "publish_asset"]}
        ] do
      decision(active, version, grants)
      assert get(api, @path).status == 401
      assert get(api, path).status == 401
    end

    Req.Test.stub(Grants, &send_resp(&1, 503, ""))
    assert get(api, path).status == 401
  end

  describe "stable asset references" do
    setup %{image: image} do
      asset = Repo.insert!(%Asset{id: image.id, name: "welcome-banner"})
      image = Repo.update!(change(image, asset_id: asset.id, visibility: "public"))
      latest = image_fixture(asset_id: asset.id, asset_version: 2, review_state: "needs_tagging")
      asset = Repo.update!(change(asset, public_id: image.id, latest_id: latest.id))
      %{image: image, asset: asset, latest: latest}
    end

    test "API responses identify only the requested version and provide a pinned download", ctx do
      %{api: api, conn: conn, image: first, asset: asset, latest: latest} = ctx
      public = "/api/v1/assets/#{asset.id}"
      preview = "/api/developer/assets/#{asset.id}"

      for {client, base, expected} <- [{conn, public, first}, {api, preview, latest}] do
        %{"image" => data} = json_response(get(client, base), 200)
        assert data["id"] == expected.id

        assert data["asset"] == %{
                 "id" => asset.id,
                 "name" => asset.name,
                 "version" => expected.asset_version,
                 "download" => "#{base}/download?v=#{expected.asset_version}"
               }

        by_name = String.replace_suffix(base, "#{asset.id}", asset.name)
        assert %{"image" => ^data} = json_response(get(client, by_name), 200)

        assert %{"image" => %{"asset" => %{"version" => 1}}} =
                 json_response(get(client, by_name <> "?v=1"), 200)
      end

      assert %{"total" => 1, "images" => [%{"asset" => %{"version" => 2}}]} =
               json_response(get(api, @path), 200)

      assert %{"total" => 1, "images" => [%{"asset" => %{"version" => 1}}]} =
               json_response(get(conn, "/api/v1/json/search/images"), 200)

      assert get(conn, preview).status == 401
      assert get(api, public).status == 403
      assert get(conn, public <> "?v=2").status == 404
      assert get(conn, public <> "?v=").status == 404
      assert get(api, preview <> "?v[]=1").status == 404
      assert get(api, preview <> "?v=99").status == 404
    end

    test "downloads support ranges and HEAD and check the selected version before storage", ctx do
      %{conn: conn, api: api, asset: asset, image: first, latest: latest} = ctx
      public = "/api/v1/assets/#{asset.name}/download"
      preview = "/api/developer/assets/#{asset.id}/download"

      for {client, path, expected} <-
            [{conn, public, first}, {api, preview, latest}, {api, preview <> "?v=1", first}] do
        Req.Test.stub(ArchiveObject, fn req ->
          assert String.ends_with?(req.request_path, "/#{expected.id}/full.png")
          req = put_resp_header(req, "etag", ~s("test-object"))

          case req.method do
            "HEAD" ->
              req |> put_resp_header("content-length", "3") |> send_resp(200, "")

            "GET" ->
              assert ["bytes=0-1"] == get_req_header(req, "range")
              req |> put_resp_header("content-range", "bytes 0-1/3") |> send_resp(206, "ab")
          end
        end)

        assert head(client, path).status == 200
        response = client |> put_req_header("range", "bytes=0-1") |> get(path)
        assert response(response, 206) == "ab"
        assert get_resp_header(response, "content-disposition") == ["attachment"]
        assert get_resp_header(response, "cache-control") == ["private, no-store"]
      end

      Req.Test.stub(ArchiveObject, fn _ -> flunk("denied requests must not contact storage") end)
      assert get(conn, public <> "?v=2").status == 404
      assert head(conn, public <> "?v=2").status == 404
      assert get(api, preview <> "?v=3").status == 404
      Repo.update!(change(first, visibility: "private"))
      assert get(conn, public).status == 404
      assert get(conn, public <> "?v=1").status == 404
      decision(false, 0, [])
      assert get(api, preview).status == 401
    end
  end

  defp bearer(conn, token), do: put_req_header(conn, "authorization", "Bearer " <> token)

  defp decision(active, version, grants) do
    Req.Test.stub(Grants, fn conn ->
      assert conn.request_path == "/internal/fairbooru/v2/developers/resolve"
      Req.Test.json(conn, %{active: active, version: version, grants: grants})
    end)
  end
end
