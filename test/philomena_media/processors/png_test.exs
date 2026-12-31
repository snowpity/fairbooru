defmodule PhilomenaMedia.Processors.PngTest do
  use ExUnit.Case, async: true

  alias PhilomenaMedia.Analyzers
  alias PhilomenaMedia.Analyzers.Result
  alias PhilomenaMedia.Processors.Png
  alias PhilomenaMedia.Remote

  @fixture Path.absname("test/support/fixtures/files/upload-test.png")

  test "keeps an sRGB PNG without orientation as uploaded" do
    edit_script = process(@fixture)

    refute Keyword.has_key?(edit_script, :replace_original)
    assert [{:copy, _, "thumb.png"}] = edit_script[:thumbnails]
  end

  test "replaces a rotated PNG with an upright stripped copy" do
    rotated = Briefly.create!(extname: ".png")

    {_output, 0} =
      Remote.cmd("magick", ["-size", "2x1", "xc:red", "-orient", "RightTop", rotated])

    stripped = process(rotated)[:replace_original]

    assert {"1x2 TopLeft", 0} =
             Remote.cmd("magick", ["identify", "-format", "%wx%h %[orientation]", stripped])
  end

  test "only optimizes modest, static originals" do
    {:ok, analysis} = Analyzers.analyze_path(@fixture)
    assert [replace_original: optimized] = Png.post_process(analysis, @fixture)
    assert {:ok, ^analysis} = Analyzers.analyze_path(optimized)
    assert [] == Png.post_process(%{analysis | animated?: true}, @fixture)
    assert [] == Png.post_process(%{analysis | dimensions: {15_739, 6300}}, @fixture)
  end

  test "skips the second remote pass on large files even at modest dimensions" do
    sparse = Briefly.create!(extname: ".png")
    File.open!(sparse, [:write, :binary], &:file.pwrite(&1, 91_457_764, <<0>>))
    assert [] == Png.post_process(%Result{dimensions: {5000, 4000}}, sparse)
  end

  defp process(file) do
    {:ok, analysis} = Analyzers.analyze_path(file)
    Png.process(analysis, file, thumb: {50, 50})
  end
end
