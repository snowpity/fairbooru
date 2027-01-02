defmodule PhilomenaWeb.DeveloperKeyView do
  use PhilomenaWeb, :view

  alias PhilomenaWeb.ArchivePaths

  # Never put the request's Host header in a command that sends credentials.
  def origin(_conn) do
    case Application.get_env(:philomena, :archive_origin) do
      "https://fairbooru.org" -> "https://fairbooru.org"
      _ -> "https://dev.fairbooru.org"
    end
  end

  def root(conn), do: origin(conn) <> ArchivePaths.prefix(conn)

  def endpoints(conn) do
    for {name, public, preview, note} <- [
          {"Search by tag", "json/search/images", "images",
           "Use q=site-2027 for a batch or combine tags with a comma. URL-encode the query. Start at page=1 and set per_page from 1 to 100 (default 25). Each page returns images and total. Developer search shows the latest processed version of each asset, newest image ID first. Use q=private for unpublished work."},
          {"Read an asset", "assets/{reference}", "assets/{reference}",
           "Use the asset name or numeric asset ID. Leave off v to follow the current version for your audience. Add ?v=2 to select version 2. A missing or inaccessible pin returns 404."},
          {"Download an asset", "assets/{reference}/download", "assets/{reference}/download",
           "Use image.asset.download from the metadata response to get matching bytes. It already includes the version. Resolve the path against this site and send the same credentials. Use HEAD for headers or Range for a partial download."},
          {"Read an image", "json/images/{id}", "images/{id}",
           "Use image.id to retrieve one specific image record. This ID stays with that version when someone uploads a replacement. Older images can lack an asset."},
          {"Download an image", nil, "images/{id}/download",
           "For older artwork without an asset, use image.download in previews. Public metadata supplies view_url and representations.full for display. Those may be rendered previews, including PNG for SVG."}
        ] do
      %{
        name: name,
        public: public && ArchivePaths.path(conn, "/api/v1/" <> public),
        preview: ArchivePaths.path(conn, "/api/developer/" <> preview),
        note: note
      }
    end
  end

  def example_response(conn) do
    %{
      image: %{
        id: 211,
        width: 1200,
        height: 1600,
        mime_type: "image/webp",
        visibility: "private",
        tags: ["[private]", "safe", "site-2027", "artist:example"],
        download: ArchivePaths.path(conn, "/api/developer/images/211/download"),
        asset: %{
          id: 210,
          name: "moon-poster",
          version: 2,
          download: ArchivePaths.path(conn, "/api/developer/assets/210/download?v=2")
        },
        credit: %{
          provider: "derpibooru",
          artists: ["example"],
          post_url: "https://derpibooru.org/images/123",
          sources: ["https://example.org/moon-poster"]
        }
      }
    }
    |> Jason.encode!(pretty: true)
  end
end
