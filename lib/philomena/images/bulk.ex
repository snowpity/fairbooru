defmodule Philomena.Images.Bulk do
  @moduledoc """
  Owner-scoped import manifests. File paths never leave the browser. The server
  rechecks the digest, grants and target when the uploader sends the bytes.
  """

  import Ecto.Query
  import Ecto.Changeset
  alias Philomena.{Archive, DnpEntries, Images, Loader, Multi, Repo}
  alias Philomena.Archive.Grants
  alias Philomena.Images.{ArchiveMutation, Asset, Batch, BatchItem, Image, TagValidator, Versions}
  alias Philomena.Images.BatchPreview
  alias Philomena.Tags.Tag
  alias PhilomenaMedia.Upload

  @max_items 1000
  @name ~r/\A[a-z0-9]+(?:-[a-z0-9]+)*\z/
  @reserved ~r/\A(?:image-)?[0-9]+\z/

  def page(actor, target) do
    with {:ok, _} <- Images.new_image(actor),
         {:ok, target} <- target_info(actor, target) do
      batches =
        Repo.all(
          from b in Batch,
            join: i in BatchItem,
            on: i.batch_id == b.id,
            where: b.user_id == ^actor.user.id,
            group_by: b.id,
            order_by: [desc: b.id],
            select: %{id: b.id, tag: b.tag, inserted_at: b.inserted_at, count: count(i.id)}
        )

      {:ok, %{batches: batches, target: target, ratings: TagValidator.batch_ratings()}}
    end
  end

  def replaceable?(actor, image) do
    not is_nil(actor.user) and Grants.allowed?(actor, :create_asset) and
      Versions.eligible?(actor, image)
  end

  defp target_info(_, nil), do: {:ok, nil}

  defp target_info(actor, id) do
    with {:ok, image} <- Archive.fetch(actor, id),
         true <- replaceable?(actor, image) do
      {:ok, %{name: Versions.name(image), id: image.id}}
    else
      _ -> {:error, :not_found}
    end
  end

  def create(actor, %{"tag" => raw, "permission" => true, "rating" => rating, "items" => files})
      when is_list(files) and length(files) in 1..@max_items and is_binary(raw) do
    with {:ok, _} <- ArchiveMutation.authorize(actor, :create_asset),
         {:ok, tag} <- shared_tag(raw),
         true <- rating in TagValidator.batch_ratings(),
         {:ok, items} <- manifest(actor, files, rating),
         {:ok, batch} <- persist(actor.user.id, tag, rating, items) do
      show(actor, batch.id)
    else
      false -> {:error, :rating}
      other -> other
    end
  end

  def create(_, _), do: {:error, :manifest}

  defp shared_tag(raw) do
    with false <- String.contains?(raw, [",", "\n", "\r"]),
         [tag] <- Tag.parse_tag_list(raw),
         true <- String.length(tag) <= 100,
         false <- Tag.reserved_name?(tag) or tag in TagValidator.batch_ratings(),
         true <- TagValidator.validate_bad_words(change(%Image{}), MapSet.new([tag])).valid?,
         %{valid?: true} = candidate <- Tag.creation_changeset(%Tag{}, %{name: tag}),
         true <- ordinary?(apply_changes(candidate)) and ordinary?(Repo.get_by(Tag, name: tag)) do
      {:ok, tag}
    else
      _ -> {:error, :tag}
    end
  end

  defp ordinary?(nil), do: true
  defp ordinary?(tag), do: is_nil(tag.aliased_tag_id) and tag.category in [nil, "", "general"]

  defp manifest(actor, files, rating) do
    items = Enum.map(files, &entry(actor, &1, rating))
    count = length(items)

    if Enum.all?(items, &is_map/1) and length(Enum.uniq_by(items, & &1.digest)) == count and
         length(Enum.uniq_by(items, & &1.name)) == count do
      {:ok, items}
    else
      {:error, :manifest}
    end
  end

  defp entry(actor, %{"name" => name, "digest" => digest} = file, default)
       when is_binary(name) and is_binary(digest) do
    rating = Map.get(file, "rating", default)

    with true <- Regex.match?(~r/\A[0-9a-f]{128}\z/, digest),
         true <- rating in TagValidator.batch_ratings(),
         {:ok, target} <- target_info(actor, file["target_id"]),
         true <- valid_name?(name, target) do
      %{
        name: name,
        digest: digest,
        rating: rating,
        target_id: target && target.id,
        status: "pending"
      }
    else
      _ -> nil
    end
  end

  defp entry(_, _, _), do: nil

  defp valid_name?(name, %{name: expected}), do: name == expected

  defp valid_name?(name, nil) do
    is_binary(name) and byte_size(name) <= 120 and Regex.match?(@name, name) and
      not Regex.match?(@reserved, name)
  end

  defp persist(user_id, tag, rating, items) do
    Repo.transact(fn ->
      batch = Repo.insert!(%Batch{user_id: user_id, tag: tag, rating: rating})
      now = DateTime.utc_now(:second)

      rows =
        Enum.map(items, &Map.merge(&1, %{batch_id: batch.id, inserted_at: now, updated_at: now}))

      Repo.insert_all(BatchItem, rows)
      {:ok, batch}
    end)
  end

  def show(actor, id) do
    with {:ok, _} <- Images.new_image(actor),
         {:ok, batch} <- owned_batch(actor, id) do
      {:ok, BatchPreview.render(actor, batch, items(batch))}
    end
  end

  defp owned_batch(actor, id) do
    with {:ok, id} <- Loader.parse_id(id),
         %Batch{} = batch <- Repo.get_by(Batch, id: id, user_id: actor.user.id) do
      {:ok, batch}
    else
      _ -> {:error, :not_found}
    end
  end

  defp items(batch),
    do: Repo.all(from i in BatchItem, where: i.batch_id == ^batch.id, order_by: i.id)

  defp owned_item(actor, id, item_id) do
    with {:ok, batch} <- owned_batch(actor, id),
         {:ok, key} <- Loader.parse_id(item_id),
         %BatchItem{} = item <- Repo.get_by(BatchItem, batch_id: batch.id, id: key) do
      {:ok, batch, item}
    else
      _ -> {:error, :not_found}
    end
  end

  def choices(actor, id, %{"items" => decisions})
      when is_list(decisions) and length(decisions) in 1..@max_items do
    with {:ok, _} <- ArchiveMutation.authorize(actor, :create_asset),
         {:ok, batch} <- owned_batch(actor, id),
         {:ok, _} <- Repo.transact(fn -> save_choices(actor, batch, decisions) end) do
      show(actor, batch.id)
    end
  end

  def choices(_, _, _), do: {:error, :invalid}

  defp save_choices(actor, batch, decisions) do
    records =
      Repo.all(
        from i in BatchItem, where: i.batch_id == ^batch.id, order_by: i.id, lock: "FOR UPDATE"
      )

    by_id = Map.new(records, &{&1.id, &1})
    preview = Map.new(BatchPreview.render(actor, batch, records).items, &{&1.id, &1})

    Enum.reduce_while(decisions, {:ok, MapSet.new()}, fn decision, {:ok, seen} ->
      with %{"id" => id} <- decision,
           false <- MapSet.member?(seen, id),
           %BatchItem{status: "pending"} = item <- by_id[id],
           {:ok, attrs} <- choice(preview[id], decision) do
        attrs =
          if attrs.choice == "new",
            do: %{attrs | name: free_name(batch, attrs.name, 2)},
            else: attrs

        Repo.update!(change(item, attrs))
        {:cont, {:ok, MapSet.put(seen, id)}}
      else
        _ -> {:halt, {:error, :conflict}}
      end
    end)
  end

  defp free_name(batch, name, number) do
    suffix = "-#{number}"
    candidate = String.slice(name, 0, 120 - byte_size(suffix)) |> String.trim_trailing("-")
    candidate = candidate <> suffix

    if Repo.exists?(from a in Asset, where: a.name == ^candidate) or
         Repo.exists?(
           from i in BatchItem, where: i.batch_id == ^batch.id and i.name == ^candidate
         ), do: free_name(batch, name, number + 1), else: candidate
  end

  defp choice(%{replaceable: true, conflict_id: id, name: name}, %{
         "choice" => "replace",
         "target_id" => raw,
         "name" => name
       }) do
    if Loader.parse_id(raw) == {:ok, id},
      do: {:ok, %{name: name, choice: "replace", target_id: id}},
      else: {:error, :conflict}
  end

  defp choice(%{status: status, name: old}, %{"choice" => "new", "name" => name})
       when status in ["conflict", "pending"] do
    if old == name and (status == "conflict" or valid_name?(name, nil)),
      do: {:ok, %{name: name, choice: "new", target_id: nil}},
      else: {:error, :conflict}
  end

  defp choice(_, _), do: {:error, :conflict}

  def upload(actor, id, item_id, attrs, upload) do
    with {:ok, _} <- ArchiveMutation.authorize(actor, :create_asset),
         {:ok, batch, item} <- owned_item(actor, id, item_id),
         {:ok, _} <- transfer(actor, batch, item, attrs, upload) do
      result(actor, batch, item)
    end
  end

  defp result(actor, batch, item) do
    {:ok, BatchPreview.one(actor, batch, Repo.get!(BatchItem, item.id))}
  end

  defp transfer(actor, batch, %{status: "pending"} = item, attrs, %Upload{} = upload) do
    preview = BatchPreview.one(actor, batch, item)

    with {:ok, decision} <- choice(preview, attrs),
         true <- preview.status == "pending" or decision.choice == "replace",
         true <- item.name == decision.name and item.target_id == decision.target_id,
         true <- is_nil(decision.target_id) or item.choice == "replace" do
      receipt = Map.put(decision, :item, item)
      Images.insert_batch_image(actor, batch, receipt, upload)
    else
      _ -> {:error, :conflict}
    end
  end

  defp transfer(_, _, %{status: "pending"}, _, _), do: {:error, :invalid}

  defp transfer(actor, batch, item, _, upload) do
    if BatchPreview.stalled?(item),
      do: Images.retry_batch_image(actor, batch, item, upload),
      else: {:ok, item.id}
  end

  def tag(actor, id, item_id, %{"image_id" => image_id, "public" => public})
      when is_integer(image_id) and is_boolean(public) do
    with {:ok, _} <- ArchiveMutation.authorize(actor, :create_asset),
         {:ok, batch, item} <- owned_item(actor, id, item_id),
         {:ok, _} <- apply_tag(actor, batch, item, image_id, public) do
      result(actor, batch, item)
    end
  end

  def tag(_, _, _, _), do: {:error, :invalid}

  defp apply_tag(_, _, %{status: "tagged", image_id: id}, id, _), do: {:ok, id}

  defp apply_tag(actor, batch, item, id, public) do
    case BatchPreview.one(actor, batch, item) do
      %{can_tag: true, image_id: ^id, public: ^public} ->
        Images.tag_batch_match(actor, id, batch.tag, item, public)

      _ ->
        {:error, :conflict}
    end
  end

  def review(actor, locator) do
    with {:ok, grants} <- ArchiveMutation.authorize(actor, :edit_tags),
         true <- :view_private in grants,
         {:ok, id} <- Loader.parse_id(locator) do
      Multi.new()
      |> ArchiveMutation.put_target(actor, id, :edit_tags, grants)
      |> Multi.run(:review_tags, fn _, %{locked_image: image} ->
        {:ok, %{added_tags: image.tags}}
      end)
      |> DnpEntries.put_dnp_tags(:dnp, :review_tags)
      |> Multi.update(:review, fn %{locked_image: image, dnp: dnp} ->
        image
        |> change(review_state: "ready", desired_tags: image.tags)
        |> Image.dnp_changeset(%{id: image.user_id}, dnp)
        |> validate_review(image)
      end)
      |> Multi.transact()
      |> case do
        {:ok, _} -> {:ok, id}
        {:error, :locked_image, _, _} -> {:error, :not_found}
        _ -> {:error, :invalid}
      end
    else
      false -> {:error, :unauthorized}
      other -> other
    end
  end

  defp validate_review(changeset, image) do
    if image.processed and image.thumbnails_generated and image.visibility == "private" and
         image.review_state == "needs_tagging" and
         TagValidator.valid_import?(Enum.map(image.tags, & &1.name)),
       do: changeset,
       else: add_error(changeset, :review_state, "is not ready")
  end
end
