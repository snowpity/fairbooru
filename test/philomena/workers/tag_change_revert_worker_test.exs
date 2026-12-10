defmodule Philomena.TagChangeRevertWorkerTest do
  use Philomena.DataCase, async: true

  # The worker runs synchronously here; only its reindex side effects are
  # dead Exq enqueues, so the tests stay Postgres-only.

  import Philomena.AttributionFixtures
  import Philomena.ImagesFixtures
  import Philomena.UsersFixtures

  alias Philomena.Archive.Grants
  alias Philomena.Images
  alias Philomena.TagChangeRevertWorker
  alias Philomena.TagChanges.TagChange

  # Images validate a 3-tag minimum, so every input keeps these on top of
  # whatever tag the test adds or removes.
  @base_tags "safe, base one, base two"

  setup do
    reset_tag_change_limits()
    user = workspace_actor(confirmed_user_fixture()).user
    reset_tag_change_limits(attribution(user))

    Req.Test.stub(Grants, fn conn ->
      Req.Test.json(conn, %{grants: ["view_private", "edit_tags"]})
    end)

    {:ok, user: user}
  end

  defp change_tags!(image, user, old_input, new_input) do
    reset_tag_change_limits(attribution(user))
    arrangement_actor = workspace_actor(user)

    assert {:ok, id} =
             Images.update_image_tags(
               arrangement_actor,
               image.id,
               %{"old_tag_input" => old_input, "tag_input" => new_input}
             )

    assert id == image.id
  end

  defp full_revert!(user, batch_size) do
    TagChangeRevertWorker.perform(%{
      "user_id" => user.id,
      "attributes" => %{
        "ip" => "203.0.113.99",
        "fingerprint" => "c1774e9294a",
        "user_id" => moderator_user_fixture().id,
        "batch_size" => batch_size
      }
    })
  end

  defp assert_revert_denied!(user, batch_size) do
    assert_raise RuntimeError, "tag change batch revert failed: :unauthorized", fn ->
      full_revert!(user, batch_size)
    end
  end

  defp image_tag_names(image) do
    image
    |> Repo.preload(:tags, force: true)
    |> Map.fetch!(:tags)
    |> Enum.map(& &1.name)
  end

  defp tag_change_count(image) do
    Repo.aggregate(from(tag_change in TagChange, where: tag_change.image_id == ^image.id), :count)
  end

  test "a full revert cannot remove tags the user added", %{user: user} do
    image_a = image_fixture(tags: @base_tags)
    image_b = image_fixture(tags: @base_tags)
    change_tags!(image_a, user, @base_tags, "#{@base_tags}, vandal tag")
    change_tags!(image_b, user, @base_tags, "#{@base_tags}, vandal tag")

    assert tag_change_count(image_a) == 1
    assert tag_change_count(image_b) == 1

    assert_revert_denied!(user, 1)

    assert "vandal tag" in image_tag_names(image_a)
    assert "vandal tag" in image_tag_names(image_b)
    assert tag_change_count(image_a) == 1
    assert tag_change_count(image_b) == 1
  end

  test "a full revert cannot restore tags the user removed", %{user: user} do
    image = image_fixture(tags: "#{@base_tags}, original tag")
    change_tags!(image, user, "#{@base_tags}, original tag", @base_tags)

    assert_revert_denied!(user, 1)

    refute "original tag" in image_tag_names(image)
    assert tag_change_count(image) == 1
  end

  test "a self-canceled add/remove pair remains unchanged when reversion is denied",
       %{user: user} do
    image = image_fixture(tags: @base_tags)
    change_tags!(image, user, @base_tags, "#{@base_tags}, vandal tag")
    change_tags!(image, user, "#{@base_tags}, vandal tag", @base_tags)

    assert_revert_denied!(user, 100)

    refute "vandal tag" in image_tag_names(image)
    assert tag_change_count(image) == 2
  end

  test "a self-canceled pair is not changed by a denied batched reversion", %{user: user} do
    image = image_fixture(tags: @base_tags)
    change_tags!(image, user, @base_tags, "#{@base_tags}, vandal tag")
    change_tags!(image, user, "#{@base_tags}, vandal tag", @base_tags)

    assert_revert_denied!(user, 1)

    refute "vandal tag" in image_tag_names(image)
    assert tag_change_count(image) == 2
  end

  test "denied reversion does not mutate images with more changes than a batch", %{user: user} do
    image_a = image_fixture(tags: @base_tags)
    image_b = image_fixture(tags: @base_tags)
    change_tags!(image_a, user, @base_tags, "#{@base_tags}, vandal tag")
    change_tags!(image_b, user, @base_tags, "#{@base_tags}, vandal one")

    change_tags!(
      image_b,
      user,
      "#{@base_tags}, vandal one",
      "#{@base_tags}, vandal one, vandal two"
    )

    change_tags!(
      image_b,
      user,
      "#{@base_tags}, vandal one, vandal two",
      "#{@base_tags}, vandal two"
    )

    assert_revert_denied!(user, 2)

    assert "vandal tag" in image_tag_names(image_a)

    names_b = image_tag_names(image_b)
    assert "vandal one" not in names_b
    assert "vandal two" in names_b
    assert "safe" in names_b
    assert tag_change_count(image_a) == 1
    assert tag_change_count(image_b) == 3
  end

  test "a self-canceled remove/add pair is unchanged by denied reversion", %{user: user} do
    image = image_fixture(tags: "#{@base_tags}, original tag")
    change_tags!(image, user, "#{@base_tags}, original tag", @base_tags)
    change_tags!(image, user, @base_tags, "#{@base_tags}, original tag")

    assert_revert_denied!(user, 1)

    assert "original tag" in image_tag_names(image)
    assert tag_change_count(image) == 2
  end
end
