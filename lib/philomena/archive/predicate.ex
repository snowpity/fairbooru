defmodule Philomena.Archive.Predicate do
  @moduledoc """
  Translate supported image-search clauses to SQL. The same predicate scopes the
  result page and its count. Unsupported stored filters must never widen a read.
  """

  import Ecto.Query
  alias Philomena.Galleries.Interaction
  alias Philomena.Images.Tagging
  alias Philomena.Tags.Tag

  @columns %{
    "id" => :id,
    "width" => :image_width,
    "height" => :image_height,
    "size" => :image_size,
    "orig_size" => :image_orig_size,
    "score" => :score,
    "faves" => :faves_count,
    "upvotes" => :upvotes_count,
    "downvotes" => :downvotes_count,
    "hides" => :hides_count,
    "comment_count" => :comments_count,
    "aspect_ratio" => :image_aspect_ratio,
    "processed" => :processed,
    "thumbnails_generated" => :thumbnails_generated,
    "mime_type" => :image_mime_type,
    "original_format" => :image_format,
    "file_name" => :image_name,
    "orig_sha512_hash" => :image_orig_sha512_hash,
    "sha512_hash" => :image_sha512_hash,
    "animated" => :image_is_animated
  }

  # Inspect the parsed expression, including nested OR and negation. This
  # restriction applies to user queries only. Stored hiding filters still run.
  def internal_metadata?(%{term: terms}) when is_map(terms) do
    Enum.any?(Map.keys(terms), &(to_string(&1) in ~w(file_name orig_sha512_hash sha512_hash)))
  end

  def internal_metadata?(map) when is_map(map),
    do: Enum.any?(map, fn {_key, value} -> internal_metadata?(value) end)

  def internal_metadata?(list) when is_list(list), do: Enum.any?(list, &internal_metadata?/1)
  def internal_metadata?(_), do: false

  def compile(%{match_all: %{}}), do: {:ok, dynamic(true)}
  def compile(%{match_none: %{}}), do: {:ok, dynamic(false)}
  def compile(%{function_score: %{query: query}}), do: compile(query)

  def compile(%{bool: bool}) when is_map(bool) do
    with [] <- Map.keys(bool) -- [:must, :filter, :should, :must_not],
         {:ok, must} <- combine(List.wrap(bool[:must]) ++ List.wrap(bool[:filter]), :and),
         {:ok, excluded} <- combine(List.wrap(bool[:must_not]), :or),
         {:ok, optional} <- combine(List.wrap(bool[:should]), :or) do
      required_should =
        Map.has_key?(bool, :should) and
          not (Map.has_key?(bool, :must) or Map.has_key?(bool, :filter))

      result = dynamic(^must and not (^excluded))
      {:ok, if(required_should, do: dynamic(^result and ^optional), else: result)}
    else
      _ -> :unsupported
    end
  end

  def compile(%{nested: %{path: :galleries, query: %{term: %{"galleries.id" => id}}}}) do
    ids = from g in Interaction, where: g.gallery_id == ^id, select: g.image_id
    {:ok, dynamic([asset: i], coalesce(i.asset_id, i.id) in subquery(ids))}
  end

  def compile(%{term: terms}) when map_size(terms) == 1 do
    [{key, value}] = Map.to_list(terms)

    case {to_string(key), value} do
      {"tags", "[private]"} ->
        {:ok, dynamic([asset: i], i.visibility == "private")}

      {"tags", "[public]"} ->
        {:ok, dynamic([asset: i], i.visibility == "public")}

      {"tags", name} when is_binary(name) ->
        tags(dynamic([t], t.name == ^name))

      {"tag_ids", id} when is_integer(id) ->
        tag_ids([id])

      {"true_uploader_id", id} when is_integer(id) ->
        {:ok, dynamic([asset: i], i.user_id == ^id)}

      {name, val} when is_map_key(@columns, name) ->
        column = Map.fetch!(@columns, name)
        {:ok, dynamic([asset: i], field(i, ^column) == ^val)}

      _ ->
        :unsupported
    end
  end

  def compile(%{terms: terms}) when map_size(terms) == 1 do
    case Map.to_list(terms) do
      [{key, ids}] when key in [:tag_ids, "tag_ids"] and is_list(ids) -> tag_ids(ids)
      _ -> :unsupported
    end
  end

  def compile(%{wildcard: %{"tags" => glob}}) when is_binary(glob) do
    if String.contains?(glob, "\\") do
      :unsupported
    else
      pattern =
        glob
        |> String.replace("%", "\\%")
        |> String.replace("_", "\\_")
        |> String.replace("*", "%")
        |> String.replace("?", "_")

      tags(dynamic([t], like(t.name, ^pattern)))
    end
  end

  def compile(_), do: :unsupported

  defp tag_ids([]), do: {:ok, dynamic(false)}

  defp tag_ids(ids) do
    taggings = from t in Tagging, where: t.tag_id in ^ids, select: t.image_id
    {:ok, dynamic([asset: i], i.id in subquery(taggings))}
  end

  defp tags(condition) do
    matching = Tag |> where(^condition) |> select([t], coalesce(t.aliased_tag_id, t.id))
    memberships = from tg in Tagging, where: tg.tag_id in subquery(matching), select: tg.image_id
    {:ok, dynamic([asset: i], i.id in subquery(memberships))}
  end

  defp combine(clauses, operation) do
    initial = if operation == :and, do: dynamic(true), else: dynamic(false)

    Enum.reduce_while(clauses, {:ok, initial}, fn clause, {:ok, acc} ->
      case compile(clause) do
        {:ok, part} when operation == :and -> {:cont, {:ok, dynamic(^acc and ^part)}}
        {:ok, part} -> {:cont, {:ok, dynamic(^acc or ^part)}}
        :unsupported -> {:halt, :unsupported}
      end
    end)
  end
end
