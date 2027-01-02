defmodule Philomena.ArchiveAssetsTest do
  use Philomena.DataCase, async: true

  import Philomena.AttributionFixtures
  import Philomena.ImagesFixtures
  import Philomena.UsersFixtures

  alias Philomena.Archive
  alias Philomena.Archive.Grants
  alias Philomena.Galleries.{Gallery, Interaction}
  alias Philomena.ImageFeatures.ImageFeature
  alias Philomena.ImageHides.ImageHide
  alias Philomena.Images.Asset

  setup do
    viewer = workspace_actor(confirmed_user_fixture())
    original = image_fixture(visibility: "public", tags: "safe, old")
    asset = Repo.insert!(%Asset{id: original.id, name: "banner-2027"})
    original = Repo.update!(change(original, asset_id: asset.id))

    published =
      image_fixture(asset_id: asset.id, asset_version: 2, visibility: "public", tags: "safe, new")

    draft =
      image_fixture(
        asset_id: asset.id,
        asset_version: 3,
        review_state: "needs_tagging",
        tags: "safe, batch"
      )

    asset = Repo.update!(change(asset, latest_id: draft.id, public_id: published.id))
    grant(["view_private"])
    %{original: original, published: published, draft: draft, asset: asset, viewer: viewer}
  end

  test "the same asset name and number follow different versions for public and preview reads",
       ctx do
    %{viewer: viewer, asset: asset, published: published, draft: draft, original: original} = ctx

    for reference <- [asset.id, to_string(asset.id), asset.name] do
      assert {:ok, public} = Archive.resolve_asset(actor(), reference, %{})
      assert public.id == published.id
      assert public.asset.name == asset.name
      assert {:ok, preview} = Archive.resolve_asset(viewer, reference, %{})
      assert preview.id == draft.id
      assert {:ok, pinned} = Archive.resolve_asset(actor(), reference, %{"v" => "1"})
      assert pinned.id == original.id
      assert {:error, :not_found} = Archive.resolve_asset(actor(), reference, %{"v" => "3"})
    end

    assert {:ok, direct} = Archive.fetch(actor(), original.id)
    assert direct.asset.name == asset.name
    assert Archive.publicly_visible?(published)
    refute Archive.publicly_visible?(original)

    assert Archive.version_history(actor(), direct) == [
             %{id: published.id, version: 2, visibility: "public", current: true},
             %{id: original.id, version: 1, visibility: "public", current: false}
           ]

    assert [%{version: 3, current: true}, %{version: 2, current: false}, %{version: 1}] =
             Archive.version_history(viewer, direct)
  end

  test "a malformed or unavailable pin cannot select the current image", %{asset: asset} do
    for pin <- ["", "0", "-1", "+2", "1.0", "not-a-number", "99", "2147483648", %{}, ["1"]] do
      assert {:error, :not_found} = Archive.resolve_asset(actor(), asset.name, %{"v" => pin})
    end

    for reference <- ["", "2147483648", "no-such-name", "-1", "banner-2027\n", %{}] do
      assert {:error, :not_found} = Archive.resolve_asset(actor(), reference, %{})
    end
  end

  test "filtering a version never promotes a different match or discloses the filtered image",
       ctx do
    %{asset: asset, viewer: viewer, published: published, draft: draft} = ctx
    Repo.insert!(%ImageHide{user_id: viewer.user.id, image_id: draft.id})
    assert {:error, :not_found} = Archive.resolve_asset(viewer, asset.id, %{})
    assert {:error, :not_found} = Archive.resolve_asset(viewer, asset.id, %{"v" => "3"})
    assert {:ok, %{total: 0}} = Archive.list(viewer, %{"scope" => "all", "q" => "safe"})

    assert [%{version: 2, current: false}, %{version: 1}] =
             Archive.version_history(viewer, published)

    Repo.update!(change(published, archive_deleted_at: DateTime.utc_now(:second)))
    assert {:error, :not_found} = Archive.resolve_asset(actor(), asset.name, %{})
    assert {:error, :not_found} = Archive.resolve_asset(actor(), asset.name, %{"v" => "2"})
    assert {:ok, %{total: 0}} = Archive.list(actor(), %{"q" => "safe"})
    assert [%{version: 1, current: false}] = Archive.version_history(actor(), published)
  end

  test "search and tag counts use the selected version before applying terms or pagination",
       ctx do
    %{published: published, draft: draft, viewer: viewer, original: original} = ctx
    assert {:ok, %{total: 0}} = Archive.list(actor(), %{"q" => "old"})
    assert {:ok, %{total: 0}} = Archive.list(viewer, %{"scope" => "all", "q" => "new"})

    assert {:ok, %{total: 1, images: [current]}} =
             Archive.list(actor(), %{"q" => "*", "per_page" => "1"})

    assert current.id == published.id
    assert {:ok, %{total: 1, images: [private]}} = Archive.list(viewer, %{"q" => "private"})
    assert private.id == draft.id

    assert {:ok, %{tags: [%{name: "new", images: 1}, %{name: "safe", images: 1}]}} =
             Archive.tags(actor(), %{})

    assert {:ok, %{tags: [%{name: "batch", images: 1}, %{name: "safe", images: 1}]}} =
             Archive.tags(viewer, %{"scope" => "all"})

    safe = Enum.find(original.tags, &(&1.name == "safe"))
    assert Archive.image_tag_counts(actor(), original) == %{safe.id => 1, visibility: 1}
  end

  test "gallery positions, membership queries and totals follow replacements alongside legacy rows",
       ctx do
    %{asset: asset, published: published, draft: draft, viewer: viewer} = ctx
    plain = image_fixture(visibility: "public")

    gallery =
      Repo.insert!(%Gallery{user_id: viewer.user.id, title: "Site", thumbnail_id: asset.id})

    for {id, position} <- [{plain.id, 0}, {asset.id, 1}] do
      Repo.insert!(%Interaction{gallery_id: gallery.id, image_id: id, position: position})
    end

    Repo.insert!(%ImageFeature{user_id: viewer.user.id, image_id: asset.id})

    for {reader, scope, expected} <- [{actor(), "public", published}, {viewer, "all", draft}] do
      params = %{"scope" => scope}

      assert {:ok, %{total: 2, images: [first, second]}} =
               Archive.list(reader, params, {:gallery, gallery.id})

      assert first.id == plain.id
      assert second.id == expected.id

      assert {:ok, %{total: 1, galleries: [%{image_count: 2}]}} =
               Archive.galleries(reader, params)

      assert {:ok, %{total: 2}} =
               Archive.list(reader, Map.put(params, "q", "gallery_id:#{gallery.id}"))

      assert {:ok, %{images: [featured]}} = Archive.list(reader, params, :featured)
      assert featured.id == expected.id
    end

    assert Archive.version_history(actor(), plain) == []
  end

  test "the tagging queue needs both grants and includes only current processed private work",
       ctx do
    %{viewer: viewer, draft: draft, asset: asset} = ctx
    params = %{"review" => "needs_tagging"}
    assert {:error, :invalid_search} = Archive.list(actor(), params)
    assert {:error, :invalid_search} = Archive.list(viewer, params)
    grant(["edit_tags"])
    assert {:error, :invalid_search} = Archive.list(viewer, params)
    grant(["view_private", "edit_tags"])

    image_fixture()
    assert {:ok, %{total: 1, images: [pending]}} = Archive.list(viewer, params)
    assert pending.id == draft.id

    draft = Repo.update!(change(draft, processed: false))
    assert {:ok, %{total: 0}} = Archive.list(viewer, params)
    assert {:error, :not_found} = Archive.resolve_asset(viewer, asset.name, %{"v" => "3"})
    assert {:error, :not_found} = Archive.resolve_asset(viewer, asset.name, %{})

    Repo.update!(change(draft, processed: true, review_state: "ready"))
    assert {:ok, %{total: 0}} = Archive.list(viewer, params)
  end

  test "bulk matches include eligible prior versions and honor private access and hides", ctx do
    %{published: published, draft: draft, viewer: viewer, original: original} = ctx
    digests = [original.image_orig_sha512_hash, draft.image_orig_sha512_hash]
    Repo.insert!(%ImageHide{user_id: viewer.user.id, image_id: published.id})
    matches = Archive.batch_matches(viewer, digests, [published.id])
    assert Enum.sort(Enum.map(matches, & &1.id)) == Enum.sort([original.id, draft.id])
    assert Enum.all?(matches, &(&1.asset.name == "banner-2027" and is_list(&1.tags)))
    assert [visible] = Archive.batch_matches(actor(), digests, [draft.id])
    assert visible.id == original.id
  end

  defp grant(grants) do
    Req.Test.stub(Grants, fn conn -> Req.Test.json(conn, %{grants: grants}) end)
  end
end
