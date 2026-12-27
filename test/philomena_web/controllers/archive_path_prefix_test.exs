defmodule PhilomenaWeb.ArchivePathPrefixTest do
  use PhilomenaWeb.ConnCase, async: false
  @endpoint PhilomenaWeb.Endpoint

  import Philomena.ImagesFixtures

  @base_path "/fairbooru"
  @trusted_proxy_ip {172, 29, 244, 2}

  setup do
    old_base_path = Application.get_env(:philomena, :fairbooru_base_path)
    old_proxy_ip = Application.get_env(:philomena, :fairbooru_trusted_proxy_ip)

    Application.put_env(:philomena, :fairbooru_base_path, @base_path)
    Application.put_env(:philomena, :fairbooru_trusted_proxy_ip, @trusted_proxy_ip)

    on_exit(fn ->
      restore_env(:fairbooru_base_path, old_base_path)
      restore_env(:fairbooru_trusted_proxy_ip, old_proxy_ip)
    end)

    :ok
  end

  test "archive HTML emits prefixed stylesheet, JavaScript and navigation URLs", %{conn: conn} do
    response = prefixed_get(conn, "/sessions/new")
    body = html_response(response, 200)

    assert body =~ ~s(href="/fairbooru/css/application.css")
    assert body =~ ~s(href="/fairbooru/css/fairbooru/balloon.webp")
    assert body =~ ~s(src="/fairbooru/css/fairbooru/fair-flyer.webp")
    assert body =~ ~s(src="/fairbooru/css/fairbooru/soiree.webp")
    assert body =~ ~s(src="/fairbooru/js/archive.js")
    assert body =~ ~s(action="/fairbooru/search")
    assert body =~ ~s(data-base-path="/fairbooru")
    refute body =~ ~s(href="/images")

    assert Enum.any?(get_resp_header(response, "set-cookie"), fn cookie ->
             String.contains?(String.downcase(cookie), "path=/fairbooru")
           end)
  end

  test "public API and oEmbed media links stay within the prefixed mount", %{conn: conn} do
    image = image_fixture(visibility: "public")
    api = prefixed_get(conn, "/api/v1/json/images/#{image.id}") |> json_response(200)
    assert api["image"]["view_url"] =~ "/fairbooru/img/view/"
    assert api["image"]["representations"]["thumb"] =~ "/fairbooru/img/"

    embed =
      prefixed_get(conn, "/api/v1/json/oembed", %{"url" => "/fairbooru/images/#{image.id}"})
      |> json_response(200)

    assert embed["url"] =~ "/fairbooru/img/view/"
    assert embed["provider_url"] =~ "/fairbooru/"
  end

  defp prefixed_get(conn, path) do
    conn
    |> proxy_request()
    |> get(path)
  end

  defp prefixed_get(conn, path, params) do
    conn
    |> proxy_request()
    |> get(path, params)
  end

  defp proxy_request(conn) do
    conn
    |> Map.put(:remote_ip, @trusted_proxy_ip)
    |> put_req_header("x-forwarded-prefix", @base_path)
  end

  defp restore_env(key, nil), do: Application.delete_env(:philomena, key)
  defp restore_env(key, value), do: Application.put_env(:philomena, key, value)
end
