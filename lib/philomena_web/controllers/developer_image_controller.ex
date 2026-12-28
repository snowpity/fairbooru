defmodule PhilomenaWeb.DeveloperImageController do
  use PhilomenaWeb, :controller

  alias Philomena.Archive
  alias Philomena.Images.ImportCredit
  alias PhilomenaWeb.ArchivePaths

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
    case Archive.fetch(conn.assigns.actor, id) do
      {:ok, image} -> json(conn, %{image: representation(conn, image)})
      _ -> send_resp(conn, 404, "")
    end
  end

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
    |> Map.merge(ImportCredit.public_fields(image.import_credit))
  end
end
