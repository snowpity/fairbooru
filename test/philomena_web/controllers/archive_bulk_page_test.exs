defmodule PhilomenaWeb.ArchiveBulkPageTest do
  use PhilomenaWeb.ConnCase, async: false
  @endpoint PhilomenaWeb.Endpoint

  import Philomena.ImagesFixtures
  import Philomena.UsersFixtures

  alias Philomena.Archive.Grants
  alias Philomena.Images.{Batch, BatchItem}
  alias Philomena.{Repo, Users}

  setup %{conn: conn} do
    user = confirmed_user_fixture()
    {:ok, user} = Users.bind_workspace_subject(user.id, "synthetic-#{user.id}")

    member =
      init_test_session(conn, %{
        workspace_session: %{
          subject: user.google_subject,
          domain: "workspace.example.test",
          token: Users.generate_workspace_session_token(user),
          expires_at: System.system_time(:second) + 600
        }
      })

    Req.Test.stub(Grants, fn conn ->
      Req.Test.json(conn, %{grants: ~w(view_private create_asset edit_tags publish_asset)})
    end)

    %{member: member, user: user}
  end

  test "only an uploader sees the batch picker and their own saved batches", %{
    conn: conn,
    member: member,
    user: user
  } do
    saved = saved_batch(user.id, "website art")
    other = saved_batch(confirmed_user_fixture().id, "unrelated")
    assert get(conn, "/images/bulk").status == 403
    assert html_response(get(member, "/images/new"), 200) =~ ~s(href="/images/bulk")
    page = html_response(get(member, "/images/bulk"), 200)
    assert page =~ ~s(data-path="/images/bulk")
    assert page =~ ~s(id="bulk-files")
    assert page =~ "webkitdirectory"
    assert page =~ ~s(id="bulk-tag")
    assert page =~ ~s(id="bulk-rating")
    assert page =~ ~s(value="safe")
    assert page =~ ~s(id="bulk-permission")
    assert page =~ ~s(href="/images/bulk?batch=#{saved.id}")
    refute page =~ "?batch=#{other.id}"
    refute page =~ "unrelated"
    refute page =~ "confirm_public"
  end

  test "an owner can add a version and review unfinished work without a publish shortcut", %{
    member: member,
    user: user
  } do
    image =
      image_fixture(
        user_id: user.id,
        visibility: "private",
        review_state: "needs_tagging",
        tags: "safe, website art"
      )

    detail = html_response(get(member, "/images/#{image.id}"), 200)
    assert detail =~ ~s(href="/images/bulk?target=#{image.id}")
    assert detail =~ ~s(action="/images/#{image.id}/ready")
    assert detail =~ ~s(href="/images?review=needs_tagging")
    refute detail =~ "Make public"
    replacement = html_response(get(member, "/images/bulk?target=#{image.id}"), 200)
    assert replacement =~ ~s(data-target="#{image.id}")
    assert replacement =~ ~s(data-name="image-#{image.id}")
    refute replacement =~ "webkitdirectory"
  end

  test "the JSON manifest and file routes preserve one receipt across a repeated browser transfer",
       %{member: member} do
    Philomena.AsyncUpload.allow_async_uploads()
    path = "/images/bulk/batches"
    entry = %{name: "moon-banner", digest: png_upload_sha512()}
    body = Jason.encode!(%{permission: true, rating: "safe", tag: "website art", items: [entry]})
    response = member |> put_req_header("content-type", "application/json") |> post(path, body)

    assert %{"id" => batch, "items" => [%{"id" => item, "status" => "pending"}]} =
             json_response(response, 200)

    url = "#{path}/#{batch}/#{item}"

    assert %{"status" => "processing"} =
             json_response(
               post(member, url, %{
                 "name" => "moon-banner",
                 "choice" => "new",
                 "file" => png_upload()
               }),
               200
             )

    Philomena.AsyncUpload.await_async_upload()
    assert %{"status" => "processing"} = json_response(post(member, url, %{}), 200)

    assert %{"items" => [%{"status" => "processing"}]} =
             json_response(get(member, "#{path}/#{batch}"), 200)

    assert Repo.aggregate(Philomena.Images.Image, :count) == 1
  end

  test "saving tags returns the editor to the review button", %{member: member, user: user} do
    image =
      image_fixture(user_id: user.id, tags: "safe, website art", review_state: "needs_tagging")

    url = "/images/#{image.id}"

    params = %{
      "image" => %{
        "old_tag_input" => "safe, website art",
        "tag_input" => "safe, website art, poster"
      }
    }

    assert redirected_to(patch(member, url <> "/tags", params), 303) == url
    assert html_response(get(member, url), 200) =~ "Mark ready"
    assert redirected_to(post(member, url <> "/ready"), 303) == url
    assert html_response(get(member, url), 200) =~ "Make public"
    assert Repo.reload!(image).visibility == "private"
  end

  defp saved_batch(user_id, tag) do
    batch = Repo.insert!(%Batch{user_id: user_id, tag: tag, rating: "safe"})

    Repo.insert!(%BatchItem{
      batch_id: batch.id,
      digest: String.duplicate("a", 128),
      name: "banner",
      rating: "safe"
    })

    batch
  end
end
