# Only inside the disposable service created by development-storage-test.sh.
alias PhilomenaMedia.Objects

{:ok, _} = Application.ensure_all_started(:briefly)
Application.put_env(:philomena, :s3_object_prefix, "fairbooru-dev")
Application.delete_env(:philomena, :archive_media_req_options)
Application.put_env(:ex_aws, :http_client, ExAws.Request.Req)
:ok = Philomena.Release.verify_development_storage()

key = "images/ci/full.png"
input = "test/support/fixtures/files/upload-test.png"
output = "/tmp/download.png"
:ok = Objects.upload(key, input)
:ok = Objects.download_file(key, output)
true = File.read!(input) == File.read!(output)
:ok = Objects.delete(key)

{:error, {:http_error, 404, _}} =
  ExAws.S3.head_object("fairbooru", PhilomenaMedia.ObjectKey.resolve!(key))
  |> ExAws.request(Application.fetch_env!(:philomena, :s3_primary_options))

# A synthetic payload larger than both the RPC frame and a multipart part.
# Exercise the actual MIME client, signed multipart upload and streaming read.
large = "/tmp/multi-part.bin"
chunk = :binary.copy(<<0, 1, 2, 255>>, 262_144)

File.open!(large, [:write, :binary], fn file ->
  for _ <- 1..9, do: :ok = IO.binwrite(file, chunk)
  :ok = IO.binwrite(file, "last partial chunk")
end)

:ok = Objects.upload(key, large)
:ok = Objects.download_file(key, output)
true = PhilomenaMedia.Sha512.file(large) == PhilomenaMedia.Sha512.file(output)
:ok = Objects.delete(key)

# Evaluate release configuration in this disposable disk 3 fixture. Loading
# configuration must never connect to Janny or submit a message to the relay.
System.delete_env("GOOGLE_WORKSPACE_REDIRECT_URI")
System.delete_env("SMTP_USERNAME")
System.delete_env("SMTP_PASSWORD")

System.put_env(%{
  "PORT" => "4000",
  "SECRET_KEY_BASE" => String.duplicate("a", 64),
  "SMTP_RELAY" => "mail.invalid",
  "SMTP_PORT" => "587",
  "MAILER_ADDRESS" => "fairbooru@snowpity.org",
  "FAIRBOORU_JANNY_ORIGIN" => "https://janny-tools-aqajdeb9cyhueydv.eastus-01.azurewebsites.net",
  "FAIRBOORU_JANNY_TOKEN" => "synthetic-janny-token"
})

read_release = fn -> Config.Reader.read!("config/runtime.exs", env: :prod)[:philomena] end
storage = Config.Reader.read!("config/runtime.exs", env: :prod)[:ex_aws]
30_000 = storage[:req_opts][:finch][:conn_max_idle_time]
staged = read_release.()
false = staged[:art_access]
true = staged[:art_leads]
"mail.invalid" = staged[Philomena.Mailer][:relay]

System.put_env(%{
  "FAIRBOORU_ART_ACCESS" => "true",
  "FAIRBOORU_WORKSPACE_RELAY" => "true",
  "SMTP_RELAY" => "smtp-relay.gmail.com"
})

config = read_release.()
true = config[:art_access]
false = config[:art_leads]
"https://dev.fairbooru.org" = config[:archive_origin]
Philomena.Mailer.WorkspaceRelay = config[Philomena.Mailer][:adapter]
nil = config[Philomena.Mailer][:auth]

System.put_env("SMTP_PASSWORD", "synthetic-password")

try do
  read_release.()
  raise "The IP-authorized relay accepted an SMTP password"
rescue
  error in RuntimeError ->
    true = String.starts_with?(error.message, "Art access requires")
end
