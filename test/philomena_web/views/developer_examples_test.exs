defmodule PhilomenaWeb.DeveloperExamplesTest do
  use ExUnit.Case, async: true

  alias PhilomenaWeb.DeveloperExamples

  setup do
    conn = Plug.Test.conn(:get, "https://dev.fairbooru.org/account/developer")
    %{samples: DeveloperExamples.samples(%{conn | script_name: ["archive"]})}
  end

  test "examples keep the mount path and reserve the key for private requests", %{
    samples: samples
  } do
    assert Enum.map(samples, & &1.id) == ~w(preview-js public-ts batch-js)
    [preview, public, batch] = samples

    for sample <- [preview, batch] do
      assert sample.code =~ "https://dev.fairbooru.org/archive/api/developer/"
      assert sample.code =~ "process.env.FAIRBOORU_API_KEY"
    end

    assert public.code =~ "https://dev.fairbooru.org/archive/api/v1/"
    refute public.code =~ "FAIRBOORU_API_KEY"
    refute public.code =~ "Authorization"
  end

  if is_nil(System.find_executable("node")) or
       elem(
         System.cmd("node", ["--experimental-strip-types", "--version"], stderr_to_stdout: true),
         1
       ) != 0 do
    @tag skip: "Running the TypeScript example requires Node 22.6+"
  end

  test "the copyable scripts work offline with synthetic API responses", %{samples: samples} do
    dir =
      Path.join(System.tmp_dir!(), "portal-#{Base.url_encode64(:crypto.strong_rand_bytes(12))}")

    File.mkdir!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    for sample <- samples, do: File.write!(Path.join(dir, sample.filename), sample.code)

    harness = Path.join(__DIR__, "developer_examples.mjs")

    {output, status} =
      System.cmd("node", ["--experimental-strip-types", harness],
        cd: dir,
        env: [{"TMPDIR", dir}, {"FAIRBOORU_API_KEY", nil}],
        stderr_to_stdout: true
      )

    assert status == 0, output
  end
end
