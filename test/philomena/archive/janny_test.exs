defmodule Philomena.Archive.JannyTest do
  use ExUnit.Case, async: true

  alias Philomena.Archive.{Grants, Janny}
  import Plug.Conn

  test "the release probe checks rejection and authenticated denial without claiming invitations" do
    Req.Test.expect(Grants, fn conn ->
      assert ["Bearer invalid-" <> _] = get_req_header(conn, "authorization")
      assert conn.request_path == "/internal/fairbooru/v2/grants/resolve"
      send_resp(conn, 401, "")
    end)

    Req.Test.expect(Grants, fn conn ->
      assert ["Bearer synthetic-test-credential"] = get_req_header(conn, "authorization")
      assert conn.request_path == "/internal/fairbooru/v2/grants/resolve"
      Req.Test.json(conn, %{active: false, grants: [], version: 0})
    end)

    assert Janny.verify!() == :ok
    Req.Test.verify!(Grants)
  end

  test "partial, inconsistent, redirected and oversized responses cannot enable signing in" do
    id = Ecto.UUID.generate()
    assert :error = Janny.resolve(:volunteer, "name@example.test")

    for body <- [
          %{active: true, grants: [], version: 0},
          %{active: false, grants: ["view_private"], version: 1},
          %{active: true, grants: ["create_asset", "create_asset"], version: 1},
          %{active: true, grants: ["upload"], version: 1},
          %{active: true, grants: [], version: 1, extra: "invalid"},
          %{grants: ["view_private"]}
        ] do
      Req.Test.expect(Grants, &Req.Test.json(&1, body))
      assert :error = Janny.resolve(:volunteer, id)
    end

    Req.Test.expect(Grants, fn conn ->
      conn |> put_resp_header("location", "https://example.invalid/") |> send_resp(307, "")
    end)

    assert :error = Janny.resolve(:volunteer, id)

    Req.Test.expect(Grants, fn conn ->
      body = JSON.encode!(%{active: true, grants: ["edit_tags"], version: 1})

      conn
      |> put_resp_content_type("application/json")
      |> send_resp(200, String.duplicate(" ", 8192) <> body)
    end)

    assert :error = Janny.resolve(:volunteer, id)
    Req.Test.verify!(Grants)
  end
end
