defmodule PhilomenaMedia.Objects.Multipart do
  @moduledoc false

  alias ExAws.S3
  alias ExAws.S3.Upload
  require Logger

  # Keep ordinary artwork and its thumbnails on a single PUT. For larger
  # originals, send just one signed part at a time per backend to limit both
  # memory pressure and the number of concurrent requests to R2.
  @part_size 8 * 1024 * 1024
  def part_size, do: @part_size

  def upload(backend, key, path, size, mime) do
    config = ExAws.Config.new(:s3, backend.config_overrides)

    operation =
      path
      |> Upload.stream_file(chunk_size: @part_size)
      |> S3.upload(backend.bucket, key, content_type: mime)

    case Upload.initialize(operation, config) do
      {:ok, %{upload_id: id} = upload} when is_binary(id) and id != "" ->
        transfer(upload, config, size)

      _ ->
        :error
    end
  end

  defp transfer(upload, config, size) do
    with {:ok, parts, ^size} <- send_parts(upload, config),
         # S3 may report a completion error in the XML body of an HTTP 200.
         {:ok, %{body: %{etag: etag}}} when is_binary(etag) and etag != "" <-
           Upload.complete(parts, upload, config) do
      {:ok, :uploaded}
    else
      _ -> abort(upload, config)
    end
  rescue
    # A file read failure or malformed storage response also needs cleanup.
    _ -> abort(upload, config)
  end

  defp send_parts(upload, config) do
    upload.src
    |> Stream.with_index(1)
    |> Enum.reduce_while({:ok, [], 0}, fn {bytes, index} = part, {:ok, parts, total} ->
      case Upload.upload_chunk(part, upload, config) do
        {^index, etag} when is_binary(etag) and etag != "" ->
          {:cont, {:ok, [{index, etag} | parts], total + byte_size(bytes)}}

        _ ->
          {:halt, :error}
      end
    end)
  end

  defp abort(upload, config) do
    operation = S3.abort_multipart_upload(upload.bucket, upload.path, upload.upload_id)

    unless match?({:ok, _}, ExAws.request(operation, config)) do
      Logger.warning("Failed to abort incomplete object upload")
    end

    :error
  end
end
