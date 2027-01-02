defmodule PhilomenaWeb.ArchiveController do
  use PhilomenaWeb, :controller
  alias Philomena.{Archive, Images}
  alias Philomena.Images.Bulk
  alias PhilomenaWeb.{ArchiveAccessPage, ArchivePaths, ArchiveView}

  plug :developer_scope when action in [:index, :gallery, :galleries, :tags, :random, :featured]
  plug :browse_size when action in [:index, :gallery, :galleries]

  defp developer_scope(%{assigns: %{archive_access: %{kind: :developer}}} = conn, _opts),
    do: %{conn | params: Map.put_new(conn.params, "scope", "all")}

  defp developer_scope(conn, _opts), do: conn

  defp browse_size(conn, _opts), do: %{conn | params: Map.put_new(conn.params, "per_page", 100)}

  def login(conn, _params), do: page(conn, :login)

  def account(%{assigns: %{archive_authenticated?: true}} = conn, _params) do
    # A Workspace session may have both Art and developer access. Check the
    # second assignment on My account only, never on every gallery request.
    developer? =
      case conn.assigns[:archive_access] do
        %{kind: :developer} ->
          true

        %{kind: :workspace} ->
          match?({:ok, _}, Archive.DeveloperKeys.load_key(conn.assigns.actor))

        _ ->
          false
      end

    conn
    |> assign(:page_title, "My account")
    |> assign(:show_developer_portal, developer?)
    |> page(:account)
  end

  def account(conn, _params), do: ArchiveAccessPage.respond(conn, 401, "")

  def index(conn, params), do: listing(conn, params, :images)
  def gallery(conn, %{"id" => id} = params), do: listing(conn, params, {:gallery, id})

  defp listing(conn, params, collection) do
    with {:ok, result} <- Archive.list(conn.assigns.actor, params, collection) do
      listing_page(conn, :listing, result)
    else
      error -> failure(conn, error)
    end
  end

  def show(conn, %{"id" => id}) do
    with {:ok, image} <- Archive.fetch(conn.assigns.actor, id) do
      counts = Archive.image_tag_counts(conn.assigns.actor, image)

      page(conn, :image, %{
        image: image,
        counts: counts,
        versions: Archive.version_history(conn.assigns.actor, image),
        asset_name: image.asset && image.asset.name,
        replaceable:
          ArchiveView.permitted?(conn, :create_asset) and
            Images.Versions.eligible?(conn.assigns.actor, image)
      })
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
      {:ok, result} -> listing_page(conn, :galleries, result)
      error -> failure(conn, error)
    end
  end

  defp listing_page(conn, section, result) do
    pages = ArchiveView.pagination(conn, result.total)

    if pages.current > pages.last do
      redirect(conn, to: ArchiveView.page_link(pages, pages.last))
    else
      page(conn, section, Map.put(result, :pages, pages))
    end
  end

  def tags(conn, params) do
    case Archive.tag_directory(conn.assigns.actor, params) do
      {:ok, []} when is_map_key(params, "slug") -> failure(conn, {:error, :not_found})
      {:ok, tags} -> page(conn, :tags, %{tags: tags})
      error -> failure(conn, error)
    end
  end

  def new(conn, params) do
    case Images.new_image(conn.assigns.actor) do
      {:ok, _form} -> page(conn, :upload, %{booru: params["from"] == "booru"})
      error -> failure(conn, error)
    end
  end

  def bulk(conn, params) do
    case Bulk.page(conn.assigns.actor, params["target"]) do
      {:ok, data} -> page(conn, :bulk, data)
      error -> failure(conn, error)
    end
  end

  def ready(conn, %{"id" => id}) do
    case Bulk.review(conn.assigns.actor, id) do
      {:ok, id} ->
        image_redirect(conn, id, "Ready for publication. This version is still private.")

      {:error, :invalid} ->
        conn
        |> put_flash(
          :error,
          "Wait for processing, then check the rating, artist restrictions and at least three distinct tags."
        )
        |> redirect(to: ArchivePaths.path(conn, "/images/#{id}"))

      error ->
        failure(conn, error)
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
      {:ok, id} ->
        submitted(conn, id, attrs)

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

    case Images.create_image(conn.assigns.actor, attrs, upload) do
      {:ok, id} -> submitted(conn, id, attrs)
      error -> failure(conn, error)
    end
  end

  def create(conn, _), do: failure(conn, {:error, :invalid})

  defp submitted(conn, id, %{"submission_visibility" => "public"}),
    do: image_redirect(conn, id, "Artwork submitted publicly.")

  defp submitted(conn, id, _attrs) do
    if private_viewer?(conn) do
      image_redirect(conn, id, "Artwork submitted privately.")
    else
      page(conn, :receipt, %{
        message: "Submission received. Your artwork was submitted privately."
      })
    end
  end

  # Never toggle based on a stale page. The requested state is explicit and
  # the domain rechecks permissions against the current locked image.
  def visibility(conn, %{"id" => id, "visibility" => "public", "confirm_public" => "true"}) do
    case Images.publish_image(conn.assigns.actor, id) do
      {:ok, image_id} -> image_redirect(conn, image_id, "This image is now public.")
      error -> failure(conn, error)
    end
  end

  def visibility(conn, %{"visibility" => "public"}),
    do: failure(conn, {:error, :confirmation_required})

  def visibility(conn, %{"id" => id, "visibility" => "private"}) do
    case Images.unpublish_image(conn.assigns.actor, id) do
      {:ok, image_id} ->
        if private_viewer?(conn) do
          image_redirect(conn, image_id, "This image is now private.")
        else
          page(conn, :receipt, %{message: "The image is now private."})
        end

      error ->
        failure(conn, error)
    end
  end

  def visibility(conn, _params), do: failure(conn, {:error, :invalid_visibility})

  defp private_viewer?(conn) do
    conn.assigns[:archive_access] && ArchiveView.permitted?(conn, :view_private)
  end

  defp image_redirect(conn, id, message) do
    conn
    |> put_flash(:info, message)
    |> put_status(:see_other)
    |> redirect(to: ArchivePaths.path(conn, "/images/#{id}"))
  end

  def tools(conn, _params) do
    if PhilomenaWeb.ArchiveView.actions(conn) == [],
      do: failure(conn, {:error, :unauthorized}),
      else: page(conn, :tools)
  end

  def edit_tags(conn, %{"id" => id, "image" => attrs}) when is_map(attrs) do
    case Images.update_image_tags(conn.assigns.actor, id, attrs) do
      {:ok, image_id} -> image_redirect(conn, image_id, "Tags saved.")
      error -> failure(conn, error)
    end
  end

  def edit_tags(conn, _), do: failure(conn, {:error, :invalid})

  # The browser form nests every field under "change". Keep the flat POST
  # contract for existing callers and pass only editable tag fields onward.
  def transition(conn, %{"change" => %{"id" => id, "action" => action} = change}) do
    if action == "publish" and change["confirm_public"] != "true" do
      failure(conn, {:error, :confirmation_required})
    else
      transition(conn, %{
        "id" => id,
        "action" => action,
        "image" => Map.take(change, ["old_tag_input", "tag_input"])
      })
    end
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
    do: ArchiveAccessPage.respond(conn, 403, "Not permitted.")

  defp failure(conn, {:error, :not_found}),
    do: ArchiveAccessPage.respond(conn, 404, "Not found.", :missing)

  defp failure(conn, {:error, :rate_limited}),
    do: ArchiveAccessPage.respond(conn, 429, "Please try again later.", :limited)

  defp failure(conn, {:error, :confirmation_required}),
    do:
      ArchiveAccessPage.respond(
        conn,
        422,
        "Please go back and confirm that anyone may view and download this artwork.",
        :invalid
      )

  defp failure(conn, {:error, :invalid_visibility}),
    do: ArchiveAccessPage.respond(conn, 422, "Choose Private or Public.", :invalid)

  defp failure(conn, {:error, reason})
       when reason in [:invalid_search, :invalid_pagination],
       do: ArchiveAccessPage.respond(conn, 400, "Invalid request or unsupported search.", :search)

  defp failure(conn, {:error, :invalid}),
    do: ArchiveAccessPage.respond(conn, 400, "Invalid request or unsupported search.", :invalid)

  # Unknown API, media and write routes must never fall through to a login page.
  def unavailable(%{method: "GET", path_info: [first | _]} = conn, _params)
      when first not in ["api", "img", "themes"] do
    if ArchiveAccessPage.html?(conn) do
      conn
      |> fetch_session()
      |> fetch_flash()
      |> put_secure_browser_headers()
      |> ArchiveAccessPage.respond(404, "", :missing)
    else
      empty_not_found(conn)
    end
  end

  def unavailable(conn, _params), do: empty_not_found(conn)

  defp empty_not_found(conn),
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
