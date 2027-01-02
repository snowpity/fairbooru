defmodule PhilomenaWeb.ArchiveApiController do
  use PhilomenaWeb, :controller
  alias Philomena.{Archive, Interactions}
  alias Philomena.Images.ImportCredit
  alias PhilomenaWeb.Api.Json.{ImageView, OembedView}
  alias PhilomenaWeb.{ArchiveAssetView, ArchiveMediaController}

  # Only publish fields approved for the archive. Upstream serializers also
  # carry internal filenames, source links, file hashes and staff attribution.
  @image_fields ~w(id created_at updated_at width height mime_type size duration animated
                   format aspect_ratio tag_ids tag_count description view_url representations
                   thumbnails_generated processed)a
  @embed_fields ~w(type version title author_name provider_name provider_url cache_age
                   thumbnail_url thumbnail_width thumbnail_height url width height
                   derpibooru_id derpibooru_tags)a

  # A browser session and an API key on the same connection still describe a
  # public API reader. Strip the website proof at this boundary as well.
  defp reader(conn), do: %{conn.assigns.actor | workspace_subject: nil, archive_access: nil}

  def show(conn, %{"id" => id}) do
    respond_image(conn, Archive.fetch(reader(conn), id))
  end

  def asset(conn, %{"reference" => reference} = params) do
    respond_image(conn, Archive.resolve_asset(reader(conn), reference, params))
  end

  def download_asset(conn, %{"reference" => reference} = params) do
    ArchiveMediaController.download_image(
      conn,
      Archive.resolve_asset(reader(conn), reference, params)
    )
  end

  defp respond_image(conn, {:ok, image}) do
    json(conn, %{
      image: representation(conn, image),
      interactions: Interactions.user_interactions(reader(conn), [image])
    })
  end

  defp respond_image(conn, error), do: failure(conn, error)

  def index(conn, params) do
    params = Map.put_new(params, "q", "*")

    with {:ok, page} <- Archive.list(reader(conn), params) do
      json(conn, %{
        images: Enum.map(page.images, &representation(conn, &1)),
        total: page.total,
        interactions: Interactions.user_interactions(reader(conn), page.images)
      })
    else
      error -> failure(conn, error)
    end
  end

  def featured(conn, _params) do
    case Archive.list(reader(conn), %{"per_page" => 1}, :featured) do
      {:ok, %{images: [image]}} ->
        respond_image(conn, {:ok, image})

      {:ok, %{images: []}} ->
        failure(conn, {:error, :not_found})

      error ->
        failure(conn, error)
    end
  end

  def tags(conn, params), do: result(conn, Archive.tags(reader(conn), params))
  def galleries(conn, params), do: result(conn, Archive.galleries(reader(conn), params))

  def tag(conn, %{"slug" => slug}) do
    case Archive.tags(reader(conn), %{"slug" => slug}) do
      {:ok, %{tags: [tag]}} -> json(conn, %{tag: tag})
      {:ok, %{tags: []}} -> failure(conn, {:error, :not_found})
      error -> failure(conn, error)
    end
  end

  def oembed(conn, %{"url" => url}) when is_binary(url) do
    with {:ok, %URI{path: uri_path} = uri} when is_binary(uri_path) <- URI.new(url),
         true <- archive_origin?(uri),
         {:ok, path} <- PhilomenaWeb.ArchivePaths.strip_prefix(conn, uri_path),
         [_, id] <-
           Regex.run(~r{^/(?:images/)?([0-9]+)/?$}, path) ||
             Regex.run(~r{^/img/(?:view/|download/)?[0-9]+/[0-9]+/[0-9]+/([0-9]+)(?:[./_])}, path),
         {:ok, image} <- Archive.fetch(reader(conn), id) do
      doc =
        OembedView.render("show.json", %{image: image, conn: conn})
        |> Map.take(@embed_fields)

      json(conn, %{
        doc
        | cache_age: 0,
          provider_name: "Fairbooru",
          title: "Fairbooru image ##{image.id}",
          url: absolute(doc.url),
          thumbnail_url: absolute(doc.thumbnail_url),
          derpibooru_tags: Archive.labels(image)
      })
    else
      _ -> failure(conn, {:error, :not_found})
    end
  end

  def oembed(conn, _), do: failure(conn, {:error, :not_found})

  def watched(%{assigns: %{current_user: nil}} = conn, _params), do: send_resp(conn, 403, "")

  def watched(conn, params) do
    with {:ok, %{images: images}} <-
           Archive.list(reader(conn), Map.put(params, "q", "my:watched")) do
      # Use only fixed markup, numeric database IDs and escaped endpoint URLs.
      origin = PhilomenaWeb.Endpoint.url()

      root =
        (origin <> PhilomenaWeb.ArchivePaths.path(conn, "/"))
        |> Phoenix.HTML.html_escape()
        |> Phoenix.HTML.safe_to_string()

      items =
        Enum.map(images, fn image ->
          url =
            (origin <> PhilomenaWeb.ArchivePaths.path(conn, "/images/#{image.id}"))
            |> Phoenix.HTML.html_escape()
            |> Phoenix.HTML.safe_to_string()

          [
            "<item><title>Image #",
            Integer.to_string(image.id),
            "</title><link>",
            url,
            "</link></item>"
          ]
        end)

      send_feed(
        conn,
        ~s(<?xml version="1.0"?><rss version="2.0"><channel><title>Fairbooru watched images</title><link>) <>
          root <>
          "</link><description>Published watched images</description>" <>
          IO.iodata_to_binary(items) <> "</channel></rss>"
      )
    else
      error -> failure(conn, error)
    end
  end

  defp representation(conn, image) do
    ImageView.render("image.json", %{image: image, conn: conn})
    |> Map.take(@image_fields)
    |> ArchiveAssetView.put_asset(conn, image, :v1)
    |> Map.merge(ImportCredit.public_fields(image.import_credit))
    |> Map.put(:tags, Archive.labels(image))
    |> Map.put(:visibility, "public")
    |> Map.update!(:view_url, &absolute/1)
    |> Map.update!(:representations, fn versions ->
      Map.new(versions, fn {version, path} -> {version, absolute(path)} end)
    end)
  end

  defp absolute("/" <> _ = path), do: PhilomenaWeb.Endpoint.url() <> path

  defp archive_origin?(%URI{scheme: nil, host: nil, path: "/" <> _}), do: true

  defp archive_origin?(%URI{scheme: scheme, host: host, port: port, userinfo: nil}) do
    match?(
      %URI{scheme: ^scheme, host: ^host, port: ^port},
      URI.parse(PhilomenaWeb.Endpoint.url())
    )
  end

  defp archive_origin?(_), do: false

  defp result(conn, {:ok, body}), do: json(conn, body)
  defp result(conn, error), do: failure(conn, error)

  # The feed uses fixed XML and escaped URLs; item identifiers are numeric.
  # sobelow_skip ["XSS.SendResp"]
  defp send_feed(conn, body) do
    conn
    |> put_resp_content_type("application/rss+xml")
    |> send_resp(200, body)
  end

  defp failure(conn, {:error, :not_found}),
    do: conn |> put_status(404) |> json(%{error: "Not found"})

  defp failure(conn, {:error, reason}) when reason in [:invalid_search, :invalid_pagination],
    do: conn |> put_status(400) |> json(%{error: "Invalid request or unsupported search"})
end
