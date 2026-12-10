defmodule PhilomenaWeb.ForwardedPrefixPlugTest do
  use ExUnit.Case, async: true

  import Plug.Conn

  alias PhilomenaWeb.{ArchivePaths, ForwardedPrefixPlug}

  @base_path "/fairbooru"
  @trusted_proxy {172, 29, 244, 2}

  test "restores the configured prefix only for the trusted proxy after it strips the path" do
    conn =
      Plug.Test.conn(:get, "/images")
      |> Map.put(:remote_ip, @trusted_proxy)
      |> put_req_header("x-forwarded-prefix", @base_path)

    conn = ForwardedPrefixPlug.call(conn, base_path: @base_path, trusted_proxy_ip: @trusted_proxy)

    assert conn.script_name == ["fairbooru"]
    assert ArchivePaths.path(conn, "/images") == "/fairbooru/images"
  end

  test "rejects missing, forged, unexpected and double-applied prefixes" do
    requests = [
      Plug.Test.conn(:get, "/images"),
      Plug.Test.conn(:get, "/images")
      |> Map.put(:remote_ip, {127, 0, 0, 1})
      |> put_req_header("x-forwarded-prefix", @base_path),
      Plug.Test.conn(:get, "/images")
      |> Map.put(:remote_ip, @trusted_proxy)
      |> put_req_header("x-forwarded-prefix", "/other"),
      Plug.Test.conn(:get, "/fairbooru/images")
      |> Map.put(:remote_ip, @trusted_proxy)
      |> put_req_header("x-forwarded-prefix", @base_path)
    ]

    for request <- requests do
      response =
        ForwardedPrefixPlug.call(request, base_path: @base_path, trusted_proxy_ip: @trusted_proxy)

      assert response.halted
      assert response.status == 404
      assert get_resp_header(response, "cache-control") == ["private, no-store"]
    end
  end

  test "root deployments ignore no prefix and reject an unsolicited proxy header" do
    assert %{halted: false, script_name: []} =
             ForwardedPrefixPlug.call(
               Plug.Test.conn(:get, "/images"),
               base_path: "",
               trusted_proxy_ip: nil
             )

    response =
      Plug.Test.conn(:get, "/images")
      |> put_req_header("x-forwarded-prefix", @base_path)
      |> ForwardedPrefixPlug.call(base_path: "", trusted_proxy_ip: nil)

    assert response.halted
    assert response.status == 404
  end
end
