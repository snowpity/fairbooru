defmodule PhilomenaWeb.ArtworkVisibilityControllerTest do
  use PhilomenaWeb.ConnCase, async: false
  @endpoint PhilomenaWeb.Endpoint

  import Philomena.AsyncUpload
  import Philomena.AttributionFixtures
  import Philomena.ImagesFixtures
  import Philomena.UsersFixtures

  alias Philomena.Archive.Grants
  alias Philomena.Images.Image
  alias Philomena.ModerationLogs.ModerationLog
  alias Philomena.Volunteers.Account
  alias Philomena.{Repo, Users}

  setup %{conn: conn} do
    previous = Application.get_env(:philomena, :art_access, false)
    Application.put_env(:philomena, :art_access, true)
    on_exit(fn -> Application.put_env(:philomena, :art_access, previous) end)

    user = confirmed_user_fixture()
    track_rate_limit(actor(user), :image_create)

    account =
      Repo.insert!(%Account{
        subject: Ecto.UUID.generate(),
        email: user.email,
        user_id: user.id,
        version: 1
      })

    session = %{
      subject: account.subject,
      version: 1,
      token: Users.generate_volunteer_session_token(user),
      expires_at: System.system_time(:second) + 600
    }

    %{signed: init_test_session(conn, %{volunteer_session: session})}
  end

  defp allow(grants) do
    Req.Test.stub(Grants, &Req.Test.json(&1, %{active: true, version: 1, grants: grants}))
  end

  defp upload(conn, fields) do
    attrs = %{"image" => png_upload(), "tag_input" => "safe, synthetic, stage"}
    post(conn, "/images", %{"image" => Map.merge(attrs, fields)})
  end

  test "publishers still upload privately by default and can open their private image with access",
       %{signed: conn, conn: guest} do
    allow_async_uploads()
    allow(["create_asset", "publish_asset", "view_private"])
    form = html_response(get(conn, "/images/new"), 200)
    assert form =~ "Submit privately"
    assert form =~ ~r/<input(?=[^>]*value="private")[^>]*\bchecked\b/
    refute form =~ ~r/<input(?=[^>]*value="public")[^>]*\bchecked\b/
    assert form =~ ~s(name="image[submission_visibility]")
    assert form =~ ~s(name="image[confirm_public]")

    response = upload(conn, %{"visibility" => "public"})
    await_async_upload()
    image = Repo.one!(Image)
    assert image.visibility == "private"
    path = "/images/#{image.id}"
    assert redirected_to(response, 303) == path
    assert get(guest, path).status == 404
    assert html_response(get(conn, path), 200) =~ "Make public"
  end

  test "an unprocessed image offers a status and reload link instead of broken files", %{
    signed: conn
  } do
    allow(["view_private"])
    image = image_fixture(visibility: "private", thumbnails_generated: false)
    page = html_response(get(conn, "/images/#{image.id}"), 200)
    assert page =~ "Preparing the image preview"
    assert page =~ "Check again"
    refute page =~ "View full size"
    refute page =~ "Make public"
  end

  test "confirmed publication on the upload form needs no follow-up request", %{
    signed: conn,
    conn: guest
  } do
    allow_async_uploads()
    allow(["create_asset", "publish_asset"])
    response = upload(conn, %{"submission_visibility" => "public", "confirm_public" => "true"})
    await_async_upload()
    image = Repo.one!(Image)
    assert image.visibility == "public"
    path = "/images/#{image.id}"
    assert redirected_to(response, 303) == path
    assert html_response(get(guest, path), 200) =~ ~s(data-visibility="public")
    assert html_response(get(conn, path), 200) =~ "Make private"
  end

  test "upload-only access hides publishing and cannot submit a forged public choice", %{
    signed: conn
  } do
    allow(["create_asset"])
    form = html_response(get(conn, "/images/new"), 200)
    assert form =~ "Submit privately"
    refute form =~ ~s(name="image[submission_visibility]")
    refute form =~ ~s(name="image[confirm_public]")

    public = %{"submission_visibility" => "public"}
    assert upload(conn, Map.put(public, "confirm_public", "true")).status == 403

    allow(["create_asset", "publish_asset"])
    assert upload(conn, public).status == 422
    assert upload(conn, %{"submission_visibility" => "unknown"}).status == 422
    refute Repo.exists?(Image)
    refute Repo.exists?(ModerationLog)
  end

  test "image controls confirm publication and allow immediate return to private", %{
    signed: conn,
    conn: guest
  } do
    allow(["publish_asset", "view_private"])
    image = image_fixture()
    path = "/images/#{image.id}"
    target = path <> "/visibility"
    private = html_response(get(conn, path), 200)
    assert private =~ "Make public"
    assert private =~ "Confirm publication"
    assert private =~ ~s(action="#{target}")
    assert private =~ ~s(name="confirm_public")
    refute private =~ "Make private"

    assert patch(conn, target, %{"visibility" => "public"}).status == 422
    assert patch(conn, target, %{"visibility" => "toggle"}).status == 422
    assert Repo.reload!(image).visibility == "private"
    refute Repo.exists?(ModerationLog)

    public = %{"visibility" => "public", "confirm_public" => "true"}
    assert redirected_to(patch(conn, target, public), 303) == path
    assert Repo.reload!(image).visibility == "public"
    assert html_response(get(conn, path), 200) =~ "Make private"
    refute html_response(get(guest, path), 200) =~ "Make private"

    assert redirected_to(patch(conn, target, %{"visibility" => "private"}), 303) == path
    assert Repo.reload!(image).visibility == "private"
    assert get(guest, path).status == 404
  end

  test "the image action rechecks both publication and private access", %{signed: conn} do
    image = image_fixture()
    path = "/images/#{image.id}"
    target = path <> "/visibility"
    public = %{"visibility" => "public", "confirm_public" => "true"}

    allow(["view_private"])
    refute html_response(get(conn, path), 200) =~ "Make public"
    assert patch(conn, target, public).status == 403

    allow(["publish_asset"])
    assert patch(conn, target, public).status == 404
    assert Repo.reload!(image).visibility == "private"
    refute Repo.exists?(ModerationLog)
  end

  test "making a public image private without private access shows only a receipt", %{
    signed: conn
  } do
    allow(["publish_asset"])
    image = image_fixture(visibility: "public", description: "Hidden after the change")
    path = "/images/#{image.id}"
    response = patch(conn, path <> "/visibility", %{"visibility" => "private"})
    receipt = html_response(response, 200)
    assert receipt =~ "now private"
    refute receipt =~ image.description
    refute receipt =~ path
    assert get(conn, path).status == 404
  end
end
