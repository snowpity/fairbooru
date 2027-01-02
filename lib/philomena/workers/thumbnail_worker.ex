defmodule Philomena.ThumbnailWorker do
  alias Philomena.Archive
  alias Philomena.Events
  alias Philomena.Images.Thumbnailer
  alias Philomena.Images

  def perform(image_id) do
    generate(image_id)
    image = Images.load_image_for_reindex!(image_id)

    if Archive.publicly_visible?(image) do
      Events.broadcast(%Events.ImageProcess{image_id: image_id})
    end

    Images.reindex_image(image)
  end

  defp generate(id) do
    Thumbnailer.generate_thumbnails(id)
  rescue
    error ->
      Images.BatchTransfers.failed(id)
      reraise error, __STACKTRACE__
  end
end
