defmodule PhilomenaMedia.Processors.WebImage do
  @moduledoc false

  alias PhilomenaMedia.Analyzers.WebImage
  alias PhilomenaMedia.{Icc, Intensities, Remote}
  alias PhilomenaMedia.Processors.{Png, Processor}

  @behaviour Processor

  @impl true
  defdelegate versions(sizes), to: Png

  @impl true
  def process(analysis, file, sizes) do
    {intensities, thumbnails} = previews(analysis, file, sizes)
    [intensities: intensities, thumbnails: thumbnails]
  end

  # Full-size artwork, including animation and embedded profiles, stays intact.
  @impl true
  def post_process(_analysis, _file), do: []

  @impl true
  def intensities(analysis, file) do
    {intensities, []} = previews(analysis, file, [])
    intensities
  end

  # Decode once per job. Ship only the resized PNGs back to the application.
  defp previews(analysis, file, sizes) do
    sample = Briefly.create!(extname: ".png")
    frames = if analysis.animated?, do: ["-delete", "1--1", "-coalesce"], else: []

    {outputs, requests} =
      Enum.map(sizes, fn {name, {width, height}} ->
        output = Briefly.create!(extname: ".png")

        args = [
          "(",
          "+clone",
          "-thumbnail",
          "#{width}x#{height}>",
          "-write",
          output,
          "+delete",
          ")"
        ]

        {args, {:copy, output, "#{name}.png"}}
      end)
      |> Enum.unzip()

    args =
      WebImage.decode_args(file) ++
        frames ++
        ["-profile", Icc.srgb_profile(), "-strip", "-depth", "8"] ++
        List.flatten(outputs) ++ ["-thumbnail", "250x250>", sample]

    {_, 0} = Remote.cmd("magick", args)
    {:ok, intensities} = Intensities.file(sample)
    {intensities, requests}
  end
end
