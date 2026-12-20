defmodule PhilomenaWeb.ApiTokenPlugTest do
  use PhilomenaWeb.ConnCase, async: true
  @endpoint PhilomenaWeb.Endpoint

  import Philomena.ImagesFixtures
  import Philomena.UsersFixtures

  alias Philomena.Repo
  alias PhilomenaWeb.ApiTokenPlug

  defp call_with_params(conn, params) do
    conn
    |> Map.put(:params, params)
    |> ApiTokenPlug.call([])
  end

  test "a valid key signs the request in as its user", %{conn: conn} do
    user = confirmed_user_fixture()

    conn = call_with_params(conn, %{"key" => user.authentication_token})

    assert conn.assigns.current_user.id == user.id
  end

  test "a missing key is anonymous and a malformed credential is rejected", %{conn: conn} do
    assert call_with_params(conn, %{}).assigns.current_user == nil
    assert response(call_with_params(conn, %{"key" => ["x"]}), 403) == ""
  end

  test "a bearer key personalizes requests but never grants private reads", %{conn: conn} do
    user = admin_user_fixture()
    private = image_fixture()
    reader = put_req_header(conn, "authorization", "Bearer " <> user.authentication_token)

    result = get(reader, "/api/v1/json/images/#{private.id}")
    assert result.assigns.current_user.id == user.id
    assert json_response(result, 404) == %{"error" => "Not found"}
    assert get_resp_header(result, "cache-control") == ["private, no-store"]
    refute result.request_path =~ user.authentication_token
    refute result.query_string =~ user.authentication_token
    refute inspect(result.assigns.current_user) =~ user.authentication_token

    assert response(get(conn, "/api/v1/rss/watched"), 403) == ""
    assert response(get(reader, "/api/v1/rss/watched"), 200) =~ "Fairbooru watched images"
  end

  test "invalid or ambiguous credentials cannot select a viewer", %{conn: conn} do
    key = confirmed_user_fixture().authentication_token
    url = "/api/v1/json/search"

    for header <- ["Bearer ", "Bearer unknown", "Basic " <> key, "Bearer " <> key <> ",other"] do
      result = conn |> put_req_header("authorization", header) |> get(url)
      assert response(result, 403) == ""
    end

    reader = put_req_header(conn, "authorization", "Bearer " <> key)
    assert response(get(reader, url <> "?key=#{key}"), 403) == ""
    assert response(get(conn, url <> "?key=old&key=#{key}"), 403) == ""

    duplicate = %{
      reader
      | req_headers: [{"authorization", "Bearer " <> key} | reader.req_headers]
    }

    assert response(get(duplicate, url), 403) == ""
  end

  test "account lockout applies to both bearer and legacy keys", %{conn: conn} do
    user = confirmed_user_fixture()
    key = user.authentication_token
    reader = put_req_header(conn, "authorization", "bearer " <> key)

    assert get(reader, "/api/v1/json/search").assigns.current_user.id == user.id
    user |> Ecto.Changeset.change(locked_at: DateTime.utc_now(:second)) |> Repo.update!()
    refute Philomena.Users.get_user_by_authentication_token(key)

    for path <- ["/api/v1/json/search", "/api/v1/rss/watched"] do
      assert response(get(reader, path), 403) == ""
      assert response(get(conn, path <> "?key=#{key}"), 403) == ""
    end

    assert %{"total" => 0} = json_response(get(conn, "/api/v1/json/search"), 200)
  end
end
