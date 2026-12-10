defmodule PhilomenaWeb.TagChange.RevertControllerTest do
  use PhilomenaWeb.ConnCase, async: true

  import Philomena.AttributionFixtures
  import Philomena.ImagesFixtures
  import Philomena.UsersFixtures

  alias Philomena.Archive.Grants
  alias Philomena.Images
  alias Philomena.Repo
  alias Philomena.TagChanges.TagChange

  import Ecto.Query

  setup do
    # Valkey rate-limit counters are not rolled back by the SQL sandbox; reset
    # the tag-change limit so accumulated counts don't trip check_limits.
    reset_tag_change_limits()

    Req.Test.stub(Grants, fn conn ->
      Req.Test.json(conn, %{grants: ["view_private", "edit_tags"]})
    end)

    :ok
  end

  # Arranges an image whose tags went from "safe" to three tags, returning the
  # image plus the id of the single TagChange row that recorded the two adds.
  defp tag_change!(user) do
    image = image_fixture()

    {:ok, _} =
      Images.update_image_tags(workspace_actor(user), image.id, %{
        "old_tag_input" => "safe",
        "tag_input" => "safe, added test tag, other added tag"
      })

    tc = Repo.one!(from tc in TagChange, where: tc.image_id == ^image.id)
    {image, tc}
  end

  defp image_tag_names(image) do
    image
    |> Repo.preload(:tags, force: true)
    |> Map.fetch!(:tags)
    |> Enum.map(& &1.name)
  end

  describe "POST /tag_changes/revert" do
    test "is rejected for anonymous users", %{conn: conn} do
      conn = post(conn, ~p"/tag_changes/revert", %{"ids" => ["1"]})

      assert redirected_to(conn) == ~p"/sessions/new"
    end

    test "is rejected for regular users", %{conn: conn} do
      conn = log_in_user(conn, confirmed_user_fixture())
      conn = post(conn, ~p"/tag_changes/revert", %{"ids" => ["1"]})

      assert redirected_to(conn) == "/"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "can't access"
    end

    test "a local moderator cannot use the inherited bulk-revert route", %{conn: conn} do
      author = confirmed_user_fixture()
      {image, tc} = tag_change!(author)

      assert "added test tag" in image_tag_names(image)

      conn = log_in_user(conn, moderator_user_fixture())
      conn = post(conn, ~p"/tag_changes/revert", %{"ids" => ["#{tc.id}"]})

      assert redirected_to(conn) == "/"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) == "You can't access that page."
      assert "added test tag" in image_tag_names(image)
      assert "other added tag" in image_tag_names(image)
    end

    test "an empty id list does not bypass the Workspace grant", %{conn: conn} do
      conn = log_in_user(conn, moderator_user_fixture())
      conn = post(conn, ~p"/tag_changes/revert", %{"ids" => []})

      assert redirected_to(conn) == "/"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) == "You can't access that page."
    end

    test "a malformed ids value does not reveal the disabled operation", %{conn: conn} do
      conn = log_in_user(conn, moderator_user_fixture())

      conn = post(conn, ~p"/tag_changes/revert", %{"ids" => "42"})

      assert redirected_to(conn) == "/"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) == "You can't access that page."
    end
  end
end
