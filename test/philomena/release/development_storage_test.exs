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

  setup do
    origin = System.get_env("APP_ORIGIN")
    keys = [:s3_primary_options, :s3_primary_bucket, :s3_object_prefix]
    previous = Map.new(keys, &{&1, Application.fetch_env(:philomena, &1)})

    on_exit(fn ->
      if origin, do: System.put_env("APP_ORIGIN", origin), else: System.delete_env("APP_ORIGIN")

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

  defp stub_store(mode) do
    owner = self()
    store = start_supervised!({Agent, fn -> :empty end})

    Req.Test.stub(ArchiveObject, fn conn ->
      send(owner, {:store, conn.method, conn.request_path})
      assert conn.host == "store"
      assert conn.port == 8080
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
