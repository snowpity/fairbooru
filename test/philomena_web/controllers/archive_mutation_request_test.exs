defmodule PhilomenaWeb.ArchiveMutationRequestTest do
  use PhilomenaWeb.ConnCase, async: true
  @endpoint PhilomenaWeb.Endpoint

  import Philomena.ImagesFixtures
  import Philomena.UsersFixtures

  alias Philomena.Archive.Grants
  alias Philomena.Users

  test "each website mutation resolves once; unpublishing does not authorize the next request", %{
    conn: conn
  } do
    member = confirmed_user_fixture()
    {:ok, member} = Users.bind_workspace_subject(member.id, "synthetic-#{member.id}")

    conn =
      init_test_session(conn, %{
        workspace_session: %{
          subject: member.google_subject,
          domain: "workspace.example.test",
          token: Users.generate_workspace_session_token(member),
          expires_at: System.system_time(:second) + 600
        }
      })

    image = image_fixture(user_id: member.id, visibility: "public", tags: "safe, poster, draft")
    path = "/images/#{image.id}"

    # No resolver expectation: even a signed-in viewer can open a public asset without Janny.
    assert get(conn, path).status == 200
    form = html_response(get(conn, "/archive/actions"), 200)
    assert form =~ ~s(name="change[id]")
    assert form =~ ~s(name="change[action]")
    assert form =~ ~s(name="change[tag_input]")
    decide(["publish_asset"])

    assert post(conn, "/archive/actions", %{"id" => image.id, "action" => "unpublish"}).status ==
             200

    Req.Test.verify!(Grants)

    decide(["publish_asset"])
    assert get(conn, path).status == 404
    Req.Test.verify!(Grants)

    params = %{"image" => %{"tag_input" => "poster"}}

    for request <- [
          fn -> put(conn, path <> "/tags", params) end,
          fn -> patch(conn, path <> "/tags", params) end,
          fn ->
            post(conn, "/archive/actions", %{
              "change" => %{"id" => image.id, "action" => "edit_tags", "tag_input" => "poster"}
            })
          end,
          fn ->
            post(
              conn,
              "/archive/actions",
              Map.merge(params, %{"id" => image.id, "action" => "edit_tags"})
            )
          end
        ] do
      decide(["edit_tags"])
      assert request.().status == 404
      Req.Test.verify!(Grants)
    end

    assert post(conn, "/archive/actions", %{
             "change" => %{"id" => image.id, "action" => "publish"}
           }).status == 422

    decide(["view_private", "publish_asset"])

    assert post(conn, "/archive/actions", %{
             "change" => %{"id" => image.id, "action" => "publish", "confirm_public" => "true"}
           }).status == 200

    Req.Test.verify!(Grants)
    assert get(conn, path).status == 200
  end

  defp decide(grants) do
    Req.Test.expect(Grants, fn conn -> Req.Test.json(conn, %{grants: grants}) end)
  end
end
