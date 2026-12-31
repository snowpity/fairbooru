import Config

fairbooru_base_path = System.get_env("FAIRBOORU_BASE_PATH", "")

valid_base_path? =
  fairbooru_base_path == "" or
    (String.starts_with?(fairbooru_base_path, "/") and
       not String.ends_with?(fairbooru_base_path, "/") and
       fairbooru_base_path
       |> String.split("/", trim: true)
       |> Enum.all?(fn segment ->
         segment not in [".", ".."] and Regex.match?(~r/\A[a-zA-Z0-9._~-]+\z/, segment)
       end))

unless valid_base_path? do
  raise "FAIRBOORU_BASE_PATH must be empty or a normalized absolute path prefix."
end

fairbooru_trusted_proxy_ip =
  if fairbooru_base_path == "" do
    nil
  else
    case :inet.parse_address(
           System.fetch_env!("FAIRBOORU_TRUSTED_PROXY_IP")
           |> String.to_charlist()
         ) do
      {:ok, ip} -> ip
      {:error, _} -> raise "FAIRBOORU_TRUSTED_PROXY_IP must be a valid IP address."
    end
  end

config :philomena,
  fairbooru_base_path: fairbooru_base_path,
  fairbooru_trusted_proxy_ip: fairbooru_trusted_proxy_ip

if config_env() != :test do
  config :philomena, Philomena.Archive.Grants,
    origin: System.get_env("FAIRBOORU_JANNY_ORIGIN"),
    credential: System.get_env("FAIRBOORU_JANNY_TOKEN")
end

config :phoenix, :filter_parameters, ~w(password token secret code state nonce subject key import)

if config_env() != :test do
  config :philomena, Philomena.Workspace,
    client_id: System.get_env("GOOGLE_WORKSPACE_CLIENT_ID"),
    client_secret: System.get_env("GOOGLE_WORKSPACE_CLIENT_SECRET"),
    redirect_uri: System.get_env("GOOGLE_WORKSPACE_REDIRECT_URI"),
    hosted_domains: String.split(System.get_env("GOOGLE_WORKSPACE_HOSTED_DOMAINS", ""), ",")
end

# ## Using releases (Elixir v1.9+)
#
# If you are doing OTP releases, you can assemble a release
# by calling `mix release`.
#
# See `mix help release` for more information.

# Test env should use 4 rounds (the minimum allowed) for speed, but all other envs should use 12 rounds for security.
config :bcrypt_elixir,
  log_rounds:
    String.to_integer(
      System.get_env("BCRYPT_ROUNDS", if(config_env() == :test, do: "4", else: "12"))
    )

config :philomena,
  anonymous_name_salt: System.fetch_env!("ANONYMOUS_NAME_SALT"),
  hcaptcha_secret_key: System.get_env("HCAPTCHA_SECRET_KEY"),
  hcaptcha_site_key: System.get_env("HCAPTCHA_SITE_KEY"),
  opensearch_url: System.get_env("OPENSEARCH_URL", "https://admin:admin@localhost:9200"),
  advert_file_root: System.fetch_env!("ADVERT_FILE_ROOT"),
  avatar_file_root: System.fetch_env!("AVATAR_FILE_ROOT"),
  badge_file_root: System.fetch_env!("BADGE_FILE_ROOT"),
  password_pepper: System.fetch_env!("PASSWORD_PEPPER"),
  avatar_url_root: System.fetch_env!("AVATAR_URL_ROOT"),
  advert_url_root: System.fetch_env!("ADVERT_URL_ROOT"),
  image_file_root: System.fetch_env!("IMAGE_FILE_ROOT"),
  tumblr_api_key: System.get_env("TUMBLR_API_KEY"),
  otp_secret_key: System.fetch_env!("OTP_SECRET_KEY"),
  image_url_root: fairbooru_base_path <> "/img",
  badge_url_root: System.fetch_env!("BADGE_URL_ROOT"),
  mailer_address: System.fetch_env!("MAILER_ADDRESS"),
  mediaproc_addr: System.fetch_env!("MEDIAPROC_ADDR"),
  tag_file_root: System.fetch_env!("TAG_FILE_ROOT"),
  hide_version: System.get_env("HIDE_VERSION", "false"),
  site_domains: System.fetch_env!("SITE_DOMAINS"),
  tag_url_root: System.fetch_env!("TAG_URL_ROOT"),
  redis_host: System.get_env("REDIS_HOST", "localhost"),
  proxy_host: System.get_env("PROXY_HOST"),
  camo_host: System.get_env("CAMO_HOST"),
  camo_key: System.get_env("CAMO_KEY"),
  cdn_host: System.fetch_env!("CDN_HOST")

