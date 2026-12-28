defmodule Philomena.DataExports.ZipGeneratorTest do
  use ExUnit.Case, async: true

  alias Philomena.DataExports.ZipGenerator

  test "the native writer preserves every chunk through finalization" do
    file = Briefly.create!(extname: ".zip")
    chunks = ["header\n", ["first", ",", "second\n"], :binary.copy("data", 32_768)]
    assert :ok = ZipGenerator.generate(file, [{"example.csv", chunks}])
    assert {:ok, [{~c"example.csv", contents}]} = :zip.extract(File.read!(file), [:memory])
    assert contents == IO.iodata_to_binary(chunks)
  end

  # An empty ZIP first writes to disk at finish, when it emits the directory.
  if File.exists?("/dev/full") do
    test "a failed central directory write is reported to the caller" do
      assert :error = ZipGenerator.generate("/dev/full", [])
    end
  end
end
