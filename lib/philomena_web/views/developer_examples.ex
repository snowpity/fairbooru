defmodule PhilomenaWeb.DeveloperExamples do
  @moduledoc false

  alias PhilomenaWeb.DeveloperKeyView

  def samples(conn) do
    root = DeveloperKeyView.root(conn)
    private = private_setup(root)

    [
      %{
        id: "preview-js",
        label: "Private preview",
        filename: "preview.mjs",
        intro:
          "Run node preview.mjs for the latest processed artwork or node preview.mjs 2 for version 2. " <>
            "The script prints the temporary folder holding the file and its credits. Keep it out of your public build.",
        code: private <> preview()
      },
      %{
        id: "public-ts",
        label: "Public build",
        filename: "publish.mts",
        intro:
          "Run node publish.mts to copy the published artwork and its credits into public/. " <>
            "Use node publish.mts 2 to pin version 2. Neither command needs a key.",
        code: published(root)
      },
      %{
        id: "batch-js",
        label: "Tagged batch",
        filename: "batch.mjs",
        intro:
          "Run node batch.mjs for a list of everything tagged site-2027, or node batch.mjs --files to download the files too. " <>
            "The script prints the temporary folder holding manifest.json. Keep the entire folder private.",
        code: private <> batch()
      }
    ]
  end

  defp private_setup(root) do
    """
    import { mkdtemp, writeFile } from "node:fs/promises";
    import { tmpdir } from "node:os";
    import { join } from "node:path";

    const api = new URL(#{Jason.encode!(root <> "/api/developer/")});
    const key = process.env.FAIRBOORU_API_KEY;
    if (!key) throw new Error("Set FAIRBOORU_API_KEY in your build secrets");

    async function get(path) {
      const url = new URL(path, api);
      if (!url.href.startsWith(api.href)) throw new Error("Unexpected Fairbooru URL");
      const headers = { Authorization: `Bearer ${key}` };
      const res = await fetch(url, { headers, redirect: "error", cache: "no-store" });
      if (res.status !== 200) throw new Error(`Fairbooru HTTP ${res.status}`);
      return res;
    }

    const dir = await mkdtemp(join(tmpdir(), "fairbooru-"));
    async function save(path, mime, name) {
      const file = await get(path);
      const format = mime.split("/")[1];
      const safe = ["png", "jpeg", "gif", "webp", "avif", "webm"];
      const filename = name + "." + (safe.includes(format) ? format : "bin");
      await writeFile(join(dir, filename), new Uint8Array(await file.arrayBuffer()));
      return filename;
    }

    """
  end

  defp preview do
    """
    const version = process.argv[2];
    const pin = version === undefined ? "" : `?v=${encodeURIComponent(version)}`;
    const metadata = await get(`assets/moon-poster${pin}`);
    const { image } = await metadata.json();
    const { asset, credit = null } = image;
    // The returned download path pins the version we just read.
    await save(asset.download, image.mime_type, "art");
    await writeFile(join(dir, "art.json"), JSON.stringify({ asset, credit }));
    console.log(dir);
    """
  end

  defp published(root) do
    """
    import { mkdir, writeFile } from "node:fs/promises";

    const api = new URL(#{Jason.encode!(root <> "/api/v1/")});
    async function get(path: string): Promise<Response> {
      const url = new URL(path, api);
      if (!url.href.startsWith(api.href)) throw new Error("Unexpected Fairbooru URL");
      const res = await fetch(url, { redirect: "error", cache: "no-store" });
      if (res.status !== 200) throw new Error(`Fairbooru HTTP ${res.status}`);
      return res;
    }

    const version = process.argv[2];
    const pin = version === undefined ? "" : `?v=${encodeURIComponent(version)}`;
    const metadata = await get(`assets/moon-poster${pin}`);
    const { image } = await metadata.json();
    const { asset, format, credit = null } = image;
    if (image.visibility !== "public") throw new Error("Expected published artwork");
    const safe = ["png", "jpg", "jpeg", "gif", "webp", "avif", "webm"];
    if (!safe.includes(format)) throw new Error("Review this format before publishing");
    const file = await get(asset.download);

    await mkdir("public", { recursive: true });
    const out = "public/moon-poster";
    await writeFile(`${out}.${format}`, new Uint8Array(await file.arrayBuffer()));
    await writeFile(`${out}.json`, JSON.stringify({ asset, credit }));
    """
  end

  defp batch do
    """
    const query = new URLSearchParams({ q: "site-2027", per_page: "100" });
    const files = process.argv.includes("--files");
    const manifest = [];
    const seen = new Set();
    let expected;
    for (let page = 1; ; page++) {
      query.set("page", String(page));
      const response = await get(`images?${query}`);
      const { images, total } = await response.json();
      expected ??= total;
      if (total !== expected) throw new Error("The batch changed. Run the build again.");
      for (const { id, asset, download, credit, mime_type } of images) {
        if (!Number.isSafeInteger(id) || seen.has(id)) throw new Error("Check the batch IDs");
        seen.add(id);
        const path = asset?.download ?? download;
        manifest.push({
          imageId: id,
          assetId: asset?.id ?? null,
          name: asset?.name ?? null,
          version: asset?.version ?? null,
          download: path,
          file: files ? await save(path, mime_type, String(id)) : undefined,
          credit: credit ?? null
        });
      }
      if (manifest.length >= total) break;
      if (!images.length) throw new Error("Incomplete search. Run the build again.");
    }

    await writeFile(join(dir, "manifest.json"), JSON.stringify(manifest));
    console.log(dir);
    """
  end
end
