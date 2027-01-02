defmodule Philomena.Images.BatchPreview do
  @moduledoc false
  import Ecto.Query
  alias Philomena.{Archive, Repo}
  alias Philomena.Archive.Grants
  alias Philomena.Images.{Asset, Versions}

  def one(actor, batch, item), do: hd(render(actor, batch, [item]).items)

  def render(actor, batch, items) do
    waiting = Enum.filter(items, &(&1.status == "pending"))
    names = Enum.map(waiting, & &1.name)
    assets = Repo.all(from a in Asset, where: a.name in ^names)

    ids =
      Enum.reject(
        Enum.map(assets, & &1.latest_id) ++ Enum.flat_map(items, &[&1.target_id, &1.image_id]),
        &is_nil/1
      )

    matches = Archive.batch_matches(actor, Enum.map(waiting, & &1.digest), ids)

    index = %{
      actor: actor,
      tag: batch.tag,
      editable: Grants.allowed?(actor, :edit_tags),
      by_id: Map.new(matches, &{&1.id, &1}),
      by_digest: Map.new(matches, &{&1.image_orig_sha512_hash, &1}),
      assets: Map.new(assets, &{&1.name, &1})
    }

    %{
      id: batch.id,
      rating: batch.rating,
      tag: batch.tag,
      items: Enum.map(items, &present(&1, index))
    }
  end

  # Transfers normally persist within minutes. A lost task, unlike a worker
  # exception, has no opportunity to mark its own receipt failed.
  def stalled?(%{status: status, updated_at: at}) when status in ["processing", "stored"],
    do: DateTime.diff(DateTime.utc_now(), at) >= 900

  def stalled?(item), do: item.status in ["failed", "retry_processing"]

  defp present(item, index) do
    base =
      Map.merge(
        Map.take(item, [:id, :digest, :name, :rating, :status, :choice]),
        %{
          image_id: nil,
          conflict_id: nil,
          replaceable: false,
          can_tag: false,
          public: false,
          target_id: nil,
          error: nil
        }
      )

    cond do
      stalled?(item) ->
        %{base | status: "failed", error: "Processing stopped. Retry with the same file."}

      item.status == "stored" ->
        %{base | status: "processing"}

      item.status != "pending" ->
        image = index.by_id[item.image_id]

        %{
          base
          | image_id: image && image.id,
            public: not is_nil(image) and image.visibility == "public"
        }

      duplicate = index.by_digest[item.digest] ->
        %{
          base
          | status: "duplicate",
            image_id: duplicate.id,
            public: duplicate.visibility == "public",
            can_tag: can_tag?(index, duplicate)
        }

      true ->
        match_name(base, item, index)
    end
  end

  defp can_tag?(index, duplicate) do
    index.editable and duplicate.tag_editing_allowed and
      not Enum.any?(duplicate.tags, &(&1.name == index.tag))
  end

  defp match_name(base, item, index) do
    asset = index.assets[item.name]
    target = index.by_id[if(asset, do: asset.latest_id, else: item.target_id)]

    cond do
      target && Versions.name(target) == item.name ->
        name_conflict(base, item, index.actor, target)

      asset != nil or item.target_id != nil ->
        %{
          base
          | status: "conflict",
            error: "This name is unavailable. Choose another name in a new batch."
        }

      true ->
        base
    end
  end

  defp name_conflict(base, item, actor, target) do
    allowed = Versions.eligible?(actor, target)
    saved = item.target_id == target.id and allowed

    %{
      base
      | status: "conflict",
        conflict_id: target.id,
        replaceable: allowed,
        target_id: if(saved, do: target.id),
        choice: if(saved, do: item.choice)
    }
  end
end
