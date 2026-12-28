defmodule PhilomenaProxy.Booru do
  @moduledoc """
  Import a single anonymously visible Philomena post. The pasted URL supplies
  only the numeric ID. Each provider owns its site and CDN URL grammar.
  """

  alias PhilomenaMedia.Upload
  alias PhilomenaProxy.Booru.HTTP

  @post ~r"\Ahttps://(?:www\.)?derpibooru\.org/(?:images/)?([1-9][0-9]{0,9})/?(?:[?#][^\s]*)?\z"i
  @asset ~r"\Ahttps://derpicdn\.net/img/(view/)?[0-9]{4}/[0-9]{1,2}/[0-9]{1,2}/([1-9][0-9]{0,9})(/full|/thumb|/rendered)?\.(png|jpe?g|gif|webm)\z"
  @mimes %{
    "png" => "image/png",
    "jpg" => "image/jpeg",
    "jpeg" => "image/jpeg",
    "gif" => "image/gif",
    "webm" => "video/webm"
  }
  @max_id 2_147_483_647
  @max_file 131_072_000

  @spec parse(term()) :: {:ok, pos_integer()} | {:error, :invalid_url}
  def parse(url) when is_binary(url) and byte_size(url) <= 4096 do
    with [_, number] <- Regex.run(@post, String.trim(url)),
         id when id <= @max_id <- String.to_integer(number) do
      {:ok, id}
    else
      _ -> {:error, :invalid_url}
    end
  end

  def parse(_), do: {:error, :invalid_url}

  @doc "Use refresh: true to recheck availability and version before importing."
  @spec fetch(pos_integer(), keyword()) :: {:ok, map()} | {:error, atom()}
  def fetch(id, options \\ [])

  def fetch(id, options) when is_integer(id) and id in 1..@max_id do
    url = "https://derpibooru.org/api/v1/json/images/#{id}"

    with {:ok, data} <-
           HTTP.get(url, "application/json", 1_048_576, Keyword.get(options, :refresh, false)) do
      case JSON.decode(data) do
        {:ok, %{"image" => %{"id" => ^id} = image}} ->
          with :ok <- ready(image), do: normalize(image)

        _ ->
          {:error, :invalid_response}
      end
    end
  end

  def fetch(_, _), do: {:error, :invalid_url}

  defp ready(image) do
    cond do
      image["duplicate_of"] -> {:error, :merged}
      image["hidden_from_users"] != false or image["spoilered"] != false -> {:error, :unavailable}
      image["deletion_reason"] -> {:error, :unavailable}
      image["processed"] != true or image["thumbnails_generated"] != true -> {:error, :not_ready}
      is_integer(image["size"]) and image["size"] > @max_file -> {:error, :too_large}
      true -> :ok
    end
  end

  defp normalize(
         %{
           "id" => id,
           "tags" => tags,
           "width" => width,
           "height" => height,
           "representations" => %{"full" => full, "thumb" => thumb}
         } = image
       )
       when is_integer(width) and width > 0 and is_integer(height) and height > 0 do
    description = image["description"] || ""
    sources = sources(image)

    with true <- strings?(tags) and strings?(sources) and is_binary(description),
         {:ok, format} <- asset(full, id, :full),
         :ok <- matching_format(image["format"], format),
         {:ok, _} <- asset(thumb, id, :thumb) do
      post = %{
        id: id,
        provider: "derpibooru",
        post_url: "https://derpibooru.org/images/#{id}",
        tags: Enum.sort(tags),
        description: description,
        source_urls: sources,
        full_url: full,
        thumbnail_url: still(thumb),
        width: width,
        height: height,
        format: format
      }

      snapshot = {post, image["sha512_hash"], image["orig_sha512_hash"], image["size"]}

      version =
        :crypto.hash(:sha256, :erlang.term_to_binary(snapshot))
        |> Base.url_encode64(padding: false)

      {:ok, Map.put(post, :version, version)}
    else
      false -> {:error, :invalid_response}
      error -> error
    end
  end

  defp normalize(_), do: {:error, :invalid_response}

  defp strings?(values), do: is_list(values) and Enum.all?(values, &is_binary/1)

  defp sources(%{"source_urls" => [_ | _] = urls}), do: Enum.uniq(urls)
  defp sources(%{"source_url" => url}) when url not in [nil, ""], do: [url]
  defp sources(_), do: []

  # Philomena's public representation for SVG submissions is a rendered PNG.
  defp matching_format("svg", "png"), do: :ok

  defp matching_format(source, format) do
    if @mimes[source] == @mimes[format], do: :ok, else: {:error, :unsupported}
  end

  # A small image's thumb may point at its full representation.
  defp asset(url, id, kind)
       when is_binary(url) and byte_size(url) <= 255 and is_integer(id) and id in 1..@max_id do
    number = Integer.to_string(id)

    case Regex.run(@asset, url) do
      [_, "view/", ^number, "", format] -> {:ok, format}
      [_, "", ^number, "/full", format] -> {:ok, format}
      [_, "", ^number, "/thumb", format] when kind == :thumb -> {:ok, format}
      [_, "", ^number, "/rendered", "png"] when kind == :thumb -> {:ok, "png"}
      _ -> {:error, :unsupported}
    end
  end

  defp asset(_, _, _), do: {:error, :invalid_response}

  # WebM previews have a GIF thumbnail or a rendered PNG for very small clips.
  defp still(url) do
    url
    |> String.replace_suffix("/thumb.webm", "/thumb.gif")
    |> String.replace_suffix("/full.webm", "/rendered.png")
  end

  @spec thumbnail(map()) :: {:ok, String.t()} | {:error, atom()}
  def thumbnail(%{id: id, thumbnail_url: url}) do
    with {:ok, format} <- asset(url, id, :thumb),
         mime = @mimes[format],
         true <- mime != "video/webm",
         {:ok, bytes} <- HTTP.get(url, mime, 2_097_152, false),
         ^mime <- signature(bytes) do
      {:ok, "data:#{mime};base64," <> Base.encode64(bytes)}
    else
      {:error, _} = error -> error
      _ -> {:error, :unsupported}
    end
  end

  @spec download(map()) :: {:ok, Upload.t()} | {:error, atom()}
  # sobelow_skip ["Traversal.FileModule"]
  def download(%{id: id, full_url: url}) do
    with {:ok, format} <- asset(url, id, :full) do
      # Plug tracks this path until Images hands it to the upload worker.
      path = Plug.Upload.random_file!("booru")
      mime = @mimes[format]

      case File.open(path, [:read, :write, :binary, :raw], &stream(&1, url, mime)) do
        {:ok, :ok} -> {:ok, %Upload{path: path, filename: "derpibooru-#{id}.#{format}"}}
        {:ok, {:error, _} = error} -> error
        {:error, _} -> {:error, :unavailable}
      end
    end
  end

  defp stream(file, url, mime) do
    with :ok <- HTTP.download(url, mime, @max_file, file),
         {:ok, prefix} <- :file.pread(file, 0, 12),
         ^mime <- signature(prefix) do
      :ok
    else
      {:error, _} = error -> error
      _ -> {:error, :unsupported}
    end
  end

  # Reject error pages and type mismatches before the normal upload analyzer.
  defp signature(<<137, "PNG\r\n", 26, "\n", _::binary>>), do: "image/png"
  defp signature(<<255, 216, 255, _::binary>>), do: "image/jpeg"
  defp signature(<<"GIF8", v, "a", _::binary>>) when v in [?7, ?9], do: "image/gif"
  defp signature(<<0x1A, 0x45, 0xDF, 0xA3, _::binary>>), do: "video/webm"
  defp signature(_), do: nil
end
