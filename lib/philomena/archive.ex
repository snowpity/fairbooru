defmodule Philomena.Archive do
  @moduledoc """
  Authoritative image reads for the archive's website, public API and media delivery.
  Index hits, stored global counts and prior file URLs never decide disclosure.
  """

  import Ecto.Query
  alias Philomena.{Filters, IntegerId, Repo}
  alias Philomena.Archive.{Grants, Predicate}
  alias Philomena.Attribution.Actor
  alias Philomena.Galleries.{Gallery, Interaction}
  alias Philomena.ImageFeatures.ImageFeature
  alias Philomena.ImageHides.ImageHide
  alias Philomena.Images.{Asset, Image, Query, Tagging}
  alias Philomena.Tags.Tag
  require Logger

  @preloads [:asset, :user, :intensity, :sources, tags: :aliases]

  @doc "Loads an eligible image from SQL only when its visibility grants the actor access."
  def fetch(%Actor{} = actor, id) do
    with {:ok, key} <- IntegerId.parse(id),
         candidates = actor |> eligible() |> where([asset: i], i.id == ^key),
         %Image{} = image <- Repo.one(candidates),
         true <-
           public?(image) or
             (image.visibility == "private" and Grants.allowed?(actor, :view_private)) do
      {:ok, Repo.preload(image, @preloads)}
    else
      _ -> {:error, :not_found}
    end
  end

  @doc false
  @spec batch_matches(Actor.t(), [String.t()], [pos_integer()]) :: [Image.t()]
  def batch_matches(%Actor{} = actor, digests, ids) do
    actor
    |> visible(Grants.allowed?(actor, :view_private))
    |> where([asset: i], i.image_orig_sha512_hash in ^digests or i.id in ^ids)
    |> preload([:asset, :tags])
    |> Repo.all()
  end

  @doc """
  Resolves a stable asset ID or name to the viewer's current version.

  A positive `"v"` selects one exact version. An inaccessible or malformed
  pin never falls back to another version.
  """
  @spec resolve_asset(Actor.t(), IntegerId.integer_id(), map()) ::
          {:ok, Image.t()} | {:error, :not_found}
  def resolve_asset(%Actor{} = actor, reference, params) do
    preview? = Grants.allowed?(actor, :view_private)
    versions = actor |> visible(preview?) |> with_assets() |> processed()

    with {:ok, asset} <- by_reference(versions, reference),
         {:ok, candidate} <- by_version(asset, params, preview?),
         %Image{} = image <- Repo.one(candidate) do
      {:ok, Repo.preload(image, @preloads)}
    else
      _ -> {:error, :not_found}
    end
  end

  @doc "Lists processed versions visible to this viewer, newest first."
  @spec version_history(Actor.t(), Image.t()) :: [
          %{id: pos_integer(), version: pos_integer(), visibility: String.t(), current: boolean()}
        ]
  def version_history(%Actor{}, %Image{asset_id: nil}), do: []

  def version_history(%Actor{} = actor, %Image{asset_id: id}) do
    preview? = Grants.allowed?(actor, :view_private)
    pointer = pointer(preview?)

    actor
    |> visible(preview?)
    |> with_assets()
    |> processed()
    |> where([asset: i], i.asset_id == ^id)
    |> order_by([asset: i], desc: i.asset_version)
    |> select([asset: i, series: a], %{
      id: i.id,
      version: i.asset_version,
      visibility: i.visibility,
      current: coalesce(i.id == field(a, ^pointer), false)
    })
    |> Repo.all()
  end

  defp by_reference(query, reference) when is_binary(reference) and byte_size(reference) <= 120 do
    cond do
      Regex.match?(~r/\A[0-9]+\z/, reference) ->
        with {:ok, id} <- positive_number(reference), do: by_reference(query, id)

      Regex.match?(~r/\A[a-z0-9]+(?:-[a-z0-9]+)*\z/, reference) ->
        {:ok, where(query, [series: a], a.name == ^reference)}

      true ->
        :error
    end
  end

  defp by_reference(query, id) when is_integer(id) and id > 0 do
    with {:ok, key} <- IntegerId.parse(id), do: {:ok, where(query, [series: a], a.id == ^key)}
  end

  defp by_reference(_, _), do: :error

  defp by_version(query, %{"v" => value}, _) do
    with {:ok, v} <- positive_number(value) do
      {:ok, where(query, [asset: i], i.asset_version == ^v)}
    end
  end

  defp by_version(query, _, preview?), do: {:ok, current_version(query, preview?)}

  defp positive_number(value) when is_binary(value) and byte_size(value) in 1..10 do
    if Regex.match?(~r/\A[1-9][0-9]*\z/, value), do: IntegerId.parse(value), else: :error
  end

  defp positive_number(_), do: :error

  @doc """
  Checks whether an image ID may be announced to unscoped subscribers.
  Recheck publication in SQL with the anonymous default filter after processing.
  """
  @spec publicly_visible?(Image.t()) :: boolean()
  def publicly_visible?(%Image{} = image) do
    visitor = %Actor{ip: %Postgrex.INET{address: {0, 0, 0, 0}}}

    public?(image) and
      visitor
      |> visible(false)
      |> with_assets()
      |> current_version(false)
      |> where([asset: i], i.id == ^image.id)
      |> Repo.exists?()
  end

  @doc "Lists visible images in a requested collection with SQL-derived totals."
  def list(%Actor{} = actor, params, collection \\ :images) do
    with {:ok, images} <- selected(actor, params),
         images <- delay_home_images(images, actor, params, collection),
         {:ok, images} <- collection(images, collection, params),
         {:ok, page, size} <- pagination(params) do
      {:ok,
       %{
         images:
           Repo.all(images |> limit(^size) |> offset(^((page - 1) * size)) |> preload(^@preloads)),
         total: images |> exclude(:order_by) |> Repo.aggregate(:count)
       }}
    end
  end

  @doc "Aggregates tags from the same access-filtered image selection used by archive search."
  def tags(%Actor{} = actor, params) do
    with {:ok, query} <- visible_tags(actor, params),
         {:ok, page, size} <- pagination(params) do
      {:ok,
       %{
         tags: Repo.all(query |> limit(^size) |> offset(^((page - 1) * size))),
         total: Repo.one(from t in subquery(exclude(query, :order_by)), select: count(t.id))
       }}
    end
  end

  @doc "Returns the complete visible tag directory for the website, including display categories."
  @spec tag_directory(Actor.t(), map()) :: {:ok, [map()]} | {:error, :invalid_search}
  def tag_directory(%Actor{} = actor, params) do
    with {:ok, query} <- visible_tags(actor, params) do
      {:ok, Repo.all(select_merge(query, [t], %{category: t.category}))}
    end
  end

  defp visible_tags(actor, params) do
    with {:ok, images} <- selected(actor, Map.take(params, ["scope"])) do
      ids = select(images, [asset: i], i.id)
      reserved_names = Tag.reserved_names()

      query =
        from t in Tag,
          join: m in Tagging,
          on: m.tag_id == t.id,
          where: m.image_id in subquery(ids) and t.name not in ^reserved_names,
          group_by: [t.id, t.name, t.slug, t.category],
          order_by: t.name,
          select: %{id: t.id, name: t.name, slug: t.slug, images: count(m.image_id)}

      query =
        case params do
          %{"slug" => slug} when is_binary(slug) ->
            where(query, [t], t.slug == ^slug)

          %{"q" => text} when is_binary(text) ->
            where(query, [t], t.name == ^String.downcase(text))

          _ ->
            query
        end

      {:ok, query}
    end
  end

  @doc """
  Counts matching images for the tags on a fetched image.

  Ordinary tag IDs use the public search scope on public images and include
  authorized private results on private images. The `:visibility` count is
  always for the image's own visibility label.
  """
  @spec image_tag_counts(Actor.t(), Image.t()) :: %{
          optional(pos_integer() | :visibility) => pos_integer()
        }
  def image_tag_counts(%Actor{} = actor, %Image{} = image) do
    preview? = image.visibility == "private" and Grants.allowed?(actor, :view_private)
    visible = visible(actor, preview?)
    images = visible |> with_assets() |> current_version(preview?)
    tag_ids = for tag <- image.tags, not Tag.reserved_name?(tag.name), do: tag.id

    # A link to an older version can remain valid. Recheck that version and
    # its tags independently, while counting only current search results.
    source =
      from [asset: i] in visible,
        where: i.id == ^image.id and i.visibility == ^image.visibility,
        select: i.id

    source_tags =
      from m in Tagging,
        where: m.image_id in subquery(source) and m.tag_id in ^tag_ids,
        select: m.tag_id

    tags =
      from [asset: i] in images,
        join: m in Tagging,
        on: m.image_id == i.id,
        where: m.tag_id in subquery(source_tags),
        group_by: m.tag_id,
        select: {m.tag_id, count()}

    # Visibility is a property of the image, so count it once without a tag join.
    visibility =
      from [asset: i] in images,
        where: i.visibility == ^image.visibility and exists(subquery(source)),
        having: count() > 0,
        select: {type(^nil, :integer), count()}

    tags
    |> union_all(^visibility)
    |> Repo.all()
    |> Map.new(fn {id, total} -> {id || :visibility, total} end)
  end

  @doc "Aggregates galleries containing images visible to the actor."
  def galleries(%Actor{} = actor, params) do
    with {:ok, images} <- selected(actor, Map.take(params, ["scope"])),
         {:ok, page, size} <- pagination(params) do
      ids = select(images, [asset: i], coalesce(i.asset_id, i.id))

      query =
        from g in Gallery,
          join: m in Interaction,
          on: m.gallery_id == g.id,
          where: m.image_id in subquery(ids),
          group_by: [g.id, g.title],
          order_by: g.id,
          select: %{id: g.id, title: g.title, image_count: count(m.image_id)}

      {:ok,
       %{
         galleries: Repo.all(query |> limit(^size) |> offset(^((page - 1) * size))),
         total: Repo.one(from g in subquery(exclude(query, :order_by)), select: count(g.id))
       }}
    end
  end

  @doc "Builds displayed labels with one SQL-backed visibility label and no reserved-tag duplicates."
  def display_labels(%Image{} = image) do
    names = for tag <- image.tags, not Tag.reserved_name?(tag.name), do: tag.name
    [if(image.visibility == "public", do: "public", else: "private") | names]
  end

  @doc "Preserves the bracketed visibility label in existing API responses."
  def labels(%Image{} = image) do
    [visibility | names] = display_labels(image)
    ["[#{visibility}]" | names]
  end

  @doc "Scoped compatibility adapter for existing context callers; never use search-index counts."
  def page(actor, scope, text, collection \\ :images) do
    filter = actor.image_filter || effective_filter(actor)
    extra = if scope.filter == %{}, do: %{match_none: %{}}, else: scope.filter
    actor = %{actor | image_filter: %{filter | query: %{bool: %{should: [filter.query, extra]}}}}
    n = Map.get(scope.pagination, :page_size, 25)
    p = Map.get(scope.pagination, :page_number, 1)

    with {:ok, result} <-
           list(
             actor,
             %{
               "q" => text,
               "per_page" => n,
               "page" => p,
               "sf" => sort_name(scope.sf),
               "sd" => Atom.to_string(scope.sd)
             },
             collection
           ) do
      {:ok,
       %Scrivener.Page{
         entries: result.images,
         page_number: p,
         page_size: n,
         total_entries: result.total,
         total_pages: max(1, div(result.total + n - 1, n))
       }}
    end
  end

  defp public?(%Image{visibility: "public", approved: true}), do: true
  defp public?(_), do: false

  defp eligible(actor) do
    q =
      from i in Image,
        as: :asset,
        where:
          i.approved and not i.hidden_from_users and not i.destroyed_content and
            is_nil(i.archive_deleted_at) and is_nil(i.duplicate_id) and
            is_nil(i.hidden_image_key) and is_nil(i.deletion_reason)

    q =
      case actor.user do
        nil ->
          q

        %{id: id} ->
          hidden = from h in ImageHide, where: h.user_id == ^id, select: h.image_id
          where(q, [asset: i], i.id not in subquery(hidden))
      end

    filter = actor.image_filter || effective_filter(actor)

    case Predicate.compile(filter.query) do
      {:ok, excluded} ->
        where(q, ^dynamic(not (^excluded)))

      :unsupported ->
        Logger.warning(
          "An archive viewer filter cannot be evaluated against SQL; denying the result set"
        )

        where(q, false)
    end
  end

  defp effective_filter(actor) do
    {:ok, selection} = Filters.load_selected_filters(actor, nil)
    Filters.compile_image_filter(actor, selection.current_filter, selection.forced_filter)
  end

  defp visible(actor, true) do
    where(eligible(actor), [asset: i], i.visibility in ["public", "private"])
  end

  defp visible(actor, false), do: where(eligible(actor), [asset: i], i.visibility == "public")

  defp processed(query) do
    where(query, [asset: i], i.processed and i.thumbnails_generated)
  end

  defp with_assets(query) do
    from [asset: i] in query, left_join: a in Asset, as: :series, on: a.id == i.asset_id
  end

  # Legacy rows have no series until their first replacement. Never choose a
  # different version just because a search term or viewer filter matched it.
  defp current_version(query, preview?) do
    pointer = pointer(preview?)

    where(
      query,
      [asset: i, series: a],
      is_nil(i.asset_id) or
        (i.id == field(a, ^pointer) and i.processed and i.thumbnails_generated)
    )
  end

  defp pointer(true), do: :latest_id
  defp pointer(false), do: :public_id

  defp selected(actor, params) do
    text = params["q"] || "*"

    with true <-
           params["scope"] in [nil, "public", "all"] and is_binary(text) and
             byte_size(text) <= 4096,
         {:ok, %{query: compiled, tag_names: tag_names}} <-
           Query.compile_with_tag_names(if(text == "", do: "*", else: text),
             user: search_user(actor.user),
             archive: true
           ),
         true <-
           not Predicate.internal_metadata?(compiled) or Grants.internal_search?(actor),
         {:ok, condition} <- Predicate.compile(compiled),
         {:ok, selection} <- selection(actor, params, tag_names) do
      {:ok, where(selection, ^condition)}
    else
      _ -> {:error, :invalid_search}
    end
  end

  defp selection(actor, %{"review" => "needs_tagging"}, _) do
    grants = Grants.for_operation(actor)

    if :view_private in grants and :edit_tags in grants do
      images =
        actor
        |> visible(true)
        |> with_assets()
        |> current_version(true)
        |> processed()
        |> where([asset: i], i.visibility == "private" and i.review_state == "needs_tagging")

      {:ok, images}
    else
      :error
    end
  end

  defp selection(_, %{"review" => _}, _), do: :error

  defp selection(actor, params, tag_names) do
    wants_private =
      params["scope"] == "all" or Enum.any?(tag_names, &(&1 in ["private", "[private]"]))

    preview? = wants_private and Grants.allowed?(actor, :view_private)
    {:ok, actor |> visible(preview?) |> with_assets() |> current_version(preview?)}
  end

  defp search_user(nil), do: nil
  defp search_user(user), do: %{user | role: "user", role_map: %{}}

  defp delay_home_images(q, _, %{"review" => "needs_tagging"}, :images), do: q

  defp delay_home_images(q, %Actor{archive_access: %{kind: kind}}, _, :images)
       when kind in [:developer, :developer_key], do: q

  defp delay_home_images(q, %Actor{user: user}, params, :images) do
    if Map.get(params, "q") in [nil, ""] and delay_home_images?(user) do
      cutoff = DateTime.add(DateTime.utc_now(:second), -180, :second)

      where(q, [asset: i], i.created_at <= ^cutoff and i.thumbnails_generated != false)
    else
      q
    end
  end

  defp delay_home_images(q, _actor, _params, _collection), do: q

  defp delay_home_images?(nil), do: true

  defp delay_home_images?(%{role: role, settings: %{staff_delay_home_images: delay?}})
       when role != "user",
       do: delay?

  defp delay_home_images?(%{settings: %{delay_home_images: delay?}}), do: delay?
  defp delay_home_images?(_user), do: true

  defp collection(q, :images, params), do: sort_images(q, params)
  defp collection(q, :random, _params), do: {:ok, order_by(q, fragment("random()"))}

  defp collection(q, :featured, _params) do
    eligible_ids = select(q, [asset: i], coalesce(i.asset_id, i.id))

    featured =
      from f in ImageFeature,
        where: f.image_id in subquery(eligible_ids),
        order_by: [desc: f.created_at, desc: f.image_id],
        select: f.image_id,
        limit: 1

    {:ok, where(q, [asset: i], coalesce(i.asset_id, i.id) in subquery(featured))}
  end

  defp collection(q, {:gallery, id}, _params) do
    case IntegerId.parse(id) do
      {:ok, key} ->
        scoped =
          from [asset: i] in q,
            join: m in Interaction,
            on: m.image_id == coalesce(i.asset_id, i.id) and m.gallery_id == ^key,
            order_by: [m.position, m.image_id]

        {:ok, scoped}

      :error ->
        {:error, :not_found}
    end
  end

  defp pagination(params) do
    with {:ok, p} when p > 0 <- IntegerId.parse(params["page"] || 1),
         {:ok, n} when n in 1..100 <- IntegerId.parse(params["per_page"] || 25) do
      {:ok, p, n}
    else
      _ -> {:error, :invalid_pagination}
    end
  end

  defp sort_images(q, params) do
    direction = if params["sd"] == "asc", do: :asc, else: :desc

    case params["sf"] || "first_seen_at" do
      "tag_count" ->
        tag_counts =
          from t in Tagging,
            group_by: t.image_id,
            select: %{image_id: t.image_id, count: count(t.tag_id)}

        query =
          from [asset: i] in q,
            left_join: t in subquery(tag_counts),
            on: t.image_id == i.id,
            order_by: [
              {^direction, coalesce(t.count, 0)},
              {^direction, i.id}
            ]

        {:ok, query}

      field_name when field_name in ["id", "first_seen_at", "score"] ->
        field_name = String.to_existing_atom(field_name)

        {:ok,
         order_by(q, [asset: i], [
           {^direction, field(i, ^field_name)},
           {^direction, i.id}
         ])}

      _ ->
        {:error, :invalid_search}
    end
  end

  defp sort_name(:id), do: "id"
  defp sort_name({:field, field}), do: Atom.to_string(field)
  defp sort_name({:random, seed}), do: "random:#{seed}"
  defp sort_name({:gallery, id}), do: "gallery_id:#{id}"
end
