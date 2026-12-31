defmodule PhilomenaMedia.ArchiveObject do
  @moduledoc """
  Bounded, version-consistent reads from the private primary S3 origin. Never
  retry a media request against a public endpoint or a possibly stale replica.
  """
  alias ExAws.S3
  alias PhilomenaMedia.ArchiveObject.HTTP
  alias PhilomenaMedia.ObjectKey

  def stat(key) do
    with {:ok, physical_key} <- ObjectKey.resolve(key),
         op = S3.head_object(bucket(), physical_key),
         {:ok, %{status_code: 200, headers: headers}} <- request(op),
         true <- header(headers, "content-encoding") in [nil, "identity"],
         length when is_binary(length) <- header(headers, "content-length"),
         true <- Regex.match?(~r/\A[0-9]{1,19}\z/, length),
         etag when is_binary(etag) and etag != "" <- header(headers, "etag") do
      {:ok, %{key: key, size: String.to_integer(length), etag: etag}}
    else
      {:error, {:http_error, 503, _}} -> {:error, :unavailable}
      _ -> :error
    end
  end

  def read(object, first, last) do
    stop = min(first + HTTP.limit() - 1, last)
    range = "bytes=#{first}-#{stop}"

    with {:ok, key} <- ObjectKey.resolve(object.key),
         op = S3.get_object(bucket(), key, range: range, if_match: object.etag),
         {:ok, %{status_code: 206, headers: headers, body: body}} <- request(op),
         true <- header(headers, "content-range") == "bytes #{first}-#{stop}/#{object.size}",
         true <- header(headers, "etag") == object.etag,
         true <- byte_size(body) == stop - first + 1 do
      {:ok, body, stop + 1}
    else
      {:error, {:http_error, 503, _}} -> {:error, :unavailable}
      _ -> :error
    end
  end

  defp bucket, do: Application.fetch_env!(:philomena, :s3_primary_bucket)

  defp request(op) do
    options =
      :philomena
      |> Application.fetch_env!(:s3_primary_options)
      |> Keyword.merge(
        http_client: HTTP,
        http_opts: [archive_read: true],
        debug_requests: false,
        retries: [max_attempts: 1, base_backoff_in_ms: 10, max_backoff_in_ms: 10]
      )

    ExAws.request(op, options)
  end

  defp header(headers, name) do
    Enum.find_value(headers, fn {key, value} -> if String.downcase(key) == name, do: value end)
  end
end
