defmodule Philomena.Images.BatchTransfers do
  @moduledoc false

  import Ecto.Query
  import Ecto.Changeset
  alias Philomena.{Archive, Multi, Repo}
  alias Philomena.Images.{BatchItem, BatchPreview, Image, Versions}
  alias PhilomenaMedia.{Sha512, Upload}

  def put_validation(multi, nil), do: multi

  def put_validation(multi, %{tag: tag, item: item}) do
    Multi.run(multi, :batch_tags, fn _, %{canonical_tags: %{added_tags: tags}} ->
      names = Enum.map(tags, & &1.name)

      if Enum.sort(names) == Enum.sort([tag, item.rating]) and ordinary_tag?(tags, tag),
        do: {:ok, nil},
        else: {:error, :tag}
    end)
  end

  defp ordinary_tag?(tags, name) do
    Enum.any?(tags, &(&1.name == name and &1.category in [nil, "", "general"]))
  end

  def put_tag_receipt(multi, nil), do: multi

  def put_tag_receipt(multi, {item, tag, public}) do
    Multi.run(multi, :batch_tag, fn repo,
                                    %{locked_image: image, canonical_tags: %{added_tags: tags}} ->
      with %BatchItem{status: "pending", digest: digest} = row <- Versions.lock_item(item.id),
           true <-
             digest == image.image_orig_sha512_hash and image.visibility == "public" == public,
           [added] <- tags,
           true <- ordinary_tag?(tags, tag),
           false <- Enum.any?(image.locked_tags, &(&1.id == added.id)) do
        repo.update(change(row, status: "tagged", image_id: image.id))
      else
        _ -> {:error, :stale_receipt}
      end
    end)
  end

  def stored(id), do: transition(id, "processing", "stored")

  def failed(id) do
    transition(id, "stored", "retry_processing")
    transition(id, "processing", "failed")
  end

  defp transition(id, from, to) do
    Repo.update_all(from(b in BatchItem, where: b.image_id == ^id and b.status == ^from),
      set: [status: to, updated_at: DateTime.utc_now(:second)]
    )
  end

  # Only retry this user's incomplete revision. When persistence succeeded,
  # the worker reads the existing object and no original is overwritten.
  def retry(actor, grants, batch, item, %Upload{} = upload) do
    with true <- batch.user_id == actor.user.id and batch.id == item.batch_id,
         true <- Sha512.file(upload.path) == item.digest,
         {:ok, {image, stored?}} <- Repo.transact(fn -> claim(actor, grants, item, upload) end) do
      {:ok, image, stored?}
    else
      _ -> {:error, :conflict}
    end
  end

  def retry(_, _, _, _, _), do: {:error, :invalid}

  defp claim(actor, grants, item, upload) do
    with %Image{} = image <-
           Repo.one(
             from i in Image,
               where: [
                 id: ^item.image_id,
                 user_id: ^actor.user.id,
                 processed: false,
                 hidden_from_users: false,
                 approved: true,
                 destroyed_content: false
               ],
               where: is_nil(i.deletion_reason) and is_nil(i.archive_deleted_at),
               where: is_nil(i.duplicate_id) and is_nil(i.hidden_image_key),
               lock: "FOR UPDATE"
           ),
         %BatchItem{} = row <- Versions.lock_item(item.id),
         true <- row.image_id == image.id and row.digest == image.image_orig_sha512_hash,
         true <- BatchPreview.stalled?(row) and :create_asset in grants,
         true <- current_target?(actor, row) do
      stored? = row.status in ["stored", "retry_processing"]
      status = if stored?, do: "stored", else: "processing"
      Repo.update!(change(row, status: status, updated_at: DateTime.utc_now(:second)))
      {:ok, {%{image | uploaded_image: upload.path}, stored?}}
    else
      _ -> {:error, :conflict}
    end
  end

  defp current_target?(_, %{target_id: nil}), do: true

  defp current_target?(actor, item) do
    case Archive.fetch(actor, item.target_id) do
      {:ok, image} -> Versions.eligible?(actor, image)
      _ -> false
    end
  end
end