app_dir = System.get_env("APP_DIR", File.cwd!())

json_config =
  %{
    avatar: "avatar.json",
    footer: "footer.json",
    quick_tag_table: "quick_tag_table.json",
    tag: "tag.json"
  }
  |> Map.new(fn {name, file} ->
    {name, JSON.decode!(File.read!("#{app_dir}/config/#{file}"))}
  end)

config :philomena,
  config: json_config

azure = System.get_env("FAIRBOORU_AZURE_ENVIRONMENT")

queues =
  cond do
    is_nil(System.get_env("START_WORKER")) ->
      []

    azure in ["development", "production"] ->
      # Both environments share a two-core VM.
      [{"videos", 1}, {"images", 1}, {"indexing", 2}, {"notifications", 1}]

    true ->
      [{"videos", 2}, {"images", 4}, {"indexing", 12}, {"notifications", 2}]
  end

config :exq, host: System.get_env("REDIS_HOST", "localhost"), queues: queues

# S3/Object store config
{storage_id, storage_secret} =
  if System.get_env("FAIRBOORU_LOCAL_STORAGE") == "true" do
    unless System.fetch_env!("APP_ORIGIN") == "https://dev.fairbooru.org" and
             System.fetch_env!("FAIRBOORU_OBJECT_PREFIX") == "fairbooru-dev" and
             System.fetch_env!("S3_HOST") == "store" and
             System.fetch_env!("S3_PORT") == "8080" and
             System.fetch_env!("S3_SCHEME") == "http" and
             System.fetch_env!("S3_BUCKET") == "fairbooru" and
             System.fetch_env!("S3_REGION") == "us-east-1" and
             is_nil(System.get_env("ALT_S3_BUCKET")) do
      raise "Local storage requires the isolated Crucible development deployment."
    end

    identity = File.read!("/run/fairbooru-storage/identity")
    credential = File.read!("/run/fairbooru-storage/credential")

    unless Regex.match?(~r/\A[0-9a-f]{20}\z/, identity) and
             Regex.match?(~r/\A[0-9a-f]{64}\z/, credential) do
      raise "Invalid local storage credential files."
    end

    {identity, credential}
  else
    {System.fetch_env!("AWS_ACCESS_KEY_ID"), System.fetch_env!("AWS_SECRET_ACCESS_KEY")}
  end

config :philomena, :s3_primary_options,
  region: System.get_env("S3_REGION", "us-east-1"),
  scheme: System.fetch_env!("S3_SCHEME"),
  host: System.fetch_env!("S3_HOST"),
  port: System.fetch_env!("S3_PORT"),
  access_key_id: storage_id,
  secret_access_key: storage_secret

config :philomena, :s3_primary_bucket, System.fetch_env!("S3_BUCKET")

config :philomena, :s3_secondary_options,
  region: System.get_env("ALT_S3_REGION", "us-east-1"),
  scheme: System.get_env("ALT_S3_SCHEME"),
  host: System.get_env("ALT_S3_HOST"),
  port: System.get_env("ALT_S3_PORT"),
  access_key_id: System.get_env("ALT_AWS_ACCESS_KEY_ID"),
  secret_access_key: System.get_env("ALT_AWS_SECRET_ACCESS_KEY")

config :philomena, :s3_secondary_bucket, System.get_env("ALT_S3_BUCKET")

