defmodule PhilomenaMedia.ObjectKeyTest do
  use ExUnit.Case, async: false

  import Plug.Conn

  alias PhilomenaMedia.{ArchiveObject, Objects}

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
    path = URI.parse(url).path
    send(opts[:owner], {:s3, method, String.trim_trailing(path, "/"), IO.iodata_to_binary(body)})

    case {method, Path.basename(path)} do
      {:put, "unavailable.png"} ->
        {:ok, %{status_code: 403, headers: [], body: "<Error><Code>AccessDenied</Code></Error>"}}

      _ ->
        respond(method, path, url, body, headers, opts)
    end
  end

  defp respond(method, path, url, body, headers, opts) do
    case {method, path} do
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
