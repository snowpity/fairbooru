defmodule PhilomenaMedia.ObjectKeyTest do
  use ExUnit.Case, async: false

  import Plug.Conn

  alias Philomena.Images.{Image, Thumbnailer}
  alias PhilomenaMedia.{ArchiveObject, Objects}
  alias PhilomenaMedia.Objects.Multipart

  @behaviour ExAws.Request.HttpClient

  @fixture Path.absname("test/support/fixtures/files/upload-test.png")
  @key "images/2026/12/14/5/full.png"
  @copy "images/2026/12/14/5-abc/full.png"
  @etag ~s("test-version")

  setup do
    opts = [
      host: "storage.invalid",
      scheme: "https://",
      port: 443,
      region: "auto",
      access_key_id: "synthetic-key",
      secret_access_key: "synthetic-secret",
      http_client: __MODULE__,
      http_opts: [owner: self()],
      retries: [max_attempts: 1, base_backoff_in_ms: 10, max_backoff_in_ms: 10]
    ]

    put_config(:s3_primary_bucket, "primary")
    put_config(:s3_secondary_bucket, "replica")
    put_config(:s3_primary_options, opts)
    put_config(:s3_secondary_options, opts)
    put_config(:s3_object_prefix, "fairbooru-dev")
    :ok
  end

  test "uploads, copies and deletes use one prefix on both backends" do
    bytes = File.read!(@fixture)

    assert :ok = Objects.upload(@key, @fixture)
    assert :ok = Objects.copy(@key, @copy)
    assert :ok = Objects.delete(@key)
    assert :ok = Objects.delete_multiple([@key, @copy])

    expected = Enum.sort(["fairbooru-dev/#{@key}", "fairbooru-dev/#{@copy}"])

    for bucket <- ["primary", "replica"] do
      root = "/#{bucket}"
      source = "/#{bucket}/fairbooru-dev/#{@key}"
      destination = "/#{bucket}/fairbooru-dev/#{@copy}"

      assert_received {:s3, :put, ^source, ^bytes}
      assert_received {:s3, :get, ^source, _}
      assert_received {:s3, :put, ^destination, ^bytes}
      assert_received {:s3, :delete, ^source, _}
      assert_received {:s3, :post, ^root, xml}

      keys = for [_, key] <- Regex.scan(~r|<Key>([^<]+)</Key>|, xml), do: key
      assert Enum.sort(keys) == expected
    end

    refute_received {:s3, _, _, _}
  end

  test "a rejected upload reaches the retry loop instead of reporting success" do
    assert_raise RuntimeError, "Object upload failed on every storage backend", fn ->
      Objects.upload("unavailable.png", @fixture)
    end

    for bucket <- ["primary", "replica"] do
      key = "/#{bucket}/fairbooru-dev/unavailable.png"
      assert_received {:s3, :put, ^key, _}
    end
  end

  test "a partial copy of the last version preserves all source objects" do
    put_config(:image_file_root, "images")

    image = %Image{
      created_at: ~U[2026-12-14 00:00:00Z],
      id: 5,
      image_width: 60,
      image_height: 60,
      image_format: "png",
      image_mime_type: "image/png"
    }

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        assert_raise RuntimeError, "Object copy failed on a storage backend", fn ->
          Thumbnailer.hide_thumbnails(image, "hidden-key")
        end
      end)

    refute log =~ "hidden-key"

    for bucket <- ["primary", "replica"], name <- ["thumb_tiny.png", "full.png"] do
      path = "/#{bucket}/fairbooru-dev/images/2026/12/14/5-hidden-key/#{name}"
      assert_received {:s3, :put, ^path, _}
    end

    refute_received {:s3, :delete, _, _}
    refute_received {:s3, :post, _, _}
  end

  test "ordinary uploads still tolerate a failed replica" do
    assert :ok = Objects.upload("images/2026/12/14/5-hidden-key/full.png", @fixture)
  end

  test "large originals use bounded, ordered, signed parts on both backends" do
    file = large_original()
    assert :ok = Objects.upload("large.png", file)
    part_size = Multipart.part_size()

    for bucket <- ["primary", "replica"] do
      path = "/#{bucket}/fairbooru-dev/large.png"
      assert_received {:start, ^path, "image/png"}
      assert_received {:part, ^path, "1", ^part_size}
      assert_received {:part, ^path, "2", 5}
      assert_received {:finish, ^path, body}
      assert body =~ ~r/<PartNumber>1<.*part1.*<PartNumber>2<.*part2/
    end

    refute_received {:abort, _}
  end

  test "failed parts and completion errors abort the transfer and fail the upload" do
    put_config(:s3_secondary_bucket, nil)
    file = large_original()

    for key <- ["bad-part.png", "bad-final.png"] do
      assert_raise RuntimeError, "Object upload failed on every storage backend", fn ->
        Objects.upload(key, file)
      end

      path = "/primary/fairbooru-dev/#{key}"
      assert_received {:abort, ^path}
    end

    refute_received {:finish, "/primary/fairbooru-dev/bad-part.png", _}
  end

  test "the configured Req client streams into a fresh file on replica fallback" do
    for backend <- [:s3_primary_options, :s3_secondary_options] do
      options = Application.fetch_env!(:philomena, backend)

      put_config(
        backend,
        Keyword.merge(options,
          http_client: ExAws.Request.Req,
          http_opts: [plug: {Req.Test, __MODULE__}]
        )
      )
    end

    Req.Test.stub(__MODULE__, fn conn ->
      assert ["AWS4-HMAC-SHA256 " <> _] = get_req_header(conn, "authorization")

      case conn.request_path do
        "/primary/fairbooru-dev/" <> _ ->
          conn |> put_resp_header("content-length", "100") |> send_resp(200, "incomplete primary")

        "/replica/fairbooru-dev/" <> _ ->
          conn |> put_resp_header("content-length", "4") |> send_resp(200, "good")
      end
    end)

    file = Briefly.create!()
    assert :ok = Objects.download_file(@key, file)
    assert File.read!(file) == "good"
  end

  test "production reads and local reads retain the expected layout on replica fallback" do
    file = Briefly.create!()

    for {prefix, physical} <- [{"fairbooru-prod", "fairbooru-prod/#{@key}"}, {nil, @key}] do
      Application.put_env(:philomena, :s3_object_prefix, prefix)
      assert :ok = Objects.download_file(@key, file)
      assert File.read!(file) == File.read!(@fixture)

      for bucket <- ["primary", "replica"] do
        path = "/#{bucket}/#{physical}"
        assert_received {:s3, :get, ^path, _}
      end
    end

    refute_received {:s3, _, _, _}
  end

  test "archive HEAD and range requests sign the same primary key and retain the logical key" do
    Application.put_env(:philomena, :s3_object_prefix, "fairbooru-prod")

    Req.Test.stub(ArchiveObject, fn conn ->
      assert conn.request_path == "/primary/fairbooru-prod/#{@key}"
      assert ["AWS4-HMAC-SHA256 " <> _] = get_req_header(conn, "authorization")
      conn = put_resp_header(conn, "etag", @etag)

      case conn.method do
        "HEAD" ->
          conn |> put_resp_header("content-length", "4") |> send_resp(200, "")

        "GET" ->
          assert ["bytes=1-2"] == get_req_header(conn, "range")
          assert [@etag] == get_req_header(conn, "if-match")
          conn |> put_resp_header("content-range", "bytes 1-2/4") |> send_resp(206, "bc")
      end
    end)

    assert {:ok, %{key: @key} = object} = ArchiveObject.stat(@key)
    assert {:ok, "bc", 3} = ArchiveObject.read(object, 1, 2)
  end

  test "invalid paths and namespace settings never reach storage" do
    Req.Test.stub(ArchiveObject, fn _conn -> flunk("unexpected archive request") end)

    for key <- [
          "",
          "/absolute",
          "C:/absolute",
          "images\\file",
          "images/../file",
          "images/./file",
          "images//file",
          "images/%2e%2e/file",
          "fairbooru-dev/#{@key}",
          "fairbooru-prod/#{@key}",
          "fairbooru-staging/#{@key}"
        ] do
      assert :error = ArchiveObject.stat(key)
      assert :error = ArchiveObject.read(%{key: key, etag: @etag, size: 1}, 0, 0)
      assert_raise ArgumentError, ~r/invalid object key/, fn -> Objects.delete(key) end
    end

    assert_raise ArgumentError, ~r/invalid object key/, fn -> Objects.copy(@key, "../file") end

    assert_raise ArgumentError, ~r/invalid object key/, fn ->
      Objects.delete_multiple([@key, "fairbooru-prod/#{@key}"])
    end

    for prefix <- ["", "fairbooru-dev/", "fairbooru-test"] do
      Application.put_env(:philomena, :s3_object_prefix, prefix)
      assert :error = ArchiveObject.stat(@key)
      assert_raise ArgumentError, ~r/invalid object key/, fn -> Objects.delete(@key) end
    end

    refute_received {:s3, _, _, _}
  end

  # Capture the signed requests from both Task.async_stream workers. A missing
  # primary object forces the ordinary download and copy paths to use the replica.
  @impl true
  def request(method, url, body, headers, opts) do
    %{path: path, query: query} = URI.parse(url)

    if query && Path.basename(path) in ["large.png", "bad-part.png", "bad-final.png"] do
      multipart(method, path, URI.decode_query(query), body, Map.new(headers), opts[:owner])
    else
      ordinary(method, url, path, body, headers, opts)
    end
  end

  defp ordinary(method, url, path, body, headers, opts) do
    send(opts[:owner], {:s3, method, String.trim_trailing(path, "/"), IO.iodata_to_binary(body)})

    case {method, Path.basename(path)} do
      {:put, "unavailable.png"} ->
        {:ok, %{status_code: 403, headers: [], body: "<Error><Code>AccessDenied</Code></Error>"}}

      _ ->
        respond(method, path, url, body, headers, opts)
    end
  end

  defp multipart(method, path, params, body, headers, owner) do
    assert "AWS4-HMAC-SHA256 " <> _ = headers["Authorization"]

    case {method, params} do
      {:post, %{"uploads" => _}} ->
        send(owner, {:start, path, headers["content-type"]})

        success(
          "<InitiateMultipartUploadResult><UploadId>test</UploadId></InitiateMultipartUploadResult>"
        )

      {:put, %{"uploadId" => "test", "partNumber" => index}} ->
        send(owner, {:part, path, index, byte_size(body)})

        if Path.basename(path) == "bad-part.png" do
          {:ok,
           %{status_code: 403, headers: [], body: "<Error><Code>AccessDenied</Code></Error>"}}
        else
          success("", [{"ETag", ~s("part#{index}")}])
        end

      {:post, %{"uploadId" => "test"}} ->
        send(owner, {:finish, path, body})

        if Path.basename(path) == "bad-final.png" do
          success("<Error><Code>InternalError</Code></Error>")
        else
          success(
            "<CompleteMultipartUploadResult><ETag>final</ETag></CompleteMultipartUploadResult>"
          )
        end

      {:delete, %{"uploadId" => "test"}} ->
        send(owner, {:abort, path})
        success("")
    end
  end

  defp success(body, headers \\ []), do: {:ok, %{status_code: 200, headers: headers, body: body}}

  defp large_original do
    path = Briefly.create!(extname: ".png")

    File.open!(path, [:write, :binary], fn io ->
      :ok = IO.binwrite(io, File.read!(@fixture))
      :ok = :file.pwrite(io, Multipart.part_size(), "final")
    end)

    path
  end

  defp respond(method, path, url, body, headers, opts) do
    case {method, path} do
      {:put, "/replica/fairbooru-dev/images/2026/12/14/5-hidden-key/full.png"} ->
        {:ok, %{status_code: 503, headers: [], body: "<Error><Code>SlowDown</Code></Error>"}}

      {:get, "/primary/" <> _} ->
        {:ok, %{status_code: 404, headers: [], body: "<Error><Code>NoSuchKey</Code></Error>"}}

      {:get, _} ->
        {:ok, %{status_code: 200, headers: [], body: File.read!(@fixture)}}

      {:post, _} ->
        {:ok, %{status_code: 200, headers: [], body: "<DeleteResult/>"}}

      _ ->
        Philomena.ExAwsHttpClientStub.request(method, url, body, headers, opts)
    end
  end

  defp put_config(key, value) do
    previous = Application.fetch_env(:philomena, key)

    on_exit(fn ->
      case previous do
        {:ok, original} -> Application.put_env(:philomena, key, original)
        :error -> Application.delete_env(:philomena, key)
      end
    end)

    Application.put_env(:philomena, key, value)
  end
end
