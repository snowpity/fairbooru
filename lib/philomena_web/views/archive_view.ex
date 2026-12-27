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

  # Keep the current collection and search when changing scope. A literal
  # [private] query requests private results even without scope=all, so leave
  # that search when switching back to published images.
  def private_scope?(conn) do
    conn.params["scope"] == "all" or private_query?(conn.params)
  end

  def scope_link(conn) do
    params =
      conn.params
      |> Map.take(~w(q sf sd per_page))
      |> Map.filter(fn {_key, value} -> is_binary(value) end)

    params =
      cond do
        private_query?(params) -> Map.delete(params, "q")
        private_scope?(conn) -> params
        true -> Map.put(params, "scope", "all")
      end

    path = if conn.private[:phoenix_action] == :gallery, do: conn.request_path, else: "/images"
    query = if params == %{}, do: "", else: "?" <> URI.encode_query(params)
    PhilomenaWeb.ArchivePaths.path(conn, path) <> query
  end

  defp private_query?(params) do
    String.contains?(String.downcase(params["q"] || ""), "[private]")
  end

  def print_shape(%{image_aspect_ratio: ratio}) when is_number(ratio) and ratio < 0.9,
    do: "portrait"

  def print_shape(%{image_aspect_ratio: ratio}) when is_number(ratio) and ratio > 1.2,
    do: "landscape"

  def print_shape(_image), do: "square"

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
