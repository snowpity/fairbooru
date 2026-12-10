defmodule Philomena.Archive.GrantsTest do
  use ExUnit.Case, async: true

  alias Philomena.Archive.Grants
  alias Philomena.Attribution.Actor
  alias Philomena.Users.User

  defp member do
    %Actor{
      ip: nil,
      workspace_subject: "fictional-sub",
      user: %User{
        google_subject: "fictional-sub",
        confirmed_at: ~U[2026-01-01 00:00:00Z],
        role: "admin"
      }
    }
  end

  test "one resolution returns the whole validated set and a later operation gets a fresh set" do
    Req.Test.expect(Grants, fn conn ->
      Req.Test.json(conn, %{grants: ["edit_tags", "view_private"]})
    end)

    assert MapSet.new(Grants.for_operation(member())) == MapSet.new([:edit_tags, :view_private])
    Req.Test.verify!(Grants)

    Req.Test.expect(Grants, fn conn -> Req.Test.json(conn, %{grants: ["edit_tags"]}) end)
    assert MapSet.new(Grants.for_operation(member())) == MapSet.new([:edit_tags])
    Req.Test.verify!(Grants)
  end

  test "uses the exact service contract and rechecks even the same actor" do
    Req.Test.expect(Grants, fn conn ->
      assert conn.method == "POST"
      assert conn.request_path == "/internal/fairbooru/v1/grants/resolve"

      assert Plug.Conn.get_req_header(conn, "authorization") == [
               "Bearer synthetic-test-credential"
             ]

      {:ok, body, conn} = Plug.Conn.read_body(conn)

      assert JSON.decode!(body) == %{
               "issuer" => "https://accounts.google.com",
               "subject" => "fictional-sub"
             }

      Req.Test.json(conn, %{grants: ["view_private"]})
    end)

    Req.Test.expect(Grants, fn conn -> Req.Test.json(conn, %{grants: []}) end)
    assert Grants.allowed?(member(), :view_private)
    refute Grants.allowed?(member(), :view_private)
  end

  test "create cannot read or publish; invalid, mixed and unsuccessful responses deny" do
    for grant <- [:view_private, :publish_asset] do
      Req.Test.expect(Grants, fn conn -> Req.Test.json(conn, %{grants: ["create_asset"]}) end)
      refute Grants.allowed?(member(), grant)
    end

    for body <- [
          %{grants: ["view_private", "admin"]},
          %{grants: "view_private"},
          %{roles: ["admin"]}
        ] do
      Req.Test.expect(Grants, fn conn -> Req.Test.json(conn, body) end)
      refute Grants.allowed?(member(), :view_private)
    end

    Req.Test.expect(Grants, fn conn -> Plug.Conn.send_resp(conn, 503, "") end)
    refute Grants.allowed?(member(), :view_private)
  end

  test "anonymous, API-key, banned and mismatched identities never contact the resolver" do
    refute Grants.allowed?(%Actor{ip: nil}, :create_asset)
    refute Grants.allowed?(%{member() | workspace_subject: nil}, :view_private)
    refute Grants.allowed?(%{member() | ban: %{}}, :view_private)
    refute Grants.allowed?(%{member() | workspace_subject: "not-the-linked-sub"}, :delete_asset)
  end

  test "a provider error, redirect, malformed JSON or timeout cannot reuse an earlier allow" do
    Req.Test.expect(Grants, fn conn -> Req.Test.json(conn, %{grants: ["edit_tags"]}) end)
    assert Grants.allowed?(member(), :edit_tags)

    for status <- [400, 401, 403, 429, 503] do
      Req.Test.expect(Grants, fn conn -> Plug.Conn.send_resp(conn, status, "") end)
      refute Grants.allowed?(member(), :edit_tags)
    end

    Req.Test.expect(Grants, fn conn ->
      conn
      |> Plug.Conn.put_resp_header("location", "https://other.invalid/")
      |> Plug.Conn.send_resp(307, "")
    end)

    refute Grants.allowed?(member(), :edit_tags)

    Req.Test.expect(Grants, fn conn ->
      conn |> Plug.Conn.put_resp_content_type("application/json") |> Plug.Conn.send_resp(200, "{")
    end)

    refute Grants.allowed?(member(), :edit_tags)

    Req.Test.expect(Grants, fn conn ->
      conn
      |> Plug.Conn.put_resp_content_type("text/plain")
      |> Plug.Conn.send_resp(200, ~s({"grants":["edit_tags"]}))
    end)

    refute Grants.allowed?(member(), :edit_tags)

    Req.Test.expect(Grants, &Req.Test.transport_error(&1, :timeout))
    refute Grants.allowed?(member(), :edit_tags)
  end
end
