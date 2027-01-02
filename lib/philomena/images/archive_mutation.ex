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
      if action in grants, do: {:ok, grants}, else: {:error, :unauthorized}
    end
  end

  # Decide both permissions together, before downloading an import or writing a file.
  def authorize_submission(actor, params) do
    with {:ok, grants} <- authorize(actor, :create_asset) do
      submission_visibility(params, grants)
    end
  end

  defp submission_visibility(params, grants) when is_map(params) do
    case Map.get(params, "submission_visibility", "private") do
      "private" ->
        {:ok, "private"}

      "public" ->
        cond do
          :publish_asset not in grants -> {:error, :unauthorized}
          params["confirm_public"] != "true" -> {:error, :confirmation_required}
          true -> {:ok, "public"}
        end

      _ ->
        {:error, :invalid_visibility}
    end
  end

  defp submission_visibility(_, _), do: {:error, :invalid}

  # Scope the pre-mutation row in the locking query. A public row may become
  # private in this operation; the receipt must not read it back for the actor.
  def put_target(multi, actor, id, action, grants) do
    view_private? = :view_private in grants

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
      |> Multi.merge(fn %{locked_image: image} -> transition_steps(image, action, actor) end)
      |> Multi.transact()
      |> case do
        {:ok, %{image: image}} -> {:ok, image.id}
        {:error, :locked_image, :not_found, _} -> {:error, :not_found}
        {:error, {:filter, _}, :not_found, _} -> {:error, :not_found}
        {:error, _step, _reason, _changes} -> {:error, :invalid}
      end
    end
  end

  defp transition_steps(image, action, actor) do
    changeset = Image.archive_changeset(image, action, actor)

    # Repeating a request after another publisher made the same change is a no-op.
    if action in [:publish, :unpublish] and not Ecto.Changeset.changed?(changeset, :visibility) do
      Multi.put(Multi.new(), :image, image)
    else
      Multi.new()
      |> put_final_review(image, action)
      |> Multi.update(:image, changeset)
      |> Images.Versions.put_transition(action)
      |> put_filter_check(actor, :image)
      |> put_tag_count_delta(action)
      |> put_transition_log(actor, action)
      |> Images.put_reindex_image(:image)
    end
  end

  # Tags and artist restrictions can change between review and publication.
  defp put_final_review(multi, %{asset_id: id} = image, :publish) when not is_nil(id) do
    tags = Philomena.Repo.preload(image, :tags).tags

    multi
    |> Multi.put(:review_tags, %{added_tags: tags})
    |> Philomena.DnpEntries.put_dnp_tags(:dnp, :review_tags)
    |> Multi.run(:final_review, fn _, %{dnp: dnp} ->
      check =
        image
        |> Ecto.Changeset.change(desired_tags: tags)
        |> Image.dnp_changeset(%{id: image.user_id}, dnp)

      if check.valid? and Images.TagValidator.valid_import?(Enum.map(tags, & &1.name)),
        do: {:ok, nil},
        else: {:error, :invalid}
    end)
  end

  defp put_final_review(multi, _, _), do: multi

  def put_submission_log(multi, _actor, "private"), do: multi
  def put_submission_log(multi, actor, "public"), do: put_transition_log(multi, actor, :publish)

  defp put_transition_log(multi, actor, action) do
    ModerationLogs.put_log(multi, :log, actor, fn %{image: image} ->
      {"Archive.Image:#{action}", Paths.image_path(image), "#{action} image #{image.id}"}
    end)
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
