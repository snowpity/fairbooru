defmodule Philomena.Release.DevelopmentStorage do
  @moduledoc false

  alias ExAws.S3
  alias PhilomenaMedia.{ArchiveObject, ObjectKey}

  @bucket "fairbooru"
  # One opaque black pixel. Read the PNG signature and payload in separate ranges.
  @png Base.decode64!(
         "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAA" <>
           "C0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
       )
  @size byte_size(@png)

  @spec verify!() :: :ok
  def verify! do
    options = Application.get_env(:philomena, :s3_primary_options, [])
    check!("target validation", fn -> development?(options) end)

    check!("startup", fn ->
      match?({:ok, _}, Application.ensure_all_started(:req)) and
        match?({:ok, _}, Application.ensure_all_started(:ex_aws_s3))
    end)

    id = Base.encode16(:crypto.strong_rand_bytes(24), case: :lower)
    logical = "images/storage-probe/#{id}/full.png"
    key = ObjectKey.resolve!(logical)
    check!("key validation", fn -> key == "fairbooru-dev/" <> logical end)

    # Objects replicates writes and logs failures instead of returning them.
    # Use the same signed operations against only the guarded origin here.
    check!("initial absence", fn -> absent?(key, options) end)

    try do
      check!("upload", fn ->
        op = S3.put_object(@bucket, key, @png, content_type: "image/png")
        match?({:ok, %{status_code: 200}}, request(op, options))
      end)

      check!("archive read", fn -> read_back?(logical) end)
    after
      # Even a lost upload response can leave the object behind.
      check!("cleanup", fn ->
        result = request(S3.delete_object(@bucket, key), options)

        match?({:ok, %{status_code: code}} when code in [200, 204], result) and
          absent?(key, options)
      end)
    end
  end

  defp development?(options) do
    System.get_env("APP_ORIGIN") == "https://dev.fairbooru.org" and
      Application.get_env(:philomena, :s3_object_prefix) == "fairbooru-dev" and
      Application.get_env(:philomena, :s3_primary_bucket) == @bucket and
      options[:host] == "store" and options[:port] == "8080" and options[:scheme] == "http" and
      options[:region] == "us-east-1" and
      is_binary(options[:access_key_id]) and options[:access_key_id] != "" and
      is_binary(options[:secret_access_key]) and options[:secret_access_key] != ""
  end

  defp read_back?(logical) do
    with {:ok, %{size: @size} = object} <- ArchiveObject.stat(logical),
         {:ok, signature, 8} <- ArchiveObject.read(object, 0, 7),
         {:ok, payload, @size} <- ArchiveObject.read(object, 8, @size - 1) do
      signature <> payload == @png
    else
      _ -> false
    end
  end

  defp absent?(key, options) do
    match?({:error, {:http_error, 404, _}}, request(S3.head_object(@bucket, key), options))
  end

  defp request(operation, options) do
    options =
      Keyword.merge(options,
        http_client: ArchiveObject.HTTP,
        retries: [max_attempts: 1, base_backoff_in_ms: 10, max_backoff_in_ms: 10]
      )

    ExAws.request(operation, options)
  end

  # Never include signed requests, object keys or provider responses in release logs.
  defp check!(stage, check) do
    passed =
      try do
        check.()
      catch
        _, _ -> false
      end

    unless passed == true do
      raise "Development storage check failed during #{stage}."
    end

    :ok
  end
end
