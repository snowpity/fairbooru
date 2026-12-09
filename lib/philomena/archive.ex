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

  def list(%Actor{} = actor, params, collection \\ :images) do
    with {:ok, images} <- selected(actor, params),
         {:ok, images} <- collection(images, collection),
         {:ok, page, size} <- pagination(params) do
      {:ok,
       %{
         images:
           Repo.all(images |> limit(^size) |> offset(^((page - 1) * size)) |> preload(^@preloads)),
         total: images |> exclude(:order_by) |> Repo.aggregate(:count)
       }}
    end
  end

  def tags(%Actor{} = actor, params) do
    with {:ok, images} <- selected(actor, Map.take(params, ["scope"])),
         {:ok, page, size} <- pagination(params) do
      ids = select(images, [asset: i], i.id)

      query =
        from t in Tag,
          join: m in Tagging,
          on: m.tag_id == t.id,
          where: m.image_id in subquery(ids) and t.name not in ["[private]", "[public]"],
          group_by: [t.id, t.name, t.slug],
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

      {:ok,
       %{
         tags: Repo.all(query |> limit(^size) |> offset(^((page - 1) * size))),
         total: Repo.one(from t in subquery(exclude(query, :order_by)), select: count(t.id))
       }}
    end
  end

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

  def labels(%Image{} = image) do
    names = for tag <- image.tags, not Tag.reserved_name?(tag.name), do: tag.name
    [if(image.visibility == "public", do: "[public]", else: "[private]") | names]
  end

  @doc "Scoped compatibility adapter for existing context callers; never use search-index counts."
  def page(actor, scope, text, collection \\ :images) do
    filter = actor.image_filter || effective_filter(actor)
    extra = if scope.filter == %{}, do: %{match_none: %{}}, else: scope.filter
    actor = %{actor | image_filter: %{filter | query: %{bool: %{should: [filter.query, extra]}}}}
    n = Map.get(scope.pagination, :page_size, 25)
    p = Map.get(scope.pagination, :page_number, 1)

    with {:ok, result} <- list(actor, %{"q" => text, "per_page" => n, "page" => p}, collection) do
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
         {:ok, compiled} <-
           Query.compile(if(text == "", do: "*", else: text), user: search_user(actor.user)),
         {:ok, condition} <- Predicate.compile(compiled) do
      wants_private =
        params["scope"] == "all" or String.contains?(String.downcase(text), "[private]")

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

  defp collection(q, :images), do: {:ok, order_by(q, [asset: i], desc: i.id)}
  defp collection(q, :random), do: {:ok, order_by(q, fragment("random()"))}

  defp collection(q, :featured) do
    featured =
      from f in ImageFeature,
        order_by: [desc: f.created_at, desc: f.image_id],
        select: f.image_id,
        limit: 1

    {:ok, where(q, [asset: i], i.id in subquery(featured))}
  end

  defp collection(q, {:gallery, id}) do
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
end