# Test stubs the ex_aws HTTP client in config/test.exs
if config_env() != :test do
  config :ex_aws, http_client: ExAws.Request.Req

  # Background downloads and uploads can sit idle between batches. Keep
  # their normal transfer timeout, but refresh stale storage connections.
  config :ex_aws, :req_opts, finch: [conn_max_idle_time: 30_000]
end

config :ex_aws, :retries,
  max_attempts: 20,
  base_backoff_in_ms: 10,
  max_backoff_in_ms: 10_000

if config_env() != :test do
  # Database config
  config :philomena, Philomena.Repo,
    url: System.fetch_env!("DATABASE_URL"),
    pool_size: String.to_integer(System.get_env("POOL_SIZE", "16")),
    timeout: 60_000,
    ownership_timeout: 60_000,
    queue_target: 20_000,
    queue_interval: 20_000
end

if config_env() == :prod do
  archive_origin = System.fetch_env!("APP_ORIGIN")
  art_access = System.get_env("FAIRBOORU_ART_ACCESS", "false")
  workspace_relay = System.get_env("FAIRBOORU_WORKSPACE_RELAY", "false")
  relay = System.fetch_env!("SMTP_RELAY")

  unless art_access in ["true", "false"] and workspace_relay == art_access do
    raise "Art access and the Workspace relay must be enabled or disabled together."
  end

  janny = "https://janny-tools-aqajdeb9cyhueydv.eastus-01.azurewebsites.net"
  origin = System.get_env("FAIRBOORU_JANNY_ORIGIN")
  token = String.trim(System.get_env("FAIRBOORU_JANNY_TOKEN", ""))
  disk3 = System.get_env("FAIRBOORU_LOCAL_STORAGE") == "true"

  # Unraid stages lead grants alongside its storage overlay. Azure requires an
  # explicit lead policy with either storage backend, before enabling email.
  paired =
    case {azure, System.get_env("FAIRBOORU_ART_LEADS")} do
      {nil, nil} ->
        disk3 and (origin not in [nil, ""] or token != "")

      {"development", "true"} when disk3 and archive_origin == "https://dev.fairbooru.org" ->
        true

      {"production", "true"} when not disk3 and archive_origin == "https://fairbooru.org" ->
        host = System.fetch_env!("S3_HOST")

        unless System.fetch_env!("S3_SCHEME") == "https" and System.fetch_env!("S3_PORT") == "443" and
                 Regex.match?(~r/\A[0-9a-f]{32}\.r2\.cloudflarestorage\.com\z/, host) and
                 System.fetch_env!("S3_REGION") == "auto" and
                 System.fetch_env!("S3_BUCKET") not in ["", "disabled"] and
                 storage_id not in ["", "disabled"] and storage_secret not in ["", "disabled"] and
                 is_nil(System.get_env("ALT_S3_BUCKET")) do
          raise "Azure production requires its own HTTPS object storage and credentials."
        end

        true

      _ ->
        raise "Azure requires the matching archive origin, storage and Art lead policy."
    end

  if azure do
    unless System.fetch_env!("GOOGLE_WORKSPACE_HOSTED_DOMAINS") == "snowpity.org" and
             System.fetch_env!("GOOGLE_WORKSPACE_REDIRECT_URI") ==
               archive_origin <> "/auth/google/callback" and
             System.fetch_env!("GOOGLE_WORKSPACE_CLIENT_ID") not in [
               "",
               "replace-me.apps.googleusercontent.com"
             ] and
             System.fetch_env!("GOOGLE_WORKSPACE_CLIENT_SECRET") not in ["", "disabled"] do
      raise "Azure requires the configured Snowpity Workspace client and callback."
    end

    # The Azure host contract pins the primary Workspace domain. The same
    # organization also issues signed Google hosted-domain claims for Mare Fair.
    config :philomena, Philomena.Workspace, hosted_domains: ~w(snowpity.org marefair.org)

    if art_access == "false" and relay != "mail.invalid" do
      raise "Azure mail must stay disabled until the Workspace relay is verified."
    end
  end

  if paired and
       (origin != janny or token in ["", "disabled"] or fairbooru_base_path != "" or
          System.get_env("FAIRBOORU_SIGN_IN_ONLY", "false") != "false") do
    raise "Art lead access requires the approved Janny origin and token."
  end

  config :philomena,
    archive_origin: archive_origin,
    art_leads: paired and art_access == "false",
    art_access: art_access == "true"

  if art_access == "true" do
    unless paired and relay == "smtp-relay.gmail.com" and System.get_env("SMTP_PORT") == "587" and
             System.get_env("MAILER_ADDRESS") == "fairbooru@snowpity.org" and
             is_nil(System.get_env("SMTP_USERNAME")) and is_nil(System.get_env("SMTP_PASSWORD")) do
      raise "Art access requires the verified storage, Janny and relay settings."
    end

    config :philomena, Philomena.Mailer, adapter: Philomena.Mailer.WorkspaceRelay
  else
    case relay |> String.downcase() |> String.trim_trailing(".") do
      "smtp-relay.gmail.com" ->
        raise "The Workspace relay requires an explicit opt-in."

      "mail.invalid" ->
        config :philomena, Philomena.Mailer, adapter: Swoosh.Adapters.Mua, relay: "mail.invalid"

      _ ->
        config :philomena, Philomena.Mailer,
          adapter: Swoosh.Adapters.Mua,
          relay: relay,
          port: String.to_integer(System.get_env("SMTP_PORT", "587")),
          auth: [
            username: System.fetch_env!("SMTP_USERNAME"),
            password: System.fetch_env!("SMTP_PASSWORD")
          ],
          ssl: [middlebox_comp_mode: false]
    end
  end

  # Production endpoint config
  {:ok, ip} = :inet.parse_address(System.get_env("APP_IP", "127.0.0.1") |> String.to_charlist())

  %URI{scheme: scheme, host: host, port: port, path: app_origin_path} =
    URI.parse(archive_origin)

  if scheme != "https" or is_nil(host) or host == "" or app_origin_path not in [nil, "", "/"] do
    raise "APP_ORIGIN must contain only the external origin; configure FAIRBOORU_BASE_PATH separately."
  end

  # Both target environments run releases built with MIX_ENV=prod.
  object_prefix =
    case host do
      "dev.fairbooru.org" -> "fairbooru-dev"
      "fairbooru.org" -> "fairbooru-prod"
      _ -> nil
    end

  if System.get_env("FAIRBOORU_OBJECT_PREFIX") != object_prefix do
    raise "FAIRBOORU_OBJECT_PREFIX must match the deployment origin."
  end

  config :philomena, :s3_object_prefix, object_prefix

  google_redirect_uri = System.get_env("GOOGLE_WORKSPACE_REDIRECT_URI")
  expected_callback_path = fairbooru_base_path <> "/auth/google/callback"

  if is_binary(google_redirect_uri) and google_redirect_uri != "" do
    case URI.parse(google_redirect_uri) do
      %URI{
        scheme: "https",
        host: ^host,
        port: ^port,
        path: ^expected_callback_path,
        userinfo: nil,
        query: nil,
        fragment: nil
      }
      when is_binary(host) and host != "" ->
        :ok

      _ ->
        raise "GOOGLE_WORKSPACE_REDIRECT_URI must be HTTPS and include the configured base path."
    end
  end

  config :philomena, PhilomenaWeb.Endpoint,
    http: [ip: ip, port: System.fetch_env!("PORT")],
    url: [host: host, scheme: scheme, port: port],
    secret_key_base: System.fetch_env!("SECRET_KEY_BASE"),
    server: not is_nil(System.get_env("START_ENDPOINT"))
else
  # Don't send email in development; test uses Swoosh.Adapters.Test
  # (config/test.exs)
  if config_env() == :dev do
    config :philomena,
      archive_origin: System.get_env("APP_ORIGIN", "http://localhost:8080"),
      art_access: false

    config :philomena, Philomena.Mailer, adapter: Swoosh.Adapters.Local
  end

  # Use this to debug slime templates
  # config :slime, :keep_lines, true
end
