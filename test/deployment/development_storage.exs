# Only inside the disposable service created by development-storage-test.sh.
alias PhilomenaMedia.Objects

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
