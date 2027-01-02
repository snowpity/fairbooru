defmodule PhilomenaMedia.Analyzers.WebImage do
  @moduledoc false

  alias PhilomenaMedia.Analyzers.{Analyzer, Result}
  alias PhilomenaMedia.Remote

  @behaviour Analyzer

  # Bound the decoded animation before the worker materializes its frames.
  @max_frames 1024
  @max_pixels 256_000_000

  # The caller supplies a staged server path, never the user's filename.
  # sobelow_skip ["Traversal.FileModule"]
  @impl true
  def analyze(path) do
    with {:ok, %{size: size}} <- File.stat(path),
         {:ok, {format, frames, duration}} <-
           File.open(path, [:read, :binary, :raw], &header(&1, size)),
         {output, 0} <-
           Remote.cmd("magick", decode_args(path) ++ ["-format", "%m %W %H\n", "info:"]),
         [first | _] = lines <- String.split(output, "\n", trim: true),
         true <- length(lines) == frames,
         [^format, width, height] <- String.split(first) do
      ext = String.downcase(format)

      %Result{
        extension: ext,
        mime_type: "image/" <> ext,
        dimensions: {String.to_integer(width), String.to_integer(height)},
        animated?: frames > 1,
        duration: duration
      }
    else
      _ -> %Result{}
    end
  end

  def decode_args(path) do
    [
      "-limit",
      "list-length",
      Integer.to_string(@max_frames),
      "-regard-warnings",
      path,
      "-auto-orient"
    ]
  end

  defp header(io, size) do
    case :file.pread(io, 0, 30) do
      {:ok, <<"RIFF", n::little-32, "WEBP", rest::binary>>} when n + 8 == size ->
        webp(io, rest, size)

      {:ok, <<n::32, "ftyp", _::binary>>} when n in 16..4096 and n <= size ->
        avif(io, n)

      _ ->
        :error
    end
  end

  # Some decoders silently return the poster of an AVIF sequence. Reject the
  # sequence brands even when the primary item looks like a standalone image.
  defp avif(io, n) do
    with {:ok, <<major::binary-4, _version::32, compatible::binary>>} <- :file.pread(io, 8, n - 8),
         0 <- rem(byte_size(compatible), 4) do
      brands = [major | for(<<brand::binary-4 <- compatible>>, do: brand)]

      if "avif" in brands and "avis" not in brands and "msf1" not in brands,
        do: {"AVIF", 1, 0.0},
        else: :error
    else
      _ -> :error
    end
  end

  defp webp(io, <<"VP8X", 10::little-32, _::6, 1::1, _::25, w::little-24, h::little-24>>, size) do
    frames = min(@max_frames, div(@max_pixels, (w + 1) * (h + 1)))
    animation(io, 30, size, {frames, 4}, 0, 0)
  end

  defp webp(_io, _header, _size), do: {"WEBP", 1, 0.0}

  # ANMF stores milliseconds. ImageMagick rounds to centiseconds, which can
  # accumulate seconds of drift. Only read chunk headers, never frame payloads.
  defp animation(_io, size, size, _limit, count, ms) when count > 0,
    do: {"WEBP", count, ms / 1000}

  defp animation(io, offset, size, {limit, metadata} = budget, count, ms) do
    with {:ok, <<name::binary-4, n::little-32, data::binary>>} <- :file.pread(io, offset, 24),
         next = offset + 8 + n + rem(n, 2),
         true <- next <= size do
      case {name, data} do
        {"ANMF", <<_::96, delay::little-24, _::8>>} when n >= 16 and count < limit ->
          animation(io, next, size, budget, count + 1, ms + delay)

        {chunk, _} when chunk in ["ANIM", "EXIF", "ICCP", "XMP "] and metadata > 0 ->
          animation(io, next, size, {limit, metadata - 1}, count, ms)

        _ ->
          :error
      end
    else
      _ -> :error
    end
  end
end
