defmodule PhilomenaWeb.ArchiveRouterBoundaryTest do
  use PhilomenaWeb.ConnCase, async: false
  @endpoint PhilomenaWeb.Endpoint

  import Philomena.UsersFixtures

  alias Philomena.Users

  @closed_routes [
    {:get, "/pages/1/history"},
    {:post, "/confirmations"},
    {:get, "/reactivations/invalid"},
    {:delete, "/admin/users/1/api_key"},
    {:post, "/images/1/vote"},
    {:get, "/images/1/favorites"},
    {:patch, "/images/1/uploader"},
    {:patch, "/images/1/description"},
    {:post, "/conversations/1/messages/1/approve"},
    {:patch, "/galleries/1/order"},
    {:get, "/ip_profiles/203.0.113.99/source_changes"},
    {:get, "/notifications"},
    {:get, "/avatar/edit"},
    {:get, "/registrations/totp/edit"},
    {:get, "/tags/1/details"},
    {:get, "/api/v1/json/forums/1/topics"},
    {:post, "/channels/1/subscription"},
    {:post, "/channels/1/read"},
    {:post, "/forums/dummy/topics/1/read"},
    {:get, "/admin/artist_links"},
    {:get, "/admin/dnp_entries"},
    {:get, "/admin/mod_notes/1/edit"}
  ]

  test "inherited non-archive routes stay unavailable on the public endpoint", %{conn: conn} do
    for {method, path} <- @closed_routes do
      response_conn = Phoenix.ConnTest.dispatch(conn, @endpoint, method, path)

      assert response_conn.status == 404, "#{method} #{path} should be unavailable"

      assert Enum.any?(
               get_resp_header(response_conn, "cache-control"),
               &String.contains?(&1, "no-store")
             )
    end
  end

  test "a legacy session cannot access an unmounted inherited route", %{conn: conn} do
    user = confirmed_user_fixture()
    session = %{user_token: Users.generate_user_session_token(user)}

    response_conn =
      conn
      |> Phoenix.ConnTest.init_test_session(session)
      |> get("/avatar/edit")

    assert response_conn.status == 404
  end
end
