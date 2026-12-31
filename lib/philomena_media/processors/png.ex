defmodule PhilomenaMedia.Processors.Png do
  @moduledoc false

  alias PhilomenaMedia.Intensities
  alias PhilomenaMedia.Analyzers.Result
  alias PhilomenaMedia.Remote
  alias PhilomenaMedia.Processors.Processor
  alias PhilomenaMedia.Strip
  alias PhilomenaMedia.Processors

  @behaviour Processor

  # Bound both the decoded image and the remote input/output for the optional
  # second compression pass. Mandatory orientation, color and thumbnail work
  # in process/3 is independent of these limits.
  @optimization_pixels 40_000_000
  @optimization_bytes 32 * 1024 * 1024

  @spec versions(Processors.version_list()) :: [Processors.version_filename()]
  def versions(sizes) do
    Enum.map(sizes, fn {name, _} -> "#{name}.png" end)
  end

  @spec process(Result.t(), Path.t(), Processors.version_list()) :: Processors.edit_script()
  def process(analysis, file, versions) do
    animated? = analysis.animated?

    stripped = strip(file, animated?)

    {:ok, intensities} = Intensities.file(stripped)

    scaled = Enum.flat_map(versions, &scale(stripped, animated?, &1))

    if stripped != file do
      [
        replace_original: stripped,
        intensities: intensities,
        thumbnails: scaled
      ]
    else
      [
        intensities: intensities,
        thumbnails: scaled
      ]
    end
  end

  @spec post_process(Result.t(), Path.t()) :: Processors.edit_script()
  def post_process(%{dimensions: {width, height}, animated?: animated?}, file) do
    # libpng also has trouble with animations.
    if animated? or width * height > @optimization_pixels or
         File.stat!(file).size > @optimization_bytes do
      []
    else
      [replace_original: optimize(file)]
    end
  end

  @spec intensities(Result.t(), Path.t()) :: Intensities.t()
  def intensities(_analysis, file) do
    {:ok, intensities} = Intensities.file(file)
    intensities
  end

  defp strip(file, true = _animated?), do: file

  defp strip(file, _animated?) do
    if Strip.requires_strip?(file), do: Strip.strip(file, ".png"), else: file
  end

  # Sobelow misidentifies removing the .bak file
  # sobelow_skip ["Traversal.FileModule"]
  defp optimize(file) do
    optimized = Briefly.create!(extname: ".png")

    {_output, 0} =
      Remote.cmd("optipng", ["-fix", "-i0", "-o2", "-quiet", "-clobber", file, "-out", optimized])

    # Remove useless .bak file
    File.rm(optimized <> ".bak")

    optimized
  end

  defp scale(file, animated?, {thumb_name, {width, height}}) do
    scaled = Briefly.create!(extname: ".png")

    scale_filter =
      "scale=w=#{width}:h=#{height}:force_original_aspect_ratio=decrease,format=rgb32"

    {_output, 0} =
      if animated? do
        Remote.cmd("ffmpeg", [
          "-loglevel",
          "0",
          "-y",
          "-i",
          file,
          "-plays",
          "0",
          "-vf",
          scale_filter,
          "-f",
          "apng",
          scaled
        ])
      else
        Remote.cmd("ffmpeg", ["-loglevel", "0", "-y", "-i", file, "-vf", scale_filter, scaled])
      end

    Remote.cmd("optipng", ["-i0", "-o1", "-quiet", "-clobber", scaled])

    [{:copy, scaled, "#{thumb_name}.png"}]
  end
end
