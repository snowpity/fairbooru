defmodule PhilomenaWeb.ArchiveView do
  use PhilomenaWeb, :view

  def label_list(image), do: Enum.join(Philomena.Archive.labels(image), ", ")
  def display_url(image), do: PhilomenaWeb.ImageView.pretty_url(image, true, false)
  def download_url(image), do: PhilomenaWeb.ImageView.pretty_url(image, true, true)

  def preview_url(image),
    do:
      PhilomenaWeb.ImageView.thumb_url(
        image,
        false,
        PhilomenaWeb.ImageView.select_version(image, :small)
      )

  def preview?(conn, image),
    do:
      image.thumbnails_generated and
        not Philomena.Images.filter_or_spoiler_hits?(image, conn.assigns.image_filter)

  def page_link(conn, step, total) do
    with {:ok, page} <- Philomena.IntegerId.parse(conn.params["page"] || 1),
         {:ok, size} <- Philomena.IntegerId.parse(conn.params["per_page"] || 25),
         next = page + step,
         true <- next > 0 and (next - 1) * size < total do
      params = conn.params |> Map.take(~w(q scope per_page)) |> Map.put("page", next)
      conn.request_path <> "?" <> URI.encode_query(params)
    else
      _ -> nil
    end
  end
end
