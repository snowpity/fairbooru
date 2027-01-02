defmodule PhilomenaMedia.Processors.WebImageTest do
  use ExUnit.Case, async: true

  alias Philomena.Images.{Image, Thumbnailer, Uploader}
  alias PhilomenaMedia.{Analyzers, Intensities, Processors, Remote, Upload}
  alias PhilomenaWeb.{ArchiveMediaPath, ImageView}

  # 130x80 synthetic fixtures. Keep the encoder out of the production worker's
  # requirements and the decoder test independent of its input filenames.
  @transparent Base.decode64!(
                 "UklGRi4AAABXRUJQVlA4TCIAAAAvgcATEA8Q8x/zH2xQGgAJQ+P/f0G7aaaI/k8ACirZHc8g"
               )
  @animated Base.decode64!(
              "UklGRpAAAABXRUJQVlA4WAoAAAACAAAAgQAATwAAQU5JTQYAAAD/////AABBTk1GLgAAAAAAAAAAAIEAAE8AAF4BAAJWUDhMFgAAAC+BwBMABxDR//6HAUgI//dLEf1PnQJBTk1GLgAAAAAAAAAAAIEAAE8AAJYAAABWUDhMFgAAAC+BwBMAB1DAiP6HAUgI//dLEf1PnQI="
            )
  @avif Base.decode64!(
          "AAAAHGZ0eXBhdmlmAAAAAG1pZjFhdmlmbWlhZgAAANZtZXRhAAAAAAAAACFoZGxyAAAAAAAAAABwaWN0AAAAAAAAAAAAAAAAAAAAACJpbG9jAAAAAERAAAEAAQAAAAAA+gABAAAAAAAAADUAAAAjaWluZgAAAAAAAQAAABVpbmZlAgAAAAABAABhdjAxAAAAAA5waXRtAAAAAAABAAAAVmlwcnAAAAA4aXBjbwAAAAxhdjFDgUBsAAAAABRpc3BlAAAAAAAAAIIAAABQAAAAEHBpeGkAAAAAAwwMDAAAABZpcG1hAAAAAAAAAAEAAQOBAgMAAAA9bWRhdBIACgpYHaBnsaAhoNwgMiUSAAOOOOEAtNt6hExM//BqaEsRhNDGPx+Q8E+6F8d+Afuzv+mQ"
        )

  test "still and animated originals survive analysis, PNG previews and duplicate checks" do
    for {bytes, ext, animated?, duration} <- [
          {@transparent, "webp", false, 0.0},
          {@animated, "webp", true, 0.5},
          {@avif, "avif", false, 0.0}
        ] do
      path = fixture(bytes)
      mime = "image/" <> ext
      assert {:ok, result} = Analyzers.analyze_path(path)
      assert result.mime_type == mime
      assert result.extension == ext
      assert result.dimensions == {130, 80}
      assert result.animated? == animated?
      assert result.duration == duration

      changeset = Uploader.analyze_upload(%Image{}, %Upload{path: path, filename: "wrong.png"})
      assert changeset.valid?
      assert changeset.changes.image_mime_type == mime
      assert changeset.changes.image_format == ext

      edits = Processors.process(result, path, thumb_tiny: {50, 50}, other: {65, 40})
      assert [{:copy, tiny, "thumb_tiny.png"}, {:copy, other, "other.png"}] = edits[:thumbnails]
      assert {:ok, %{dimensions: {50, 31}, animated?: false}} = Analyzers.analyze_path(tiny)
      assert {:ok, %{dimensions: {65, 40}}} = Analyzers.analyze_path(other)

      if bytes == @transparent,
        do: assert({"False", 0} == Remote.cmd("magick", [tiny, "-format", "%[opaque]", "info:"]))

      assert %Intensities{} = edits[:intensities]
      assert Processors.intensities(result, path) == edits[:intensities]
      refute Keyword.has_key?(edits, :replace_original)
      assert Processors.post_process(result, path) == []
      assert File.read!(path) == bytes
    end
  end

  test "preserves millisecond frame timing when the worker rounds frame delays" do
    bytes = :binary.replace(@animated, <<350::little-24>>, <<347::little-24>>)
    assert {:ok, %{duration: 0.497}} = Analyzers.analyze_path(fixture(bytes))
  end

  test "refuses malformed images, animated AVIF and animations beyond the decoded pixel budget" do
    for bytes <- [
          binary_part(@transparent, 0, 35),
          binary_part(@avif, 0, 90),
          :binary.replace(@avif, "miaf", "avis"),
          :binary.replace(
            @animated,
            <<129::little-24, 79::little-24>>,
            <<16_000::little-24, 16_000::little-24>>
          )
        ] do
      path = fixture(bytes)
      refute Uploader.analyze_upload(%Image{}, %Upload{path: path, filename: "fake.webp"}).valid?
    end
  end

  test "archive URLs use the original format only for full artwork, including the small-image fallback" do
    for ext <- ["avif", "webp"] do
      mime = "image/" <> ext

      image = %Image{
        id: 8249,
        created_at: ~U[2027-01-01 00:00:00Z],
        hidden_from_users: false,
        image_width: 130,
        image_height: 80,
        image_format: ext,
        image_mime_type: mime
      }

      urls = ImageView.thumb_urls(image, false)
      assert Thumbnailer.all_versions(image) == ["thumb_tiny.png", "full." <> ext]
      assert {:ok, %{type: "image/png", disposition: "inline"}} = resolve(image, urls.thumb_tiny)
      assert {:ok, %{type: ^mime, disposition: "inline"}} = resolve(image, urls.thumb)
      assert {:ok, %{type: ^mime, disposition: "inline"}} = resolve(image, urls.full)

      assert {:ok, %{type: ^mime, disposition: "attachment"}} =
               resolve(image, ImageView.pretty_url(image, true, true))

      assert :error = resolve(image, String.replace(urls.thumb_tiny, ".png", "." <> ext))
    end
  end

  defp resolve(image, url) do
    [_, tail] = String.split(url, "/img/")
    {:ok, request} = ArchiveMediaPath.parse(String.split(tail, "/"))
    ArchiveMediaPath.resolve(request, image)
  end

  defp fixture(bytes) do
    path = Briefly.create!()
    File.write!(path, bytes)
    path
  end
end
