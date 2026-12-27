defmodule Philomena.ArchiveTagCountsTest do
  use Philomena.DataCase, async: true

  import Philomena.AttributionFixtures
  import Philomena.ImagesFixtures
  import Philomena.UsersFixtures

  alias Philomena.Archive
  alias Philomena.Archive.Grants
  alias Philomena.Filters.Filter
  alias Philomena.ImageHides.ImageHide

  test "public counts include only eligible images and only the source image's tags" do
    image = image_fixture(visibility: "public", tags: "safe, oc:star chart, artist:ink drop")
    other = image_fixture(visibility: "public", tags: "safe, oc:star chart, meadow")
    image_fixture(visibility: "public", tags: "safe")
    image_fixture(visibility: "public", tags: "unrelated")
    image_fixture(tags: "safe, artist:ink drop")
    image_fixture(visibility: "public", tags: "safe", hidden_from_users: true)
    image_fixture(visibility: "public", tags: "safe", approved: false)

    image_fixture(
      visibility: "public",
      tags: "safe",
      archive_deleted_at: ~U[2026-01-01 00:00:00Z]
    )

    ids = Map.new(image.tags, &{&1.name, &1.id})

    counts = %{
      ids["safe"] => 3,
      ids["oc:star chart"] => 2,
      ids["artist:ink drop"] => 1,
      visibility: 4
    }

    assert Archive.image_tag_counts(actor(), image) == counts

    Repo.update!(change(other, visibility: "private"))

    assert Archive.image_tag_counts(actor(), image) ==
             %{
               ids["safe"] => 2,
               ids["oc:star chart"] => 1,
               ids["artist:ink drop"] => 1,
               visibility: 3
             }
  end

  test "private counts require a current grant even for tags also found on public images" do
    viewer = workspace_actor(confirmed_user_fixture())
    public = image_fixture(visibility: "public", tags: "shared")
    private = image_fixture(tags: "shared")
    image_fixture(tags: "shared")
    [tag] = private.tags

    Req.Test.expect(Grants, fn conn -> Req.Test.json(conn, %{grants: ["view_private"]}) end)
    assert Archive.image_tag_counts(viewer, private) == %{tag.id => 3, visibility: 2}
    assert Archive.image_tag_counts(viewer, public) == %{tag.id => 1, visibility: 1}
    Req.Test.expect(Grants, fn conn -> Req.Test.json(conn, %{grants: []}) end)
    assert Archive.image_tag_counts(viewer, private) == %{}
    assert Archive.image_tag_counts(actor(), private) == %{}
    Req.Test.verify!(Grants)
  end

  test "the viewer's hidden images and forced filter apply to tag totals" do
    image = image_fixture(visibility: "public", tags: "meadow")
    hidden = image_fixture(visibility: "public", tags: "meadow")
    filtered = image_fixture(visibility: "public", tags: "meadow, suppressed")
    [tag] = image.tags
    suppressed = Enum.find(filtered.tags, &(&1.name == "suppressed"))
    filter = Repo.insert!(%Filter{name: "Forced", system: true, hidden_tag_ids: [suppressed.id]})
    user = Repo.update!(change(confirmed_user_fixture(), forced_filter_id: filter.id))
    Repo.insert!(%ImageHide{user_id: user.id, image_id: hidden.id})

    assert Archive.image_tag_counts(actor(), image) == %{tag.id => 3, visibility: 3}
    assert Archive.image_tag_counts(actor(user), image) == %{tag.id => 1, visibility: 1}
    assert Archive.image_tag_counts(actor(user), filtered) == %{}
  end
end
