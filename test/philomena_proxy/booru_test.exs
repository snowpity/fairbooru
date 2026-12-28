defmodule PhilomenaProxy.BooruTest do
  use ExUnit.Case, async: true

  import Plug.Conn
  alias PhilomenaProxy.{Booru, Http}

  @png File.read!("test/support/fixtures/files/upload-test.png")
  @thumb "https://derpicdn.net/img/2026/1/2/42/thumb.png"
  @full "https://derpicdn.net/img/view/2026/1/2/42.png"
  @post %{
    id: 42,
    hidden_from_users: false,
    processed: true,
    thumbnails_generated: true,
    spoilered: false,
    width: 512,
    height: 512,
    format: "png",
    tags: ["safe", "artist:example", "oc:sample"],
    description: "Moon poster",
    source_urls: ["https://example.org/art"],
    representations: %{full: @full, thumb: @thumb}
  }

  setup do
    prefix = "booru:test:#{inspect(self())}:"

    keys =
      Enum.map(
        ["paused", "requests", "https://derpibooru.org/api/v1/json/images/42", @thumb],
        &(prefix <> &1)
      )

    on_exit(fn -> Redix.command!(:redix, ["DEL" | keys]) end)
    :ok
  end

  test "extract only an ID from a trusted image page or short link" do
    for url <- [
          "https://derpibooru.org/42",
          "https://derpibooru.org/images/42/?q=example#comments",
          " https://www.derpibooru.org/images/42 "
        ] do
      assert {:ok, 42} = Booru.parse(url)
    end

    for url <- [
          "http://derpibooru.org/images/42",
          "https://derpibooru.org.example.org/images/42",
          "https://derpibooru.org@other.example/42",
          "https://other.example@derpibooru.org/42",
          "https://derpibooru.org:8000/42",
          "https://derpibooru.org/images/0",
          "https://derpibooru.org/images/2147483648",
          "https://derpibooru.org/images/42/other",
          "https://derpibooru.org/images/42%2Fother",
          "https://derpibooru.org/search?q=poster",
          @full,
          nil
        ] do
      assert {:error, :invalid_url} = Booru.parse(url)
    end
  end

  test "anonymous metadata, bounded data preview and streamed upload use the approved hosts" do
    Req.Test.stub(Http, fn conn ->
      assert conn.method == "GET"
      assert conn.scheme == :https
      assert conn.query_string == ""
      assert get_req_header(conn, "authorization") == []
      assert get_req_header(conn, "cookie") == []

      case {conn.host, conn.request_path} do
        {"derpibooru.org", "/api/v1/json/images/42"} ->
          Req.Test.json(conn, %{image: @post})

        {"derpicdn.net", "/img/2026/1/2/42/thumb.png"} ->
          conn |> put_resp_content_type("image/png") |> send_resp(200, @png)

        {"derpicdn.net", "/img/view/2026/1/2/42.png"} ->
          <<part::binary-size(2), rest::binary>> = @png
          conn = conn |> put_resp_content_type("image/png") |> send_chunked(200)
          {:ok, conn} = chunk(conn, part)
          {:ok, conn} = chunk(conn, rest)
          conn
      end
    end)

    assert {:ok, post} = Booru.fetch(42)
    assert post.id == 42
    assert post.provider == "derpibooru"
    assert post.post_url == "https://derpibooru.org/images/42"
    assert post.tags == Enum.sort(@post.tags)
    assert post.source_urls == @post.source_urls
    assert post.description == @post.description
    assert {:ok, "data:image/png;base64," <> encoded} = Booru.thumbnail(post)
    assert Base.decode64!(encoded) == @png

    assert {:ok, %PhilomenaMedia.Upload{filename: "derpibooru-42.png", path: path}} =
             Booru.download(post)

    assert File.read!(path) == @png
  end

  test "cached previews revalidate at confirmation and keep the legacy primary source" do
    original = Map.merge(@post, %{source_urls: [], source_url: "https://example.org/source"})

    Req.Test.stub(Http, fn conn ->
      send(self(), :fetched)

      post =
        if get_req_header(conn, "cache-control") == ["no-cache"],
          do: %{original | description: "Edited"},
          else: original

      conn
      |> put_resp_header("cache-control", "public, max-age=30")
      |> Req.Test.json(%{image: post})
    end)

    assert {:ok, first} = Booru.fetch(42)
    assert first.source_urls == ["https://example.org/source"]
    assert_received :fetched
    assert {:ok, ^first} = Booru.fetch(42)
    refute_received :fetched
    assert {:ok, updated} = Booru.fetch(42, refresh: true)
    assert_received :fetched
    refute first.version == updated.version
  end

  test "unavailable, filtered, unfinished and malformed metadata never results in a file request" do
    for {changes, expected} <- [
          {%{hidden_from_users: true}, :unavailable},
          {%{spoilered: true}, :unavailable},
          {%{duplicate_of: 9}, :merged},
          {%{processed: false}, :not_ready},
          {%{thumbnails_generated: false}, :not_ready},
          {%{size: 131_072_001}, :too_large},
          {%{tags: ["safe", 1]}, :invalid_response},
          {%{id: 41}, :invalid_response},
          {%{format: "gif"}, :unsupported}
        ] do
      Req.Test.stub(Http, fn conn ->
        assert conn.host == "derpibooru.org"
        Req.Test.json(conn, %{image: Map.merge(@post, changes)})
      end)

      assert {:error, ^expected} = Booru.fetch(42)
    end
  end

  test "check CDN host, path and post ID at both network boundaries" do
    Req.Test.stub(Http, fn _ -> flunk("unexpected file fetch") end)

    for url <- [
          "https://example.org/img/view/2026/1/2/42.png",
          "https://derpicdn.net/img/view/2026/1/2/43.png",
          @full <> "?private=example",
          "https://derpicdn.net/img/view/2026/1/2/42.svg",
          "https://derpicdn.net/img/view/2026/1/2/../42.png"
        ] do
      assert {:error, _} = Booru.download(%{id: 42, full_url: url})
      assert {:error, _} = Booru.thumbnail(%{id: 42, thumbnail_url: url})
    end

    Req.Test.stub(Http, fn conn ->
      image = %{@post | representations: %{full: @thumb, thumb: @thumb}}
      Req.Test.json(conn, %{image: image})
    end)

    assert {:error, :unsupported} = Booru.fetch(42)
  end

  test "reject redirects, transport errors, oversized metadata and non-image bodies" do
    Req.Test.stub(Http, fn conn ->
      assert conn.host == "derpibooru.org"
      conn |> put_resp_header("location", "https://example.org/other") |> send_resp(302, "")
    end)

    assert {:error, :unavailable} = Booru.fetch(42)
    Req.Test.stub(Http, &Req.Test.transport_error(&1, :timeout))
    assert {:error, :unavailable} = Booru.fetch(42)

    Req.Test.stub(Http, fn conn ->
      conn |> put_resp_content_type("application/json") |> send_resp(200, "{")
    end)

    assert {:error, :invalid_response} = Booru.fetch(42)
    Req.Test.stub(Http, &send_resp(&1, 200, :binary.copy("a", 1_048_577)))
    assert {:error, :too_large} = Booru.fetch(42)

    Req.Test.stub(Http, fn conn ->
      conn |> put_resp_content_type("image/png") |> send_resp(200, "<html>")
    end)

    assert {:error, :unsupported} = Booru.download(%{id: 42, full_url: @full})
    assert {:error, :unsupported} = Booru.thumbnail(%{id: 42, thumbnail_url: @thumb})
  end

  test "reject compressed responses and truncated or oversized streaming bodies" do
    for {header, value} <- [{"content-encoding", "gzip"}, {"content-length", "123456"}] do
      Req.Test.stub(Http, fn conn ->
        conn
        |> put_resp_content_type("image/png")
        |> put_resp_header(header, value)
        |> send_resp(200, @png)
      end)

      assert {:error, :invalid_response} = Booru.download(%{id: 42, full_url: @full})
    end

    Req.Test.stub(Http, &send_resp(&1, 200, :binary.copy("a", 2_097_153)))
    assert {:error, :too_large} = Booru.thumbnail(%{id: 42, thumbnail_url: @thumb})
  end

  for {code, body, wait} <- [{501, "challenge", 5}, {429, "retry", 60}, {500, "", 900}] do
    test "provider pauses all requests after HTTP #{code}" do
      Req.Test.stub(Http, fn conn ->
        conn = if unquote(code) == 429, do: put_resp_header(conn, "retry-after", "60"), else: conn
        send_resp(conn, unquote(code), unquote(body))
      end)

      assert {:error, :rate_limited} = Booru.fetch(42)
      Req.Test.stub(Http, fn _ -> flunk("called provider while paused") end)
      assert {:error, :rate_limited} = Booru.fetch(43)
      assert {:error, :rate_limited} = Booru.thumbnail(%{id: 42, thumbnail_url: @thumb})

      assert Redix.command!(:redix, ["TTL", "booru:test:#{inspect(self())}:paused"]) in (unquote(
                                                                                           wait
                                                                                         ) - 1)..unquote(
               wait
             )
    end
  end
end
