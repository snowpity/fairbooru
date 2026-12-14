defmodule PhilomenaWeb.ArchiveView do
  use PhilomenaWeb, :view

  @actions [
    {:edit_tags, "Edit ordinary tags", "edit_tags"},
    {:publish_asset, "Publish", "publish"},
    {:publish_asset, "Unpublish", "unpublish"},
    {:delete_asset, "Reversibly delete", "delete"},
    {:delete_asset, "Restore archive deletion", "restore"}
  ]

  def actions(conn) do
    for {permission, label, value} <- @actions, permitted?(conn, permission), do: {label, value}
  end

  def permitted?(%{assigns: %{current_ban: ban}}, _) when not is_nil(ban), do: false

  def permitted?(
        %{assigns: %{archive_authenticated?: true, archive_access: %{grants: grants}}},
        permission
      ),
      do: permission in grants

  # Before cutover the provider is contacted only on protected operations.
  def permitted?(%{assigns: %{workspace_authenticated?: true}}, _), do: true
  def permitted?(_, _), do: false

  def label_list(image), do: Enum.join(Philomena.Archive.labels(image), ", ")
  def display_url(conn, image), do: PhilomenaWeb.ImageView.pretty_url(image, true, false, conn)
  def download_url(conn, image), do: PhilomenaWeb.ImageView.pretty_url(image, true, true, conn)

  def preview_url(conn, image),
    do:
      PhilomenaWeb.ImageView.thumb_url(
        image,
        false,
        PhilomenaWeb.ImageView.select_version(image, :small),
        conn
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
      PhilomenaWeb.ArchivePaths.path(conn, conn.request_path) <> "?" <> URI.encode_query(params)
    else
      _ -> nil
    end
  end
end
