defmodule Philomena.Images.BulkTest do
  use Philomena.DataCase, async: false

  import Philomena.AsyncUpload
  import Philomena.AttributionFixtures
  import Philomena.FiltersFixtures
  import Philomena.ImagesFixtures
  import Philomena.UsersFixtures

  alias Philomena.{Archive, Images, Users}
  alias Philomena.Archive.{Grants, Janny}
  alias Philomena.Images.{Asset, BatchItem, BatchTransfers, Bulk, Image, Thumbnailer}
  alias Philomena.TagChanges.TagChange

  @grants ~w(view_private create_asset edit_tags publish_asset delete_asset)
  @new %{"choice" => "new", "name" => "banner"}

  def request(:get, _, _, _, _) do
    {:ok,
     %{
       status_code: 200,
       headers: [],
       body: File.read!("test/support/fixtures/files/upload-test.png")
     }}
  end

  def request(method, url, body, headers, options),
    do: Philomena.ExAwsHttpClientStub.request(method, url, body, headers, options)

  setup do
    filter = system_filter_fixture()
    user = confirmed_user_fixture() |> change(current_filter_id: filter.id) |> Repo.update!()
    {:ok, user} = Users.bind_workspace_subject(user.id, "synthetic-#{user.id}")
    actor = %{actor(user) | workspace_subject: user.google_subject}
    allow_async_uploads()
    track_rate_limit(actor, :image_create)
    track_rate_limit(actor, :tag_update)
    on_exit(fn -> reset_tag_change_limits(attribution(user)) end)
    grants(@grants)
    %{actor: actor}
  end

  defp grants(list), do: Req.Test.stub(Grants, &Req.Test.json(&1, %{grants: list}))

  test "a failed replacement cannot block the next version or take over if it finishes late", %{
    actor: actor
  } do
    original = image_fixture(user_id: actor.user.id, visibility: "public")

    asset =
      Repo.insert!(%Asset{
        id: original.id,
        owner_id: actor.user.id,
        name: "banner",
        latest_id: original.id,
        public_id: original.id
      })

    Repo.update!(change(original, asset_id: asset.id))

    failed =
      image_fixture(
        asset_id: asset.id,
        asset_version: 2,
        user_id: actor.user.id,
        processed: false,
        thumbnails_generated: false
      )

    assert {:ok, %{id: batch, items: [item]}} = Bulk.create(actor, manifest())

    decision = %{
      "id" => item.id,
      "name" => "banner",
      "choice" => "replace",
      "target_id" => original.id
    }

    assert {:ok, _} = Bulk.choices(actor, batch, %{"items" => [decision]})
    assert {:ok, _} = Bulk.upload(actor, batch, item.id, decision, media_png_upload())
    await_async_upload()
    finish(failed)
    assert Repo.reload!(asset).latest_id == original.id
    newest = Repo.get_by!(Image, asset_id: asset.id, asset_version: 3)
    finish(newest)
    assert Repo.reload!(asset).latest_id == newest.id
    assert Repo.reload!(asset).public_id == original.id
  end

  test "publication rechecks artist restrictions after review", %{actor: actor} do
    image =
      image_fixture(
        user_id: actor.user.id,
        tags: "safe, poster, artist:test",
        review_state: "needs_tagging"
      )

    asset =
      Repo.insert!(%Asset{
        id: image.id,
        name: "banner",
        owner_id: actor.user.id,
        latest_id: image.id
      })

    Repo.update!(change(image, asset_id: asset.id))
    assert {:ok, _} = Bulk.review(actor, image.id)
    tag = Repo.get_by!(Philomena.Tags.Tag, name: "artist:test")

    Philomena.DnpEntriesFixtures.dnp_entry_fixture(confirmed_user_fixture(), tag, %{
      "dnp_type" => "Artist Upload Only",
      state: "listed"
    })

    assert {:error, :invalid} = Images.publish_image(actor, image.id)
    assert is_nil(Repo.reload!(asset).public_id)
    assert Repo.reload!(image).visibility == "private"
  end

  test "keep both can split a legacy image reference into a new name", %{actor: actor} do
    image = image_fixture(user_id: actor.user.id)
    name = "image-#{image.id}"

    assert {:ok, %{items: [item]} = batch} =
             Bulk.create(actor, manifest(%{"target_id" => image.id, "name" => name}))

    assert {:ok, %{items: [copy]}} =
             Bulk.choices(actor, batch.id, %{
               "items" => [%{"id" => item.id, "name" => name, "choice" => "new"}]
             })

    assert copy.status == "pending" and copy.name == name <> "-2"
    assert is_nil(copy.target_id)
    refute Repo.exists?(Asset)
  end

  defp manifest(attrs \\ %{}) do
    file = Map.merge(%{"name" => "banner", "digest" => png_upload_sha512()}, attrs)
    %{"tag" => "mare fair 2027", "rating" => "safe", "permission" => true, "items" => [file]}
  end

  defp finish(image) do
    image
    |> Images.update_thumbnail_metadata!(%{}, :thumbnail)
    |> Images.update_thumbnail_metadata!(%{}, :process)
  end

  test "a private two-tag submission reaches builds only after processing and requires review", %{
    actor: actor
  } do
    params = Map.put(manifest(), "submission_visibility", "public")
    assert {:ok, %{items: [item]} = batch} = Bulk.create(actor, params)
    assert item.status == "pending"

    assert {:ok, %{status: "processing"}} =
             Bulk.upload(actor, batch.id, item.id, @new, media_png_upload())

    await_async_upload()
    assert {:ok, %{status: "processing"}} = Bulk.upload(actor, batch.id, item.id, @new, nil)
    image = Repo.one!(Image)
    assert image.review_state == "needs_tagging" and image.visibility == "private"
    assert image.asset_id == image.id
    assert Repo.get!(Asset, image.id).owner_id == actor.user.id

    assert Enum.sort(Enum.map(Repo.preload(image, :tags).tags, & &1.name)) == [
             "mare fair 2027",
             "safe"
           ]

    assert {:error, :not_found} = Archive.resolve_asset(actor, "banner", %{})
    assert {:error, :invalid} = Bulk.review(actor, image.id)
    original = Application.fetch_env!(:philomena, :s3_primary_options)
    on_exit(fn -> Application.put_env(:philomena, :s3_primary_options, original) end)

    Application.put_env(
      :philomena,
      :s3_primary_options,
      Keyword.put(original, :http_client, __MODULE__)
    )

    Thumbnailer.generate_thumbnails(image.id)
    assert {:ok, %{items: [%{status: "ready"}]}} = Bulk.show(actor, batch.id)
    assert {:ok, %{id: id}} = Archive.resolve_asset(actor, "banner", %{})
    assert id == image.id
    assert {:error, :invalid} = Images.publish_image(actor, id)
    assert {:error, :invalid} = Bulk.review(actor, id)
    grants(~w(view_private edit_tags))
    assert {:ok, ^id} = Images.update_image_tags(actor, id, %{"tag_input" => "poster"})
    assert {:ok, ^id} = Bulk.review(actor, id)
    assert Repo.reload!(image).visibility == "private"
    assert {:error, :unauthorized} = Images.publish_image(actor, id)
    grants(~w(view_private publish_asset))
    assert {:ok, ^id} = Images.publish_image(actor, id)
    grants([])
    assert {:ok, %{id: ^id}} = Archive.resolve_asset(actor, id, %{})
  end

  test "a new version retains its owner, private preview and individually withdrawable links", %{
    actor: actor
  } do
    original = image_fixture(visibility: "public", user_id: actor.user.id)
    name = "image-#{original.id}"

    assert {:ok, %{items: [item]} = batch} =
             Bulk.create(actor, manifest(%{"target_id" => original.id, "name" => name}))

    assert item.replaceable
    choice = %{"id" => item.id, "name" => name, "choice" => "replace", "target_id" => original.id}

    assert {:ok, %{items: [%{choice: "replace"}]}} =
             Bulk.choices(actor, batch.id, %{"items" => [choice]})

    assert {:ok, _} = Bulk.upload(actor, batch.id, item.id, choice, media_png_upload())
    await_async_upload()
    row = Repo.get!(BatchItem, item.id)
    replacement = Repo.get!(Image, row.image_id)
    assert replacement.asset_id == original.id and replacement.asset_version == 2
    assert Repo.get!(Asset, original.id).owner_id == actor.user.id
    assert {:ok, %{asset_version: 1}} = Archive.resolve_asset(actor, name, %{})
    BatchTransfers.failed(replacement.id)
    assert {:ok, %{items: [%{status: "failed"}]}} = Bulk.show(actor, batch.id)

    assert {:ok, %{status: "processing"}} =
             Bulk.upload(actor, batch.id, item.id, choice, media_png_upload())

    assert Repo.aggregate(Image, :count) == 2
    finish(replacement)
    assert {:ok, %{asset_version: 2}} = Archive.resolve_asset(actor, original.id, %{})
    grants([])
    assert {:ok, %{asset_version: 1}} = Archive.resolve_asset(actor, name, %{})
    assert {:error, :not_found} = Archive.resolve_asset(actor, name, %{"v" => "2"})
    grants(@grants)
    assert {:ok, _} = Images.update_image_tags(actor, replacement.id, %{"tag_input" => "poster"})
    assert {:ok, _} = Bulk.review(actor, replacement.id)
    assert {:ok, _} = Images.publish_image(actor, replacement.id)
    finish(Repo.reload!(original))
    assert {:ok, %{asset_version: 2}} = Archive.resolve_asset(actor, name, %{})
    grants([])
    assert {:ok, %{asset_version: 1}} = Archive.resolve_asset(actor, name, %{"v" => "1"})
    grants(@grants)
    assert {:ok, _} = Images.unpublish_image(actor, original.id)
    grants([])
    assert {:error, :not_found} = Archive.resolve_asset(actor, name, %{"v" => "1"})
    assert {:error, :not_found} = Archive.fetch(actor, original.id)
    assert {:ok, %{asset_version: 2}} = Archive.resolve_asset(actor, name, %{})
  end

  test "reusing a visible match adds only the shared tag once with fresh publication consent", %{
    actor: actor
  } do
    existing =
      image_fixture(
        tags: "safe, poster, illustration",
        visibility: "public",
        image_orig_sha512_hash: png_upload_sha512()
      )

    assert {:ok, %{items: [item]} = batch} = Bulk.create(actor, manifest())
    assert item.status == "duplicate" and item.public and item.can_tag

    assert {:error, :conflict} =
             Bulk.tag(actor, batch.id, item.id, %{"image_id" => existing.id, "public" => false})

    attrs = %{"image_id" => existing.id, "public" => true}

    for _ <- 1..2 do
      assert {:ok, %{status: "tagged"}} = Bulk.tag(actor, batch.id, item.id, attrs)
    end

    assert Repo.aggregate(Image, :count) == 1
    assert Repo.aggregate(TagChange, :count) == 1
    image = Repo.reload!(existing) |> Repo.preload(:tags)
    assert image.visibility == "public"

    assert Enum.sort(Enum.map(image.tags, & &1.name)) == [
             "illustration",
             "mare fair 2027",
             "poster",
             "safe"
           ]
  end

  test "hidden matches stay hidden and a different file cannot fulfill a receipt", %{actor: actor} do
    image = image_fixture()
    grants(["create_asset"])

    assert {:ok, %{items: [item]} = batch} =
             Bulk.create(actor, manifest(%{"digest" => image.image_orig_sha512_hash}))

    assert item.status == "pending" and is_nil(item.image_id) and not item.can_tag
    assert {:error, :conflict} = Bulk.upload(actor, batch.id, item.id, @new, media_png_upload())
    assert Repo.aggregate(Image, :count) == 1
    assert Repo.aggregate(Asset, :count) == 0
  end

  test "only a verified leadership decision allows another person's replacement", %{actor: actor} do
    image = image_fixture(visibility: "public", user_id: confirmed_user_fixture().id)
    old = Application.get_env(:philomena, :art_access, false)
    Application.put_env(:philomena, :art_access, true)
    on_exit(fn -> Application.put_env(:philomena, :art_access, old) end)

    for direct <- [true, false] do
      data = %{active: true, version: 42, grants: @grants}
      data = if direct, do: Map.put(data, :kind, "workspace_grant"), else: data
      Req.Test.stub(Grants, &Req.Test.json(&1, data))
      assert {:ok, decision} = Janny.resolve(:workspace, actor.workspace_subject)

      access =
        Map.merge(decision, %{
          kind: :workspace,
          subject: actor.workspace_subject,
          user_id: actor.user.id
        })

      current = %{actor | archive_access: access}
      assert Bulk.replaceable?(current, image) == not direct
      refute Bulk.replaceable?(%{current | workspace_subject: nil}, image)
    end
  end

  test "keep both saves a fresh name without touching the existing asset", %{actor: actor} do
    original = image_fixture(user_id: actor.user.id)

    Repo.insert!(%Asset{
      id: original.id,
      owner_id: actor.user.id,
      name: "banner",
      latest_id: original.id
    })

    original |> change(asset_id: original.id) |> Repo.update!()
    assert {:ok, %{items: [item]} = batch} = Bulk.create(actor, manifest())
    assert item.status == "conflict" and item.replaceable

    assert {:ok, %{items: [%{name: "banner-2", status: "pending"}]}} =
             Bulk.choices(actor, batch.id, %{"items" => [Map.put(@new, "id", item.id)]})

    assert {:ok, _} =
             Bulk.upload(
               actor,
               batch.id,
               item.id,
               %{@new | "name" => "banner-2"},
               media_png_upload()
             )

    await_async_upload()
    assert Repo.aggregate(Asset, :count) == 2
    assert Repo.get!(Asset, original.id).latest_id == original.id
  end
end
