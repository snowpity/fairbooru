defmodule Philomena.Images.BooruImport do
  @moduledoc false

  alias Philomena.Images.{ImportCredit, TagValidator}
  alias Philomena.RateLimiter
  alias Philomena.Tags.Tag
  alias PhilomenaProxy.Booru

  @salt "archive-booru-review-v1"
  @lifetime 15 * 60
  @max_tag_input 6_000 * 257

  # The browser can edit ordinary tags and the description. Bind the other
  # fields to this account and review, without giving it a download URL.
  def preview(actor, url) do
    with {:ok, id} <- Booru.parse(url),
         :ok <- RateLimiter.record_action(actor, :booru_preview, 5),
         {:ok, post} <- Booru.fetch(id),
         {:ok, credit} <- ImportCredit.build(post),
         {:ok, thumbnail} <- Booru.thumbnail(post) do
      tags = Enum.flat_map(post.tags, &ordinary_tag/1)
      summary = Map.take(post, [:id, :version, :format, :width, :height])
      omitted = length(post.tags) - length(tags)
      data = %{post: summary, credit: credit, omitted: omitted, edit: "edit" in tags}
      token = Phoenix.Token.encrypt(PhilomenaWeb.Endpoint, @salt, {actor.user.id, data})

      {:ok,
       Map.merge(data, %{
         token: token,
         thumbnail: thumbnail,
         tag_input: tags |> Enum.uniq() |> Enum.join(", "),
         description: post.description
       })}
    end
  end

  def review(%{user: %{id: uid}}, %{"token" => token} = params)
      when is_binary(token) and byte_size(token) <= 131_072 do
    with tags when is_binary(tags) and byte_size(tags) <= @max_tag_input <-
           params["tag_input"] || "",
         description when is_binary(description) and byte_size(description) <= 1_048_576 <-
           params["description"] || "",
         true <- length(String.split(tags, ",", parts: 6001)) <= 6000,
         {:ok, {^uid, data}} <-
           Phoenix.Token.decrypt(PhilomenaWeb.Endpoint, @salt, token, max_age: @lifetime) do
      {:ok,
       Map.merge(data, %{token: token, thumbnail: nil, tag_input: tags, description: description})}
    else
      false -> {:error, :too_much_text}
      field when is_binary(field) -> {:error, :too_much_text}
      _ -> {:error, :expired, Map.take(params, ["tag_input", "description"])}
    end
  end

  def review(_, _), do: {:error, :expired}

  def download(actor, review, %{"permission" => "true"}) do
    with :ok <- validate_edits(review),
         :ok <- RateLimiter.record_action(actor, :booru_download, 5),
         {:ok, post} <- Booru.fetch(review.post.id, refresh: true),
         {:ok, credit} <- ImportCredit.build(post),
         true <- post.version == review.post.version and credit == review.credit do
      Booru.download(post)
    else
      false -> {:error, :changed}
      error -> error
    end
  end

  def download(_actor, _review, _params), do: {:error, :permission}

  defp ordinary_tag(name) do
    case Tag.parse_tag_list(name) do
      [tag] -> if Tag.reserved_name?(tag) or String.contains?(name, ","), do: [], else: [tag]
      _ -> []
    end
  end

  defp validate_edits(%{description: text}) when byte_size(text) > 50_000,
    do: {:error, :description}

  defp validate_edits(%{tag_input: text, credit: credit, edit: edit}) do
    names = String.split(text, ",")
    tags = Enum.flat_map(names, &ordinary_tag/1)

    # The upload transaction evaluates artist and edit restrictions on the
    # submitted tags. Reviewers must retain the source tags that trigger them.
    artists = Enum.map(credit.artists, &Tag.clean_tag_name("artist:" <> &1))
    required = if edit, do: ["edit" | artists], else: artists

    cond do
      length(tags) != length(names) or not TagValidator.valid_import?(tags) ->
        {:error, :tags}

      not MapSet.subset?(MapSet.new(required), MapSet.new(tags)) ->
        {:error, :attribution}

      true ->
        :ok
    end
  end
end
