defmodule Philomena.ArchiveVisibilityTest do
  use Philomena.DataCase, async: true

  import Philomena.AttributionFixtures
  import Philomena.ImagesFixtures
  import Philomena.UsersFixtures

  alias Philomena.Archive
  alias Philomena.Archive.Grants
  alias Philomena.Filters.Filter
  alias Philomena.Images.Image
  alias Philomena.Tags.Tag
  alias Philomena.{Multi, Tags}

  test "only the image row supplies visibility, plain on the website and bracketed in JSON" do
    tags = for name <- ~w([private] public [public] private poster), do: %Tag{name: name}

    for visibility <- ~w(public private) do
      image = %Image{visibility: visibility, tags: tags}
      assert Archive.display_labels(image) == [visibility, "poster"]
      assert Archive.labels(image) == ["[#{visibility}]", "poster"]
    end
  end

  test "both spellings select visibility and only a current grant can reveal private results" do
    viewer = workspace_actor(confirmed_user_fixture())
    public = image_fixture(visibility: "public", tags: "poster")
    private = image_fixture(tags: "poster")
    image_fixture(tags: "poster", approved: false)

    for term <- ["public", "[public]"] do
      assert search(actor(), term) == [public.id]
    end

    for term <- ["private", "[private]", "PrIvAtE, poster"] do
      assert search(actor(), term) == []
      Req.Test.expect(Grants, fn conn -> Req.Test.json(conn, %{grants: ["view_private"]}) end)
      assert search(viewer, term) == [private.id]
      Req.Test.expect(Grants, fn conn -> Req.Test.json(conn, %{grants: []}) end)
      assert search(viewer, term) == []
    end

    Req.Test.expect(Grants, fn conn -> Req.Test.json(conn, %{grants: ["view_private"]}) end)
    assert search(viewer, "(private OR public), poster") == Enum.sort([private.id, public.id])
    assert search(actor(), "(private OR public), poster") == [public.id]
    Req.Test.verify!(Grants)
  end

  test "partial names, namespaces and wildcards do not request private scope" do
    viewer = workspace_actor(confirmed_user_fixture())
    tags = "private jet, artist:private, [private] study"
    public = image_fixture(visibility: "public", tags: tags)
    image_fixture(tags: tags)

    Req.Test.stub(Grants, fn conn -> Req.Test.json(conn, %{grants: ["view_private"]}) end)

    for term <- ["private jet", "artist:private", "private*", "[private] study"] do
      assert search(viewer, term) == [public.id]
    end
  end

  test "stored filters retain ordinary tag semantics for plain names" do
    image = image_fixture(visibility: "public")
    filter = Repo.insert!(%Filter{name: "Forced", system: true, hidden_complex_str: "public"})
    user = Repo.update!(change(confirmed_user_fixture(), forced_filter_id: filter.id))

    assert search(actor(user), "public") == [image.id]
    Repo.update!(change(filter, hidden_complex_str: "[public]"))
    assert search(actor(user), "public") == []
  end

  test "plain names are reserved for tag writes, aliases, implications and direct SQL updates" do
    row = Philomena.TagsFixtures.tag_fixture()
    tag = %Tag{name: "synthetic", implied_tags: []}

    for name <- ["private", "\u200e_pUBliC ", "[private]", "[public]"] do
      refute Tag.creation_changeset(%Tag{}, %{name: name}).valid?
      refute Tag.alias_form_changeset(%Tag{}, %{target_tag: name}).valid?
      refute Tag.changeset(tag, %{implied_tag_list: name}, []).valid?

      assert {:error, :canonical_tags, :reserved_visibility_label, _} =
               Multi.new()
               |> Tags.put_canonicalize_tag_name_sets([
                 {:tags, ["ordinary", name], allow_insert_new?: true}
               ])
               |> Multi.transact()

      assert {:error, rejected} =
               row
               |> change(name: name)
               |> check_constraint(:name, name: :tags_reserved_visibility_check)
               |> Repo.update(mode: :savepoint)

      assert rejected.errors[:name]
      assert Repo.reload!(row).name == row.name
    end
  end

  defp search(viewer, term) do
    assert {:ok, %{total: total, images: images}} = Archive.list(viewer, %{"q" => term})
    assert total == length(images)
    Enum.sort(Enum.map(images, & &1.id))
  end
end
