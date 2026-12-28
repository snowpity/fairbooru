defmodule PhilomenaWeb.ArchiveController do
  use PhilomenaWeb, :controller
  alias Philomena.{Archive, Images}

  plug :developer_scope when action in [:index, :gallery, :galleries, :tags, :random, :featured]

  defp developer_scope(%{assigns: %{archive_access: %{kind: :developer}}} = conn, _opts),
    do: %{conn | params: Map.put_new(conn.params, "scope", "all")}

  defp developer_scope(conn, _opts), do: conn

  def login(conn, _params), do: page(conn, :login)

  def index(conn, params), do: listing(conn, params, :images)
  def gallery(conn, %{"id" => id} = params), do: listing(conn, params, {:gallery, id})

  defp listing(conn, params, collection) do
    with {:ok, result} <- Archive.list(conn.assigns.actor, params, collection) do
      page(conn, :listing, result)
    else
      error -> failure(conn, error)
    end
  end

  def show(conn, %{"id" => id}) do
    with {:ok, image} <- Archive.fetch(conn.assigns.actor, id) do
      counts = Archive.image_tag_counts(conn.assigns.actor, image)
      page(conn, :image, %{image: image, counts: counts})
    else
      error -> failure(conn, error)
    end
  end

  def random(conn, params), do: single(conn, params, :random)
  def featured(conn, params), do: single(conn, params, :featured)

  defp single(conn, params, collection) do
    with {:ok, %{images: [image]}} <-
           Archive.list(
             conn.assigns.actor,
             Map.merge(params, %{"per_page" => 1, "page" => 1}),
             collection
           ) do
      redirect(conn, to: PhilomenaWeb.ArchivePaths.path(conn, "/images/#{image.id}"))
    else
      {:ok, %{images: []}} -> failure(conn, {:error, :not_found})
      error -> failure(conn, error)
    end
  end

  def galleries(conn, params) do
    case Archive.galleries(conn.assigns.actor, params) do
      {:ok, result} -> page(conn, :galleries, result)
      error -> failure(conn, error)
    end
  end

  def tags(conn, params) do
    case Archive.tags(conn.assigns.actor, params) do
      {:ok, %{tags: []}} when is_map_key(params, "slug") -> failure(conn, {:error, :not_found})
      {:ok, result} -> page(conn, :tags, result)
      error -> failure(conn, error)
    end
  end

  def new(conn, params) do
    case Images.new_image(conn.assigns.actor) do
      {:ok, _form} -> page(conn, :upload, %{booru: params["from"] == "booru"})
      error -> failure(conn, error)
    end
  end

  def preview_import(conn, %{"import" => %{"url" => url}}) when is_binary(url) do
    case Images.preview_import(conn.assigns.actor, url) do
      {:ok, review} -> page(conn, :import_review, review)
      {:error, reason} -> import_error(conn, reason, :upload, %{booru: true})
    end
  end

  def preview_import(conn, _params), do: failure(conn, {:error, :invalid})

  def import_image(conn, %{"import" => attrs}) when is_map(attrs) do
    case Images.import_image(conn.assigns.actor, attrs) do
      {:ok, _id} = result ->
        receipt(conn, result, "Submission received.")

      {:error, :expired, draft} ->
        import_error(conn, :expired, :upload, %{booru: true, draft: draft})

      {:error, reason, review} ->
        import_error(conn, reason, :import_review, review)

      {:error, :expired} ->
        import_error(conn, :expired, :upload, %{booru: true})

      {:error, :too_much_text} ->
        import_error(conn, :too_much_text, :upload, %{booru: true})

      error ->
        failure(conn, error)
    end
  end

  def import_image(conn, _params), do: failure(conn, {:error, :invalid})

  defp import_error(conn, reason, _section, _data)
       when reason in [:unauthorized, :ban, :forced_filter],
       do: failure(conn, {:error, reason})

  defp import_error(conn, reason, section, data) do
    conn
    |> put_status(if(reason == :rate_limited, do: 429, else: 422))
    |> page(section, Map.put(data, :error, reason))
  end

  def create(conn, %{"image" => attrs}) when is_map(attrs) do
    upload = PhilomenaMedia.Upload.cast(attrs, "image")
    result = Images.create_image(conn.assigns.actor, attrs, upload)
    receipt(conn, result, "Submission received.")
  end

  def create(conn, _), do: failure(conn, {:error, :invalid})

  def tools(conn, _params) do
    if PhilomenaWeb.ArchiveView.actions(conn) == [],
      do: failure(conn, {:error, :unauthorized}),
      else: page(conn, :tools)
  end

  def edit_tags(conn, %{"id" => id, "image" => attrs}) when is_map(attrs) do
    receipt(conn, Images.update_image_tags(conn.assigns.actor, id, attrs), "Tag edit received.")
  end

  def edit_tags(conn, _), do: failure(conn, {:error, :invalid})

  # The browser form nests every field under "change". Keep the flat POST
  # contract for existing callers and pass only editable tag fields onward.
  def transition(conn, %{"change" => %{"id" => id, "action" => action} = change}) do
    transition(conn, %{
      "id" => id,
      "action" => action,
      "image" => Map.take(change, ["old_tag_input", "tag_input"])
    })
  end

  def transition(conn, %{"id" => id, "action" => action} = params) do
    actor = conn.assigns.actor

    result =
      case action do
        "publish" ->
          Images.publish_image(actor, id)

        "unpublish" ->
          Images.unpublish_image(actor, id)

        "delete" ->
          Images.delete_image(actor, id)

        "restore" ->
          Images.restore_image(actor, id)

        "edit_tags" ->
          case params["image"] do
            attrs when is_map(attrs) -> Images.update_image_tags(actor, id, attrs)
            _ -> {:error, :invalid}
          end

        _ ->
          {:error, :invalid}
      end

    receipt(conn, result, "Change received.")
  end

  def transition(conn, _), do: failure(conn, {:error, :invalid})

  defp receipt(conn, {:ok, _}, message), do: page(conn, :receipt, %{message: message})
  defp receipt(conn, error, _message), do: failure(conn, error)

  defp failure(conn, {:error, reason}) when reason in [:unauthorized, :ban, :forced_filter],
    do: send_resp(conn, 403, "Not permitted.")

  defp failure(conn, {:error, :not_found}), do: send_resp(conn, 404, "Not found.")
  defp failure(conn, {:error, :rate_limited}), do: send_resp(conn, 429, "Please try again later.")

  defp failure(conn, {:error, reason})
       when reason in [:invalid_search, :invalid_pagination, :invalid],
       do: send_resp(conn, 400, "Invalid request or unsupported search.")

  def unavailable(conn, _params),
    do: conn |> put_resp_header("cache-control", "no-store") |> send_resp(404, "")

  defp page(conn, section, data \\ %{}) do
    conn
    |> put_view(PhilomenaWeb.ArchiveView)
    |> render("page.html",
      section: section,
      data: data,
      layout: {PhilomenaWeb.LayoutView, "archive.html"}
    )
  end
end
