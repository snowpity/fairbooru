defmodule PhilomenaMedia.Processors.Mp4Test do
  use ExUnit.Case, async: true

  alias PhilomenaMedia.{Analyzers, Remote}
  alias PhilomenaMedia.Processors.{Gif, Webm}

  test "GIF and WebM derivatives put the MP4 index before the video data" do
    gif = Briefly.create!(extname: ".gif")

    assert {_, 0} =
             Remote.cmd("magick", ["-size", "32x32", "-delay", "10", "xc:red", "xc:blue", gif])

    {:ok, analysis} = Analyzers.analyze_path(gif)
    gif_files = Gif.process(analysis, gif, [])[:thumbnails]
    assert_fast_start(gif_files, "full.mp4")

    {:copy, webm, _} = List.keyfind(gif_files, "full.webm", 2)
    {:ok, analysis} = Analyzers.analyze_path(webm)
    webm_files = Webm.process(analysis, webm, small: {16, 16})[:thumbnails]
    assert_fast_start(webm_files, "full.mp4")
    assert_fast_start(webm_files, "small.mp4")
  end

  defp assert_fast_start(files, name) do
    assert {:copy, path, ^name} = List.keyfind(files, name, 2)
    data = File.read!(path)
    assert {index, 4} = :binary.match(data, "moov")
    assert {media, 4} = :binary.match(data, "mdat")
    assert index < media
  end
end
