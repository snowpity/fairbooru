defmodule PhilomenaWeb.ArchiveMediaControllerTest do
  use PhilomenaWeb.ConnCase, async: true
  @endpoint PhilomenaWeb.Endpoint

  import ExUnit.CaptureLog
  import Philomena.AttributionFixtures, only: [actor: 0, actor: 1]
  import Philomena.ImagesFixtures
  import Philomena.UsersFixtures

  alias Philomena.Archive.Grants
  alias Philomena.Filters.{Filter, ImageFilter}
  alias Philomena.ImageHides.ImageHide
  alias Philomena.Repo
  alias PhilomenaMedia.ArchiveObject
  alias PhilomenaWeb.{ArchiveMediaController, ArchiveMediaMethodPlug, ImageView}

  @etag ~s("synthetic-v1")
  @body <<0, 1, 200, 201, 202, 255>>

  setup do
    image = image_fixture(visibility: "public", image_width: 800, image_height: 600)
    %{image: image}
  end

  test "view, download and thumbnail serve their selected representation", %{image: image} do
    for {path, leaf, disposition} <- [
          {ImageView.pretty_url(image, true, false), "full.png", "inline"},
          {ImageView.pretty_url(image, false, true), "full.png", "attachment"},
          {ImageView.thumb_url(image, false, :thumb), "thumb.png", "inline"}
        ] do
      stub_origin(image, leaf, @body)
      conn = request("GET", path)
      assert response(conn, 200) == @body
      assert get_resp_header(conn, "content-disposition") == [disposition]
      assert get_resp_header(conn, "content-type") == ["image/png"]
      assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
      assert get_resp_header(conn, "cross-origin-resource-policy") == ["same-origin"]
      assert get_resp_header(conn, "location") == []
      assert get_resp_header(conn, "set-cookie") == []
      assert_no_store(conn)
    end
  end

  test "media URLs carry one external prefix that the proxy strips before routing", %{
    image: image
  } do
    conn = Map.put(Plug.Test.conn(:get, "/"), :script_name, ["fairbooru"])
    url = ImageView.pretty_url(image, true, false, conn)
    assert String.starts_with?(url, "/fairbooru/img/view/")

    stub_origin(image, "full.png", @body)
    internal_path = String.replace_prefix(url, "/fairbooru", "")
    assert response(request("GET", internal_path), 200) == @body
  end

  test "routed HEAD ignores Range and reads only object metadata", %{conn: conn, image: image} do
    stub_origin(image, "full.png", @body)

    conn =
      conn
      |> put_req_header("range", "bytes=1-3")
      |> head(ImageView.pretty_url(image, true, false))

    assert response(conn, 200) == ""
    assert get_resp_header(conn, "accept-ranges") == ["bytes"]
    assert get_resp_header(conn, "content-length") == ["6"]
    assert get_resp_header(conn, "content-range") == []
    assert_received {:origin, "HEAD", []}
    refute_received {:origin, "GET", _}
    assert_no_store(conn)
  end

  test "bounded, open and suffix ranges return exact bytes; invalid ranges never GET", %{
    image: image
  } do
    stub_origin(image, "full.png", @body)
    path = ImageView.pretty_url(image, true, false)

    for {range, first, last} <- [{"1-3", 1, 3}, {"3-", 3, 5}, {"-2", 4, 5}, {"4-999", 4, 5}] do
      conn = request("GET", path, [{"range", "bytes=#{range}"}])
      assert response(conn, 206) == binary_part(@body, first, last - first + 1)
      assert get_resp_header(conn, "content-range") == ["bytes #{first}-#{last}/6"]
      assert_received {:origin, "GET", [_]}
      assert_no_store(conn)
    end

    for range <- ["6-", "3-1", "-0", "0-1,4-5", "x-y"] do
      conn = request("GET", path, [{"range", "bytes=#{range}"}])
      assert response(conn, 416) == ""
      assert get_resp_header(conn, "content-range") == ["bytes */6"]
      refute_received {:origin, "GET", _}
      assert_no_store(conn)
    end

    conn = request("GET", path, [{"range", "bytes=1-3"}, {"if-range", ~s("stale")}])
    assert response(conn, 200) == @body
    assert get_resp_header(conn, "content-range") == []
  end

  test "large GET consists of bounded, ETag-pinned S3 Range requests", %{image: image} do
    bytes = :binary.copy(<<201>>, 1_048_576) <> <<17, 18>>
    stub_origin(image, "full.png", bytes)
    conn = request("GET", ImageView.pretty_url(image, true, false))
    assert response(conn, 200) == bytes
    assert_received {:origin, "GET", ["bytes=0-1048575"]}
    assert_received {:origin, "GET", ["bytes=1048576-1048577"]}
    refute_received {:origin, "GET", _}
  end

  test "a stalled HEAD and a transient range error recover without changing the version", %{
    image: image
  } do
    path = ImageView.pretty_url(image, true, false)

    Req.Test.expect(ArchiveObject, fn conn ->
      assert conn.method == "HEAD"
      Req.Test.transport_error(conn, :timeout)
    end)

    Req.Test.expect(ArchiveObject, &metadata(&1, 6))

    Req.Test.expect(ArchiveObject, fn conn ->
      assert conn.method == "GET"
      assert [@etag] == get_req_header(conn, "if-match")
      assert ["bytes=1-3"] == get_req_header(conn, "range")
      send_resp(conn, 503, "private provider response")
    end)

    stub_origin(image, "full.png", @body)

    logs =
      capture_log(fn ->
        conn = request("GET", path, [{"range", "bytes=1-3"}])
        assert response(conn, 206) == binary_part(@body, 1, 3)
        assert_received {:origin, "GET", ["bytes=1-3"]}
        refute_received {:origin, _, _}
      end)

    assert logs =~ "method=head transient=timeout attempt=1"
    assert logs =~ "method=get transient=503 attempt=1"
    refute logs =~ "full.png"
    refute logs =~ "AWS4-HMAC-SHA256"
    refute logs =~ "private provider response"
  end

  test "only the failed chunk is retried after streaming starts", %{image: image} do
    bytes = :binary.copy("a", 1_048_576) <> "bc"
    Req.Test.expect(ArchiveObject, &metadata(&1, byte_size(bytes)))

    Req.Test.expect(ArchiveObject, fn conn ->
      assert ["bytes=0-1048575"] == get_req_header(conn, "range")

      conn
      |> put_resp_header("etag", @etag)
      |> put_resp_header("content-range", "bytes 0-1048575/1048578")
      |> send_resp(206, binary_part(bytes, 0, 1_048_576))
    end)

    Req.Test.expect(ArchiveObject, fn conn ->
      assert ["bytes=1048576-1048577"] == get_req_header(conn, "range")
      assert [@etag] == get_req_header(conn, "if-match")
      Req.Test.transport_error(conn, :closed)
    end)

    stub_origin(image, "full.png", bytes)

    capture_log(fn ->
      conn = request("GET", ImageView.pretty_url(image, true, false))
      assert response(conn, 200) == bytes
      assert_received {:origin, "GET", ["bytes=1048576-1048577"]}
      refute_received {:origin, _, _}
    end)
  end

  test "exhausted transient reads return an empty, uncacheable 503 before headers", %{
    image: image
  } do
    path = ImageView.thumb_url(image, false, :thumb)

    for method <- ["HEAD", "GET"] do
      if method == "GET", do: Req.Test.expect(ArchiveObject, &metadata(&1, 6))

      Req.Test.expect(ArchiveObject, 2, fn conn ->
        assert conn.method == method
        Req.Test.transport_error(conn, :timeout)
      end)

      logs =
        capture_log(fn ->
          conn = request(method, path, [{"range", "bytes=1-3"}])
          assert response(conn, 503) == ""
          assert get_resp_header(conn, "retry-after") == ["5"]
          assert get_resp_header(conn, "content-range") == []
          assert get_resp_header(conn, "content-disposition") == []
          assert get_resp_header(conn, "etag") == []
          assert_no_store(conn)
        end)

      Req.Test.verify!(ArchiveObject)
      assert logs =~ "transient=timeout attempt=2"
      refute logs =~ "thumb.png"
    end
  end

  @tag capture_log: true
  test "backoff, genuine misses and version conflicts never trigger a second read", %{
    image: image
  } do
    path = ImageView.pretty_url(image, true, false)

    for {origin, status} <- [{429, 503}, {403, 404}, {404, 404}, {412, 404}] do
      Req.Test.expect(ArchiveObject, &metadata(&1, 6))

      Req.Test.expect(ArchiveObject, fn conn ->
        conn = if origin == 429, do: put_resp_header(conn, "retry-after", "3600"), else: conn
        send_resp(conn, origin, "provider details")
      end)

      assert response(request("GET", path), status) == ""
      Req.Test.verify!(ArchiveObject)
    end
  end

  test "an origin that ignores Range cannot send whole-object bytes", %{image: image} do
    Req.Test.stub(ArchiveObject, fn conn ->
      case conn.method do
        "HEAD" -> metadata(conn, byte_size(@body))
        "GET" -> send_resp(conn, 200, @body)
      end
    end)

    conn = request("GET", ImageView.thumb_url(image, false, :thumb), [{"range", "bytes=1-2"}])
    assert response(conn, 404) == ""
    assert get_resp_header(conn, "content-range") == []
    assert_no_store(conn)
  end

  test "the signed-request HTTP transport stops oversized bodies even on a 200" do
    Req.Test.stub(ArchiveObject, &send_resp(&1, 200, :binary.copy("x", 1_048_577)))

    assert {:error, _} =
             ArchiveObject.HTTP.request(:get, "https://synthetic.invalid/object", "", [], [])
  end

  test "unpublishing denies existing thumbnail and pretty URLs before origin reads", %{
    image: image
  } do
    thumb = ImageView.thumb_url(image, false, :thumb)
    stub_origin(image, "thumb.png", @body)
    assert response(request("GET", thumb), 200) == @body
    assert_received {:origin, "HEAD", []}
    assert_received {:origin, "GET", [_]}

    image |> Ecto.Changeset.change(visibility: "private") |> Repo.update!()

    for {method, path} <- [
          {"HEAD", thumb},
          {"GET", ImageView.pretty_url(image, false, true)},
          {"GET", ImageView.pretty_url(image, true, false)}
        ] do
      conn = request(method, path, [{"range", "bytes=0-0"}])
      assert response(conn, 404) == ""
      assert get_resp_header(conn, "content-range") == []
      assert_no_store(conn)
    end

    refute_received {:origin, _, _}
  end

  test "a revoked private grant denies the same URL on its next request", %{image: image} do
    image |> Ecto.Changeset.change(visibility: "private") |> Repo.update!()
    sub = "synthetic-media-viewer"

    user =
      confirmed_user_fixture() |> Ecto.Changeset.change(google_subject: sub) |> Repo.update!()

    member = %{actor(user) | workspace_subject: sub}
    path = ImageView.pretty_url(image, true, false)
    stub_origin(image, "full.png", @body)
    Req.Test.expect(Grants, fn conn -> Req.Test.json(conn, %{grants: ["view_private"]}) end)
    assert response(request("GET", path, [], member), 200) == @body
    assert_received {:origin, "HEAD", []}
    assert_received {:origin, "GET", [_]}

    Req.Test.expect(Grants, fn conn -> Req.Test.json(conn, %{grants: []}) end)
    conn = request("GET", path, [{"range", "bytes=0-0"}], member)
    assert response(conn, 404) == ""
    assert_no_store(conn)
    refute_received {:origin, _, _}
  end

  test "viewer hides and effective tag filters reach the byte boundary", %{image: image} do
    member = actor(confirmed_user_fixture())
    path = ImageView.thumb_url(image, false, :thumb)
    Repo.insert!(%ImageHide{user_id: member.user.id, image_id: image.id})
    assert response(request("HEAD", path, [], member), 404) == ""

    viewer = actor()
    filter = %Filter{hidden_tag_ids: Enum.map(image.tags, & &1.id)}
    viewer = %{viewer | image_filter: ImageFilter.compile(viewer, filter, nil)}
    assert response(request("GET", path, [{"range", "bytes=0-0"}], viewer), 404) == ""
  end

  test "hidden rows, wrong dates and unknown filenames never touch storage", %{image: image} do
    full = ImageView.thumb_url(image, false, :full)

    for path <- [
          String.replace(full, "/#{image.created_at.year}/", "/1900/"),
          String.replace(full, "/#{image.id}/full", "/#{image.id}-abcdef012345/full"),
          String.replace(full, "full.png", "notes.png"),
          String.replace(full, "full.png", "full.svg")
        ] do
      assert response(request("GET", path), 404) == ""
    end

    image |> Ecto.Changeset.change(hidden_from_users: true) |> Repo.update!()
    conn = request("HEAD", full)
    assert response(conn, 404) == ""
    assert_no_store(conn)
  end

  test "raw SVG is attachment-only, including on legacy view URLs" do
    image =
      image_fixture(visibility: "public", image_format: "svg", image_mime_type: "image/svg+xml")

    stub_origin(image, "full.svg", "synthetic SVG bytes")
    path = ImageView.pretty_url(image, true, true) |> String.replace("/download/", "/view/")
    conn = request("GET", path)
    assert response(conn, 200) == "synthetic SVG bytes"
    assert get_resp_header(conn, "content-disposition") == ["attachment"]
    assert get_resp_header(conn, "content-type") == ["application/octet-stream"]
    assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
    assert get_resp_header(conn, "content-security-policy") == ["sandbox; default-src 'none'"]
  end

  defp request(method, url, headers \\ [], actor \\ actor()) do
    filter = actor.image_filter || ImageFilter.compile(actor, nil, nil)

    conn =
      method
      |> Plug.Test.conn(url)
      |> ArchiveMediaMethodPlug.call([])
      |> Plug.Head.call([])
      |> assign(:actor, %{actor | image_filter: filter})

    conn = Enum.reduce(headers, conn, fn {k, v}, conn -> put_req_header(conn, k, v) end)
    ["img" | segments] = conn.path_info
    ArchiveMediaController.show(conn, %{"path" => segments})
  end

  defp assert_no_store(conn) do
    assert Enum.join(get_resp_header(conn, "cache-control"), ",") =~ "no-store"
  end

  defp stub_origin(image, leaf, bytes) do
    owner = self()
    %{year: y, month: m, day: d} = image.created_at
    root = Application.fetch_env!(:philomena, :image_file_root)
    suffix = "/#{root}/#{y}/#{m}/#{d}/#{image.id}/#{leaf}"

    Req.Test.stub(ArchiveObject, fn conn ->
      assert String.ends_with?(conn.request_path, suffix)
      assert ["AWS4-HMAC-SHA256 " <> _] = get_req_header(conn, "authorization")
      range = get_req_header(conn, "range")
      send(owner, {:origin, conn.method, range})

      case conn.method do
        "HEAD" ->
          assert range == []
          metadata(conn, byte_size(bytes))

        "GET" ->
          assert [@etag] == get_req_header(conn, "if-match")
          ["bytes=" <> bounds] = range
          [first, last] = bounds |> String.split("-") |> Enum.map(&String.to_integer/1)
          part = binary_part(bytes, first, last - first + 1)

          conn
          |> put_resp_header("etag", @etag)
          |> put_resp_header("content-range", "bytes #{bounds}/#{byte_size(bytes)}")
          |> send_resp(206, part)
      end
    end)
  end

  defp metadata(conn, size) do
    conn
    |> put_resp_header("content-length", Integer.to_string(size))
    |> put_resp_header("etag", @etag)
    |> send_resp(200, "")
  end
end
