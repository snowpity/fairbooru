defmodule PhilomenaWeb.ArchiveMediaController do
  use PhilomenaWeb, :controller

  alias Philomena.Archive
  alias Philomena.Attribution.Actor
  alias PhilomenaMedia.ArchiveObject
  alias PhilomenaWeb.{ArchiveMediaPath, ArchiveMediaRange}

  defp media_headers(conn) do
    conn
    |> put_resp_header("cache-control", "private, no-store")
    |> put_resp_header("cross-origin-resource-policy", "same-origin")
    |> put_resp_header("x-content-type-options", "nosniff")
    |> put_resp_header("content-security-policy", "sandbox; default-src 'none'")
  end

  def download(conn, %{"id" => id}) do
    download_image(conn, Archive.fetch(conn.assigns.actor, id))
  end

  def download_image(conn, result) do
    conn = media_headers(conn)

    with method when method in ["GET", "HEAD"] <- conn.private[:archive_media_method],
         {:ok, image} <- result do
      %{year: y, month: m, day: d} = image.created_at

      request = %{
        date: Enum.map([y, m, d], &Integer.to_string/1),
        leaf: "full.#{image.image_format}",
        download: true
      }

      serve(conn, image, request, method)
    else
      _ -> send_resp(conn, 404, "")
    end
  end

  def show(conn, %{"path" => segments}) do
    conn = media_headers(conn)

    with method when method in ["GET", "HEAD"] <- conn.private[:archive_media_method],
         %Actor{} = actor <- conn.assigns[:actor],
         {:ok, request} <- ArchiveMediaPath.parse(segments),
         {:ok, image} <- Archive.fetch(actor, request.id) do
      serve(conn, image, request, method)
    else
      _ -> send_resp(conn, 404, "")
    end
  end

  defp serve(conn, image, request, method) do
    with {:ok, media} <- ArchiveMediaPath.resolve(request, image),
         {:ok, object} <- ArchiveObject.stat(media.key) do
      case ArchiveMediaRange.select(conn, method, object.size) do
        :unsatisfiable ->
          conn
          |> put_resp_header("accept-ranges", "bytes")
          |> put_resp_header("content-range", "bytes */#{object.size}")
          |> send_resp(416, "")

        interval ->
          deliver(conn, media, object, method, interval)
      end
    else
      {:error, :unavailable} -> unavailable(conn)
      _ -> send_resp(conn, 404, "")
    end
  end

  defp unavailable(conn) do
    conn
    |> put_resp_header("retry-after", "5")
    |> send_resp(503, "")
  end

  # The body is a validated media representation; SVG is attachment-only with
  # nosniff and a sandbox policy before these bytes are sent.
  # sobelow_skip ["XSS.SendResp"]
  defp deliver(conn, media, object, method, {status, first, last}) do
    response =
      conn
      |> put_resp_header("content-type", media.type)
      |> put_resp_header("content-encoding", "identity")
      |> put_resp_header("content-disposition", media.disposition)
      |> put_resp_header("accept-ranges", "bytes")
      |> put_range(status, first, last, object.size)

    if method == "HEAD" or object.size == 0 do
      response |> put_resp_header("content-length", "#{object.size}") |> send_resp(status, "")
    else
      case ArchiveObject.read(object, first, last) do
        {:ok, bytes, next} when next > last ->
          response
          |> put_resp_header("content-length", Integer.to_string(byte_size(bytes)))
          |> send_resp(status, bytes)

        {:ok, bytes, next} ->
          response |> send_chunked(status) |> stream(bytes, object, next, last)

        {:error, :unavailable} ->
          unavailable(conn)

        :error ->
          send_resp(conn, 404, "")
      end
    end
  end

  defp put_range(conn, 206, first, last, size),
    do: put_resp_header(conn, "content-range", "bytes #{first}-#{last}/#{size}")

  defp put_range(conn, 200, _, _, _), do: conn

  defp stream(conn, bytes, object, next, last) do
    case chunk(conn, bytes) do
      {:ok, conn} when next > last ->
        conn

      {:ok, conn} ->
        case ArchiveObject.read(object, next, last) do
          {:ok, bytes, next} -> stream(conn, bytes, object, next, last)
          _ -> raise "archive origin changed or failed during transfer"
        end

      {:error, _disconnected} ->
        conn
    end
  end
end
