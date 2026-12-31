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
  alias Philomena.Images.{Image, Query, Tagging}
  alias Philomena.Tags.Tag
  require Logger

  @preloads [:user, :intensity, :sources, tags: :aliases]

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

  @doc """
  Checks whether an image ID may be announced to unscoped subscribers.
  Recheck publication in SQL with the anonymous default filter after processing.
  """
  @spec publicly_visible?(Image.t()) :: boolean()
  def publicly_visible?(%Image{} = image) do
    visitor = %Actor{ip: %Postgrex.INET{address: {0, 0, 0, 0}}}

    public?(image) and
      visitor
      |> eligible()
      |> where([asset: i], i.id == ^image.id and i.visibility == "public")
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
    scope = if image.visibility == "private", do: "all", else: "public"
    {:ok, images} = selected(actor, %{"scope" => scope})
    tag_ids = for tag <- image.tags, not Tag.reserved_name?(tag.name), do: tag.id

    # Only return counts for tags still attached to a visible source image.
    tags =
      from [asset: i] in images,
        join: m in Tagging,
        on: m.image_id == i.id,
        where: m.tag_id in ^tag_ids,
        group_by: m.tag_id,
        having: filter(count(), m.image_id == ^image.id) > 0,
        select: {m.tag_id, count()}

    # Visibility is a property of the image, so count it once without a tag join.
    visibility =
      from [asset: i] in images,
        where: i.visibility == ^image.visibility,
        having: filter(count(), i.id == ^image.id) > 0,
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
      ids = select(images, [asset: i], i.id)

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
         {:ok, condition} <- Predicate.compile(compiled) do
      wants_private =
        params["scope"] == "all" or Enum.any?(tag_names, &(&1 in ["private", "[private]"]))

      include_private = wants_private and Grants.allowed?(actor, :view_private)
      q = actor |> eligible() |> where(^condition)

      {:ok,
       where(
         q,
         [asset: i],
         (i.visibility == "public" and i.approved == true) or
           (i.visibility == "private" and ^include_private)
       )}
    else
      _ -> {:error, :invalid_search}
    end
  end

  defp search_user(nil), do: nil
  defp search_user(user), do: %{user | role: "user", role_map: %{}}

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
    eligible_ids = select(q, [asset: i], i.id)

    featured =
      from f in ImageFeature,
        where: f.image_id in subquery(eligible_ids),
        order_by: [desc: f.created_at, desc: f.image_id],
        select: f.image_id,
        limit: 1

    {:ok, where(q, [asset: i], i.id in subquery(featured))}
  end

  defp collection(q, {:gallery, id}, _params) do
    case IntegerId.parse(id) do
      {:ok, key} ->
        scoped =
          from [asset: i] in q,
            join: m in Interaction,
            on: m.image_id == i.id and m.gallery_id == ^key,
            order_by: [m.position, i.id]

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
