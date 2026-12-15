defmodule Philomena.Release.DevelopmentStorageTest do
  use ExUnit.Case, async: false

  import Plug.Conn

  alias Philomena.Release
  alias PhilomenaMedia.ArchiveObject

  @options [
    scheme: "http",
    host: "store",
    port: "8080",
    region: "us-east-1",
    access_key_id: "synthetic-key",
    secret_access_key: "synthetic-secret"
  ]
  @etag ~s("synthetic-version")
  @r2 String.duplicate("a", 32) <> ".r2.cloudflarestorage.com"

  setup do
    env =
      Map.new(~w(APP_ORIGIN FAIRBOORU_AZURE_ENVIRONMENT FAIRBOORU_LOCAL_STORAGE), fn key ->
        {key, System.get_env(key)}
      end)

    keys = [:s3_primary_options, :s3_primary_bucket, :s3_object_prefix, :s3_secondary_bucket]
    previous = Map.new(keys, &{&1, Application.fetch_env(:philomena, &1)})

    on_exit(fn ->
      for {key, value} <- env do
        if value, do: System.put_env(key, value), else: System.delete_env(key)
      end

      Enum.each(previous, fn
        {key, {:ok, value}} -> Application.put_env(:philomena, key, value)
        {key, :error} -> Application.delete_env(:philomena, key)
      end)
    end)

    System.put_env("APP_ORIGIN", "https://dev.fairbooru.org")
    Application.put_env(:philomena, :s3_primary_options, @options)
    Application.put_env(:philomena, :s3_primary_bucket, "fairbooru")
    Application.put_env(:philomena, :s3_object_prefix, "fairbooru-dev")
    :ok
  end

  test "production signs two conditional range reads and deletes only its own R2 probe" do
    production()
    stub_store(:normal, @r2, 443)
    assert :ok = Release.verify_production_storage()
    assert_received {:store, "HEAD", path}
    assert path =~ ~r|^/org-private/fairbooru-prod/images/storage-probe/[a-f0-9]{48}/full\.png$|

    for expected <- ~w(PUT HEAD GET GET DELETE HEAD) do
      assert_received {:store, method, ^path}
      assert method == expected
    end

    refute_received {:store, _, _}
  end

  test "production refuses development, disabled and unapproved storage before any request" do
    stub_store(:normal, @r2, 443)

    reject = fn ->
      assert_raise RuntimeError,
                   "Production storage check failed during target validation.",
                   fn ->
                     Release.verify_production_storage()
                   end
    end

    reject.()
    options = production()

    for {key, value} <- [
          {:s3_object_prefix, "fairbooru-dev"},
          {:s3_primary_bucket, "disabled"},
          {:s3_secondary_bucket, "other"},
          {:s3_primary_options, Keyword.put(options, :host, "store")},
          {:s3_primary_options, Keyword.put(options, :host, @r2 <> ".invalid")},
          {:s3_primary_options, Keyword.put(options, :scheme, "http")},
          {:s3_primary_options, Keyword.put(options, :secret_access_key, "disabled")}
        ] do
      previous = Application.get_env(:philomena, key)
      Application.put_env(:philomena, key, value)
      reject.()
      Application.put_env(:philomena, key, previous)
    end

    System.put_env("FAIRBOORU_LOCAL_STORAGE", "true")
    reject.()
    refute_received {:store, _, _}
  end

  defp production do
    System.put_env(%{
      "APP_ORIGIN" => "https://fairbooru.org",
      "FAIRBOORU_AZURE_ENVIRONMENT" => "production",
      "FAIRBOORU_LOCAL_STORAGE" => "false"
    })

    options = Keyword.merge(@options, scheme: "https", host: @r2, port: "443", region: "auto")
    Application.put_env(:philomena, :s3_primary_options, options)
    Application.put_env(:philomena, :s3_primary_bucket, "org-private")
    Application.put_env(:philomena, :s3_object_prefix, "fairbooru-prod")
    Application.delete_env(:philomena, :s3_secondary_bucket)
    options
  end

  test "each run signs all requests and removes only the unique PNG it verified" do
    stub_store(:normal)

    paths =
      for _ <- 1..2 do
        assert :ok = Release.verify_development_storage()
        assert_received {:store, "HEAD", path}
        assert path =~ ~r|^/fairbooru/fairbooru-dev/images/storage-probe/[a-f0-9]{48}/full\.png$|

        for expected <- ~w(PUT HEAD GET GET DELETE HEAD) do
          assert_received {:store, method, ^path}
          assert method == expected
        end

        path
      end

    assert Enum.uniq(paths) == paths
    refute_received {:store, _, _}
  end

  test "wrong origin, namespace, bucket or service address cannot send a request" do
    stub_store(:normal)

    for {key, value} <- [
          {:s3_object_prefix, "fairbooru-prod"},
          {:s3_primary_bucket, "other"},
          {:s3_primary_options, Keyword.put(@options, :host, "external.invalid")},
          {:s3_primary_options, Keyword.put(@options, :port, "80")}
        ] do
      original = Application.fetch_env!(:philomena, key)
      Application.put_env(:philomena, key, value)
      assert_failure("target validation")
      Application.put_env(:philomena, key, original)
    end

    System.put_env("APP_ORIGIN", "https://fairbooru.org")
    assert_failure("target validation")
    refute_received {:store, _, _}
  end

  test "an occupied key cannot be overwritten or deleted" do
    stub_store(:occupied)
    assert_failure("initial absence")
    assert_received {:store, "HEAD", _}
    refute_received {:store, _, _}
  end

  test "a changed ETag fails the check and still cleans up" do
    stub_store(:changed)
    assert_failure("archive read")
    assert_received {:store, "DELETE", _}
  end

  test "corrupt bytes with a matching ETag still fail the check" do
    stub_store(:corrupt)
    assert_failure("archive read")
    assert_received {:store, "DELETE", _}
  end

  test "a lost upload response triggers cleanup without exposing error details" do
    stub_store(:lost)
    assert_failure("upload")
    assert_received {:store, "DELETE", _}
  end

  test "a forbidden response after deletion cannot prove absence" do
    stub_store(:denied)
    assert_failure("cleanup")
    assert_received {:store, "DELETE", _}
  end

  defp assert_failure(stage) do
    assert_raise RuntimeError, "Development storage check failed during #{stage}.", fn ->
      Release.verify_development_storage()
    end
  end

  defp stub_store(mode, host \\ "store", port \\ 8080) do
    owner = self()
    store = start_supervised!({Agent, fn -> :empty end})

    Req.Test.stub(ArchiveObject, fn conn ->
      send(owner, {:store, conn.method, conn.request_path})
      assert conn.host == host
      assert conn.port == port
      assert ["AWS4-HMAC-SHA256 " <> _] = get_req_header(conn, "authorization")
      respond(conn, store, mode)
    end)
  end

  defp respond(%{method: "HEAD"} = conn, store, mode) do
    case Agent.get(store, & &1) do
      :empty when mode == :occupied -> send_resp(conn, 200, "")
      :deleted when mode == :denied -> send_resp(conn, 403, "")
      status when status in [:empty, :deleted] -> send_resp(conn, 404, "")
      png -> metadata(conn, png)
    end
  end

  defp respond(%{method: "PUT"} = conn, store, mode) do
    assert ["image/png"] == get_req_header(conn, "content-type")
    {:ok, png, conn} = read_body(conn)
    assert <<137, "PNG\r\n", 26, 10, _::binary>> = png
    Agent.update(store, fn _ -> png end)
    if mode == :lost, do: raise("sensitive storage failure")
    send_resp(conn, 200, "")
  end

  defp respond(%{method: "GET"} = conn, store, mode) do
    assert [@etag] == get_req_header(conn, "if-match")
    ["bytes=" <> range] = get_req_header(conn, "range")
    [first, last] = range |> String.split("-") |> Enum.map(&String.to_integer/1)
    png = Agent.get(store, & &1)
    etag = if mode == :changed, do: ~s("unexpected"), else: @etag
    bytes = binary_part(png, first, last - first + 1)
    body = if mode == :corrupt, do: :binary.copy("x", byte_size(bytes)), else: bytes

    conn
    |> put_resp_header("etag", etag)
    |> put_resp_header("content-range", "bytes #{range}/#{byte_size(png)}")
    |> send_resp(206, body)
  end

  defp respond(%{method: "DELETE"} = conn, store, _mode) do
    Agent.update(store, fn _ -> :deleted end)
    send_resp(conn, 204, "")
  end

  defp metadata(conn, png) do
    conn
    |> put_resp_header("etag", @etag)
    |> put_resp_header("content-length", Integer.to_string(byte_size(png)))
    |> send_resp(200, "")
  end
end
