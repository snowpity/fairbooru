defmodule PhilomenaWeb.ArchiveMediaPath do
  @moduledoc false

  alias Philomena.Images.{Image, Thumbnailer}
  alias Philomena.IntegerId

  @pretty ~r/\A([0-9]{1,10})(?:__[a-z0-9_+-]{0,151})?\.([a-z0-9]{1,4})\z/
  @directory ~r/\A[0-9]{1,10}\z/
  @leaf ~r/\A[a-z_]{1,12}\.[a-z0-9]{1,4}\z/
  @source_types ~w(image/png image/jpeg image/gif video/webm image/svg+xml image/webp image/avif)
  @types %{
    "png" => "image/png",
    "jpg" => "image/jpeg",
    "jpeg" => "image/jpeg",
    "gif" => "image/gif",
    "webp" => "image/webp",
    "avif" => "image/avif",
    "webm" => "video/webm",
    "mp4" => "video/mp4",
    "svg" => "application/octet-stream"
  }

  def parse([mode, y, m, d, name]) when mode in ["view", "download"] do
    with [id, ext] <- Regex.run(@pretty, name, capture: :all_but_first),
         {:ok, id} <- IntegerId.parse(id) do
      {:ok, %{id: id, date: [y, m, d], leaf: "full.#{ext}", download: mode == "download"}}
    else
      _ -> :error
    end
  end

  def parse([y, m, d, directory, leaf]) do
    with true <- Regex.match?(@leaf, leaf),
         true <- Regex.match?(@directory, directory),
         {:ok, id} <- IntegerId.parse(directory) do
      {:ok, %{id: id, date: [y, m, d], leaf: leaf, download: false}}
    else
      _ -> :error
    end
  end

  def parse(_), do: :error

  # Never concatenate a request path onto a bucket root. Pick the actual
  # filename and prefix from the representation list and the authorized row.
  def resolve(request, %Image{} = image) do
    %{year: y, month: m, day: d} = image.created_at

    with true <- request.date == Enum.map([y, m, d], &Integer.to_string/1),
         true <- image.image_mime_type in @source_types,
         leaf when is_binary(leaf) <-
           Enum.find(Thumbnailer.all_versions(image), &(&1 == request.leaf)),
         [_, ext] <- String.split(leaf, "."),
         {:ok, type} <- Map.fetch(@types, ext) do
      {:ok,
       %{
         key: Path.join(Thumbnailer.image_thumb_prefix(image), leaf),
         type: type,
         disposition: if(request.download or ext == "svg", do: "attachment", else: "inline")
       }}
    else
      _ -> :error
    end
  end
end
