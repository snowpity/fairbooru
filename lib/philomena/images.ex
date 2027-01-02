defmodule Philomena.Images do
  @moduledoc """
  Image browsing, uploads, metadata, moderation, interactions, and indexing.

  Request-facing operations accept an actor and load image locators before
  authorizing the requested action. Worker and cross-context services are
  named separately from that controller boundary.
  """

  import Ecto.Query, warn: false
  import Philomena.Query.Unnest

  import Philomena.Authorization, only: [verify_not_banned: 1, verify_write_access: 1]

  require Logger

  alias Philomena.Multi
  alias Philomena.Repo
  alias Philomena.Events

  alias PhilomenaQuery.Search
  alias Philomena.ThumbnailWorker
  alias Philomena.ImagePurgeWorker
  alias Philomena.DuplicateReports
  alias Philomena.DnpEntries
  alias Philomena.Images.Image
  alias Philomena.Images.ArchiveMutation
  alias Philomena.Images.{BatchTransfers, Versions}
  alias Philomena.Images.BooruImport
  alias Philomena.Images.Filtering
  alias Philomena.Images.Uploader
  alias Philomena.Images.Tagging
  alias Philomena.Images.Thumbnailer
  alias Philomena.Images.Source
  alias Philomena.Images.SourceInputForm
  alias Philomena.Images.SourceDiffer
  alias Philomena.Images.TagDiffer
  alias Philomena.Images.TagInputForm
  alias Philomena.Images.TagValidator
  alias Philomena.Images.BatchTagForm
  alias Philomena.Images.VoteForm
  alias Philomena.Images
  alias Philomena.IntegerId
  alias Philomena.IndexWorker
  alias Philomena.Loader
  alias Philomena.RateLimiter
  alias Philomena.Attribution.Actor
  alias Philomena.ModerationLogs
  alias Philomena.ModerationLogs.Paths
  alias Philomena.ImageFeatures.ImageFeature
  alias Philomena.ImageVotes
  alias Philomena.ImageHides
  alias Philomena.ImageFaves
  alias Philomena.SourceChanges
  alias Philomena.SourceChanges.SourceChange
  alias Philomena.TagChanges
  alias Philomena.TagChanges.Limits
  alias Philomena.TagChanges.TagChange
  alias Philomena.Tags
  alias Philomena.UserStatistics
  alias Philomena.Tags.Tag
  alias Philomena.Notifications
  alias Philomena.Interactions
  alias Philomena.Reports
  alias Philomena.Comments
  alias Philomena.Galleries
  alias Philomena.Images.ImagePage
  alias Philomena.Images.Query, as: ImageQuery
  alias Philomena.Images.Search, as: ImageSearch
  alias Philomena.Images.Search.Scope
  alias Philomena.SourceChanges.SourceChange
  alias Philomena.Users
  alias Philomena.Users.User
  alias PhilomenaQuery.Batch

  @source_update_window 5
  @tag_update_window 5
  @batch_tag_size 1_000

  use Philomena.Subscriptions,
    on_delete: :clear_image_notification,
    id_name: :image_id

  ## Shared locators

  # Archive actors cannot use inherited role abilities for routes outside
  # ArchiveRouter. Other actors retain the upstream policy for trusted
  # internal callers; the production endpoint never mounts those routes.
  @workspace_read_actions [:show, :index_watched]

  defp authorize(%Actor{workspace_subject: subject, archive_access: access}, action, _resource)
       when (is_binary(subject) or is_map(access)) and action not in @workspace_read_actions,
       do: {:error, :unauthorized}

  defp authorize(%Actor{} = actor, action, resource),
    do: Philomena.Authorization.authorize(actor, action, resource)

  defp load_image_member(actor, action, image_id, preloads \\ [])

  defp load_image_member(%Actor{} = actor, :show, image_id, preloads) do
    with {:ok, image} <- Philomena.Archive.fetch(actor, image_id),
         do: {:ok, Repo.preload(image, preloads)}
  end

  defp load_image_member(%Actor{}, :destroy, _image_id, _preloads),
    do: {:error, :unauthorized}

  defp load_image_member(
         %Actor{workspace_subject: subject, archive_access: access},
         _action,
         _image_id,
         _preloads
       )
       when is_binary(subject) or is_map(access),
       do: {:error, :unauthorized}

  defp load_image_member(%Actor{} = actor, action, image_id, preloads) do
    Loader.fetch_and_authorize(Image, actor, action, image_id, preloads)
  end

  ## Query helpers

  defp maybe_jump_to_last_page(
         %Actor{
           user: %{
             settings: %{comments_newest_first: false, comments_always_jump_to_last: true}
           }
         } = actor,
         image,
         scrivener
       ) do
    Keyword.merge(scrivener, page: Comments.last_comment_page(actor, image, scrivener))
  end

  defp maybe_jump_to_last_page(_actor, _image, scrivener), do: scrivener

  ## Event broadcasting

  defp broadcast_image_update(image) do
    Events.broadcast(%Events.ImageUpdate{image: image})
  end

  defp broadcast_description_update(image, old_description) do
    Events.broadcast(%Events.ImageDescriptionUpdate{
      image_id: image.id,
      new_description: image.description,
      old_description: old_description
    })

    broadcast_image_update(image)
  end

  defp broadcast_source_update(image, added, removed) do
    Events.broadcast(%Events.ImageSourceUpdate{
      image_id: image.id,
      added_sources: added,
      removed_sources: removed
    })

    broadcast_image_update(image)
  end

  defp broadcast_batch_update(image_ids, added_tags, removed_tags) do
    Events.broadcast(%Events.ImageBatchUpdate{
      image_ids: image_ids,
      added_tag_names: Enum.map(added_tags, & &1.name),
      removed_tag_names: Enum.map(removed_tags, & &1.name)
    })
  end

  ## Moderation and lifecycle

  defp put_hide_image(multi, changeset, image, user) do
    multi
    |> Multi.update(:image, changeset)
    |> Reports.put_close_reports(:reports, user, image_id: image.id)
    |> Multi.run(:tags, fn _repo, %{image: image} ->
      image = Repo.preload(image, :tags, force: true)
      {:ok, image.tags}
    end)
    |> Tags.put_image_count_delta(
      :tag_image_counts,
      fn %{tags: tags} -> Enum.map(tags, & &1.id) end,
      -1
    )
    |> Multi.on_commit(fn %{image: image} ->
      spawn(fn ->
        Thumbnailer.hide_thumbnails(image, image.hidden_image_key)
        purge_files(image, image.hidden_image_key)
      end)

      Comments.reindex_comments_on_image(image)
      reindex_image(image)
    end)
  end

  ## Metadata editing

  defp put_lock_image(%Multi{} = multi, %Actor{} = actor, image_id, action, preloads) do
    image_query =
      Image
      |> where(id: ^image_id)
      |> preload(^preloads)

    multi
    |> Multi.lock_one(:locked_image, image_query)
    |> Multi.run(:authorize, fn _repo, %{locked_image: image} ->
      with :ok <- authorize(actor, action, image) do
        {:ok, nil}
      end
    end)
  end

  defp map_lock_errors(result) do
    case result do
      {:error, :locked_image, :not_found, _changes} ->
        {:error, :not_found}

      {:error, :authorize, :unauthorized, _changes} ->
        {:error, :unauthorized}
    end
  end

  defp apply_taggings(%Multi{} = multi, image_step) do
    multi
    |> Multi.insert_all(:inserted_taggings, Tagging, fn
      %{^image_step => %{id: image_id, added_tags: added}} ->
        pairs = Enum.map(added, &{image_id, &1.id})

        from pair in unnest(pairs, image_id: :integer, tag_id: :integer),
          select: %{image_id: pair.image_id, tag_id: pair.tag_id}
    end)
    |> Multi.delete_all(:deleted_taggings, fn
      %{^image_step => %{id: image_id, removed_tags: removed}} ->
        pairs = Enum.map(removed, &{image_id, &1.id})

        from t in Tagging,
          join: pair in unnest(pairs, image_id: :integer, tag_id: :integer),
          on: t.image_id == pair.image_id and t.tag_id == pair.tag_id
    end)
  end

  defp update_loaded_sources(%Image{} = image, %Actor{} = actor, added_sources, removed_sources) do
    Multi.new()
    |> Multi.reserve_action(
      fn -> RateLimiter.record_action(actor, :source_update, @source_update_window) end,
      fn -> RateLimiter.rollback_action(actor, :source_update) end
    )
    |> put_lock_image(actor, image.id, :edit_metadata, [:sources])
    |> Multi.run(:image, fn repo, %{locked_image: image} ->
      changeset = Image.source_changeset(image, added_sources, removed_sources)

      if Image.meaningful_source_update?(changeset) do
        repo.update(changeset)
      else
        {:error, :no_change}
      end
    end)
    |> SourceChanges.put_record_image_changes(actor)
    |> UserStatistics.put_increment(actor.user, :metadata_updates_count)
    |> put_reindex_image(:image)
    |> Multi.on_commit(fn %{image: %{added_sources: added, removed_sources: removed} = image} ->
      image = Repo.preload(image, [:user, :sources, tags: :aliases])
      broadcast_source_update(image, added, removed)
    end)
    |> Multi.transact()
    |> case do
      {:error, :action_reservation, :rate_limited, _changes} ->
        {:error, :rate_limited}

      {:ok, %{image: %Image{} = image}} ->
        {:ok, image}

      {:error, :image, :no_change, _changes} ->
        {:error, :no_change}

      {:error, :image, %Ecto.Changeset{} = changeset, _changes} ->
        {:error, changeset}

      error ->
        map_lock_errors(error)
    end
  end

  @doc false
  def tag_batch_match(actor, image_id, tag, item, public) do
    with {:ok, grants} <- ArchiveMutation.authorize(actor, :edit_tags) do
      update_archive_tags(actor, image_id, grants, [tag], [], {item, tag, public})
    end
  end

  defp update_archive_tags(
         actor,
         image_id,
         grants,
         added_tag_names,
         removed_tag_names,
         receipt \\ nil
       ) do
    Multi.new()
    |> ArchiveMutation.put_target(actor, image_id, :edit_tags, grants)
    |> Multi.reserve_action(
      fn -> RateLimiter.record_action(actor, :tag_update, @tag_update_window) end,
      fn -> RateLimiter.rollback_action(actor, :tag_update) end
    )
    |> Tags.put_canonicalize_tag_name_sets([
      {:removed_tags, removed_tag_names, []},
      {:added_tags, added_tag_names, allow_insert_new?: true, expand_implications?: true}
    ])
    |> BatchTransfers.put_tag_receipt(receipt)
    |> Multi.run(:image, fn
      repo,
      %{
        locked_image: image,
        canonical_tags: %{added_tags: added_tags, removed_tags: removed_tags}
      } ->
        changeset = Image.tag_changeset(image, added_tags, removed_tags, image.locked_tags)

        if Image.meaningful_tag_update?(changeset) do
          repo.update(changeset)
        else
          {:error, :no_change}
        end
    end)
    |> apply_taggings(:image)
    |> ArchiveMutation.put_filter_check(actor, :image)
    |> Multi.run(:check_limits, fn _repo, %{image: image} ->
      record_tag_change_limits(image, actor)
    end)
    |> Multi.on_rollback(fn
      %{check_limits: {tag_changed_count, rating_changed_count}} ->
        %Actor{ip: ip, user: user} = actor
        Limits.rollback_action(user, ip, tag_changed_count, rating_changed_count)

      _ ->
        :ok
    end)
    |> TagChanges.put_tag_change(actor)
    |> Tags.put_image_tag_count_changes()
    |> UserStatistics.put_increment(actor.user, :metadata_updates_count)
    |> put_reindex_image(:image)
    |> Multi.on_commit(fn %{image: image} ->
      Comments.reindex_comments_on_image(image)
    end)
    |> Multi.transact_with_automatic_retry()
    |> case do
      {:error, :action_reservation, :rate_limited, _changes} ->
        {:error, :rate_limited}

      {:ok, %{image: %Image{id: id}}} ->
        {:ok, id}

      {:error, :image, :no_change, _changes} ->
        {:ok, image_id}

      {:error, :batch_tag, :stale_receipt, _} ->
        {:error, :conflict}

      {:error, :locked_image, :not_found, _changes} ->
        {:error, :not_found}

      {:error, {:filter, _}, :not_found, _changes} ->
        {:error, :not_found}

      {:error, :check_limits, _reason, _changes} ->
        {:error, :rate_limited}

      {:error, _step, _reason, _changes} ->
        {:error, :invalid}
    end
  end

  defp record_tag_change_limits(image, %Actor{ip: ip, user: user}) do
    tag_changed_count = length(image.added_tags) + length(image.removed_tags)
    rating_changed_count = if(image.ratings_changed, do: 1, else: 0)

    case Limits.record_action(user, ip, tag_changed_count, rating_changed_count) do
      :ok -> {:ok, {tag_changed_count, rating_changed_count}}
      error -> error
    end
  end

  ## Forms and uploads

  defp image_interaction_allowed?(%Actor{user: nil}, _image), do: false
  defp image_interaction_allowed?(_actor, %Image{hidden_from_users: true}), do: false

  defp image_interaction_allowed?(actor, image) do
    with :ok <- verify_not_banned(actor),
         :ok <- authorize(actor, :vote, image),
         :ok <- Filtering.verify_not_forced(actor, image) do
      true
    else
      _error -> false
    end
  end

  defp comment_changeset_for(_actor, %Image{hidden_from_users: true}), do: nil

  defp comment_changeset_for(actor, image) do
    with :ok <- verify_not_banned(actor),
         :ok <- authorize(actor, :create_comment, image),
         :ok <- Filtering.verify_not_forced(actor, image) do
      Comments.new_comment_changeset()
    else
      _error -> nil
    end
  end

  defp image_changeset_for(actor, image, action) do
    with :ok <- verify_not_banned(actor),
         :ok <- authorize(actor, action, image),
         :ok <- Filtering.verify_not_forced(actor, image) do
      change_image(%{image | sources: sources_for_edit(image.sources)})
    else
      _error -> nil
    end
  end

  defp uploader_changeset_for(actor, image) do
    case authorize(actor, :show, :identity_metadata) do
      :ok ->
        image_changeset_for(actor, image, :update_uploader)

      _error ->
        nil
    end
  end

  defp sources_for_edit([]), do: [%Source{}]
  defp sources_for_edit(sources), do: sources

  defp async_upload(image, upload) do
    {:ok, upload_pid} =
      Task.Supervisor.start_child(Philomena.ImageUploadSupervisor, fn ->
        # Make sure task will finish before VM exit
        Process.flag(:trap_exit, true)

        # Wait to be freed up by the caller
        receive do
          :ready -> nil
        end

        # Start trying to upload
        try_upload(image, 0)
      end)

    # Give the upload to the linked process
    Plug.Upload.give_away(upload.path, upload_pid, self())

    # Free up the linked process
    send(upload_pid, :ready)

    :ok
  end

  defp try_upload(image, retry_count) when retry_count < 100 do
    try do
      Uploader.persist_upload(image)

      if image.asset_id do
        BatchTransfers.stored(image.id)
        enqueue_image_repair(image)
      else
        repair_image(image)
      end
    rescue
      e ->
        Logger.error("Upload failed: #{inspect(e.__struct__)} [try ##{retry_count}]")
        Process.sleep(5000)
        try_upload(image, retry_count + 1)
    end
  end

  defp try_upload(image, retry_count) do
    if image.asset_id, do: BatchTransfers.failed(image.id)
    Logger.error("Aborting upload of #{image.id} after #{retry_count} retries")
  end

  ## Approval and verification

  defp put_approval_steps(%Multi{} = multi) do
    multi
    |> UserStatistics.put_increment(
      fn %{image: image} ->
        if image.approved, do: image.user_id
      end,
      :images_count
    )
    |> Multi.merge(fn
      %{image: %{approved: true, user_id: user_id}} when user_id != nil ->
        put_suggest_user_verification(Multi.new(), user_id)

      _changes ->
        Multi.new()
    end)
  end

  defp put_suggest_user_verification(%Multi{} = multi, user_id) do
    multi
    |> Multi.one(:verification_candidate, where(User, id: ^user_id))
    |> Multi.merge(fn
      %{verification_candidate: %{images_count: 5, verified: false}} ->
        # This deliberately fires only at the fifth approved image so later
        # uploads cannot create duplicate verification reports. Users who cross
        # the threshold through maintenance updates are handled manually rather
        # than adding an existence query to every approval transaction.
        Reports.put_create_system_report(
          Multi.new(),
          "Verification",
          "User has uploaded enough approved images to be considered for verification.",
          :reported_user_id,
          user_id
        )

      _changes ->
        Multi.new()
    end)
  end

  ## Media processing

  defp orig_sha512_match_query(image_id, sha512) do
    query =
      Image
      |> where(image_orig_sha512_hash: ^sha512)
      |> select([i], i.id)
      |> limit(1)

    if image_id do
      where(query, [i], i.id != ^image_id)
    else
      query
    end
  end

  defp put_orig_sha512_match_id(%Multi{} = multi, %Ecto.Changeset{} = changeset) do
    image_id = changeset.data.id
    sha512 = Ecto.Changeset.fetch_field!(changeset, :image_orig_sha512_hash)

    multi
    |> Multi.lock_advisory(:file_digest_lock, sha512 || "invalid")
    |> Multi.run(:orig_sha512_match_id, fn repo, _ ->
      {:ok, sha512 && repo.one(orig_sha512_match_query(image_id, sha512))}
    end)
  end

  defp repair_image(%Image{} = image) do
    Image
    |> where(id: ^image.id)
    |> Repo.update_all(set: [thumbnails_generated: false, processed: false])

    enqueue_image_repair(image)
  end

  defp enqueue_image_repair(image) do
    Exq.enqueue(Exq, queue(image.image_mime_type), ThumbnailWorker, [image.id])

    image
  end

  defp queue("video/webm"), do: "videos"
  defp queue(_mime_type), do: "images"

  defp purge_files(image, hidden_key) do
    files =
      if is_nil(hidden_key) do
        Thumbnailer.thumbnail_urls(image, nil)
      else
        Thumbnailer.thumbnail_urls(image, hidden_key) ++
          Thumbnailer.thumbnail_urls(image, nil)
      end

    Exq.enqueue(Exq, "indexing", ImagePurgeWorker, [files])
  end

  ## Bulk operations

  defp batch_tag_pairs(image_ids, added_tags, removed_tags) do
    # Compute cartesian products of image IDs and tag IDs.
    added =
      for image_id <- image_ids, tag <- added_tags do
        %{image_id: image_id, tag_id: tag.id}
      end

    removed =
      for image_id <- image_ids, tag <- removed_tags do
        %{image_id: image_id, tag_id: tag.id}
      end

    {added, removed}
  end

  defp put_perform_batch_update(%Multi{} = multi, attributes) do
    multi
    |> Multi.insert_all(
      :inserted_taggings,
      Tagging,
      fn %{locked_image_ids: image_ids, pairs: {added, _removed}} ->
        # Scope insertions to existing, requested images.
        pairs =
          added
          |> Enum.filter(&(&1.image_id in image_ids))
          |> Enum.map(&{&1.image_id, &1.tag_id})

        from pair in unnest(pairs, image_id: :integer, tag_id: :integer),
          select: %{image_id: pair.image_id, tag_id: pair.tag_id}
      end,
      on_conflict: :nothing,
      returning: [:image_id, :tag_id]
    )
    |> Multi.delete_all(:deleted_taggings, fn
      %{locked_image_ids: image_ids, pairs: {_added, removed}} ->
        # Scope deletions to existing, requested images.
        pairs =
          removed
          |> Enum.filter(&(&1.image_id in image_ids))
          |> Enum.map(&{&1.image_id, &1.tag_id})

        from t in Tagging,
          join: pair in unnest(pairs, image_id: :integer, tag_id: :integer),
          on: t.image_id == pair.image_id and t.tag_id == pair.tag_id,
          select: [t.image_id, t.tag_id]
    end)
    |> TagChanges.put_batch_tag_changes(:inserted_taggings, :deleted_taggings, attributes)
    |> Tags.put_batch_image_count_changes(:inserted_taggings, :deleted_taggings, :visible_images)
    |> Multi.on_commit(fn %{locked_image_ids: image_ids} ->
      reindex_images(image_ids)
      Comments.reindex_comments_on_images(image_ids)
    end)
  end

  defp put_batch_tag(%Multi{} = multi, actor, image_ids, added_names, removed_names, attributes) do
    image_query =
      Image
      |> where([i], i.id in ^image_ids)
      |> order_by(asc: :id)

    image_query =
      if authorize(actor, :show, %Image{hidden_from_users: true}) == :ok do
        image_query
      else
        where(image_query, hidden_from_users: false)
      end

    multi
    |> Multi.lock_all(:locked_image_ids, select(image_query, [i], i.id))
    |> Multi.all(:visible_images, where(image_query, hidden_from_users: false))
    |> Tags.put_canonicalize_tag_name_sets([
      {:removed_tags, removed_names, []},
      {:added_tags, added_names, expand_implications?: true}
    ])
    |> Multi.run(:changes, fn
      _repo, %{canonical_tags: %{added_tags: added_tags, removed_tags: removed_tags}} ->
        if Enum.empty?(added_tags) and Enum.empty?(removed_tags) do
          {:error, :no_change}
        else
          {:ok, nil}
        end
    end)
    |> Multi.run(:pairs, fn
      _repo,
      %{
        locked_image_ids: image_ids,
        canonical_tags: %{added_tags: added_tags, removed_tags: removed_tags}
      } ->
        {:ok, batch_tag_pairs(image_ids, added_tags, removed_tags)}
    end)
    |> put_perform_batch_update(attributes)
    |> Multi.on_commit(fn
      %{
        locked_image_ids: image_ids,
        canonical_tags: %{added_tags: added_tags, removed_tags: removed_tags}
      } ->
        broadcast_batch_update(image_ids, added_tags, removed_tags)
    end)
  end

  ## Voting and hiding

  defp deleted_vote_type(%{undownvote: {1, _}}), do: "downvote"
  defp deleted_vote_type(%{unupvote: {1, _}}), do: "upvote"
  defp deleted_vote_type(_changes), do: "vote"

  @doc group: "Browsing and discovery"
  @doc """
  Loads the most recent featured image visible to `actor`.

  The historical include-hidden switch cannot bypass archive restrictions.

  ## Examples

      iex> show_featured_image(actor, false)
      {:ok, %Image{}}

      iex> show_featured_image(actor, false)
      {:error, :not_found}

  """
  @spec show_featured_image(Actor.t(), boolean()) :: {:ok, Image.t()} | {:error, :not_found}
  def show_featured_image(%Actor{} = actor, include_hidden?) when is_boolean(include_hidden?) do
    case Philomena.Archive.list(actor, %{"per_page" => 1}, :featured) do
      {:ok, %{images: [image]}} -> {:ok, image}
      {:ok, %{images: []}} -> {:error, :not_found}
    end
  end

  @doc group: "Browsing and discovery"
  @doc """
  Loads the default image listing page for the viewer's search `scope`.

  Returns a page of eligible published records using the authoritative SQL
  catalog, not visibility flags or totals from the search index.

  ## Examples

      iex> list_images(actor, scope)
      %Scrivener.Page{}

  """
  @spec list_images(Actor.t(), Scope.t()) :: Scrivener.Page.t()
  def list_images(%Actor{} = actor, scope) do
    {:ok, page} = Philomena.Archive.page(actor, scope, scope.q)
    page
  end

  @doc group: "Browsing and discovery"
  @doc """
  Runs the search the scope's "q" parameter describes for `actor`.

  Uses the archive catalog and optionally preloads associations on eligible
  rows. Raw search-engine hits, cursors and unscoped tag statistics are not
  returned. Use `Philomena.Archive.tags/2` for viewer-scoped tag totals.

  ## Examples

      iex> query_images(actor, scope)
      {:ok, %{images: %Scrivener.Page{}, tags: []}}

      iex> query_images(actor, bad_query_scope)
      {:error, "There was an error parsing your query."}

  """
  @spec query_images(Actor.t(), Scope.t(), Keyword.t()) ::
          {:ok, %{images: Scrivener.Page.t(), tags: [Tag.t()]}} | {:error, String.t()}
  def query_images(%Actor{} = actor, scope, opts \\ []) do
    if scope.q in [nil, ""] do
      {:ok,
       %{
         images: %Scrivener.Page{
           entries: [],
           page_number: scope.pagination.page_number,
           page_size: scope.pagination.page_size,
           total_entries: 0,
           total_pages: 1
         },
         tags: []
       }}
    else
      with false <- Keyword.get(opts, :hits, false) or not is_nil(scope.sort),
           {:ok, page} <- Philomena.Archive.page(actor, scope, scope.q) do
        entries = Repo.preload(page.entries, Keyword.get(opts, :preload, []))
        {:ok, %{images: %{page | entries: entries}, tags: []}}
      else
        _ -> {:error, "Unsupported archive search or pagination."}
      end
    end
  end

  @doc group: "Browsing and discovery"
  @doc """
  Loads an image representation for the JSON API or oEmbed on behalf of
  `actor`.

  The image carries the associations required by the API renderer.
  Missing IDs are actor-independent.

  ## Examples

      iex> show_api_image(actor, "1")
      {:ok, %Image{}}

      iex> show_api_image(actor, "missing")
      {:error, :not_found}

  """
  @spec show_api_image(Actor.t(), IntegerId.integer_id()) ::
          {:ok, Image.t()} | {:error, :not_found}
  def show_api_image(%Actor{} = actor, image_id) do
    Philomena.Archive.fetch(%{actor | workspace_subject: nil, archive_access: nil}, image_id)
  end

  @doc group: "Browsing and discovery"
  @doc """
  Runs the "my:watched" search for the viewer scope, with the watched-feed
  preloads, and returns the record page.

  ## Examples

      iex> list_watched_images(actor, scope)
      {:ok, %Scrivener.Page{}}

  """
  @spec list_watched_images(Actor.t(), Scope.t()) ::
          {:ok, Scrivener.Page.t()} | {:error, :unauthorized | String.t()}
  def list_watched_images(%Actor{} = actor, scope) do
    with :ok <- authorize(actor, :index_watched, Image) do
      Philomena.Archive.page(
        %{actor | workspace_subject: nil, archive_access: nil},
        scope,
        "my:watched"
      )
    end
  end

  @doc group: "Browsing and discovery"
  @doc """
  Loads the image named by `id` for showing, on behalf of `actor`.

  The image carries its preloads plus virtual fields for these counts: distinct
  tag changes, tags touched by those changes, and source changes.
  Missing, duplicate, hidden and unreadable rows return `{:error, :not_found}`.

  ## Examples

      iex> show_image(actor, "1")
      {:ok, %Image{tag_change_count: 2, tag_change_tag_count: 5, source_change_count: 1}}

      iex> show_image(actor, "bad")
      {:error, :not_found}

  """
  @spec show_image(Actor.t(), IntegerId.integer_id()) ::
          {:ok, Image.t()}
          | {:error, :not_found}
  def show_image(%Actor{} = actor, id) do
    with {:ok, image} <-
           load_image_member(actor, :show, id, [:deleter, :locked_tags, user: [awards: :badge]]) do
      {changes, tags} = TagChanges.count_for_image(image)

      {:ok,
       %{
         image
         | tag_change_count: changes,
           tag_change_tag_count: tags,
           source_change_count: SourceChanges.count_for_image(image)
       }}
    end
  end

  @doc group: "Browsing and discovery"
  @doc """
  Assembles the `ImagePage` for `actor`: the visible page of comments,
  the viewer's subscription state, their galleries paired with membership of
  this image, their interactions, and changesets for each action available on
  the page.

  Clears the viewer's notification for the image as a side effect, so the
  caller must read any notification counts afterwards. `comment_pagination`
  is the `page`/`page_size` keyword list. Viewers who read oldest-first and
  prefer jumping to the newest comments land on the last page unless they
  asked for a specific one. Interaction controls and comment changesets are
  omitted when the actor is banned, the image is hidden or forced-filtered, or
  the corresponding action is forbidden. A missing fingerprint does not omit
  them; only the submitted write requires one. Moderation
  changesets follow their own action authorization so authorized staff can
  still render management controls for hidden images.

  ## Examples

      iex> show_image_page(actor, image, page: 1, page_size: 25)
      %ImagePage{}

  """
  @spec show_image_page(Actor.t(), Image.t(), Repo.pagination_params()) :: ImagePage.t()
  def show_image_page(%Actor{user: user} = actor, %Image{} = image, comment_pagination) do
    clear_image_notification(image, user)

    comment_pagination = maybe_jump_to_last_page(actor, image, comment_pagination)
    {:ok, gallery_choices} = Galleries.gallery_choices_for_image(actor, image)

    can_interact = image_interaction_allowed?(actor, image)

    %ImagePage{
      image: image,
      comments: Comments.list_image_comments(actor, image, comment_pagination),
      watching: subscribed?(image, user),
      can_interact: can_interact,
      user_galleries: gallery_choices,
      interactions: Interactions.user_interactions(actor, [image]),
      comment_changeset: comment_changeset_for(actor, image),
      description_changeset: image_changeset_for(actor, image, :edit_description),
      tag_changeset: image_changeset_for(actor, image, :edit_metadata),
      source_changeset: image_changeset_for(actor, image, :edit_metadata),
      file_changeset: image_changeset_for(actor, image, :replace_file),
      hide_changeset: image_changeset_for(actor, image, :hide),
      feature_changeset: image_changeset_for(actor, image, :feature),
      repair_changeset: image_changeset_for(actor, image, :repair),
      hash_changeset: image_changeset_for(actor, image, :remove_hash),
      uploader_changeset: uploader_changeset_for(actor, image)
    }
  end

  @doc group: "Browsing and discovery"
  @doc """
  Finds the image adjacent to the one `image_id` names in the listing the
  scope's parameters describe, for prev/next navigation, on behalf of
  `actor`.

  The image locator is parsed and loaded before `:show` authorization, so both
  malformed and unknown ids are `{:error, :not_found}`. The scope's "q"
  parameter (blank means everything) is compiled for the viewer; malformed
  queries return the parser error instead of navigating an unfiltered result.

  Returns `{:ok, {image, {adjacent, hit}}}`, where the hit carries the sort cursor
  for the caller to reuse, or `{:ok, {image, nil}}` at the end of the sequence.

  ## Examples

      iex> list_image_navigation(actor, scope, "42")
      {:ok, {%Image{}, {%Image{}, %{"sort" => [...]}}}}

  """
  @spec list_image_navigation(Actor.t(), Scope.t(), IntegerId.integer_id()) ::
          {:ok, {Image.t(), {Image.t(), map()} | nil}}
          | {:error, :unauthorized | :not_found | String.t()}
  def list_image_navigation(%Actor{user: user} = actor, scope, image_id) do
    with {:ok, image} <- load_image_member(actor, :show, image_id),
         {:ok, query} <- ImageQuery.compile(scope.q || "*", user: user) do
      {:ok, {image, ImageSearch.find_consecutive(actor, scope, image, query)}}
    end
  end

  @doc group: "Browsing and discovery"
  @doc """
  Returns the 1-based page number on which the image `image_id`
  names appears when all images are listed by the default sort, on behalf of
  `actor`.

  Loading and authorization follow `find_consecutive_image/3`.

  ## Examples

      iex> list_image_index_page(actor, scope, "42")
      {:ok, 3}

  """
  @spec list_image_index_page(Actor.t(), Scope.t(), IntegerId.integer_id()) ::
          {:ok, pos_integer()} | {:error, :unauthorized | :not_found}
  def list_image_index_page(%Actor{} = actor, scope, image_id) do
    with {:ok, image} <- load_image_member(actor, :show, image_id) do
      pagination = %{scope.pagination | page_number: 1}

      {definition, _tags} =
        ImageSearch.query(
          actor,
          scope,
          ImageSearch.default_sort(),
          %{range: %{id: %{gt: image.id}}},
          pagination: pagination
        )

      images = ImageSearch.execute(definition, preload: [])

      {:ok, div(images.total_entries, pagination.page_size) + 1}
    end
  end

  @doc group: "Browsing and discovery"
  @doc """
  Loads images related to the one `image_id` names. Related images share its
  lowest-population tags, weighted towards its most distinctive ones and the
  favers it has in common.

  Loading and authorization follow `find_consecutive_image/3`; the image
  carries the faves, sources, and tags the scoring reads.

  Returns `{:ok, {image, images}}` with the related images scored best-first.

  ## Examples

      iex> list_related_images(actor, scope, "42")
      {:ok, {%Image{}, %Scrivener.Page{}}}

  """
  @spec list_related_images(Actor.t(), Scope.t(), IntegerId.integer_id()) ::
          {:ok, {Image.t(), Scrivener.Page.t()}} | {:error, :unauthorized | :not_found}
  def list_related_images(%Actor{} = actor, scope, image_id) do
    with {:ok, image} <-
           load_image_member(actor, :show, image_id, [:faves, :sources, tags: :aliases]) do
      tags_to_match =
        image.tags
        |> Enum.reject(&(&1.category == "rating"))
        |> Enum.sort_by(& &1.images_count)
        |> Enum.take(10)
        |> Enum.map(& &1.id)

      low_count_tags =
        tags_to_match
        |> Enum.take(5)
        |> Enum.map(&%{term: %{tag_ids: &1}})

      high_count_tags =
        tags_to_match
        |> Enum.take(-5)
        |> Enum.map(&%{term: %{tag_ids: &1}})

      favs_to_match =
        image.faves
        |> Enum.take(11)
        |> Enum.map(&%{term: %{favourited_by_user_ids: &1.user_id}})

      query = %{
        bool: %{
          must: [
            %{bool: %{should: low_count_tags, boost: 2}},
            %{bool: %{should: high_count_tags, boost: 3, minimum_should_match: "5%"}},
            %{bool: %{should: favs_to_match, boost: 0.2, minimum_should_match: "5%"}}
          ],
          must_not: %{term: %{id: image.id}}
        }
      }

      {definition, _tags} =
        ImageSearch.query(
          actor,
          scope,
          ImageSearch.relevance_sort(),
          query,
          pagination: %{scope.pagination | page_number: 1}
        )

      {:ok, {image, ImageSearch.execute(definition)}}
    end
  end

  @doc group: "Browsing and discovery"
  @doc """
  Picks a random image id from the listing the scope's "q" parameter
  describes (everything when absent), respecting the scope's filter and
  visibility switches.

  Returns `{:ok, id}` or `{:ok, nil}` when nothing matches. A malformed query
  returns `{:error, parser_message}`.

  ## Examples

      iex> list_random_images(actor, scope)
      {:ok, 42}

  """
  @spec list_random_images(Actor.t(), Scope.t()) ::
          {:ok, integer() | nil} | {:error, :unauthorized | String.t()}
  def list_random_images(%Actor{} = actor, scope) do
    first = %{scope | pagination: %{page_size: 1, page_number: 1}}

    with {:ok, page} <- Philomena.Archive.page(actor, first, scope.q, :random) do
      {:ok,
       case page.entries do
         [image] -> image.id
         [] -> nil
       end}
    end
  end

  @doc group: "Browsing and discovery"
  @doc """
  Loads the image named by `image_id`, applying `preloads`, and authorizes
  `actor` for `:show` on it.

  Returns `{:ok, image}`, `{:error, :unauthorized}`, or `{:error, :not_found}`.

  ## Examples

      iex> load_visible_image(actor, "1")
      {:ok, %Image{}}

      iex> load_visible_image(actor, "999999999")
      {:error, :not_found}

  """
  @spec load_visible_image(Actor.t(), IntegerId.integer_id(), list()) ::
          {:ok, Image.t()} | {:error, :unauthorized | :not_found}
  def load_visible_image(actor, image_id, preloads \\ []) do
    load_image_member(actor, :show, image_id, preloads)
  end

  @doc group: "Browsing and discovery"
  @doc """
  Loads an image as a report target on behalf of `actor`.

  The image is authorized for `:show` and carries the sources and tag aliases
  rendered by the shared report form. Missing IDs are always not-found.

  ## Examples

      iex> load_report_target(actor, "1")
      {:ok, %Image{}}
  """
  @spec load_report_target(Actor.t(), IntegerId.integer_id()) ::
          {:ok, Image.t()} | {:error, :unauthorized | :not_found}
  def load_report_target(%Actor{} = actor, image_id) do
    load_image_member(actor, :show, image_id, [:sources, tags: :aliases])
  end

  @doc group: "Browsing and discovery"
  @doc """
  Loads images by ID with the associations required by rich text references.

  Unknown IDs are omitted. Results are not guaranteed to follow the input
  order; callers which need keyed access should index them by ID.

  ## Examples

      iex> list_images_by_ids([42, 999_999_999])
      [%Image{id: 42}]

  """
  @spec list_images_by_ids([integer()]) :: [Image.t()]
  def list_images_by_ids(ids) when is_list(ids) do
    Image
    |> where([image], image.id in ^ids)
    |> preload([:sources, tags: :aliases])
    |> Repo.all()
  end

  @doc group: "Cross-context transaction helpers"
  @doc """
  Prevents legacy duplicate-report workflows from merging assets (including
  their metadata and interactions) across archive visibility boundaries.
  """
  @spec put_merge_image(Multi.t(), Image.t(), Image.t(), User.t()) :: Multi.t()
  def put_merge_image(%Multi{} = multi, %Image{}, %Image{}, %User{}),
    do: Multi.error(multi, :archive_merge, :unauthorized)

  @doc group: "Cross-context transaction helpers"
  @doc """
  Adds the inverse of a source change to `multi` without recording a new
  source-change row.

  The image is locked and reindexed after the transaction commits. The
  corresponding source-change row can be deleted by composing this operation
  with `Philomena.SourceChanges.put_erase_source_change/2`.

  ## Examples

      iex> put_revert_source_change(multi, source_change)
      %Philomena.Multi{}

  """
  @spec put_revert_source_change(Multi.t(), SourceChange.t()) :: Multi.t()
  def put_revert_source_change(%Multi{} = multi, %SourceChange{} = source_change) do
    {added_sources, removed_sources} =
      if source_change.added do
        {[], [source_change.source_url]}
      else
        {[source_change.source_url], []}
      end

    image_query =
      Image
      |> where(id: ^source_change.image_id)
      |> preload(:sources)

    multi
    |> Multi.lock_one(:locked_image, image_query)
    |> Multi.update(:image, fn %{locked_image: image} ->
      Image.source_changeset(image, added_sources, removed_sources)
    end)
    |> put_reindex_image(:image)
  end

  @doc group: "Cross-context transaction helpers"
  @doc """
  Adds a denormalized image counter adjustment to `multi`.

  Image interactions and other contexts use this function instead of updating
  the `images` table themselves. `amount_or_callback` reads the exact delta
  from prior Multi changes when it is known only after a delete.
  """
  @spec put_image_counter_delta(
          Multi.t(),
          Multi.name(),
          integer(),
          atom(),
          integer() | (Multi.changes() -> integer())
        ) :: Multi.t()
  def put_image_counter_delta(
        %Multi{} = multi,
        step,
        image_id,
        field,
        amount_or_callback
      )
      when is_atom(field) and is_integer(image_id) do
    put_image_counter_deltas(multi, step, image_id, fn changes ->
      cond do
        is_function(amount_or_callback, 1) -> %{field => amount_or_callback.(changes)}
        is_integer(amount_or_callback) -> %{field => amount_or_callback}
      end
    end)
  end

  @doc group: "Cross-context transaction helpers"
  @doc """
  Adds multiple denormalized image counter adjustments to `multi`.

  The owner attaches one image reindex after commit for the complete update.
  """
  @spec put_image_counter_deltas(
          Multi.t(),
          Multi.name(),
          integer(),
          (Multi.changes() -> %{atom() => integer()})
        ) :: Multi.t()
  def put_image_counter_deltas(%Multi{} = multi, step, image_id, increments_callback) do
    Multi.run(multi, step, fn repo, changes ->
      increments = increments_callback.(changes)

      {count, _} = repo.update_all(where(Image, id: ^image_id), inc: Map.to_list(increments))

      {:ok, count}
    end)
    |> Multi.on_commit(fn _changes -> reindex_images([image_id]) end)
  end

  @doc group: "Cross-context transaction helpers"
  @doc """
  Adds deletion of image taggings represented by `query` to `multi`.

  Tag maintenance composes this function when removing or migrating a tag.
  """
  @spec put_delete_taggings(Multi.t(), Multi.name(), Ecto.Query.t()) :: Multi.t()
  def put_delete_taggings(%Multi{} = multi, step, %Ecto.Query{} = query) do
    image_ids_step = {:tagging_image_ids, step}
    image_ids_query = query |> exclude(:select) |> select([tagging], tagging.image_id)

    multi
    |> Multi.all(image_ids_step, image_ids_query)
    |> Multi.delete_all(step, query)
    |> Multi.on_commit(fn %{^image_ids_step => image_ids} -> reindex_images(image_ids) end)
  end

  @doc group: "Cross-context transaction helpers"
  @doc """
  Adds insertion of image taggings represented by `entries` to `multi`.

  Tag maintenance composes this function when migrating a tag.
  """
  @spec put_insert_taggings(Multi.t(), Multi.name(), [map()] | Ecto.Query.t()) :: Multi.t()
  def put_insert_taggings(%Multi{} = multi, step, entries) when is_list(entries) do
    multi
    |> Multi.insert_all(step, Tagging, entries,
      on_conflict: :nothing,
      returning: [:image_id, :tag_id]
    )
    |> Multi.on_commit(fn %{^step => {_count, taggings}} ->
      taggings
      |> Enum.map(& &1.image_id)
      |> reindex_images()
    end)
  end

  def put_insert_taggings(%Multi{} = multi, step, %Ecto.Query{} = query) do
    image_ids_step = {:tagging_image_ids, step}
    image_ids_query = query |> exclude(:select) |> select([tagging], tagging.image_id)

    multi
    |> Multi.all(image_ids_step, image_ids_query)
    |> Multi.insert_all(step, Tagging, query,
      on_conflict: :nothing,
      returning: [:image_id, :tag_id]
    )
    |> Multi.on_commit(fn %{^image_ids_step => image_ids} -> reindex_images(image_ids) end)
  end

  @doc group: "Cross-context transaction helpers"
  @doc """
  Copies an image's taggings to another image inside `multi`.

  The inserted tag IDs are returned in `:copied_tag_ids` for Tags' counter
  maintenance.
  """
  @spec put_copy_taggings(Multi.t(), Image.t(), Image.t()) :: Multi.t()
  def put_copy_taggings(%Multi{} = multi, %Image{} = source, %Image{} = target) do
    source_taggings_query =
      Tagging
      |> where(image_id: ^source.id)
      |> select([tagging], %{
        image_id: type(^target.id, :integer),
        tag_id: tagging.tag_id
      })

    multi
    |> Multi.all(:source_taggings, source_taggings_query)
    |> Multi.insert_all(
      :target_taggings,
      Tagging,
      fn %{source_taggings: source_taggings} -> source_taggings end,
      on_conflict: :nothing,
      returning: [:tag_id]
    )
    |> Multi.run(:copied_tag_ids, fn _repo, %{target_taggings: {_count, taggings}} ->
      {:ok, Enum.map(taggings, & &1.tag_id)}
    end)
    |> Multi.on_commit(fn _changes -> reindex_images([target.id]) end)
  end

  @doc group: "Forms and uploads"
  @doc """
  Returns an `%Ecto.Changeset{}` for tracking image changes.

  ## Examples

      iex> change_image(image)
      %Ecto.Changeset{source: %Image{}}

  """
  @spec change_image(Image.t()) :: Ecto.Changeset.t()
  def change_image(%Image{} = image) do
    Image.changeset(image, %{})
  end

  @doc group: "Forms and uploads"
  @doc """
  Gets the tag list for a single image.
  """
  @spec tag_list(Image.t()) :: String.t()
  def tag_list(%Image{tags: tags}) do
    tags
    |> Tag.display_order()
    |> Enum.map_join(", ", & &1.name)
  end

  @doc group: "Forms and uploads"
  @doc """
  Builds the changeset for a new image upload, on behalf of `actor`.

  Requires the website create grant. A banned actor is rejected with `{:error, :ban}`.

  ## Examples

      iex> new_image(actor)
      {:ok, %Ecto.Changeset{}}

      iex> new_image(banned_actor)
      {:error, :ban}

  """
  @spec new_image(Actor.t()) ::
          {:ok, Ecto.Changeset.t()} | {:error, :ban | :unauthorized}
  def new_image(%Actor{} = actor) do
    with :ok <- verify_not_banned(actor),
         true <- Philomena.Archive.Grants.allowed?(actor, :create_asset) do
      {:ok, change_image(%Image{sources: [%Source{}]})}
    else
      false -> {:error, :unauthorized}
      error -> error
    end
  end

  @doc "Preview one public post for an uploader. No archive records or media objects are created."
  @spec preview_import(Actor.t(), term()) :: {:ok, map()} | {:error, atom()}
  def preview_import(%Actor{} = actor, url) do
    with {:ok, _} <- ArchiveMutation.authorize(actor, :create_asset) do
      BooruImport.preview(actor, url)
    end
  end

  @doc "Confirm a reviewed post and submit with the same visibility rules as a local file."
  @spec import_image(Actor.t(), map()) ::
          {:ok, integer()} | {:error, atom()} | {:error, atom(), map()}
  def import_image(%Actor{} = actor, params) do
    with {:ok, visibility} <- ArchiveMutation.authorize_submission(actor, params),
         {:ok, review} <- BooruImport.review(actor, params) do
      with {:ok, upload} <- BooruImport.download(actor, review, params),
           fields = Map.take(params, ["tag_input", "description"]),
           {:ok, id} <- insert_image(actor, fields, upload, review.credit, visibility) do
        {:ok, id}
      else
        {:error, reason} -> {:error, reason, review}
      end
    end
  end

  @image_create_window 5

  @doc group: "Forms and uploads"
  @doc """
  Uploads a new image on behalf of `actor`, who must have the website
  create grant and pass the write-access check. Banned actors get `{:error, :ban}`
  and actors without a fingerprint `{:error, :unauthorized}`. The upload window
  applies regardless of local role.

  Submissions default to private. A public submission requires the separate
  publication grant, an explicit public selection and confirmation on the form.
  The visibility and publication log are committed with the image.

  Upon success, the image row has been created and processing continues in the
  background. The receipt contains only the ID. A grant to submit is not a grant
  to read (or publish) even one's own submission.

  ## Examples

      iex> create_image(actor, %{"tag_input" => "safe, poster, draft"}, upload)
      {:ok, 42}

      iex> create_image(banned_actor, params, upload)
      {:error, :ban}

  """
  @spec create_image(Actor.t(), map() | nil, PhilomenaMedia.Upload.t() | nil) ::
          {:ok, integer()}
          | {:error,
             :ban
             | :unauthorized
             | :rate_limited
             | :invalid
             | :confirmation_required
             | :invalid_visibility}
  def create_image(%Actor{} = actor, params, upload) do
    with {:ok, visibility} <- ArchiveMutation.authorize_submission(actor, params) do
      insert_image(actor, params, upload, nil, visibility)
    end
  end

  @doc false
  def insert_batch_image(actor, batch, receipt, upload) do
    params = %{"tag_input" => Enum.join([receipt.item.rating, batch.tag], ", ")}
    insert_image(actor, params, upload, nil, "private", Map.put(receipt, :tag, batch.tag))
  end

  @doc false
  def retry_batch_image(actor, batch, item, upload) do
    with {:ok, grants} <- ArchiveMutation.authorize(actor, :create_asset),
         {:ok, image, stored?} <- BatchTransfers.retry(actor, grants, batch, item, upload) do
      if stored?, do: enqueue_image_repair(image), else: async_upload(image, upload)
      {:ok, image.id}
    end
  end

  defp insert_image(
         %Actor{user: user} = actor,
         params,
         upload,
         credit,
         visibility,
         receipt \\ nil
       ) do
    with true <- is_map(params),
         {:ok, tag_input_form} <-
           %TagInputForm{}
           |> TagInputForm.changeset(params)
           |> TagInputForm.apply(%Image{}),
         {:ok, source_input_form} <-
           %SourceInputForm{}
           |> SourceInputForm.changeset(params)
           |> SourceInputForm.apply(%Image{}),
         %{added: added_tag_names} = TagDiffer.diff_inputs(nil, tag_input_form.tag_input),
         %{added: added_sources} = SourceDiffer.diff_inputs(nil, source_input_form.sources),
         {:ok, _image} <-
           %Image{}
           |> Ecto.Changeset.change()
           |> TagValidator.validate_added_tag_names(added_tag_names)
           |> Ecto.Changeset.apply_action(:insert) do
      image_changeset =
        %Image{
          visibility: visibility,
          review_state: if(receipt, do: "needs_tagging", else: "ready")
        }
        |> Image.creation_changeset(params, actor)
        |> Image.import_credit_changeset(credit)
        |> Uploader.analyze_upload(upload)
        |> Image.approve_changeset()

      Multi.new()
      |> Multi.reserve_action(
        fn -> RateLimiter.record_action(actor, :image_create, @image_create_window) end,
        fn -> RateLimiter.rollback_action(actor, :image_create) end
      )
      |> put_orig_sha512_match_id(image_changeset)
      |> Tags.put_canonicalize_tag_name_sets([
        {:added_tags, added_tag_names, allow_insert_new?: true, expand_implications?: true}
      ])
      |> BatchTransfers.put_validation(receipt)
      |> DnpEntries.put_dnp_tags(:dnp_tags, :canonical_tags)
      |> Multi.insert(:image, fn
        %{
          canonical_tags: %{added_tags: added_tags},
          dnp_tags: tags_with_dnp,
          orig_sha512_match_id: orig_sha512_match_id
        } ->
          image_changeset
          |> Image.source_changeset(added_sources, [])
          |> Image.tag_changeset(added_tags, [])
          |> Image.dnp_changeset(user, tags_with_dnp)
          |> Image.validate_orig_sha512_hash(orig_sha512_match_id)
      end)
      |> apply_taggings(:image)
      |> ArchiveMutation.put_filter_check(actor, :image)
      |> ArchiveMutation.put_submission_log(actor, visibility)
      |> Versions.put_receipt(actor, receipt)
      |> Tags.put_image_count_delta(
        :added_tag_count,
        fn %{image: image} -> Enum.map(image.added_tags, & &1.id) end,
        1
      )
      |> put_approval_steps()
      |> put_reindex_image(:image)
      |> Multi.transact_with_automatic_retry()
      |> case do
        {:ok, %{image: %Image{} = image} = changes} ->
          image = if receipt, do: changes.receipt, else: image
          :ok = async_upload(image, upload)

          {:ok, image.id}

        {:error, :action_reservation, :rate_limited, _changes} ->
          {:error, :rate_limited}

        {:error, :receipt, _, _} ->
          {:error, :conflict}

        {:error, _step, _reason, _changes} ->
          {:error, :invalid}
      end
    else
      false -> {:error, :invalid}
      {:error, %Ecto.Changeset{}} -> {:error, :invalid}
      error -> error
    end
  end

  @type archive_result ::
          {:ok, integer()} | {:error, :ban | :unauthorized | :not_found | :invalid}

  @doc "Publishes an eligible image. Requires the independent website publication grant."
  @spec publish_image(Actor.t(), IntegerId.integer_id()) :: archive_result()
  def publish_image(%Actor{} = actor, id), do: ArchiveMutation.transition(actor, id, :publish)

  @doc "Revokes publication without changing the image's tags or media."
  @spec unpublish_image(Actor.t(), IntegerId.integer_id()) :: archive_result()
  def unpublish_image(%Actor{} = actor, id), do: ArchiveMutation.transition(actor, id, :unpublish)

  @doc "Reversibly deletes an eligible asset; never moves or purges its objects."
  @spec delete_image(Actor.t(), IntegerId.integer_id()) :: archive_result()
  def delete_image(%Actor{} = actor, id), do: ArchiveMutation.transition(actor, id, :delete)

  @doc "Restores only an archive deletion, retaining publication and any independent moderation."
  @spec restore_image(Actor.t(), IntegerId.integer_id()) :: archive_result()
  def restore_image(%Actor{} = actor, id), do: ArchiveMutation.transition(actor, id, :restore)

  @doc group: "Moderation and lifecycle"
  @doc """
  Returns the paginated approval queue for `actor`: unapproved images, oldest
  first, with the listing preloads.

  Returns `{:ok, images}` as a `m:Scrivener.Page` or `{:error, :unauthorized}`.

  ## Examples

      iex> list_approval_queue(moderator, pagination)
      {:ok, %Scrivener.Page{}}

      iex> list_approval_queue(user, pagination)
      {:error, :unauthorized}

  """
  @spec list_approval_queue(Actor.t(), Repo.pagination_params()) ::
          {:ok, Scrivener.Page.t()} | {:error, :unauthorized}
  def list_approval_queue(%Actor{} = actor, pagination) do
    with :ok <- authorize(actor, :approve, %Image{}) do
      images =
        Image
        |> where(approved: false)
        |> order_by(asc: :id)
        |> preload([:user, :sources, tags: [:aliases, :aliased_tag]])
        |> Repo.paginate(pagination)

      {:ok, images}
    end
  end

  @doc group: "Moderation and lifecycle"
  @doc """
  Approves the image named by `image_id` for public viewing, on behalf of
  `actor`.

  An image that is already approved returns an error changeset and is left
  untouched. On success the image is made visible, statistics are updated, the
  image and its comments are reindexed, and a moderation log is written
  attributing the approval to `actor`. Approval at the uploader's fifth
  approved image also creates a verification report in the same transaction.

  Returns `{:ok, image}` with the approved image.

  ## Examples

      iex> create_image_approve(moderator, "42")
      {:ok, %Image{}}

      iex> create_image_approve(user, "42")
      {:error, :unauthorized}

  """
  @spec create_image_approve(Actor.t(), IntegerId.integer_id()) ::
          {:ok, Image.t()}
          | {:error, Ecto.Changeset.t()}
          | {:error, :ban | :unauthorized | :not_found}
  def create_image_approve(%Actor{} = actor, image_id) do
    with :ok <- verify_write_access(actor),
         {:ok, image} <- load_image_member(actor, :approve, image_id) do
      Multi.new()
      |> Multi.lock_one(:locked_image, where(Image, id: ^image.id))
      |> Multi.update(:image, fn %{locked_image: image} -> Image.approve_changeset(image) end)
      |> ModerationLogs.put_log(:moderation_log, actor, fn %{locked_image: image} ->
        {"Image.Approve:create", Paths.image_path(image), "Approved image #{image.id}"}
      end)
      |> put_approval_steps()
      |> put_reindex_image(:image)
      |> Multi.on_commit(fn %{image: image} -> Comments.reindex_comments_on_image(image) end)
      |> Multi.transact()
      |> case do
        {:ok, %{image: %Image{} = image}} ->
          {:ok, image}

        {:error, :image, %Ecto.Changeset{} = changeset, _changes} ->
          {:error, changeset}

        error ->
          error
      end
    end
  end

  @doc group: "Moderation and lifecycle"
  @doc """
  Counts the number of images pending approval that a user can moderate.

  ## Examples

      iex> count_pending_approvals(admin)
      42

      iex> count_pending_approvals(user)
      nil

  """
  @spec count_pending_approvals(Actor.t()) :: non_neg_integer() | nil
  def count_pending_approvals(%Actor{} = actor) do
    if authorize(actor, :approve, %Image{}) == :ok do
      Image
      |> where(approved: false)
      |> Repo.aggregate(:count)
    else
      nil
    end
  end

  @doc group: "Moderation and lifecycle"
  @doc """
  Marks the image named by `image_id` as the current featured image, on behalf
  of `actor`.

  The image is loaded by id and authorized for `:feature`. On success the feature is
  recorded and a moderation log is written attributing it to `actor`.

  Returns `{:ok, feature}` with the created feature, or
  `{:error, %Ecto.Changeset{}}` when the image is deleted.

  ## Examples

      iex> create_image_feature(moderator, "42")
      {:ok, %ImageFeature{}}

      iex> create_image_feature(user, "42")
      {:error, :unauthorized}

  """
  @spec create_image_feature(Actor.t(), IntegerId.integer_id()) ::
          {:ok, ImageFeature.t()}
          | {:error, :ban | :unauthorized | :not_found | Ecto.Changeset.t()}
  def create_image_feature(%Actor{} = actor, image_id) do
    with :ok <- verify_write_access(actor),
         {:ok, image} <- load_image_member(actor, :feature, image_id) do
      Multi.new()
      |> Multi.lock_one(:locked_image, where(Image, id: ^image.id))
      |> Multi.insert(:feature, fn %{locked_image: image} ->
        %ImageFeature{user_id: actor.user.id, image_id: image.id}
        |> ImageFeature.feature_changeset(image)
      end)
      |> ModerationLogs.put_log(:moderation_log, actor, fn %{locked_image: image} ->
        {"Image.Feature:create", Paths.image_path(image), "Featured image #{image.id}"}
      end)
      |> Multi.transact()
      |> case do
        {:ok, %{feature: %ImageFeature{} = feature}} ->
          {:ok, feature}

        {:error, :feature, %Ecto.Changeset{} = changeset, _changes} ->
          {:error, changeset}
      end
    end
  end

  @doc group: "Moderation and lifecycle"
  @doc "Disabled legacy operation. No website grant authorizes permanent destruction."
  @spec create_image_destroy(Actor.t(), IntegerId.integer_id()) :: {:error, :unauthorized}
  def create_image_destroy(%Actor{}, _image_id), do: {:error, :unauthorized}

  @doc group: "Moderation and lifecycle"
  @doc """
  Locks (`locked?` true) or unlocks (`locked?` false) comments on the image
  named by `image_id`, on behalf of `actor`.

  The image is loaded by id and authorized for `:lock_comments`. On success commenting
  is toggled, the image is reindexed, and a moderation log is written attributing
  the change to `actor`.

  Returns `{:ok, image}` with the updated image.

  ## Examples

      iex> update_image_comment_lock(moderator, "42", true)
      {:ok, %Image{}}

      iex> update_image_comment_lock(user, "42", true)
      {:error, :unauthorized}

  """
  @spec update_image_comment_lock(Actor.t(), IntegerId.integer_id(), boolean()) ::
          {:ok, Image.t()} | {:error, :ban | :unauthorized | :not_found}
  def update_image_comment_lock(%Actor{} = actor, image_id, locked?) do
    with :ok <- verify_write_access(actor),
         {:ok, image} <- load_image_member(actor, :lock_comments, image_id) do
      {log_type, log_body} =
        if locked? do
          {"Image.CommentLock:create", "Locked comments on image #{image.id}"}
        else
          {"Image.CommentLock:delete", "Unlocked comments on image #{image.id}"}
        end

      Multi.new()
      |> Multi.lock_one(:locked_image, where(Image, id: ^image.id))
      |> Multi.update(:image, fn %{locked_image: image} ->
        Image.lock_comments_changeset(image, locked?)
      end)
      |> ModerationLogs.put_log(:moderation_log, actor, fn %{image: image} ->
        {log_type, Paths.image_path(image), log_body}
      end)
      |> put_reindex_image(:image)
      |> Multi.transact()
      |> case do
        {:ok, %{image: %Image{} = image}} ->
          {:ok, image}
      end
    end
  end

  @doc group: "Moderation and lifecycle"
  @doc """
  Locks (`locked?` true) or unlocks (`locked?` false) description editing on the
  image named by `image_id`, on behalf of `actor`.

  The image is loaded by id and authorized for `:lock_description`. On success description
  editing is toggled, the image is reindexed, and a moderation log is written
  attributing the change to `actor`.

  Returns `{:ok, image}` with the updated image.

  ## Examples

      iex> update_image_description_lock(moderator, "42", true)
      {:ok, %Image{}}

      iex> update_image_description_lock(user, "42", true)
      {:error, :unauthorized}

  """
  @spec update_image_description_lock(Actor.t(), IntegerId.integer_id(), boolean()) ::
          {:ok, Image.t()} | {:error, :ban | :unauthorized | :not_found}
  def update_image_description_lock(%Actor{} = actor, image_id, locked?) do
    with :ok <- verify_write_access(actor),
         {:ok, image} <- load_image_member(actor, :lock_description, image_id) do
      {log_type, log_body} =
        if locked? do
          {"Image.DescriptionLock:create", "Locked description editing on image #{image.id}"}
        else
          {"Image.DescriptionLock:delete", "Unlocked description editing on image #{image.id}"}
        end

      Multi.new()
      |> Multi.lock_one(:locked_image, where(Image, id: ^image.id))
      |> Multi.update(:image, fn %{locked_image: image} ->
        Image.lock_description_changeset(image, locked?)
      end)
      |> ModerationLogs.put_log(:moderation_log, actor, fn %{image: image} ->
        {log_type, Paths.image_path(image), log_body}
      end)
      |> put_reindex_image(:image)
      |> Multi.transact()
      |> case do
        {:ok, %{image: %Image{} = image}} ->
          {:ok, image}
      end
    end
  end

  @doc group: "Moderation and lifecycle"
  @doc """
  Locks (`locked?` true) or unlocks (`locked?` false) tag editing on the image
  named by `image_id`, on behalf of `actor`.

  The image is loaded by id and authorized for `:lock_tags`. On success tag editing
  is toggled, the image is reindexed, and a moderation log is written attributing
  the change to `actor`.

  Returns `{:ok, image}` with the updated image.

  ## Examples

      iex> update_image_tag_lock(moderator, "42", true)
      {:ok, %Image{}}

      iex> update_image_tag_lock(user, "42", true)
      {:error, :unauthorized}

  """
  @spec update_image_tag_lock(Actor.t(), IntegerId.integer_id(), boolean()) ::
          {:ok, Image.t()} | {:error, :ban | :unauthorized | :not_found}
  def update_image_tag_lock(%Actor{} = actor, image_id, locked?) do
    with :ok <- verify_write_access(actor),
         {:ok, image} <- load_image_member(actor, :lock_tags, image_id) do
      {log_type, log_body} =
        if locked? do
          {"Image.TagLock:create", "Locked tags on image #{image.id}"}
        else
          {"Image.TagLock:delete", "Unlocked tags on image #{image.id}"}
        end

      Multi.new()
      |> Multi.lock_one(:locked_image, where(Image, id: ^image.id))
      |> Multi.update(:image, fn %{locked_image: image} ->
        Image.lock_tags_changeset(image, locked?)
      end)
      |> ModerationLogs.put_log(:moderation_log, actor, fn %{image: image} ->
        {log_type, Paths.image_path(image), log_body}
      end)
      |> put_reindex_image(:image)
      |> Multi.transact()
      |> case do
        {:ok, %{image: %Image{} = image}} ->
          {:ok, image}
      end
    end
  end

  @doc group: "Moderation and lifecycle"
  @doc """
  Loads the image named by `image_id` for moderation, on behalf of `actor`.

  The image is loaded by id and authorized for `:hide`. Callers use this loader
  to render moderation forms, so a banned actor gets `{:error, :ban}`, while a
  missing fingerprint is left to the submitted write.

  Returns `{:ok, image}` with the loaded image, carrying the associations
  named by `opts[:preload]` (none by default).

  ## Examples

      iex> load_hidable_image(moderator, "42")
      {:ok, %Image{}}

      iex> load_hidable_image(user, "42")
      {:error, :unauthorized}

  """
  @spec load_hidable_image(Actor.t(), IntegerId.integer_id(), Keyword.t()) ::
          {:ok, Image.t()} | {:error, :ban | :unauthorized | :not_found}
  def load_hidable_image(%Actor{} = actor, image_id, opts \\ []) do
    with :ok <- verify_not_banned(actor) do
      load_image_member(actor, :hide, image_id, Keyword.get(opts, :preload, []))
    end
  end

  @doc group: "Moderation and lifecycle"
  @doc """
  Repairs the image named by `image_id`, on behalf of `actor`, by regenerating
  its thumbnails and purging its cached files.

  The image is loaded by id and authorized for `:repair`. On success the thumbnail
  regeneration job is enqueued, the image's CDN files are purged, and a moderation
  log is written attributing the repair to `actor`.

  Returns `{:ok, image}` with the loaded image.

  ## Examples

      iex> create_image_repair(moderator, "42")
      {:ok, %Image{}}

      iex> create_image_repair(user, "42")
      {:error, :unauthorized}

  """
  @spec create_image_repair(Actor.t(), IntegerId.integer_id()) ::
          {:ok, Image.t()} | {:error, :ban | :unauthorized | :not_found}
  def create_image_repair(%Actor{} = actor, image_id) do
    with :ok <- verify_write_access(actor),
         {:ok, image} <- load_image_member(actor, :repair, image_id) do
      query = where(Image, id: ^image.id)

      Multi.new()
      |> Multi.update_all(:image_repair, query,
        set: [thumbnails_generated: false, processed: false]
      )
      |> ModerationLogs.put_log(
        :moderation_log,
        actor,
        "Image.Repair:create",
        Paths.image_path(image),
        "Repaired image #{image.id}"
      )
      |> Multi.transact()
      |> case do
        {:ok, _changes} ->
          enqueue_image_repair(image)
          purge_files(image, image.hidden_image_key)
          {:ok, image}

        error ->
          error
      end
    end
  end

  @doc group: "Moderation and lifecycle"
  @doc """
  Hides (soft-deletes) the image named by `image_id` from public view, on behalf
  of `actor`, recording the deletion reason from `attrs`.

  The image is loaded by id and authorized for `:hide`. On success the image is
  hidden (its reports and duplicate reports closed, tag counts decremented,
  thumbnails purged, everything reindexed) and a moderation log is written attributing
  the deletion to `actor`.

  Returns `{:ok, image}` with the hidden image, or `{:error, changeset}` when
  the hide is rejected (e.g. a blank deletion reason), leaving the image visible.

  ## Examples

      iex> create_image_hide(moderator, "42", %{"deletion_reason" => "Rule violation"})
      {:ok, %Image{}}

      iex> create_image_hide(user, "42", %{"deletion_reason" => "Rule violation"})
      {:error, :unauthorized}

  """
  @spec create_image_hide(Actor.t(), IntegerId.integer_id(), map()) ::
          {:ok, Image.t()} | {:error, :ban | :unauthorized | :not_found | Ecto.Changeset.t()}
  def create_image_hide(%Actor{user: user} = actor, image_id, attrs) do
    with :ok <- verify_write_access(actor),
         {:ok, image} <- load_image_member(actor, :hide, image_id) do
      changeset_fun = fn %{locked_image: image} -> Image.hide_changeset(image, attrs, user) end

      Multi.new()
      |> Multi.lock_one(:locked_image, where(Image, id: ^image.id))
      |> put_hide_image(changeset_fun, image, user)
      |> Galleries.put_remove_image_interactions(image)
      |> DuplicateReports.put_reject_image_reports(:duplicate_reports, image.id)
      |> ModerationLogs.put_log(:moderation_log, actor, fn %{image: hidden} ->
        {
          "Image.Delete:create",
          Paths.image_path(hidden),
          "Deleted image #{hidden.id} (#{hidden.deletion_reason})"
        }
      end)
      |> Multi.transact()
      |> case do
        {:ok, %{image: %Image{} = image}} ->
          {:ok, image}

        {:error, :image, %Ecto.Changeset{} = changeset, _changes} ->
          {:error, changeset}
      end
    end
  end

  @doc group: "Moderation and lifecycle"
  @doc """
  Restores (unhides) the image named by `image_id` from moderation hiding, on
  behalf of `actor`.

  The image is loaded by id and authorized for `:unhide`. Restoring an image that
  is not hidden still succeeds (it is left visible). On success the image is
  made visible, its content reindexed, and a moderation log is written
  attributing the restore to `actor`.

  Returns `{:ok, image}` with the restored image.

  ## Examples

      iex> delete_image_user_hide(moderator, "42")
      {:ok, %Image{}}

      iex> delete_image_user_hide(user, "42")
      {:error, :unauthorized}

  """
  @spec delete_image_hide(Actor.t(), IntegerId.integer_id()) ::
          {:ok, Image.t()} | {:error, :ban | :unauthorized | :not_found | Ecto.Changeset.t()}
  def delete_image_hide(%Actor{} = actor, image_id) do
    with :ok <- verify_write_access(actor),
         {:ok, image} <- load_image_member(actor, :unhide, image_id) do
      Multi.new()
      |> Multi.lock_one(:locked_image, where(Image, id: ^image.id))
      |> Multi.run(:hidden_image_key, fn _repo, %{locked_image: image} ->
        {:ok, image.hidden_image_key}
      end)
      |> Multi.update(:image, fn %{locked_image: image} ->
        Image.unhide_changeset(image)
      end)
      |> Multi.run(:tags, fn repo, %{image: image} ->
        {:ok, repo.preload(image, :tags, force: true).tags}
      end)
      |> Tags.put_image_count_delta(
        :tag_image_counts,
        fn %{tags: tags} -> Enum.map(tags, & &1.id) end,
        1
      )
      |> put_reindex_image(:image)
      |> Multi.on_commit(fn %{image: image, tags: tags} ->
        Comments.reindex_comments_on_image(image)
        {image, tags}
      end)
      |> ModerationLogs.put_log(:moderation_log, actor, fn %{image: image} ->
        {"Image.Delete:delete", Paths.image_path(image), "Restored image #{image.id}"}
      end)
      |> Multi.transact()
      |> case do
        {:ok, %{image: %Image{} = image, tags: _tags, hidden_image_key: key}} ->
          spawn(fn -> Thumbnailer.unhide_thumbnails(image, key) end)
          purge_files(image, key)

          {:ok, image}

        {:error, :image, %Ecto.Changeset{} = changeset, _changes} ->
          {:error, changeset}
      end
    end
  end

  @doc group: "Moderation and lifecycle"
  @doc """
  Removes the vote cast by the user named by `user_id` on the image named by
  `image_id`, on behalf of `actor`.

  The image is loaded by id and authorized for `:tamper`; the target user is then
  loaded by id. A non-castable or unknown user is is `{:error, :not_found}`, checked
  after image authorization. Removing a vote the user never cast still succeeds.
  On success the image is reindexed and a moderation log recording the removed vote
  type and target user is written.

  Returns `{:ok, image}` with the image.

  ## Examples

      iex> delete_user_vote(moderator, "42", "7")
      {:ok, %Image{}}

      iex> delete_user_vote(user, "42", "7")
      {:error, :unauthorized}

  """
  @spec delete_user_vote(
          actor :: Actor.t(),
          image_id :: IntegerId.integer_id(),
          user_id :: IntegerId.integer_id()
        ) ::
          {:ok, Image.t()} | {:error, :ban | :unauthorized | :not_found}
  def delete_user_vote(%Actor{} = actor, image_id, user_id) do
    with :ok <- verify_write_access(actor),
         {:ok, image} <- load_image_member(actor, :tamper, image_id),
         {:ok, user} <- Loader.fetch(User, user_id) do
      Multi.new()
      |> Multi.lock_one(:locked_image, where(Image, id: ^image.id))
      |> ImageVotes.delete_vote_for_loaded_image(image, user)
      |> ModerationLogs.put_log(:moderation_log, actor, fn changes ->
        vote_type = deleted_vote_type(changes)

        {
          "Image.Tamper:create",
          Paths.image_path(image),
          "Deleted #{vote_type} by #{user.name} on image #{image.id}"
        }
      end)
      |> Multi.on_commit(fn _changes -> reindex_image(image) end)
      |> Multi.transact()
      |> case do
        {:ok, _changes} -> {:ok, image}
        error -> error
      end
    end
  end

  @doc group: "Moderation and lifecycle"
  @doc """
  Removes canceling addition/removal pairs from an image's source history.
  Unmatched changes and the image's current state are preserved.

  ## Examples

    iex> create_image_source_change_squash(moderator, image_id)
    {:ok, %Image{}}

    iex> create_image_source_change_squash(user, image_id)
    {:error, :unauthorized}

  """
  @spec create_image_source_change_squash(Actor.t(), IntegerId.integer_id()) ::
          {:ok, Image.t()} | {:error, :ban | :unauthorized | :not_found}
  def create_image_source_change_squash(%Actor{} = actor, image_id) do
    with :ok <- verify_write_access(actor),
         :ok <- authorize(actor, :squash, SourceChange),
         {:ok, image} <- Images.load_visible_image(actor, image_id) do
      Multi.new()
      |> Multi.lock_one(:image, where(Image, id: ^image.id))
      |> SourceChanges.put_squash_source_changes(image.id)
      |> Philomena.ModerationLogs.put_log(
        :moderation_log,
        actor,
        "Image.SourceChange.Squash:create",
        Philomena.ModerationLogs.Paths.image_path(image),
        "Squashed source change history on image #{image.id}"
      )
      |> Multi.transact()
      |> case do
        {:ok, %{image: %Image{} = image}} ->
          {:ok, image}
      end
    end
  end

  @doc group: "Moderation and lifecycle"
  @doc """
  Removes canceling addition/removal pairs from an image's tag history.
  Unmatched changes and the image's current state are preserved.

  ## Examples

    iex> create_image_tag_change_squash(moderator, image_id)
    {:ok, %Image{}}

    iex> create_image_tag_change_squash(user, image_id)
    {:error, :unauthorized}

  """
  @spec create_image_tag_change_squash(Actor.t(), Loader.integer_id()) ::
          {:ok, Image.t()} | {:error, :ban | :unauthorized | :not_found}
  def create_image_tag_change_squash(%Actor{} = actor, image_id) do
    with :ok <- verify_write_access(actor),
         :ok <- authorize(actor, :squash, TagChange),
         {:ok, image} <- Images.load_visible_image(actor, image_id) do
      Multi.new()
      |> Multi.lock_one(:image, where(Image, id: ^image.id))
      |> TagChanges.put_squash_tag_changes(image.id)
      |> Philomena.ModerationLogs.put_log(
        :moderation_log,
        actor,
        "Image.TagChange.Squash:create",
        Philomena.ModerationLogs.Paths.image_path(image),
        "Squashed tag change history on image #{image.id}"
      )
      |> Multi.transact()
      |> case do
        {:ok, %{image: %Image{} = image}} ->
          {:ok, image}
      end
    end
  end

  @doc group: "Visibility and filtering"
  @doc """
  Returns whether `image` matches the viewer's compiled hide/spoiler policy.
  """
  @spec filter_or_spoiler_hits?(Image.t(), Philomena.Filters.ImageFilter.t()) :: boolean()
  def filter_or_spoiler_hits?(%Image{} = image, image_filter) do
    Filtering.filter_or_spoiler_hits?(image, image_filter)
  end

  @doc group: "Visibility and filtering"
  @doc """
  Verifies the Images-owned forced-filter prerequisite for a loaded image.

  This narrow cross-context service is used by comment actions after image
  authorization succeeds. Controllers must call their owning action instead.

  ## Examples

      iex> verify_forced_filter_access(actor, image)
      :ok

  """
  @spec verify_forced_filter_access(Actor.t(), Image.t()) ::
          :ok | {:error, :forced_filter}
  def verify_forced_filter_access(%Actor{} = actor, %Image{} = image) do
    Filtering.verify_not_forced(actor, image)
  end

  @doc group: "Metadata editing"
  @doc """
  Clears the original SHA-512 hash of the image named by `image_id`, on behalf
  of `actor`, allowing the same file to be uploaded again.

  The image is loaded by id and authorized for `:remove_hash`. On success the hash is
  cleared, the image is reindexed, and a moderation log is written attributing the
  change to `actor`.

  Returns `{:ok, image}` with the updated image.

  ## Examples

      iex> delete_image_hash(moderator, "42")
      {:ok, %Image{}}

      iex> delete_image_hash(user, "42")
      {:error, :unauthorized}

  """
  @spec delete_image_hash(Actor.t(), IntegerId.integer_id()) ::
          {:ok, Image.t()} | {:error, :ban | :unauthorized | :not_found}
  def delete_image_hash(%Actor{} = actor, image_id) do
    with :ok <- verify_write_access(actor),
         {:ok, image} <- load_image_member(actor, :remove_hash, image_id) do
      Multi.new()
      |> Multi.lock_one(:locked_image, where(Image, id: ^image.id))
      |> Multi.update(:image, fn %{locked_image: image} -> Image.remove_hash_changeset(image) end)
      |> ModerationLogs.put_log(:moderation_log, actor, fn %{image: image} ->
        {"Image.Hash:delete", Paths.image_path(image), "Cleared hash of image #{image.id}"}
      end)
      |> put_reindex_image(:image)
      |> Multi.transact()
      |> case do
        {:ok, %{image: %Image{} = image}} ->
          {:ok, image}
      end
    end
  end

  @doc group: "Metadata editing"
  @doc """
  Updates the moderation notes on the image named by `image_id`, on behalf of
  `actor`, from `attrs` (a map with a `"scratchpad"` key).

  The image is loaded by id and authorized for `:edit_scratchpad`. On success the notes are
  updated, the image is reindexed, and a moderation log is written attributing the
  change to `actor`.

  Returns `{:ok, image}` with the updated image.

  ## Examples

      iex> update_image_scratchpad(moderator, "42", %{"scratchpad" => "watch closely"})
      {:ok, %Image{}}

      iex> update_image_scratchpad(user, "42", %{"scratchpad" => "watch closely"})
      {:error, :unauthorized}

  """
  @spec update_image_scratchpad(Actor.t(), IntegerId.integer_id(), map()) ::
          {:ok, Image.t()} | {:error, :ban | :unauthorized | :not_found | Ecto.Changeset.t()}
  def update_image_scratchpad(%Actor{} = actor, image_id, attrs) do
    with :ok <- verify_write_access(actor),
         {:ok, image} <- load_image_member(actor, :edit_scratchpad, image_id) do
      Multi.new()
      |> Multi.lock_one(:locked_image, where(Image, id: ^image.id))
      |> Multi.update(:image, fn %{locked_image: image} ->
        Image.scratchpad_changeset(image, attrs)
      end)
      |> ModerationLogs.put_log(:moderation_log, actor, fn %{image: image} ->
        {
          "Image.Scratchpad:update",
          Paths.image_path(image),
          "Updated mod notes on image #{image.id} (#{image.scratchpad})"
        }
      end)
      |> put_reindex_image(:image)
      |> Multi.transact()
      |> case do
        {:ok, %{image: %Image{} = image}} ->
          {:ok, image}

        {:error, :image, %Ecto.Changeset{} = changeset, _changes} ->
          {:error, changeset}
      end
    end
  end

  @doc group: "Metadata editing"
  @doc """
  Deletes the source change history of the image named by `image_id`, on behalf
  of `actor`.

  The image is loaded by id and authorized for `:remove_source_history`. On success the source history
  is removed, the image is reindexed, and a moderation log is written attributing
  the deletion to `actor`.

  Returns `{:ok, image}` with the updated image.

  ## Examples

      iex> delete_image_source_history(moderator, "42")
      {:ok, %Image{}}

      iex> delete_image_source_history(user, "42")
      {:error, :unauthorized}

  """
  @spec delete_image_source_history(Actor.t(), IntegerId.integer_id()) ::
          {:ok, Image.t()} | {:error, :ban | :unauthorized | :not_found}
  def delete_image_source_history(%Actor{} = actor, image_id) do
    with :ok <- verify_write_access(actor),
         {:ok, image} <-
           load_image_member(actor, :remove_source_history, image_id, [:source_changes]) do
      query = Image |> where(id: ^image.id) |> preload(:source_changes)

      Multi.new()
      |> Multi.lock_one(:locked_image, query)
      |> Multi.update(:image, fn %{locked_image: image} ->
        Image.remove_source_history_changeset(image)
      end)
      |> ModerationLogs.put_log(:moderation_log, actor, fn %{image: image} ->
        {
          "Image.SourceHistory:delete",
          Paths.image_path(image),
          "Deleted source history for image #{image.id}"
        }
      end)
      |> put_reindex_image(:image)
      |> Multi.transact()
      |> case do
        {:ok, %{image: %Image{} = image}} ->
          {:ok, image}
      end
    end
  end

  @doc group: "Metadata editing"
  @doc """
  Replaces the file content of the image named by `image_id`, on behalf of
  `actor`, from `attrs` (a map with an `"image"` upload).

  The image is loaded by id and authorized for `:replace_file`. On success the
  file is replaced, thumbnails are regenerated in the image's current storage
  path, old files are purged, the image is reindexed, and a moderation log is
  written attributing the change to `actor`.

  Returns `{:ok, image}` with the updated image, or
  `{:error, %Ecto.Changeset{}}` when the replacement is rejected (e.g. no file,
  or a file already uploaded as another image), leaving the image untouched.

  ## Examples

      iex> update_image_file(moderator, "42", upload)
      {:ok, %Image{}}

      iex> update_image_file(user, "42", upload)
      {:error, :unauthorized}

  """
  @spec update_image_file(Actor.t(), IntegerId.integer_id(), PhilomenaMedia.Upload.t() | nil) ::
          {:ok, Image.t()}
          | {:error, :ban | :unauthorized | :not_found | Ecto.Changeset.t()}
  def update_image_file(%Actor{} = actor, image_id, upload) do
    with :ok <- verify_write_access(actor),
         {:ok, image} <- load_image_member(actor, :replace_file, image_id) do
      # TODO: replacement is fundamentally unsafe until previews have
      # keys which are unique per instantiation of the original file.
      image_changeset =
        image
        |> Image.changeset(%{})
        |> Uploader.analyze_upload(upload)

      Multi.new()
      |> put_orig_sha512_match_id(image_changeset)
      |> Multi.lock_one(:locked_image, where(Image, id: ^image.id))
      |> Multi.update(:image, fn
        %{locked_image: image, orig_sha512_match_id: orig_sha512_match_id} ->
          image
          |> Image.changeset(%{})
          |> Ecto.Changeset.merge(image_changeset)
          |> Image.validate_orig_sha512_hash(orig_sha512_match_id)
      end)
      |> ModerationLogs.put_log(:moderation_log, actor, fn %{image: image} ->
        {"Image.File:update", Paths.image_path(image), "Updated file of image #{image.id}"}
      end)
      |> put_reindex_image(:image)
      |> Multi.transact()
      |> case do
        {:ok, %{image: %Image{} = image}} ->
          Uploader.persist_upload(image)
          repair_image(image)
          purge_files(image, image.hidden_image_key)

          {:ok, image}

        {:error, :image, %Ecto.Changeset{} = changeset, _changes} ->
          {:error, changeset}
      end
    end
  end

  @doc group: "Metadata editing"
  @doc """
  Updates the description of the image named by `image_id`, on behalf of
  `actor`, from `attrs` (a map with a `"description"` key).

  Banned actors are rejected first with `{:error, :ban}` (a write with no
  fingerprint is `{:error, :unauthorized}`). The image is then loaded by id and
  authorized for `:edit_description`. The uploader may edit a non-hidden image
  whose description editing is allowed, and staff may edit any image.

  Returns `{:ok, {image, old_description}}` with the updated image (its author,
  sources, and tags preloaded) and the description it replaced. The context
  broadcasts the description and image updates after persistence. Returns
  `{:error, %Ecto.Changeset{}}` when the new
  description is rejected (e.g. too long), leaving the image untouched.

  ## Examples

      iex> update_image_description(actor, "42", %{"description" => "New description"})
      {:ok, {%Image{}, "Old description"}}

      iex> update_image_description(actor, "42", %{"description" => "..."})
      {:error, :unauthorized}

  """
  @spec update_image_description(Actor.t(), IntegerId.integer_id(), map()) ::
          {:ok, {Image.t(), String.t() | nil}}
          | {:error, :ban | :unauthorized | :not_found | Ecto.Changeset.t()}
  def update_image_description(%Actor{} = actor, image_id, attrs) do
    with :ok <- verify_write_access(actor),
         {:ok, image_id} <- Loader.parse_id(image_id) do
      Multi.new()
      |> put_lock_image(actor, image_id, :edit_description, [:user, :sources, tags: :aliases])
      |> Multi.update(:image, fn %{locked_image: image} ->
        Image.description_changeset(image, attrs)
      end)
      |> put_reindex_image(:image)
      |> Multi.transact()
      |> case do
        {:ok, %{locked_image: %Image{} = old_image, image: %Image{} = image}} ->
          broadcast_description_update(image, old_image.description)

          {:ok, {image, old_image.description}}

        {:error, :image, %Ecto.Changeset{} = changeset, _changes} ->
          {:error, changeset}

        error ->
          map_lock_errors(error)
      end
    end
  end

  @doc group: "Metadata editing"
  @doc """
  Updates the sources of the image named by `image_id`, on behalf of `actor`,
  from `attrs` (`"old_sources"`/`"sources"` maps),
  recording source change records attributed to the actor.

  Banned actors are rejected first with `{:error, :ban}` (a write with no
  fingerprint is `{:error, :unauthorized}`), before the image is loaded. A
  non-exempt actor who has updated metadata within the last 5 seconds gets
  `{:error, :rate_limited}` during the transaction reservation. The image is
  loaded by id (with its author, sources, and tags preloaded) and authorized
  for `:edit_metadata` before that reservation. Sources are editable on a
  non-hidden image by anyone (anonymous included). On success the sources are
  updated and attributed, the actor's metadata-update stat is incremented when
  sources actually changed, and the image is reindexed.

  Returns `{:ok, %{image: image, source_change_count: count}}`. The context
  broadcasts the source and image updates after persistence. Returns
  `{:error, %Ecto.Changeset{}}` when
  the update is rejected (e.g. more than the allowed number of sources), leaving
  the image untouched.

  ## Examples

      iex> update_image_sources(actor, "42", %{"old_sources" => %{}, "sources" => %{"0" => %{"source" => "http://example.com"}}})
      {:ok, %{image: %Image{}, source_change_count: 1}}

  """
  @spec update_image_sources(Actor.t(), IntegerId.integer_id(), map()) ::
          {:ok,
           %{
             image: Image.t(),
             source_change_count: non_neg_integer()
           }}
          | {:error, :ban | :unauthorized | :not_found | :rate_limited | Ecto.Changeset.t()}
  def update_image_sources(%Actor{} = actor, image_id, attrs) do
    with :ok <- verify_write_access(actor),
         {:ok, image} <- load_image_member(actor, :edit_metadata, image_id, [:sources]),
         {:ok, source_input_form} <-
           %SourceInputForm{}
           |> SourceInputForm.changeset(attrs)
           |> SourceInputForm.apply(image) do
      %{added: added_sources, removed: removed_sources} =
        SourceDiffer.diff_inputs(
          source_input_form.old_sources,
          source_input_form.sources
        )

      case update_loaded_sources(image, actor, added_sources, removed_sources) do
        {:ok, %Image{} = image} ->
          {:ok,
           %{
             image: image,
             source_change_count: SourceChanges.count_for_image(image)
           }}

        {:error, :no_change} ->
          {:ok,
           %{
             image: image,
             source_change_count: SourceChanges.count_for_image(image)
           }}

        {:error, %Ecto.Changeset{} = changeset} ->
          {:error, changeset}

        error ->
          error
      end
    end
  end

  @doc group: "Metadata editing"
  @doc """
  Updates the locked tag list of the image named by `image_id`, on behalf of
  `actor`, from `attrs` (a map with a `"tag_input"` key).

  The image is loaded by id and authorized for `:lock_tags`. A blank `tag_input` clears
  the list. On success the locked tags are replaced, the image is reindexed, and a
  moderation log is written attributing the change to `actor`. Only existing tags
  are considered; aliases resolve to their canonical tags and implications are not
  expanded.

  Returns `{:ok, image}` with the updated image.

  ## Examples

      iex> update_image_locked_tags(moderator, "42", %{"tag_input" => "safe, solo"})
      {:ok, %Image{}}

      iex> update_image_locked_tags(user, "42", %{"tag_input" => "safe, solo"})
      {:error, :unauthorized}

  """
  @spec update_image_locked_tags(Actor.t(), IntegerId.integer_id(), map()) ::
          {:ok, Image.t()} | {:error, :ban | :unauthorized | :not_found | Ecto.Changeset.t()}
  def update_image_locked_tags(%Actor{} = actor, image_id, attrs) do
    with :ok <- verify_write_access(actor),
         {:ok, image} <- load_image_member(actor, :lock_tags, image_id, [:locked_tags]),
         {:ok, tag_input_form} <-
           %TagInputForm{}
           |> TagInputForm.changeset(attrs)
           |> TagInputForm.apply(image) do
      tag_names = Tag.parse_tag_list(tag_input_form.tag_input)

      image_query =
        Image
        |> where(id: ^image.id)
        |> preload(:locked_tags)

      Multi.new()
      |> Multi.lock_one(:locked_image, image_query)
      |> Tags.put_canonicalize_tag_name_sets([{:tags, tag_names, []}])
      |> Multi.update(:image, fn %{locked_image: image, canonical_tags: %{tags: tags}} ->
        Image.locked_tags_changeset(image, attrs, tags)
      end)
      |> ModerationLogs.put_log(:moderation_log, actor, fn %{image: image} ->
        {
          "Image.TagLock:update",
          Paths.image_path(image),
          "Updated list of locked tags on image #{image.id}"
        }
      end)
      |> put_reindex_image(:image)
      |> Multi.transact_with_automatic_retry()
      |> case do
        {:ok, %{image: %Image{} = image}} ->
          {:ok, image}

        {:error, :image, %Ecto.Changeset{} = changeset, _changes} ->
          {:error, changeset}
      end
    end
  end

  @doc group: "Metadata editing"
  @doc """
  Applies an ordinary tag diff with the independent website edit grant.
  The locked image must allow tagging and pass moderation and forced filters.
  Changes retain the actor's attribution and never include a visibility label.
  Neither success nor validation failures return image data.
  """
  @spec update_image_tags(Actor.t(), IntegerId.integer_id(), map()) ::
          archive_result() | {:error, :rate_limited}
  def update_image_tags(%Actor{} = actor, image_id, attrs) do
    with {:ok, grants} <- ArchiveMutation.authorize(actor, :edit_tags),
         {:ok, id} <- Loader.parse_id(image_id),
         true <- is_map(attrs),
         {:ok, tag_input_form} <-
           %TagInputForm{}
           |> TagInputForm.changeset(attrs)
           |> Ecto.Changeset.apply_action(:update),
         %{added: added_tag_names, removed: removed_tag_names} =
           TagDiffer.diff_inputs(
             tag_input_form.old_tag_input,
             tag_input_form.tag_input
           ),
         {:ok, _image} <-
           %Image{}
           |> Ecto.Changeset.change()
           |> TagValidator.validate_added_tag_names(added_tag_names)
           |> Ecto.Changeset.apply_action(:update) do
      update_archive_tags(actor, id, grants, added_tag_names, removed_tag_names)
    else
      false -> {:error, :invalid}
      {:error, %Ecto.Changeset{}} -> {:error, :invalid}
      error -> error
    end
  end

  @doc group: "Metadata editing"
  @doc """
  Reassigns the uploader of the image named by `image_id`, on behalf of `actor`,
  from `image_params`.

  `image_params` is a map with a `"username"` key. A blank username clears the
  uploader, anonymizing it.

  Authorization requires both `:show` on `:identity_metadata` and
  `:update_uploader` on the loaded image. The identity capability is checked
  first; malformed and missing image ids are otherwise `{:error, :not_found}`.
  On success the uploader is reassigned, the image and its tag changes are
  reindexed, and a moderation log is written attributing the change to `actor`.

  Returns `{:ok, image}` with the updated image (its new uploader and their awards
  preloaded), `{:error, :invalid_params}` when `image_params` is not
  a map, or `{:error, %Ecto.Changeset{}}` when the username names no user, both
  leaving the image untouched.

  ## Examples

      iex> update_image_uploader(moderator, "42", %{"username" => "Admin"})
      {:ok, %Image{}}

      iex> update_image_uploader(user, "42", %{"username" => "Admin"})
      {:error, :unauthorized}

  """
  @spec update_image_uploader(Actor.t(), IntegerId.integer_id(), any()) ::
          {:ok, Image.t()}
          | {:error, :ban | :unauthorized | :not_found | Ecto.Changeset.t()}
  def update_image_uploader(%Actor{} = actor, image_id, image_params) do
    with :ok <- authorize(actor, :show, :identity_metadata),
         :ok <- verify_write_access(actor),
         {:ok, image} <- load_image_member(actor, :update_uploader, image_id),
         {:ok, image} <-
           image
           |> Image.username_changeset(image_params)
           |> Ecto.Changeset.apply_action(:update) do
      username = image.username

      uploader =
        if username do
          case Users.load_active_user_by_name(actor, username) do
            {:ok, user} -> user
            _error -> nil
          end
        end

      Multi.new()
      |> Multi.lock_one(:locked_image, where(Image, id: ^image.id))
      |> Multi.update(:image, fn %{locked_image: image} ->
        Image.uploader_changeset(image, username, uploader)
      end)
      |> ModerationLogs.put_log(:moderation_log, actor, fn %{image: image} ->
        {
          "Image.Uploader:update",
          Paths.image_path(image),
          "Changed uploader of image #{image.id}"
        }
      end)
      |> put_reindex_image(:image)
      |> Multi.on_commit(fn %{image: image} -> TagChanges.reindex_tag_changes_on_image(image) end)
      |> Multi.transact()
      |> case do
        {:ok, %{image: %Image{} = image}} ->
          {:ok, Repo.preload(image, user: [awards: :badge])}

        {:error, :image, %Ecto.Changeset{} = changeset, _changes} ->
          {:error, changeset}
      end
    end
  end

  @doc group: "Metadata editing"
  @doc """
  Sets or clears the anonymity status of the image named by `image_id`,
  on behalf of `actor`.

  Authorization requires both `:show` on `:identity_metadata` and
  `:update_anonymous` on the loaded image. The identity capability is checked
  first; malformed and missing image ids are otherwise `{:error, :not_found}`.
  On success the anonymity is toggled, the image and its tag changes are
  reindexed, and a moderation log is written attributing the change to `actor`.

  Returns `{:ok, image}` with the updated image.

  ## Examples

      iex> update_image_anonymous(moderator, "42", true)
      {:ok, %Image{}}

      iex> update_image_anonymous(user, "42", true)
      {:error, :unauthorized}

  """
  @spec update_anonymous(Actor.t(), IntegerId.integer_id(), boolean()) ::
          {:ok, Image.t()} | {:error, :ban | :unauthorized | :not_found}
  def update_anonymous(%Actor{} = actor, image_id, anonymous?) do
    with :ok <- authorize(actor, :show, :identity_metadata),
         :ok <- verify_write_access(actor),
         {:ok, image} <- load_image_member(actor, :update_anonymous, image_id) do
      log_type = if anonymous?, do: "Image.Anonymous:create", else: "Image.Anonymous:delete"

      Multi.new()
      |> Multi.lock_one(:locked_image, where(Image, id: ^image.id))
      |> Multi.update(:image, fn %{locked_image: image} ->
        Image.anonymous_changeset(image, %{anonymous: anonymous?})
      end)
      |> ModerationLogs.put_log(:moderation_log, actor, fn %{image: image} ->
        {log_type, Paths.image_path(image), "Updated anonymity of image #{image.id}"}
      end)
      |> put_reindex_image(:image)
      |> Multi.on_commit(fn %{image: image} -> TagChanges.reindex_tag_changes_on_image(image) end)
      |> Multi.transact()
      |> case do
        {:ok, %{image: %Image{} = image}} ->
          {:ok, image}
      end
    end
  end

  @doc group: "Metadata editing"
  @doc """
  Updates the deletion reason of the image named by `image_id`, on behalf of
  `actor`, from `attrs`.

  The image is loaded by id and authorized for `:update_hide_reason`. Only an already-hidden
  image may have its reason changed; a visible image is `{:error, :not_deleted}`,
  left untouched. On success the reason is updated, the image is reindexed, and
  a moderation log is written attributing the change to `actor`.

  Returns `{:ok, image}` with the updated image, or `{:error, %Ecto.Changeset{}}`
  when the new reason is rejected (e.g. blank), leaving the image untouched.

  ## Examples

      iex> update_image_hide(moderator, "42", %{"deletion_reason" => "Duplicate"})
      {:ok, %Image{}}

      iex> update_image_hide(user, "42", %{"deletion_reason" => "Duplicate"})
      {:error, :unauthorized}

  """
  @spec update_image_hide(Actor.t(), IntegerId.integer_id(), map()) ::
          {:ok, Image.t()}
          | {:error, :ban | :unauthorized | :not_found | Ecto.Changeset.t()}
  def update_image_hide(%Actor{} = actor, image_id, attrs) do
    with :ok <- verify_write_access(actor),
         {:ok, image} <- load_image_member(actor, :update_hide_reason, image_id) do
      Multi.new()
      |> Multi.lock_one(:locked_image, where(Image, id: ^image.id))
      |> Multi.update(:image, fn %{locked_image: image} ->
        Image.hide_reason_changeset(image, attrs)
      end)
      |> ModerationLogs.put_log(:moderation_log, actor, fn %{image: image} ->
        {
          "Image.Delete:update",
          Paths.image_path(image),
          "Changed deletion reason of #{image.id} (#{image.deletion_reason})"
        }
      end)
      |> put_reindex_image(:image)
      |> Multi.transact()
      |> case do
        {:ok, %{image: %Image{} = image}} ->
          {:ok, image}

        {:error, :image, %Ecto.Changeset{} = changeset, _changes} ->
          {:error, changeset}
      end
    end
  end

  @doc group: "Bulk operations"
  @doc """
  Applies a batch tag edit to `image_ids` on behalf of `actor`.

  Authorizes `:batch_update` against the tag model, parses the tag list and
  image IDs, and runs the batch update in chunks of 1,000 IDs. Batch tagging is
  a staff feature and is not rate-limited. Each successful chunk writes an
  `"Admin.Batch.Tag:update"` moderation log and broadcasts its update to the
  firehose.

  On success returns `{:ok, result}` where `result` is a map with:

    * `:succeeded` - the number of image IDs successfully updated;
    * `:failed` - the number of image IDs in failed chunks, matching no image,
      or inaccessible to the actor.

  Returns `{:error, :unauthorized}` when `actor` may not batch-tag, or an
  invalid `BatchTagForm` changeset when the parameters cannot be cast.
  """
  @spec update_batch_tags(Actor.t(), map()) ::
          {:ok, %{succeeded: non_neg_integer(), failed: non_neg_integer()}}
          | {:error, :unauthorized | Ecto.Changeset.t()}
  def update_batch_tags(%Actor{} = actor, params) do
    with :ok <- authorize(actor, :batch_update, Tag),
         {:ok, form} <-
           %BatchTagForm{}
           |> BatchTagForm.changeset(params)
           |> Ecto.Changeset.apply_action(:create) do
      tag_names = Tag.parse_tag_list(form.tag_list)

      added_names = Enum.reject(tag_names, &String.starts_with?(&1, "-"))

      removed_names =
        tag_names
        |> Enum.filter(&String.starts_with?(&1, "-"))
        |> Enum.map(&String.replace_leading(&1, "-", ""))

      attributes = %{
        ip: actor.ip,
        fingerprint: actor.fingerprint,
        user_id: actor.user.id
      }

      form.image_ids
      |> Enum.chunk_every(@batch_tag_size)
      |> Enum.reduce({0, 0}, fn image_ids, {succeeded, failed} ->
        Multi.new()
        |> put_batch_tag(actor, image_ids, added_names, removed_names, attributes)
        |> ModerationLogs.put_log(:moderation_log, actor, fn %{locked_image_ids: image_ids} ->
          {
            "Admin.Batch.Tag:update",
            Paths.profile_path(actor.user),
            "Batch tagged '#{form.tag_list}' on #{Enum.count(image_ids)} images"
          }
        end)
        |> Multi.transact_with_automatic_retry()
        |> case do
          {:ok, %{locked_image_ids: processed_ids}} ->
            unprocessed_ids = image_ids -- processed_ids

            {succeeded + Enum.count(processed_ids), failed + Enum.count(unprocessed_ids)}

          _error ->
            {succeeded, failed + Enum.count(image_ids)}
        end
      end)
      |> then(fn {succeeded, failed} ->
        {:ok, %{succeeded: succeeded, failed: failed}}
      end)
    end
  end

  @doc group: "Bulk operations"
  @doc "Legacy bulk reversions have no verified website actor and cannot edit archive assets."
  @spec batch_revert([map()], map()) :: {:error, :unauthorized}
  def batch_revert(_changes, _attributes), do: {:error, :unauthorized}

  @doc group: "Background jobs"
  @doc """
  Executes the worker-side CDN purge operation for image files.

  Calls the system purge-cache command to remove the specified files from the CDN cache.

  ## Examples

      iex> perform_purge(["file1.jpg", "file2.jpg"])
      :ok

  """
  @spec perform_purge([String.t()]) :: :ok
  def perform_purge(files) do
    {_out, 0} = System.cmd("purge-cache", [JSON.encode!(%{files: files})])

    :ok
  end

  @doc group: "Background jobs"
  @doc """
  Persists metadata calculated by the thumbnail worker.

  The worker supplies derived attributes and a processing stage.
  """
  @spec update_thumbnail_metadata!(Image.t(), map(), :thumbnail | :process) :: Image.t()
  def update_thumbnail_metadata!(%Image{} = image, attrs, :thumbnail) do
    image
    |> Image.thumbnail_changeset(attrs)
    |> Repo.update!()
  end

  def update_thumbnail_metadata!(%Image{} = image, attrs, :process) do
    Versions.processed!(image, attrs)
  end

  @doc group: "Background jobs"
  @doc """
  Replaces attribution data on a user's images in batches.
  """
  @spec wipe_user_attribution!(integer(), term(), String.t()) :: :ok
  def wipe_user_attribution!(user_id, ip, fingerprint) do
    Image
    |> where(user_id: ^user_id)
    |> Batch.query_batches()
    |> Enum.each(&Repo.update_all(&1, set: [ip: ip, fingerprint: fingerprint]))

    :ok
  end

  @doc group: "Background jobs"
  @doc """
  Decrements vote counters for the supplied images after user vote cleanup.
  """
  @spec decrement_vote_counters!([integer()], boolean()) :: {non_neg_integer(), nil}
  def decrement_vote_counters!(image_ids, true) when is_list(image_ids) do
    Repo.update_all(where(Image, [image], image.id in ^image_ids),
      inc: [upvotes_count: -1, score: -1]
    )
  end

  def decrement_vote_counters!(image_ids, false) when is_list(image_ids) do
    Repo.update_all(where(Image, [image], image.id in ^image_ids),
      inc: [downvotes_count: -1, score: 1]
    )
  end

  @doc group: "Background jobs"
  @doc """
  Decrements favorite counters for the supplied images after user favorite
  cleanup.
  """
  @spec decrement_fave_counters!([integer()]) :: {non_neg_integer(), nil}
  def decrement_fave_counters!(image_ids) when is_list(image_ids) do
    Repo.update_all(where(Image, [image], image.id in ^image_ids), inc: [faves_count: -1])
  end

  @doc group: "Subscriptions and notifications"
  @doc """
  Subscribes `actor` to the image named by `image_id`, so they are notified of
  new comments on it.

  The image is loaded by id and authorized for `:subscribe`. Subscribing is
  idempotent and, as subscription management, is deliberately exempt from
  `verify_write_access/1`. The image is reindexed so `my:subs` finds it.

  Returns `{:ok, image}`, or `{:error, %Ecto.Changeset{}}` if the subscription
  insert is rejected.

  ## Examples

      iex> create_image_subscription(user, "42")
      {:ok, %Image{}}

      iex> create_image_subscription(user, "999999999")
      {:error, :not_found}

  """
  @spec create_image_subscription(Actor.t(), IntegerId.integer_id()) ::
          {:ok, Image.t()} | {:error, :unauthorized | :not_found | Ecto.Changeset.t()}
  def create_image_subscription(%Actor{} = actor, image_id) do
    with {:ok, image} <- load_image_member(actor, :subscribe, image_id),
         {:ok, _subscription} <- create_subscription(image, actor.user) do
      {:ok, reindex_image(image)}
    end
  end

  @doc group: "Subscriptions and notifications"
  @doc """
  Unsubscribes `actor` from the image named by `image_id`.

  Loading and authorization mirror `create_image_subscription/2`. Unsubscribing is
  idempotent and cannot fail, so there is no changeset error shape. Like
  subscription creation, deletion is deliberately exempt from
  `verify_write_access/1` and reindexes the image.

  Returns `{:ok, image}`, `{:error, :unauthorized}`, or `{:error, :not_found}`.

  ## Examples

      iex> delete_image_subscription(user, "42")
      {:ok, %Image{}}

  """
  @spec delete_image_subscription(Actor.t(), IntegerId.integer_id()) ::
          {:ok, Image.t()} | {:error, :unauthorized | :not_found}
  def delete_image_subscription(%Actor{} = actor, image_id) do
    with {:ok, image} <- load_image_member(actor, :unsubscribe, image_id) do
      # Deletion is idempotent and cannot fail; the hard match crashes if it does.
      {:ok, _subscription} = delete_subscription(image, actor.user)
      {:ok, reindex_image(image)}
    end
  end

  @doc group: "Subscriptions and notifications"
  @doc """
  Clears `actor`'s unread notifications for the image named by `image_id`.

  This personal read-state operation is deliberately exempt from
  `verify_write_access/1`. The image is loaded before `:mark_read`
  authorization, which allows dismissing notifications even when the image
  is hidden. Missing IDs are actor-independent.

  Returns `{:ok, image}` after clearing `actor`'s image comment and image merge
  notifications for it.

  ## Examples

      iex> create_image_read(user, "42")
      {:ok, %Image{}}

      iex> create_image_read(user, "nonexistent")
      {:error, :not_found}

  """
  @spec create_image_read(Actor.t(), IntegerId.integer_id()) ::
          {:ok, Image.t()} | {:error, :unauthorized | :not_found}
  def create_image_read(%Actor{} = actor, image_id) do
    with {:ok, image} <- load_image_member(actor, :mark_read, image_id) do
      clear_image_notification(image, actor.user)
      {:ok, image}
    end
  end

  @doc group: "User interactions"
  @doc """
  Records a personal hide of the image named by `image_id` for `actor`, so the
  image is filtered out of `actor`'s browsing. This is the per-user hide
  interaction, distinct from the moderator hide `hide_image/3`.

  Banned actors are rejected first with `{:error, :ban}` (a write with no
  fingerprint is `{:error, :unauthorized}`), before the image is loaded. The
  image is then loaded by id and authorized for `:vote`. Hiding is
  idempotent.

  Returns `{:ok, image}` with the image reloaded.

  ## Examples

      iex> create_image_user_hide(actor, "42")
      {:ok, %Image{}}

  """
  @spec create_image_user_hide(Actor.t(), IntegerId.integer_id()) ::
          {:ok, Image.t()} | {:error, :ban | :unauthorized | :not_found}
  def create_image_user_hide(actor, image_id) do
    with :ok <- verify_write_access(actor),
         {:ok, image} <- load_image_member(actor, :vote, image_id) do
      Multi.new()
      |> Multi.lock_one(:locked_image, where(Image, id: ^image.id))
      |> ImageHides.put_hide_for_loaded_image(image, actor.user)
      |> Multi.transact()
      |> case do
        {:ok, _changes} ->
          {:ok, Repo.reload!(image)}
      end
    end
  end

  @doc group: "User interactions"
  @doc """
  Removes `actor`'s personal hide of the image named by `image_id`. This is the
  per-user unhide interaction, distinct from the moderator unhide `unhide_image/2`.

  Loading, authorization, and ban semantics mirror `create_image_hide/2`.
  Removing a hide is idempotent.

  Returns `{:ok, image}` with the image reloaded.

  ## Examples

      iex> delete_image_user_hide(actor, "42")
      {:ok, %Image{}}

  """
  @spec delete_image_user_hide(Actor.t(), IntegerId.integer_id()) ::
          {:ok, Image.t()} | {:error, :ban | :unauthorized | :not_found}
  def delete_image_user_hide(actor, image_id) do
    with :ok <- verify_write_access(actor),
         {:ok, image} <- load_image_member(actor, :vote, image_id) do
      Multi.new()
      |> Multi.lock_one(:locked_image, where(Image, id: ^image.id))
      |> ImageHides.delete_hide_for_loaded_image(image, actor.user)
      |> Multi.transact()
      |> case do
        {:ok, _changes} ->
          {:ok, Repo.reload!(image)}
      end
    end
  end

  @doc group: "User interactions"
  @doc """
  Records `actor`'s fave of `image_id`, which also casts an implicit upvote
  (replacing an existing downvote). Faving is idempotent.

  Write access, image authorization, and forced-filter enforcement happen before
  the transaction.

  ## Examples

      iex> create_image_fave(actor, "42")
      {:ok, %Image{}}

  """
  @spec create_image_fave(Actor.t(), IntegerId.integer_id()) ::
          {:ok, Image.t()}
          | {:error, :ban | :unauthorized | :not_found | :forced_filter}
  def create_image_fave(%Actor{user: user} = actor, image_id) do
    with :ok <- verify_write_access(actor),
         {:ok, image} <-
           load_image_member(actor, :vote, image_id, [:sources, tags: :aliases]),
         :ok <- Filtering.verify_not_forced(actor, image) do
      Multi.new()
      |> Multi.lock_one(:locked_image, where(Image, id: ^image.id))
      |> ImageFaves.put_fave_for_loaded_image(image, user)
      |> ImageVotes.put_vote_for_loaded_image(image, user, true)
      |> Multi.transact()
      |> case do
        {:ok, _changes} ->
          {:ok, Repo.reload!(image)}
      end
    end
  end

  @doc group: "User interactions"
  @doc """
  Removes `actor`'s fave of `image_id`, leaving any upvote in place. Unfaving is
  idempotent and enforces the same prerequisites as `create_fave/2`.

  Returns `{:ok, image}` with the image reloaded.

  ## Examples

      iex> delete_image_fave(actor, "42")
      {:ok, %Image{}}

  """
  @spec delete_image_fave(Actor.t(), IntegerId.integer_id()) ::
          {:ok, Image.t()}
          | {:error, :ban | :unauthorized | :not_found | :forced_filter}
  def delete_image_fave(%Actor{user: user} = actor, image_id) do
    with :ok <- verify_write_access(actor),
         {:ok, image} <-
           load_image_member(actor, :vote, image_id, [:sources, tags: :aliases]),
         :ok <- Filtering.verify_not_forced(actor, image) do
      Multi.new()
      |> Multi.lock_one(:locked_image, where(Image, id: ^image.id))
      |> ImageFaves.delete_fave_for_loaded_image(image, user)
      |> Multi.transact()
      |> case do
        {:ok, _changes} ->
          {:ok, Repo.reload!(image)}
      end
    end
  end

  @doc group: "User interactions"
  @doc """
  Records `actor`'s vote on `image_id` from `attrs`, replacing any existing
  vote. The `up` parameter accepts booleans and their form-encoded string
  values. Invalid attributes return their vote form changeset. Voting is
  idempotent.

  Write access, image authorization, and forced-filter enforcement happen before
  the transaction.

  ## Examples

      iex> create_image_vote(actor, "42", %{"up" => "1"})
      {:ok, %Image{}}

  """
  @spec create_image_vote(Actor.t(), IntegerId.integer_id(), map()) ::
          {:ok, Image.t()}
          | {:error,
             :ban
             | :unauthorized
             | :not_found
             | :forced_filter
             | Ecto.Changeset.t()}
  def create_image_vote(%Actor{user: user} = actor, image_id, attrs) do
    with :ok <- verify_write_access(actor),
         {:ok, image} <-
           load_image_member(actor, :vote, image_id, [:sources, tags: :aliases]),
         :ok <- Filtering.verify_not_forced(actor, image),
         {:ok, %{up: up}} <-
           %VoteForm{}
           |> VoteForm.changeset(attrs)
           |> VoteForm.apply(image) do
      Multi.new()
      |> Multi.lock_one(:locked_image, where(Image, id: ^image.id))
      |> ImageVotes.put_vote_for_loaded_image(image, user, up)
      |> Multi.transact()
      |> case do
        {:ok, _changes} ->
          {:ok, Repo.reload!(image)}
      end
    end
  end

  @doc group: "User interactions"
  @doc """
  Removes `actor`'s vote on `image_id`. Unvoting is idempotent and enforces the
  same prerequisites as `create_vote/3`.

  Returns `{:ok, image}` with the image reloaded.

  ## Examples

      iex> delete_image_vote(actor, "42")
      {:ok, %Image{}}

  """
  @spec delete_image_vote(Actor.t(), IntegerId.integer_id()) ::
          {:ok, Image.t()}
          | {:error, :ban | :unauthorized | :not_found | :forced_filter}
  def delete_image_vote(%Actor{user: user} = actor, image_id) do
    with :ok <- verify_write_access(actor),
         {:ok, image} <-
           load_image_member(actor, :vote, image_id, [:sources, tags: :aliases]),
         :ok <- Filtering.verify_not_forced(actor, image) do
      Multi.new()
      |> Multi.lock_one(:locked_image, where(Image, id: ^image.id))
      |> ImageVotes.delete_vote_for_loaded_image(image, user)
      |> Multi.transact()
      |> case do
        {:ok, _changes} ->
          {:ok, Repo.reload!(image)}
      end
    end
  end

  @doc group: "User interactions"
  @doc """
  Assembles the interaction listing for the image named by `image_id`, on behalf
  of `actor`.

  The image is loaded by id and authorized for `:index` (visible for any
  non-hidden image, and to staff for hidden ones).

  The image is returned with its faves preloaded. Votes and hides are loaded and
  `has_votes` is `true` only when `actor` may `:tamper` with the image;
  otherwise `has_votes` is `false` and those associations are not fetched.

  Returns `{:ok, {image, has_votes}}`.

  ## Examples

      iex> list_image_faves(moderator, "42")
      {:ok, {%Image{}, true}}

      iex> list_image_faves(user, "42")
      {:ok, {%Image{}, false}}

  """
  @spec list_image_faves(Actor.t(), IntegerId.integer_id()) ::
          {:ok, {Image.t(), boolean()}} | {:error, :unauthorized | :not_found}
  def list_image_faves(%Actor{} = actor, image_id) do
    with {:ok, image} <- load_image_member(actor, :index, image_id, faves: :user) do
      case authorize(actor, :tamper, image) do
        :ok ->
          {:ok, {Repo.preload(image, upvotes: :user, downvotes: :user, hides: :user), true}}

        {:error, :unauthorized} ->
          {:ok, {image, false}}
      end
    end
  end

  # Invoked dynamically by the shared subscription implementation.
  @doc false
  @spec clear_image_notification(Image.t(), User.t() | nil) :: :ok
  def clear_image_notification(%Image{} = image, user) do
    Notifications.clear_image_comment(image, user)
    Notifications.clear_image_merge(image, user)
    :ok
  end

  @doc group: "Search indexing"
  @doc """
  Updates image search indices when a user's name changes.

  ## Examples

      iex> user_name_reindex("old_username", "new_username")
      :ok

  """
  @spec user_name_reindex(String.t(), String.t()) :: term()
  def user_name_reindex(old_name, new_name) do
    data = Images.SearchIndex.user_name_update_by_query(old_name, new_name)

    Search.update_by_query(Image, data.query, data.set_replacements, data.replacements)
  end

  @doc group: "Search indexing"
  @doc """
  Adds an after-commit image reindex step to a transaction workflow.

  The referenced step must resolve to an image. The indexing job is enqueued
  only after the database transaction commits.
  """
  @spec put_reindex_image(Multi.t(), Ecto.Multi.name()) :: Multi.t()
  def put_reindex_image(%Multi{} = multi, step) do
    Multi.on_commit(multi, fn %{^step => image} -> reindex_image(image) end)
  end

  @doc group: "Search indexing"
  @doc """
  Loads an image for an invariant-enforced indexing job.

  This worker service raises when the queued image no longer exists; request
  paths must use an actor-scoped loader instead.

  ## Examples

      iex> load_image_for_reindex!(42)
      %Image{}

  """
  @spec load_image_for_reindex!(integer()) :: Image.t()
  def load_image_for_reindex!(image_id) when is_integer(image_id) do
    Repo.one!(Image |> where(id: ^image_id) |> preload(:tags))
  end

  @doc group: "Search indexing"
  @doc """
  Queues a single image for search index updates.
  Returns the image struct unchanged, for use in a pipeline.

  ## Examples

      iex> reindex_image(image)
      %Image{}

  """
  @spec reindex_image(Image.t()) :: Image.t()
  def reindex_image(%Image{} = image) do
    Exq.enqueue(Exq, "indexing", IndexWorker, ["Images", "id", [image.id]])

    image
  end

  @doc group: "Search indexing"
  @doc """
  Queues all listed image IDs for search index updates.
  Returns the list unchanged, for use in a pipeline.

  ## Examples

      iex> reindex_images([1, 2, 3])
      [1, 2, 3]

  """
  @spec reindex_images([integer()]) :: [integer()]
  def reindex_images(image_ids) do
    Exq.enqueue(Exq, "indexing", IndexWorker, ["Images", "id", image_ids])

    image_ids
  end

  @doc group: "Search indexing"
  @doc """
  Returns the preload configuration for image indexing.

  Specifies which associations should be preloaded when indexing images,
  optimizing the queries for better performance.

  ## Examples

      iex> indexing_preloads()
      [sources: query, user: query, ...]

  """
  @spec indexing_preloads() :: list()
  def indexing_preloads do
    user_query = select(User, [u], map(u, [:id, :name]))
    sources_query = select(Source, [s], map(s, [:image_id, :source]))
    alias_tags_query = select(Tag, [t], map(t, [:aliased_tag_id, :name]))

    base_tags_query =
      Tag
      |> select([t], [:category, :id, :name])
      |> preload(aliases: ^alias_tags_query)

    [
      :gallery_interactions,
      sources: sources_query,
      user: user_query,
      favers: user_query,
      downvoters: user_query,
      upvoters: user_query,
      hiders: user_query,
      subscribers: user_query,
      deleter: user_query,
      tags: base_tags_query
    ]
  end

  @doc group: "Search indexing"
  @doc """
  Performs the worker-side search reindex operation for images matching the
  given criteria. PostgreSQL is the source of truth; OpenSearch is updated
  asynchronously by the indexing jobs queued elsewhere in this context.

  ## Parameters
  - column: The database column to filter on (e.g., :id)
  - condition: A list of values to match against the column

  ## Examples

      iex> perform_reindex(:id, [1, 2, 3])
      :ok

  """
  @spec perform_reindex(atom(), [term()]) :: term()
  def perform_reindex(column, condition) do
    Image
    |> preload(^indexing_preloads())
    |> where([i], field(i, ^column) in ^condition)
    |> Search.reindex(Image)
  end
end
