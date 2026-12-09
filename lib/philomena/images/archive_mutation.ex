defmodule Philomena.Images.ArchiveMutation do
  @moduledoc false

  import Ecto.Query
  alias Philomena.Archive.{Grants, Predicate}
  alias Philomena.Attribution.Actor
  alias Philomena.Images
  alias Philomena.Images.Image
  alias Philomena.ImageHides.ImageHide
  alias Philomena.{Filters, Loader, ModerationLogs, Multi, Tags}
  alias Philomena.ModerationLogs.Paths

  def authorize(%Actor{} = actor, action) do
    with :ok <- Philomena.Authorization.verify_write_access(actor) do
      grants = Grants.for_operation(actor)
      if MapSet.member?(grants, action), do: {:ok, grants}, else: {:error, :unauthorized}
    end
  end

  # Scope the pre-mutation row in the locking query. A public row may become
  # private in this operation; the receipt must not read it back for the actor.
  def put_target(multi, actor, id, action, grants) do
    view_private? = MapSet.member?(grants, :view_private)

    query =
      from i in Image,
        where: i.visibility == "public" or (i.visibility == "private" and ^view_private?),
        where:
          i.id == ^id and i.approved and not i.destroyed_content and is_nil(i.duplicate_id) and
            is_nil(i.hidden_image_key) and is_nil(i.deletion_reason)

    query =
      case action do
        :restore ->
          where(query, [i], i.hidden_from_users and not is_nil(i.archive_deleted_at))

        :edit_tags ->
          from i in query,
            where:
              not i.hidden_from_users and is_nil(i.archive_deleted_at) and i.tag_editing_allowed,
            preload: [:tags, :locked_tags]

        _transition ->
          where(query, [i], not i.hidden_from_users and is_nil(i.archive_deleted_at))
      end

    multi
    |> Multi.lock_one(:locked_image, query)
    |> put_filter_check(actor, :locked_image)
  end

  def put_filter_check(multi, %Actor{user: user} = actor, step) do
    Multi.run(multi, {:filter, step}, fn repo, %{^step => image} ->
      hidden = from h in ImageHide, where: h.user_id == ^user.id, select: h.image_id

      query =
        from i in Image, as: :asset, where: i.id == ^image.id and i.id not in subquery(hidden)

      with {:ok, excluded} <- Predicate.compile(effective_filter(actor).query),
           true <- repo.exists?(where(query, ^dynamic(not (^excluded)))) do
        {:ok, nil}
      else
        _ -> {:error, :not_found}
      end
    end)
  end

  defp effective_filter(%Actor{image_filter: nil} = actor) do
    {:ok, selection} = Filters.load_selected_filters(actor, nil)
    Filters.compile_image_filter(actor, selection.current_filter, selection.forced_filter)
  end

  defp effective_filter(%Actor{image_filter: filter}), do: filter

  def transition(actor, locator, action)
      when action in [:publish, :unpublish, :delete, :restore] do
    grant = if action in [:publish, :unpublish], do: :publish_asset, else: :delete_asset

    with {:ok, grants} <- authorize(actor, grant),
         {:ok, id} <- Loader.parse_id(locator) do
      Multi.new()
      |> put_target(actor, id, action, grants)
      |> Multi.update(:image, fn %{locked_image: image} ->
        Image.archive_changeset(image, action, actor)
      end)
      |> put_filter_check(actor, :image)
      |> put_tag_count_delta(action)
      |> ModerationLogs.put_log(:log, actor, fn %{image: image} ->
        {"Archive.Image:#{action}", Paths.image_path(image), "#{action} image #{image.id}"}
      end)
      |> Images.put_reindex_image(:image)
      |> Multi.transact()
      |> case do
        {:ok, %{image: image}} -> {:ok, image.id}
        {:error, :locked_image, :not_found, _} -> {:error, :not_found}
        {:error, {:filter, _}, :not_found, _} -> {:error, :not_found}
        {:error, _step, _reason, _changes} -> {:error, :invalid}
      end
    end
  end

  defp put_tag_count_delta(multi, action) when action in [:delete, :restore] do
    multi
    |> Multi.all(:tag_ids, fn %{image: image} ->
      from t in Images.Tagging, where: t.image_id == ^image.id, select: t.tag_id
    end)
    |> Tags.put_image_count_delta(
      :tag_image_counts,
      & &1.tag_ids,
      if(action == :delete, do: -1, else: 1)
    )
  end

  defp put_tag_count_delta(multi, _action), do: multi
end
