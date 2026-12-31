defmodule PhilomenaMedia.Objects do
  @moduledoc """
  Replication wrapper for object storage backends.

  While cloud services can be an inexpensive way to access large amounts of storage, they
  are inherently less available than local file-based storage. For this reason, it is generally
  recommended to maintain a secondary storage provider, such as in the
  [3-2-1 backup strategy](https://www.backblaze.com/blog/the-3-2-1-backup-strategy/).

  Functions in this module replicate operations on both the primary and secondary storage
  providers. Alternatively, a mode with only a primary storage provider is supported.

  This module assumes storage endpoints are S3-compatible and can be communicated with via the
  `m:ExAws` module. This does not preclude the usage of local file-based storage, which can be
  accomplished with the [`s3proxy` project](https://github.com/gaul/s3proxy). The development
  repository provides an example of `s3proxy` in use.

  Bucket names should be set with configuration on `s3_primary_bucket` and `s3_secondary_bucket`.
  If `s3_secondary_bucket` is not set, then only the primary will be used. However, the primary
  bucket name must always be set.

  These are read from environment variables at runtime by Philomena.

      # S3/Object store config
      config :philomena, :s3_primary_bucket, System.fetch_env!("S3_BUCKET")
      config :philomena, :s3_secondary_bucket, System.get_env("ALT_S3_BUCKET")

  Additional options (e.g. controlling the remote endpoint used) may be set with
  `s3_primary_options` and `s3_secondary_options` keys. This allows you to use a provider other
  than AWS, like [Cloudflare R2](https://developers.cloudflare.com/r2/).

  These are read from environment variables at runtime by Philomena.

      config :philomena, :s3_primary_options,
        region: System.get_env("S3_REGION", "us-east-1"),
        scheme: System.fetch_env!("S3_SCHEME"),
        host: System.fetch_env!("S3_HOST"),
        port: System.fetch_env!("S3_PORT"),
        access_key_id: System.fetch_env!("AWS_ACCESS_KEY_ID"),
        secret_access_key: System.fetch_env!("AWS_SECRET_ACCESS_KEY"),
        http_opts: [timeout: 180_000, recv_timeout: 180_000]

  """
  alias PhilomenaMedia.Mime
  alias PhilomenaMedia.ObjectKey
  alias PhilomenaMedia.Objects.Multipart
  alias ExAws.S3
  require Logger

  @type key :: String.t()
  @typep operation_fn :: (... -> ExAws.Operation.S3.t())

  @doc """
  Creates S3 buckets for all configured storage backends.
  """
  @spec create_buckets() :: :ok
  def create_buckets do
    replicate_request(&ExAws.S3.put_bucket/2, &[&1[:bucket], &1[:config_overrides][:region]])
  end

  @doc """
  Fetch a key from the storage backend and write it into the destination path.

  ## Example

      key = "2024/1/1/5/full.png"
      Objects.download_file(key, file_path)

  """
  @spec download_file(key(), Path.t()) :: :ok
  def download_file(key, file_path) do
    download_object(ObjectKey.resolve!(key), file_path)
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp download_object(key, file_path) do
    # Each Req attempt opens the stream in truncate mode. A partial response
    # must never be handed to the processor or prefixed to a replica retry.
    staged = Briefly.create!()

    try do
      if Enum.any?(backends(), &download_from(&1, key, staged)) do
        case File.rename(staged, file_path) do
          :ok -> :ok
          {:error, :exdev} -> File.cp!(staged, file_path)
          {:error, reason} -> raise File.Error, reason: reason, action: "move", path: file_path
        end
      else
        raise "Object download failed on every storage backend"
      end
    after
      File.rm(staged)
    end
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp download_from(opts, key, staged) do
    stream = File.stream!(staged)
    http_opts = [into: stream, compressed: false, redirect: false]

    options =
      Keyword.update(opts.config_overrides, :http_opts, http_opts, &Keyword.merge(&1, http_opts))

    case request(&S3.get_object/2, [opts.bucket, key], %{opts | config_overrides: options}) do
      {:ok, %{status_code: 200, headers: headers, body: body}} ->
        # Alternative ExAws clients may return bytes instead of a collectable.
        if is_binary(body), do: File.write!(staged, body)
        size = Integer.to_string(File.stat!(staged).size)

        (body == stream or is_binary(body)) and
          Enum.all?(headers, fn {name, value} ->
            case String.downcase(name) do
              "content-length" -> value == size
              "content-encoding" -> value == "identity"
              _ -> true
            end
          end)

      _ ->
        false
    end
  end

  @doc """
  Upload a file from the given path, using bounded parts for large originals.

  ## Example

      key = "2024/1/1/5/full.png"
      Objects.put(key, file_path)

  """
  @spec put(key(), Path.t()) :: :ok
  def put(key, file_path) do
    put_object(ObjectKey.resolve!(key), file_path, :any)
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp put_object(key, file_path, required) do
    {_, mime} = Mime.file(file_path)
    size = File.stat!(file_path).size

    if size > Multipart.part_size() do
      replicate_request(:put_object, &Multipart.upload(&1, key, file_path, size, mime), required)
    else
      contents = File.read!(file_path)

      replicate_request(
        &S3.put_object/4,
        &[&1[:bucket], key, contents, [content_type: mime]],
        required
      )
    end
  end

  @doc """
  Upload a file from the given path to storage.

  ## Example

      key = "2024/1/1/5/full.png"
      Objects.upload(key, file_path)

  """
  @spec upload(key(), Path.t()) :: :ok
  def upload(key, file_path), do: put(key, file_path)

  @doc """
  Copies a key, raising unless every configured destination confirms the write.

  > #### Warning {: .warning}
  >
  > `copy/2` does not use the `PutObjectCopy` S3 request. It downloads the file and uploads it again.
  > This may use more disk space than expected if the file is large.

  ## Example

      source_key = "2024/1/1/5/full.png"
      dest_key = "2024/1/1/5-a5323e542e0f/full.png"
      Objects.copy(source_key, dest_key)

  """
  @spec copy(key(), key()) :: :ok
  def copy(source_key, dest_key) do
    # Validate both keys before downloading. A successful copy authorizes
    # deleting the source on every backend, so a partial write must fail.
    source = ObjectKey.resolve!(source_key)
    destination = ObjectKey.resolve!(dest_key)
    file_path = Briefly.create!()
    download_object(source, file_path)
    put_object(destination, file_path, :all)
  end

  @doc """
  Removes the key from storage.

  ## Example

      key = "2024/1/1/5/full.png"
      Objects.delete(key)

  """
  @spec delete(key()) :: :ok
  def delete(key) do
    key = ObjectKey.resolve!(key)
    replicate_request(&S3.delete_object/2, &[&1[:bucket], key])
  end

  @doc """
  Removes all given keys from storage.

  ## Example

      keys = [
        "2024/1/1/5/full.png",
        "2024/1/1/5/small.png",
        "2024/1/1/5/thumb.png",
        "2024/1/1/5/thumb_tiny.png"
      ]
      Objects.delete_multiple(keys)

  """
  @spec delete_multiple([key()]) :: :ok
  def delete_multiple(keys) do
    keys = Enum.map(keys, &ObjectKey.resolve!/1)
    replicate_request(&S3.delete_multiple_objects/2, &[&1[:bucket], keys])
  end

  # Keep object keys and payloads out of logs, including hidden paths.
  @spec request(operation_fn(), [term()], map()) :: term()
  defp request(operation, args, opts) do
    {:name, operation_name} = Function.info(operation, :name)

    Logger.debug("S3.#{operation_name}")

    operation
    |> apply(args)
    |> ExAws.request(opts[:config_overrides])
    |> case do
      {:ok, output} ->
        {:ok, output}

      # Backend bodies may echo signed request data.
      {:error, {:http_error, status_code, _} = err} when is_integer(status_code) ->
        Logger.warning("S3.#{operation_name} failed (HTTP #{status_code})")
        {:error, err}

      # This is a less likely generic case of an error like connection timeout
      {:error, err} ->
        Logger.warning("S3.#{operation_name} failed")
        {:error, err}
    end
  end

  # Run the S3 request across the primary and replica backends. This is only
  # useful for mutating operations that need to write the new changes to both
  # destinations. A total write failure must reach the uploader's retry loop
  # before it queues processing or releases the temporary file.
  @spec replicate_request(operation_fn() | atom(), (map() -> term()), :all | :any) :: :ok
  defp replicate_request(operation, args, required \\ :any)

  defp replicate_request(operation, args, required) when is_function(operation) do
    {:name, operation_name} = Function.info(operation, :name)
    replicate_request(operation_name, &request(operation, args.(&1), &1), required)
  end

  defp replicate_request(operation_name, send_request, required) do
    backends = backends()

    total_err =
      backends
      |> Task.async_stream(send_request, timeout: :infinity)
      |> Enum.filter(&(not match?({:ok, {:ok, _}}, &1)))
      |> Enum.count()

    cond do
      required == :all and total_err > 0 ->
        raise "Object copy failed on a storage backend"

      operation_name == :put_object and total_err == length(backends) ->
        raise "Object upload failed on every storage backend"

      total_err > 0 and total_err == length(backends) ->
        Logger.error("S3.#{operation_name} failed for all (#{total_err}) backends")

      total_err > 0 ->
        Logger.warning("S3.#{operation_name} failed for #{total_err} backends")

      true ->
        :ok
    end
  end

  defp backends do
    primary_opts() ++ replica_opts()
  end

  defp primary_opts do
    [
      %{
        config_overrides: Application.fetch_env!(:philomena, :s3_primary_options),
        bucket: Application.fetch_env!(:philomena, :s3_primary_bucket)
      }
    ]
  end

  defp replica_opts do
    replica_bucket = Application.get_env(:philomena, :s3_secondary_bucket)

    if not is_nil(replica_bucket) do
      [
        %{
          config_overrides: Application.fetch_env!(:philomena, :s3_secondary_options),
          bucket: replica_bucket
        }
      ]
    else
      []
    end
  end
end
