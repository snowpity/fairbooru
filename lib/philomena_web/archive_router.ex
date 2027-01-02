defmodule PhilomenaWeb.ArchiveRouter do
  @moduledoc """
  Externally mounted archive routes. Do not forward unmatched requests to the
  inherited router: its metadata, socket events and staff tools assumed a public booru.
  """
  use PhilomenaWeb, :router
  import PhilomenaWeb.Fingerprint
  import PhilomenaWeb.UserAuth

  pipeline :browser do
    plug :fetch_session
    plug :fetch_flash
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug :private_headers
    plug :fetch_fingerprint
    plug :fetch_current_user, :workspace
    plug PhilomenaWeb.EnsureUserEnabledPlug
  end

  pipeline :member_state do
    plug PhilomenaWeb.TotpPlug
    plug PhilomenaWeb.TorPlug
  end

  pipeline :api do
    plug :private_headers
    plug :fetch_fingerprint
    plug PhilomenaWeb.ApiTokenPlug
    plug PhilomenaWeb.EnsureUserEnabledPlug
    plug PhilomenaWeb.TorPlug
  end

  pipeline :developer_api do
    plug :private_headers
    plug PhilomenaWeb.DeveloperTokenPlug
    plug :fetch_fingerprint
    plug PhilomenaWeb.EnsureUserEnabledPlug
    plug PhilomenaWeb.TorPlug
  end

  pipeline :developer_reader do
    plug :require_developer_reader
  end

  pipeline :attributed do
    plug PhilomenaWeb.UserAttributionPlug
    plug PhilomenaWeb.CurrentFilterPlug
  end

  pipeline :api_filter do
    plug PhilomenaWeb.FilterIdPlug
  end

  pipeline :viewer do
    plug PhilomenaWeb.ImageFilterPlug
    plug :archive_actor
  end

  pipeline :media_state do
    plug :check_media_state
  end

  scope "/", PhilomenaWeb do
    pipe_through :browser
    get "/sessions/new", ArchiveController, :login
    post "/auth/google", WorkspaceController, :request
    post "/auth/volunteer", VolunteerController, :login
    get "/invitations/accept", VolunteerController, :invitation
    post "/invitations/accept", VolunteerController, :accept
    get "/password/forgot", VolunteerController, :forgot
    post "/password/forgot", VolunteerController, :request_reset
    get "/password/reset", VolunteerController, :password
    post "/password/reset", VolunteerController, :reset
    get "/auth/google/callback", WorkspaceController, :callback
    delete "/sessions", SessionController, :delete
  end

  scope "/", PhilomenaWeb do
    pipe_through [:browser, :require_authenticated_user]
    get "/sessions/totp/new", Session.TotpController, :new
    post "/sessions/totp", Session.TotpController, :create
  end

  scope "/", PhilomenaWeb do
    pipe_through [:browser, :media_state, :attributed, :viewer]
    get "/img/*path", ArchiveMediaController, :show
  end

  scope "/", PhilomenaWeb do
    pipe_through [:browser, :member_state]
    get "/themes", ThemeController, :index
    get "/rules", ArchiveRuleController, :index
    get "/rules/:id", ArchiveRuleController, :show
  end

  scope "/", PhilomenaWeb do
    pipe_through [:browser, :member_state, :attributed, :viewer]
    get "/account", ArchiveController, :account
    get "/profile", ArchiveController, :account
    get "/account/binding", WorkspaceController, :reference
    get "/account/developer", DeveloperKeyController, :show
    post "/account/developer", DeveloperKeyController, :create
    delete "/account/developer", DeveloperKeyController, :delete
    get "/", ArchiveController, :index
    get "/images", ArchiveController, :index
    get "/search", ArchiveController, :index
    get "/images/random", ArchiveController, :random
    get "/images/featured", ArchiveController, :featured
    get "/images/new", ArchiveController, :new
    get "/images/bulk", ArchiveController, :bulk
    post "/images/bulk/batches", ArchiveBatchController, :create
    get "/images/bulk/batches/:id", ArchiveBatchController, :show
    post "/images/bulk/batches/:id/choices", ArchiveBatchController, :choices
    post "/images/bulk/batches/:id/:item_id", ArchiveBatchController, :upload
    post "/images/bulk/batches/:id/:item_id/tag", ArchiveBatchController, :tag
    post "/images/:id/ready", ArchiveController, :ready
    post "/images/import/preview", ArchiveController, :preview_import
    post "/images/import", ArchiveController, :import_image
    post "/images", ArchiveController, :create
    get "/images/:id", ArchiveController, :show
    put "/images/:id/tags", ArchiveController, :edit_tags
    patch "/images/:id/tags", ArchiveController, :edit_tags
    patch "/images/:id/visibility", ArchiveController, :visibility
    get "/archive/actions", ArchiveController, :tools
    post "/archive/actions", ArchiveController, :transition
    get "/galleries", ArchiveController, :galleries
    get "/galleries/:id", ArchiveController, :gallery
    get "/tags", ArchiveController, :tags
    get "/tags/:slug", ArchiveController, :tags
    get "/:id", ArchiveController, :show
  end

  scope "/api/developer", PhilomenaWeb do
    pipe_through [:developer_api, :attributed, :viewer, :developer_reader]
    get "/images", DeveloperImageController, :index
    get "/images/:id", DeveloperImageController, :show
    get "/images/:id/download", ArchiveMediaController, :download
    get "/assets/:reference", DeveloperImageController, :asset
    get "/assets/:reference/download", DeveloperImageController, :download_asset
  end

  scope "/api/v1", PhilomenaWeb do
    pipe_through [:api, :attributed, :api_filter, :viewer]
    get "/json/images/featured", ArchiveApiController, :featured
    get "/assets/:reference", ArchiveApiController, :asset
    get "/assets/:reference/download", ArchiveApiController, :download_asset
    get "/json/images/:id", ArchiveApiController, :show
    get "/json/search/images", ArchiveApiController, :index
    get "/json/search", ArchiveApiController, :index
    get "/json/search/tags", ArchiveApiController, :tags
    get "/json/tags/:slug", ArchiveApiController, :tag
    get "/json/search/galleries", ArchiveApiController, :galleries
    get "/json/oembed", ArchiveApiController, :oembed
    get "/rss/watched", ArchiveApiController, :watched
  end

  match :*, "/*path", PhilomenaWeb.ArchiveController, :unavailable

  defp private_headers(conn, _opts) do
    conn
    |> put_resp_header("cache-control", "private, no-store")
    |> put_resp_header("referrer-policy", "no-referrer")
    |> put_resp_header("cross-origin-resource-policy", "same-origin")
  end

  defp archive_actor(conn, _opts) do
    actor = conn.assigns.actor
    subject = if conn.assigns[:workspace_authenticated?] == true, do: actor.user.google_subject

    assign(conn, :actor, %{
      actor
      | workspace_subject: subject,
        archive_access: conn.assigns[:archive_access],
        image_filter: conn.assigns.image_filter
    })
  end

  defp check_media_state(conn, _opts) do
    if (conn.assigns.current_user && !conn.assigns.archive_authenticated?) ||
         (is_nil(conn.assigns.current_user) && PhilomenaWeb.TorPlug.onion?(conn.host)) do
      conn |> send_resp(404, "") |> halt()
    else
      conn
    end
  end

  defp require_developer_reader(conn, _opts) do
    if Philomena.Archive.Grants.allowed?(conn.assigns.actor, :view_private),
      do: conn,
      else: conn |> send_resp(403, "") |> halt()
  end
end
