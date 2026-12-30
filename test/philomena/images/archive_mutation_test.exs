defmodule Philomena.Images.ArchiveMutationTest do
  use Philomena.DataCase, async: false

  import Philomena.AsyncUpload
  import Philomena.AttributionFixtures
  import Philomena.FiltersFixtures
  import Philomena.ImagesFixtures
  import Philomena.UsersFixtures

  alias Philomena.Archive.Grants
  alias Philomena.{Images, Multi, Tags, Users}
  alias Philomena.ImageHides.ImageHide
  alias Philomena.Images.Image
  alias Philomena.ModerationLogs.ModerationLog
  alias Philomena.TagChanges.TagChange
  alias Philomena.Tags.Tag

  setup do
    filter = system_filter_fixture()
    user = confirmed_user_fixture() |> change(current_filter_id: filter.id) |> Repo.update!()
    {:ok, user} = Users.bind_workspace_subject(user.id, "synthetic-#{user.id}")
    {:ok, actor: %{actor(user) | workspace_subject: user.google_subject}}
  end

  defp grants(names) do
    Req.Test.stub(Grants, fn conn -> Req.Test.json(conn, %{grants: names}) end)
  end

  defp with_one_decision(names, operation) do
    Req.Test.expect(Grants, fn conn -> Req.Test.json(conn, %{grants: names}) end)
    result = operation.()
    Req.Test.verify!(Grants)
    result
  end

  test "create-only stages an attributed private image despite forged inputs", %{actor: actor} do
    allow_async_uploads()
    track_rate_limit(actor, :image_create)

    attrs = %{
      "tag_input" => "safe, synthetic, stage",
      "visibility" => "public",
      "user_id" => actor.user.id + 1,
      "anonymous" => true,
      "deleted_by_id" => actor.user.id
    }

    assert {:ok, id} =
             with_one_decision(["create_asset"], fn ->
               Images.create_image(actor, attrs, media_png_upload())
             end)

    assert is_integer(id)
    await_async_upload()
    image = Repo.get!(Image, id)
    assert image.visibility == "private"
    assert image.approved and not image.anonymous
    assert image.user_id == actor.user.id and is_nil(image.deleter_id)

    assert {:error, :not_found} =
             with_one_decision(["create_asset"], fn -> Philomena.Archive.fetch(actor, id) end)

    assert {:error, :unauthorized} =
             with_one_decision(["create_asset"], fn -> Images.publish_image(actor, id) end)

    # Knowing the receipt's ID (and being its uploader) does not bypass private view.
    assert {:error, :not_found} =
             with_one_decision(["edit_tags"], fn ->
               Images.update_image_tags(actor, id, %{tag_input: "new"})
             end)

    assert {:error, :invalid} =
             with_one_decision(["create_asset"], fn ->
               Images.create_image(actor, %{attrs | "tag_input" => "safe, stage, [PUBLIC]"}, nil)
             end)

    assert Repo.aggregate(Image, :count) == 1
    refute Repo.exists?(ModerationLog)
  end

  test "a confirmed public upload uses one grant decision and records publication at creation",
       %{actor: actor} do
    allow_async_uploads()
    track_rate_limit(actor, :image_create)

    attrs = %{
      "tag_input" => "safe, synthetic, stage",
      "submission_visibility" => "public",
      "confirm_public" => "true"
    }

    assert {:ok, id} =
             with_one_decision(["create_asset", "publish_asset"], fn ->
               Images.create_image(actor, attrs, media_png_upload())
             end)

    assert %Image{approved: true, visibility: "public"} = Repo.get!(Image, id)
    log = Repo.one!(ModerationLog)
    assert log.type == "Archive.Image:publish"
    assert log.user_id == actor.user.id
    assert log.body == "publish image #{id}"
    await_async_upload()
    assert Repo.get!(Image, id).visibility == "public"
  end

  test "a filtered public submission rolls back both the image and publication", %{actor: actor} do
    track_rate_limit(actor, :image_create)
    hidden = Philomena.TagsFixtures.tag_fixture()
    filter = system_filter_fixture(hidden_tag_ids: [hidden.id])
    user = actor.user |> change(forced_filter_id: filter.id) |> Repo.update!()
    grants(["create_asset", "publish_asset"])

    attrs = %{
      "tag_input" => "safe, synthetic, #{hidden.name}",
      "submission_visibility" => "public",
      "confirm_public" => "true"
    }

    assert {:error, :invalid} =
             Images.create_image(%{actor | user: user}, attrs, media_png_upload())

    refute Repo.exists?(Image)
    refute Repo.exists?(ModerationLog)
  end

  test "uploads and imports reject invalid selections before processing any media", %{
    actor: actor
  } do
    grants = ["create_asset", "publish_asset"]
    public = %{"submission_visibility" => "public"}
    confirmed = Map.put(public, "confirm_public", "true")

    for {permissions, params, reason} <- [
          {["create_asset"], confirmed, :unauthorized},
          {["publish_asset"], confirmed, :unauthorized},
          {grants, public, :confirmation_required},
          {grants, %{confirmed | "confirm_public" => "false"}, :confirmation_required},
          {grants, %{confirmed | "submission_visibility" => "other"}, :invalid_visibility}
        ] do
      assert {:error, ^reason} =
               with_one_decision(permissions, fn -> Images.create_image(actor, params, nil) end)

      assert {:error, ^reason} =
               with_one_decision(permissions, fn -> Images.import_image(actor, params) end)
    end

    refute Repo.exists?(Image)
    refute Repo.exists?(ModerationLog)
  end

  test "repeating a visibility action does not toggle it or duplicate its log", %{actor: actor} do
    image = image_fixture()
    id = image.id
    grants(["publish_asset", "view_private"])

    assert {:ok, ^id} = Images.publish_image(actor, id)
    assert {:ok, ^id} = Images.publish_image(actor, id)
    assert Repo.reload!(image).visibility == "public"
    assert Repo.one!(ModerationLog).type == "Archive.Image:publish"

    assert {:ok, ^id} = Images.unpublish_image(actor, id)
    assert {:ok, ^id} = Images.unpublish_image(actor, id)
    assert Repo.reload!(image).visibility == "private"
    assert Repo.aggregate(ModerationLog, :count) == 2
  end

  test "ordinary editing is independent of publication and respects locks and filters",
       %{actor: actor} do
    grants(["edit_tags"])
    image = image_fixture(tags: "safe, synthetic, locked", visibility: "public")
    [locked] = Enum.filter(image.tags, &(&1.name == "locked"))

    image
    |> Repo.preload(:locked_tags)
    |> change()
    |> put_assoc(:locked_tags, [locked])
    |> Repo.update!()

    track_rate_limit(actor, :tag_update)
    on_exit(fn -> reset_tag_change_limits(attribution(actor.user)) end)

    attrs = %{old_tag_input: "locked", tag_input: "new", visibility: "private"}
    assert {:ok, id} = Images.update_image_tags(actor, image.id, attrs)
    assert id == image.id
    edited = Repo.reload!(image) |> Repo.preload(:tags)
    assert Enum.sort(Enum.map(edited.tags, & &1.name)) == ~w(locked new safe synthetic)
    assert edited.visibility == "public"
    assert Repo.one!(TagChange).user_id == actor.user.id

    assert {:error, :invalid} =
             Images.update_image_tags(actor, id, %{tag_input: "new, [PRIVATE]"})

    assert {:error, :unauthorized} = Images.delete_image(actor, id)
    assert {:error, :unauthorized} = Images.update_batch_tags(actor, %{tag_list: "[public]"})

    only_after_edit = Philomena.TagsFixtures.tag_fixture()
    proposed_filter = system_filter_fixture(hidden_tag_ids: [only_after_edit.id])
    user = actor.user |> change(forced_filter_id: proposed_filter.id) |> Repo.update!()

    proposed = %{tag_input: only_after_edit.name}
    assert {:error, :not_found} = Images.update_image_tags(%{actor | user: user}, id, proposed)

    refute Repo.exists?(
             from t in Images.Tagging,
               where: t.image_id == ^id and t.tag_id == ^only_after_edit.id
           )

    assert Repo.aggregate(TagChange, :count) == 1

    filter = system_filter_fixture(hidden_tag_ids: [locked.id])

    for field <- [:forced_filter_id, :current_filter_id] do
      user = actor.user |> change(%{field => filter.id}) |> Repo.update!()
      assert {:error, :not_found} = Images.update_image_tags(%{actor | user: user}, id, attrs)
    end

    image |> change(tag_editing_allowed: false) |> Repo.update!()
    assert {:error, :not_found} = Images.update_image_tags(actor, id, attrs)
  end

  test "publish and delete are independent, revocable and never restore legacy moderation", %{
    actor: actor
  } do
    image = image_fixture(user_id: actor.user.id, tags: "safe, synthetic, stage")
    id = image.id
    grants(["publish_asset", "view_private"])
    assert {:ok, ^id} = Images.publish_image(actor, id)
    assert Repo.reload!(image).visibility == "public"
    assert {:error, :unauthorized} = Images.delete_image(actor, id)

    grants(["delete_asset"])
    assert {:error, :unauthorized} = Images.unpublish_image(actor, id)
    assert {:ok, ^id} = Images.delete_image(actor, id)
    deleted = Repo.reload!(image)
    assert deleted.hidden_from_users and not is_nil(deleted.archive_deleted_at)
    assert deleted.deleter_id == actor.user.id
    assert deleted.image == image.image and not deleted.destroyed_content

    assert Images.Thumbnailer.image_thumb_prefix(deleted) ==
             Images.Thumbnailer.image_thumb_prefix(image)

    assert deleted.visibility == "public"
    assert {:error, :not_found} = Images.delete_image(actor, id)
    assert {:error, :unauthorized} = Images.create_image_destroy(actor, id)
    assert {:ok, ^id} = Images.restore_image(actor, id)

    assert %{archive_deleted_at: nil, hidden_from_users: false, visibility: "public"} =
             Repo.reload!(image)

    assert {:error, :not_found} = Images.restore_image(actor, id)
    assert Repo.aggregate(ModerationLog, :count) == 3

    grants(["publish_asset", "delete_asset"])
    assert {:ok, ^id} = Images.unpublish_image(actor, id)
    assert Repo.reload!(image).visibility == "private"
    assert {:error, :not_found} = Philomena.Archive.fetch(actor, id)
    assert {:error, :not_found} = Images.publish_image(actor, id)
    assert {:error, :not_found} = Images.delete_image(actor, id)

    grants(["publish_asset", "delete_asset", "view_private"])
    assert {:ok, ^id} = Images.delete_image(actor, id)
    grants(["delete_asset"])
    assert {:error, :not_found} = Images.restore_image(actor, id)
    grants(["publish_asset", "delete_asset", "view_private"])
    assert {:ok, ^id} = Images.restore_image(actor, id)
    assert Repo.reload!(image).visibility == "private"

    for attrs <- [[hidden_from_users: true], [destroyed_content: true], [approved: false]] do
      held = image_fixture(attrs)
      assert {:error, :not_found} = Images.publish_image(actor, held.id)
      assert {:error, :not_found} = Images.restore_image(actor, held.id)
    end

    Repo.insert!(%ImageHide{user_id: actor.user.id, image_id: id})
    assert {:error, :not_found} = Images.publish_image(actor, id)
  end

  test "legacy roles and keys cannot grant writes, nor bypass bans or rate limits",
       %{actor: actor} do
    image = image_fixture()
    admin = actor(admin_user_fixture())

    for denied <- [actor(), admin, %{actor | workspace_subject: nil}] do
      assert {:error, :unauthorized} = Images.create_image(denied, %{}, nil)
      assert {:error, :unauthorized} = Images.update_image_tags(denied, image.id, %{})
      assert {:error, :unauthorized} = Images.publish_image(denied, image.id)
      assert {:error, :unauthorized} = Images.create_image_destroy(denied, image.id)
    end

    assert {:error, :unauthorized} = Images.delete_image_hide(actor, image.id)
    assert {:error, :ban} = Images.delete_image(%{actor | ban: %{}}, image.id)
    assert {:error, :unauthorized} = Images.publish_image(%{actor | fingerprint: nil}, image.id)
    assert {:error, :unauthorized} = Images.batch_revert([], %{user_id: admin.user.id})

    grants(["edit_tags", "view_private"])
    privileged = %{actor | user: %{actor.user | role: "admin", bypass_rate_limits: true}}
    exceed_rate_limit(privileged, :tag_update)

    assert {:error, :rate_limited} =
             Images.update_image_tags(privileged, image.id, %{tag_input: "new"})
  end

  test "a Workspace administrator cannot call an unmounted staff context action directly" do
    workspace_admin = workspace_actor(admin_user_fixture())
    image = image_fixture(user_id: workspace_admin.user.id)

    assert {:error, :unauthorized} =
             Images.update_image_uploader(workspace_admin, image.id, %{"username" => "someone"})

    assert Repo.reload!(image).user_id == workspace_admin.user.id
    assert Repo.aggregate(ModerationLog, :count) == 0
  end

  test "every private target requires both grants in one fresh decision, even for its uploader",
       %{actor: actor} do
    image = image_fixture(user_id: actor.user.id, tags: "safe, synthetic, stage")

    deleted =
      image_fixture(
        user_id: actor.user.id,
        hidden_from_users: true,
        archive_deleted_at: DateTime.utc_now(:second)
      )

    edit = &Images.update_image_tags(actor, &1, %{tag_input: "synthetic edit"})

    for {grant, id, mutate} <- [
          {"edit_tags", image.id, edit},
          {"publish_asset", image.id, &Images.publish_image(actor, &1)},
          {"publish_asset", image.id, &Images.unpublish_image(actor, &1)},
          {"delete_asset", image.id, &Images.delete_image(actor, &1)},
          {"delete_asset", deleted.id, &Images.restore_image(actor, &1)}
        ] do
      assert {:error, :not_found} = with_one_decision([grant], fn -> mutate.(id) end)
      assert {:error, :not_found} = with_one_decision([grant], fn -> mutate.(0) end)

      assert {:error, :unauthorized} =
               with_one_decision(["view_private"], fn -> mutate.(id) end)
    end

    assert Repo.reload!(image).visibility == "private"
    assert Repo.reload!(deleted).hidden_from_users
    assert Repo.aggregate(ModerationLog, :count) == 0
    assert Repo.aggregate(TagChange, :count) == 0

    track_rate_limit(actor, :tag_update)
    on_exit(fn -> reset_tag_change_limits(attribution(actor.user)) end)
    assert {:ok, id} = with_one_decision(["edit_tags", "view_private"], fn -> edit.(image.id) end)
    assert id == image.id
    assert {:error, :not_found} = with_one_decision(["edit_tags"], fn -> edit.(id) end)
    assert Repo.aggregate(TagChange, :count) == 1
  end

  test "reserved names cannot be created, aliased, implied, imported or renamed" do
    name = "\u200e_[pUBliC] "
    refute Tag.creation_changeset(%Tag{}, %{name: name}).valid?
    refute Tag.alias_form_changeset(%Tag{}, %{target_tag: " [PrIvAtE] "}).valid?
    tag = %Tag{name: "synthetic", implied_tags: []}
    refute Tag.changeset(tag, %{implied_tag_list: "[public]"}, []).valid?

    assert {:error, :canonical_tags, :reserved_visibility_label, _} =
             Multi.new()
             |> Tags.put_canonicalize_tag_name_sets([
               {:tags, ["ordinary", name], allow_insert_new?: true}
             ])
             |> Multi.transact()

    refute Repo.exists?(Tag)
    row = Philomena.TagsFixtures.tag_fixture()

    assert {:error, rejected} =
             row
             |> change(name: name)
             |> check_constraint(:name, name: :tags_reserved_visibility_check)
             |> Repo.update(mode: :savepoint)

    assert rejected.errors[:name]
    assert Repo.reload!(row).name == row.name
  end
end
