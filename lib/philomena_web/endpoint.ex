defmodule PhilomenaWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :philomena

  plug PhilomenaWeb.ForwardedPrefixPlug

  # Overwrite remote_ip based on X-Forwarded-For
  plug Plug.RewriteOn, :x_forwarded_for

  # Serve at "/" the static files from "priv/static" directory.
  #
  # You should set gzip to true if you are running phx.digest
  # when deploying your static files in production.
  plug Plug.Static,
    at: "/",
    from: :philomena,
    gzip: false,
    only: ~w(css fonts js favicon.ico robots.txt)

  # Code reloading can be explicitly enabled under the
  # :code_reloader configuration of your endpoint.
  if code_reloading? do
    plug Phoenix.CodeReloader
  end

  plug Plug.RequestId
  plug Plug.Telemetry, event_prefix: [:phoenix, :endpoint]

  plug Plug.Parsers,
    parsers: [:urlencoded, {:multipart, file_length: 136_314_880}, :json],
    pass: ["*/*"],
    json_decoder: Phoenix.json_library()

  plug PhilomenaWeb.ArchiveMediaMethodPlug
  plug Plug.MethodOverride
  plug Plug.Head

  # The session will be stored in the cookie and signed,
  # this means its contents can be read but not tampered with.
  # Set :encryption_salt if you would also like to encrypt it.
  plug PhilomenaWeb.WorkspaceSessionPlug,
    store: :cookie,
    extra: "SameSite=Lax",
    key: "_fairbooru_workspace",
    secure: Application.compile_env(:philomena, :secure_workspace_cookie, false),
    signing_salt: "signed cookie",
    encryption_salt: "authenticated encrypted cookie"

  plug PhilomenaWeb.RenderTimePlug
  plug PhilomenaWeb.ReferrerPlug
  plug PhilomenaWeb.LastIpPlug
  plug PhilomenaWeb.ArchiveRouter
end
