defmodule Philomena.Images.Versions do
  @moduledoc """
  Changes the two current versions only under the asset row lock.
  Public history stays visible until each version is explicitly withdrawn.
  """

  import Ecto.Query
  import Ecto.Changeset
  alias Philomena.{Archive, Repo, Multi}
  alias Philomena.Images.{Asset, BatchItem, Image}

  def name(%Image{asset: %Asset{name: name}}), do: name
  def name(%Image{id: id}), do: "image-#{id}"

  def owned?(%{archive_access: %{kind: :workspace, art_manager: true}}, _), do: true
  def owned?(%{user: %{id: id}}, %Image{asset: %Asset{owner_id: owner}}), do: id == owner
  def owned?(%{user: %{id: id}}, %Image{user_id: owner}), do: id == owner
  def owned?(_, _), do: false

  # The caller verifies the current upload grant as well as target visibility.
  def eligible?(actor, image) do
    image.processed and image.thumbnails_generated and owned?(actor, image) and
      (is_nil(image.asset_id) or image.asset.latest_id == image.id)
  end

  def put_receipt(multi, _, nil), do: multi

  def put_receipt(multi, actor, %{item: item, name: name, target_id: target_id}) do
    Multi.run(multi, :receipt, fn repo, %{image: image} ->
      with %BatchItem{status: "pending"} = locked <- lock_item(item.id),
           true <- locked.digest == image.image_orig_sha512_hash,
           true <- locked.target_id == target_id,
           true <- locked.name == name,
           {:ok, asset, version} <- allocate(actor, image, name, target_id),
           {:ok, versioned} <-
             repo.update(change(image, asset_id: asset.id, asset_version: version)),
           {:ok, _} <- repo.update(change(locked, image_id: image.id, status: "processing")) do
        {:ok, versioned}
      else
        _ -> {:error, :stale_receipt}
      end
    end)
  end

  def lock_item(id), do: Repo.one(from b in BatchItem, where: b.id == ^id, lock: "FOR UPDATE")

  defp allocate(actor, image, name, nil) do
    with {:ok, asset} <- insert_asset(image, name, actor.user.id, nil) do
      {:ok, asset, 1}
    end
  end

  defp allocate(actor, _, name, target_id) do
    # Re-read the target after locking. Prior preview choices cannot authorize
    # a replacement or silently move it onto a different revision.
    with %Image{} <- Repo.one(from i in Image, where: i.id == ^target_id, lock: "FOR UPDATE"),
         {:ok, target} <- Archive.fetch(actor, target_id),
         true <- name(target) == name and eligible?(actor, target),
         {:ok, asset} <- lock_or_create(target, name),
         true <- asset.latest_id == target_id,
         false <- pending?(asset.id) do
      version =
        Repo.one(from i in Image, where: i.asset_id == ^asset.id, select: max(i.asset_version))

      {:ok, asset, version + 1}
    else
      _ -> {:error, :stale_receipt}
    end
  end

  defp insert_asset(image, name, owner, latest_id) do
    public_id = if image.visibility == "public", do: latest_id

    %Asset{id: image.id, name: name, owner_id: owner, latest_id: latest_id, public_id: public_id}
    |> change()
    |> unique_constraint(:name)
    |> Repo.insert()
  end

  defp lock_or_create(%Image{asset_id: nil} = target, name) do
    with {:ok, asset} <- insert_asset(target, name, target.user_id, target.id),
         {:ok, _} <- Repo.update(change(target, asset_id: asset.id)) do
      {:ok, asset}
    end
  end

  defp lock_or_create(target, _), do: {:ok, lock_asset(target.asset_id)}

  defp lock_asset(id), do: Repo.one!(from a in Asset, where: a.id == ^id, lock: "FOR UPDATE")

  defp pending?(id) do
    cutoff = DateTime.add(DateTime.utc_now(:second), -900)

    Repo.exists?(
      from i in Image,
        join: b in BatchItem,
        on: b.image_id == i.id,
        where: i.asset_id == ^id and not i.processed and not i.hidden_from_users,
        where: b.status in ["processing", "stored"] and b.updated_at > ^cutoff
    )
  end

  def processed!(%Image{asset_id: nil} = image, attrs),
    do: Repo.update!(Image.process_changeset(image, attrs))

  def processed!(image, attrs) do
    {:ok, result} =
      Repo.transact(fn ->
        updated = Repo.update!(Image.process_changeset(image, attrs))

        Repo.update_all(
          from(b in BatchItem,
            where:
              b.image_id == ^image.id and
                b.status in ["processing", "stored", "failed", "retry_processing"]
          ),
          set: [status: "ready"]
        )

        asset = lock_asset(image.asset_id)

        unless Repo.exists?(
                 from i in Image,
                   where:
                     i.asset_id == ^asset.id and
                       i.asset_version > ^image.asset_version and not i.hidden_from_users
               ) do
          refresh_latest(asset)
        end

        {:ok, updated}
      end)

    result
  end

  # Recomputing from eligible rows makes late worker completions harmless.
  defp refresh_latest(asset) do
    latest =
      Repo.one(
        from i in Image,
          where: [
            asset_id: ^asset.id,
            processed: true,
            thumbnails_generated: true,
            approved: true,
            hidden_from_users: false,
            destroyed_content: false
          ],
          where: is_nil(i.archive_deleted_at) and is_nil(i.duplicate_id),
          where: is_nil(i.hidden_image_key) and is_nil(i.deletion_reason),
          order_by: [desc: i.asset_version],
          limit: 1,
          select: i.id
      )

    Repo.update!(change(asset, latest_id: latest))
  end

  def put_transition(multi, action) do
    Multi.run(multi, :version_transition, fn
      _, %{image: %{asset_id: nil}} ->
        {:ok, nil}

      _, %{image: image} ->
        asset = lock_asset(image.asset_id)
        asset = if action in [:delete, :restore], do: refresh_latest(asset), else: asset
        publish(asset, image, action)
    end)
  end

  defp publish(%{latest_id: id} = asset, %{id: id}, :publish),
    do: Repo.update(change(asset, public_id: id))

  defp publish(_, _, :publish), do: {:error, :superseded}

  defp publish(%{public_id: id} = asset, %{id: id}, action) when action in [:unpublish, :delete],
    do: Repo.update(change(asset, public_id: nil))

  defp publish(%{public_id: nil} = asset, %{visibility: "public", id: id}, :restore),
    do: Repo.update(change(asset, public_id: id))

  defp publish(_, _, _), do: {:ok, nil}
end
