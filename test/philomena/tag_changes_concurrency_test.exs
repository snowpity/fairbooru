defmodule Philomena.TagChangesConcurrencyTest do
  use Philomena.ConcurrentDataCase

  import Philomena.ImagesFixtures
  import Philomena.TagsFixtures
  import Philomena.TagChangesFixtures
  import Philomena.UsersFixtures

  alias Philomena.Archive.Grants
  alias Philomena.Repo
  alias Philomena.TagChanges
  alias Philomena.TagChanges.TagChange
  alias Philomena.Tags

  @base_tags "safe, base one, base two"

  setup do
    Req.Test.stub(Grants, fn conn ->
      Req.Test.json(conn, %{grants: ["view_private", "edit_tags"]})
    end)

    :ok
  end

  defp image_tag_ids(image) do
    image
    |> Repo.preload(:tags, force: true)
    |> Map.fetch!(:tags)
    |> Enum.map(& &1.id)
  end

  test "a denied reversion cannot undo a concurrent alias migration" do
    user = confirmed_user_fixture()
    source = tag_fixture(name: unique_tag_name())
    target = tag_fixture(name: unique_tag_name())
    image = image_fixture(tags: @base_tags)
    tag_change = create_tag_change!(image, source, user, true)

    source =
      source
      |> Ecto.Changeset.change(aliased_tag_id: target.id, images_count: 1)
      |> Repo.update!()

    attributes = tag_change_attributes(user)

    results =
      concurrently([
        fn -> Tags.perform_alias(source.id, target.id) end,
        fn -> TagChanges.revert_for_worker([tag_change.id], attributes) end
      ])

    assert Enum.count(results, &(&1 == :ok)) == 1
    assert Enum.count(results, &(&1 == {:error, :unauthorized})) == 1

    ids = image_tag_ids(image)
    refute source.id in ids
    assert target.id in ids
    assert Repo.reload!(source).images_count == 0
    assert Repo.reload!(target).images_count == 1
  end

  test "a denied reversion leaves the migrated source tagging intact" do
    user = confirmed_user_fixture()
    source = tag_fixture(name: unique_tag_name())
    target = tag_fixture(name: unique_tag_name())
    image = image_fixture(tags: "#{@base_tags}, #{source.name}")
    removed_change = create_tag_change!(image, source, user, false)
    _later_add = create_tag_change!(image, source, user, true)

    source =
      source
      |> Ecto.Changeset.change(aliased_tag_id: target.id, images_count: 1)
      |> Repo.update!()

    attributes = tag_change_attributes(user)
    initial_change_count = Repo.aggregate(TagChange, :count)

    results =
      concurrently([
        fn -> Tags.perform_alias(source.id, target.id) end,
        fn -> TagChanges.revert_for_worker([removed_change.id], attributes) end
      ])

    assert Enum.count(results, &(&1 == :ok)) == 1
    assert Enum.count(results, &(&1 == {:error, :unauthorized})) == 1

    ids = image_tag_ids(image)
    refute source.id in ids
    assert target.id in ids
    assert Repo.reload!(source).images_count == 0
    assert Repo.reload!(target).images_count == 1
    assert Repo.aggregate(TagChange, :count) == initial_change_count
  end

  test "a denied reversion does not change edits after alias migration" do
    user = confirmed_user_fixture()
    source = tag_fixture(name: unique_tag_name())
    target = tag_fixture(name: unique_tag_name())
    image = image_fixture(tags: @base_tags)
    added_change = create_tag_change!(image, source, user, true)

    source =
      source
      |> Ecto.Changeset.change(aliased_tag_id: target.id, images_count: 1)
      |> Repo.update!()

    assert :ok = Tags.perform_alias(source.id, target.id)
    removed_change = create_tag_change!(image, target, user, false)
    initial_change_count = Repo.aggregate(TagChange, :count)

    assert {:error, :unauthorized} =
             TagChanges.revert_for_worker(
               [added_change.id, removed_change.id],
               tag_change_attributes(user)
             )

    ids = image_tag_ids(image)
    refute source.id in ids
    refute target.id in ids
    assert Repo.aggregate(TagChange, :count) == initial_change_count
  end
end
