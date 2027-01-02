defmodule PhilomenaWeb.DeveloperImageController do
  use PhilomenaWeb, :controller

  alias Philomena.Archive
  alias Philomena.Images.ImportCredit
  alias PhilomenaWeb.{ArchiveAssetView, ArchiveMediaController, ArchivePaths}

  def index(conn, params) do
    options =
      params
      |> Map.take(~w(q page per_page))
      |> Map.put_new("q", "*")
      |> Map.put("scope", "all")
      |> Map.put("sf", "id")

    case Archive.list(conn.assigns.actor, options) do
      {:ok, page} ->
        json(conn, %{images: Enum.map(page.images, &representation(conn, &1)), total: page.total})

      {:error, _} ->
        send_resp(conn, 400, "")
    end
  end

  def show(conn, %{"id" => id}) do
    respond_image(conn, Archive.fetch(conn.assigns.actor, id))
  end

  def asset(conn, %{"reference" => reference} = params) do
    respond_image(conn, Archive.resolve_asset(conn.assigns.actor, reference, params))
  end

  def download_asset(conn, %{"reference" => reference} = params) do
    result = Archive.resolve_asset(conn.assigns.actor, reference, params)
    ArchiveMediaController.download_image(conn, result)
  end

  defp respond_image(conn, {:ok, image}), do: json(conn, %{image: representation(conn, image)})
  defp respond_image(conn, _), do: send_resp(conn, 404, "")

  defp representation(conn, image) do
    %{
      id: image.id,
      width: image.image_width,
      height: image.image_height,
      mime_type: image.image_mime_type,
      visibility: image.visibility,
      tags: Archive.labels(image),
      download: ArchivePaths.path(conn, "/api/developer/images/#{image.id}/download")
    }
    |> ArchiveAssetView.put_asset(conn, image, :developer)
    |> Map.merge(ImportCredit.public_fields(image.import_credit))
  end
end
