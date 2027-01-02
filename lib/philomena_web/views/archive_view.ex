defmodule PhilomenaWeb.ArchiveView do
  use PhilomenaWeb, :view

  alias Philomena.Tags.Tag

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

  def current_version?(%{asset: %{latest_id: latest}, id: id}), do: latest == id
  def current_version?(_), do: true

  def image_caption(%{import_credit: %{artists: [_ | _] = artists}}, _labels),
    do: Enum.join(artists, ", ")

  def image_caption(_, labels), do: caption(labels)

  def caption(labels) do
    artists = for "artist:" <> artist <- labels, artist != "", do: artist
    characters = for "oc:" <> character <- labels, character != "", do: character

    cond do
      artists != [] -> Enum.join(Enum.sort(artists), ", ")
      characters != [] -> Enum.join(Enum.sort(characters), " · ")
      true -> Enum.find(labels, "Image", &(&1 not in ["safe", "oc"]))
    end
  end

  # New archive tags may not yet have a catalog category. Use the same
  # namespace conventions for display without changing their stored metadata.
  def tag_category(%{category: value}) when is_binary(value) and value != "", do: value
  def tag_category(%{name: "artist:" <> _}), do: "origin"
  def tag_category(%{name: "oc:" <> _}), do: "oc"
  def tag_category(%{name: "species:" <> _}), do: "species"

  def tag_category(%{name: name})
      when name in ~w(safe suggestive questionable explicit semi-grimdark grimdark grotesque),
      do: "rating"

  def tag_category(%{name: name})
      when name in ~w(pony pegasus unicorn alicorn dragon griffon changeling) or
             name == "earth pony",
      do: "species"

  def tag_category(_), do: "general"

  # Keep the directory separate from the rating-first order on individual images.
  @directory_groups [
    "Original characters",
    "Artists",
    "Characters",
    "Ratings",
    "Species",
    "Other categories",
    "General"
  ]

  def tag_groups(tags) do
    groups = Enum.group_by(tags, &directory_group/1)
    for title <- @directory_groups, entries = groups[title], do: {title, entries}
  end

  defp directory_group(%{name: "oc:" <> _}), do: "Original characters"
  defp directory_group(%{name: "artist:" <> _}), do: "Artists"

  defp directory_group(tag) do
    case tag_category(tag) do
      "oc" -> "Original characters"
      "character" -> "Characters"
      "rating" -> "Ratings"
      "species" -> "Species"
      "general" -> "General"
      _ -> "Other categories"
    end
  end

  def import_message(:invalid_url),
    do: "Paste a Derpibooru image page link, such as https://derpibooru.org/images/12345."

  def import_message(:merged),
    do: "This post was merged. Open its current image page on Derpibooru and paste that link."

  def import_message(:not_ready), do: "Derpibooru is still processing the image. Try again later."

  def import_message(:unavailable),
    do: "The post is unavailable to public visitors. Check the link and its visibility."

  def import_message(:unsupported),
    do: "This file format cannot be imported. Try uploading a supported file."

  def import_message(:too_large),
    do: "This file exceeds the import size limit. Choose a smaller file."

  def import_message(:rate_limited), do: "Too many requests. Wait before trying again."

  def import_message(:invalid_response),
    do: "The source could not provide a usable image. Check the post or try again later."

  def import_message(:invalid_credit),
    do:
      "We couldn't verify the artist or public source links. Check the original post before uploading."

  def import_message(:expired),
    do: "Your preview is no longer valid. Copy any edits below and fetch the post again."

  def import_message(:changed),
    do:
      "The source changed since your preview. Copy your edits and fetch the post again to review it."

  def import_message(:permission),
    do: "Confirm that you have permission to reuse this artwork before submitting."

  def import_message(:description), do: "Shorten the description to 50,000 bytes or less."

  def import_message(:too_much_text),
    do: "The review was too long. Go back and shorten the tags or description."

  def import_message(:attribution),
    do:
      "Keep the original artist tags and the edit tag if present. They determine which upload restrictions apply."

  def import_message(:tags),
    do:
      "Use at least three distinct, comma-separated tags with a valid rating. Leave out visibility labels and empty tags."

  def import_message(_),
    do:
      "The submission could not be accepted. Check the file, artist restrictions and tags. It may already be in the archive."

  def archive_tags(image) do
    image.tags
    |> Enum.reject(&Tag.reserved_name?(&1.name))
    |> Enum.map(&%{id: &1.id, name: &1.name, category: tag_category(&1)})
    |> Tag.display_order()
  end

  def tag_link(conn, name, scope) do
    query = URI.encode_query(%{"q" => name, "scope" => scope})
    PhilomenaWeb.ArchivePaths.path(conn, "/search") <> "?" <> query
  end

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

  # The archive has already validated both numbers and counted visible rows.
  def pagination(conn, total) do
    {:ok, current} = Philomena.IntegerId.parse(conn.params["page"] || 1)
    {:ok, size} = Philomena.IntegerId.parse(conn.params["per_page"])

    params =
      conn.params
      |> Map.take(~w(q scope sf sd review))
      |> Map.filter(fn {_, v} -> is_binary(v) end)

    %{
      path: PhilomenaWeb.ArchivePaths.path(conn, "/" <> Enum.join(conn.path_info, "/")),
      params: params,
      current: current,
      size: size,
      last: max(1, div(total + size - 1, size))
    }
  end

  def page_link(pages, number, size \\ nil) do
    query = Map.merge(pages.params, %{"page" => number, "per_page" => size || pages.size})
    pages.path <> "?" <> URI.encode_query(query)
  end

  def page_numbers(%{last: last}) when last <= 7, do: 1..last

  def page_numbers(%{current: current, last: last}) do
    cond do
      current <= 4 -> [1, 2, 3, 4, 5, :gap, last]
      current >= last - 3 -> [1, :gap, last - 4, last - 3, last - 2, last - 1, last]
      true -> [1, :gap, current - 1, current, current + 1, :gap, last]
    end
  end
end
