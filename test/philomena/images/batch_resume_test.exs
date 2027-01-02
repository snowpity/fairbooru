defmodule Philomena.Images.BatchResumeTest do
  use Philomena.DataCase, async: false

  import Philomena.AttributionFixtures
  import Philomena.ImagesFixtures
  import Philomena.UsersFixtures

  alias Philomena.Archive.Grants
  alias Philomena.Images.{Asset, Batch, BatchItem, Bulk, Image}

  setup do
    previous = Application.fetch_env(:philomena, :art_access)
    Application.put_env(:philomena, :art_access, true)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:philomena, :art_access, value)
        :error -> Application.delete_env(:philomena, :art_access)
      end
    end)

    Req.Test.stub(Grants, fn _ -> flunk("Unexpected fallback to a legacy grant lookup") end)
    %{actor: uploader()}
  end

  defp uploader do
    actor = workspace_actor(confirmed_user_fixture())

    access = %{
      user_id: actor.user.id,
      subject: actor.workspace_subject,
      version: 1,
      kind: :workspace,
      grants: [:view_private, :create_asset]
    }

    %{actor | archive_access: access}
  end

  defp file(n) do
    digest = :crypto.hash(:sha512, "sample-#{n}") |> Base.encode16(case: :lower)
    %{"name" => "poster-#{n}", "digest" => digest}
  end

  defp manifest(files) do
    %{"permission" => true, "tag" => "sample posters", "rating" => "safe", "items" => files}
  end

  test "two resumes preserve 196 accepted files and leave only failed and missing files to retry",
       %{actor: actor} do
    files =
      1..300
      |> Enum.map(&file/1)
      |> List.update_at(0, &Map.put(&1, "rating", "suggestive"))
      |> List.update_at(196, &Map.put(&1, "digest", png_upload_sha512()))

    assert {:ok, batch} = Bulk.create(actor, manifest(files))
    assert Enum.frequencies_by(batch.items, & &1.status) == %{"pending" => 300}
    ids = interrupted_import(actor, batch)

    assert {:ok, first} = Bulk.show(actor, to_string(batch.id))

    assert Enum.frequencies_by(first.items, & &1.status) ==
             %{"ready" => 184, "processing" => 12, "failed" => 4, "pending" => 100}

    assert first.tag == "sample posters"
    assert first.rating == "safe"
    assert hd(first.items).rating == "suggestive"
    assert Enum.map(first.items, & &1.digest) == Enum.map(files, & &1["digest"])
    assert Enum.map(Enum.take(first.items, 196), & &1.image_id) == Enum.take(ids, 196)

    # The response can be lost before or after processing. Replaying the
    # transfer must return the original receipt in either case.
    for i <- [0, 184] do
      item = Enum.at(first.items, i)
      attrs = %{"name" => item.name, "choice" => "new"}
      assert {:ok, ^item} = Bulk.upload(actor, batch.id, item.id, attrs, media_png_upload())
    end

    assert {:ok, ^first} = Bulk.show(actor, batch.id)
    retry_stored_file(actor, first, ids)
    assert Repo.aggregate(BatchItem, :count) == 300
    assert Repo.aggregate(Image, :count) == 200
    assert Repo.aggregate(Asset, :count) == 200
    refute Repo.exists?(from i in Image, where: i.asset_version != 1 or i.asset_id != i.id)
  end

  test "a different uploader or a revoked assignment cannot resume or change an import",
       %{actor: actor} do
    assert {:ok, %{id: id, items: [item]} = batch} = Bulk.create(actor, manifest([file(1)]))
    other = uploader()
    revoked = put_in(actor.archive_access.grants, [:view_private])
    assert {:ok, %{batches: []}} = Bulk.page(other, nil)

    for {viewer, reason} <- [{other, :not_found}, {revoked, :unauthorized}] do
      assert {:error, ^reason} = Bulk.show(viewer, id)
      assert {:error, ^reason} = Bulk.choices(viewer, id, %{"items" => [%{"id" => item.id}]})
      assert {:error, ^reason} = Bulk.upload(viewer, id, item.id, %{}, nil)

      assert {:error, ^reason} =
               Bulk.tag(viewer, id, item.id, %{"image_id" => 1, "public" => true})
    end

    assert {:error, :not_found} = Bulk.show(actor, "not-a-batch")
    assert {:error, :not_found} = Bulk.upload(actor, id, "not-an-item", %{}, nil)
    assert {:ok, ^batch} = Bulk.show(actor, id)
    refute Repo.exists?(Image)
  end

  test "a saved replacement is invalidated when a different version becomes current",
       %{actor: actor} do
    original = image_fixture(user_id: actor.user.id)

    asset =
      Repo.insert!(%Asset{
        id: original.id,
        latest_id: original.id,
        owner_id: actor.user.id,
        name: "poster-1"
      })

    Repo.update!(change(original, asset_id: asset.id))
    assert {:ok, %{id: id, items: [item]}} = Bulk.create(actor, manifest([file(1)]))

    choice = %{
      "id" => item.id,
      "name" => item.name,
      "choice" => "replace",
      "target_id" => original.id
    }

    assert {:ok, saved} = Bulk.choices(actor, id, %{"items" => [choice]})
    assert hd(saved.items).choice == "replace"
    assert {:ok, ^saved} = Bulk.show(actor, id)

    newer = image_fixture(user_id: actor.user.id, asset_id: asset.id, asset_version: 2)
    Repo.update!(change(asset, latest_id: newer.id))
    assert {:ok, %{items: [stale]}} = Bulk.show(actor, id)
    assert stale.conflict_id == newer.id
    assert is_nil(stale.choice)
    assert {:error, :conflict} = Bulk.choices(actor, id, %{"items" => [choice]})
    assert {:error, :conflict} = Bulk.upload(actor, id, item.id, choice, media_png_upload())
    assert Repo.aggregate(Image, :count) == 2
    assert Repo.get!(Asset, asset.id).latest_id == newer.id
    assert is_nil(Repo.get!(BatchItem, item.id).image_id)
  end

  test "a malformed manifest never leaves a partial batch", %{actor: actor} do
    first = file(1)
    valid = manifest([first])

    for tag <- ["", "safe", "public", "[private]", "first, second", String.duplicate("x", 101)] do
      assert {:error, :tag} = Bulk.create(actor, %{valid | "tag" => tag})
    end

    assert {:error, :rating} = Bulk.create(actor, %{valid | "rating" => "unknown"})
    assert {:error, :manifest} = Bulk.create(actor, %{valid | "permission" => false})

    for items <- [
          [],
          List.duplicate(first, 1001),
          [first, nil],
          [first, %{first | "name" => "same-content"}],
          [first, %{file(2) | "name" => first["name"]}],
          [first, Map.put(file(2), "rating", "unknown")],
          [%{first | "name" => "folder/notes.png"}],
          [%{first | "name" => "123"}],
          [%{first | "digest" => "bad"}]
        ] do
      assert {:error, :manifest} = Bulk.create(actor, manifest(items))
    end

    refute Repo.exists?(Batch)
    refute Repo.exists?(BatchItem)
  end

  defp retry_stored_file(actor, batch, ids) do
    [retry, changed] = Enum.slice(batch.items, 196, 2)
    assert {:error, :conflict} = Bulk.upload(actor, batch.id, changed.id, %{}, media_png_upload())

    for _ <- 1..2 do
      assert {:ok, %{status: "processing"}} =
               Bulk.upload(actor, batch.id, retry.id, %{}, media_png_upload())

      assert Repo.get!(BatchItem, retry.id).image_id == Enum.at(ids, 196)
    end

    assert {:ok, resumed} = Bulk.show(actor, batch.id)
    assert Enum.take(resumed.items, 196) == Enum.take(batch.items, 196)

    assert Enum.frequencies_by(resumed.items, & &1.status) ==
             %{"ready" => 184, "processing" => 13, "failed" => 3, "pending" => 100}
  end

  # Model 196 accepted transfers and four failed processing jobs without running the worker.
  defp interrupted_import(actor, batch) do
    now = DateTime.utc_now(:second)
    accepted = Enum.take(batch.items, 200)

    rows =
      for {item, n} <- Enum.with_index(accepted, 1) do
        %{
          ip: actor.ip,
          fingerprint: actor.fingerprint,
          user_id: actor.user.id,
          image_is_animated: false,
          image_orig_size: 1024,
          image_orig_sha512_hash: item.digest,
          first_seen_at: now,
          created_at: now,
          updated_at: now,
          approved: true,
          processed: n <= 184,
          thumbnails_generated: n <= 184,
          review_state: "needs_tagging"
        }
      end

    {200, images} =
      Repo.insert_all(Image, rows, returning: [:id, :image_orig_sha512_hash, :processed])

    by_digest = Map.new(images, &{&1.image_orig_sha512_hash, &1})

    assets =
      for item <- accepted do
        image = by_digest[item.digest]

        %{
          id: image.id,
          owner_id: actor.user.id,
          name: item.name,
          latest_id: if(image.processed, do: image.id)
        }
      end

    Repo.insert_all(Asset, assets)

    Repo.update_all(
      from(i in Image, where: i.user_id == ^actor.user.id, update: [set: [asset_id: i.id]]),
      []
    )

    receipts =
      from b in BatchItem,
        join: i in Image,
        on: i.image_orig_sha512_hash == b.digest,
        where: b.batch_id == ^batch.id,
        update: [set: [image_id: i.id, status: "processing"]]

    Repo.update_all(receipts, [])
    ready_ids = Enum.map(Enum.take(accepted, 184), & &1.id)
    failed_ids = Enum.map(Enum.slice(batch.items, 196, 4), & &1.id)
    Repo.update_all(from(b in BatchItem, where: b.id in ^ready_ids), set: [status: "ready"])

    Repo.update_all(from(b in BatchItem, where: b.id in ^failed_ids),
      set: [status: "retry_processing"]
    )

    Enum.map(assets, & &1.id)
  end
end
