# Refresh the Fairbooru screenshots

These crops use the current archive templates, scripts and Evening Plum styling with a synthetic staff account and the sample moon poster. Two fixtures show the globe and lock above the thumbnails and give their shared tags a count of two. The capture checks both icons at four viewport widths. The tag editor changes only the example text in the browser and never submits the form. There are no real inboxes, uploads or API keys. The browser only loads local fixture pages and assets.

The [tag directory](../screens/tag-directory.png) shows OCs and artists first. After capturing it, the fixture adds 100 sample images to check the [page controls](../screens/artwork-pages.png) and the jump form at phone and desktop widths.

The import preview uses the real form with simulated Derpibooru metadata and a local PNG of the moon poster. The fixture never fetches a real post or sends a submission. The matching credit panel uses a fictional artist and an example source link.

The bulk example selects two local moon files, enters the shared tag and rating and checks that the controls fit four screen widths. A second fixture shows the public poster and its private replacement. The capture checks that the replacement offers **Mark ready** and has no publishing action. Set `GUIDE_OUTPUT` to a temporary directory to compare new screenshots before copying only the affected ones.

The example publisher can view private art, upload, edit tags and publish. The browser checks that files and imports start private, then previews the public confirmation without submitting. The image header shows where to change visibility after upload.

The developer guide starts at the same link a signed-out visitor would open. The fixture checks the sign-in destination, signed-in Account menu and Developer portal at phone and desktop widths. It compares the guide’s private preview and pinned public requests with **Quick start**. It never submits credentials, generates a key or runs a command from the page.

Run from the Fairbooru root with the normal [Compose test setup](../../../AGENTS.md), a prepared local test database, and the frontend dependencies installed. The first step can reuse an existing Playwright installation if Node can resolve it. Set `GUIDE_CHROMIUM` only to select an existing compatible Chromium executable.

1. Install Playwright for this capture if needed. This example keeps dependencies under the ignored build directory.

   ```sh
   npm install --prefix _build/guide-browser playwright
   node _build/guide-browser/node_modules/playwright/cli.js install chromium
   ```

2. Build the current CSS and JavaScript, render the test pages and take screenshots.

   ```sh
   (cd assets && node node_modules/vite/bin/vite.js build --outDir ../_build/guide-static)
   docker compose exec -T -e MIX_ENV=test app mix test docs/guides/capture/screens_test.exs
   NODE_PATH="$PWD/_build/guide-browser/node_modules" node docs/guides/capture/screens.cjs
   ```

3. Inspect the [screenshots](../screens) for clipping, missing styles and accurate labels. Regenerate the affected handouts and review the PDF before sharing. Commit the refreshed crops with changes to the guide. Janny Tools captures come from its own simulated staff tests.

On PowerShell, use `Push-Location assets` and `Pop-Location` around the Vite command, then set `$env:NODE_PATH = "$PWD/_build/guide-browser/node_modules"` before running the capture script. If you already built the current assets under `priv/static`, skip the Vite command and set `$env:GUIDE_ASSETS = 'priv/static'`. The script removes each temporary HTML file after capture. If the browser stops early, rerun the test before capturing again.

## Janny Tools

Publish the companion repository locally with `IncludeFrontend=true` following its README. Run `node docs/guides/capture/janny.cjs ../janny-tools` from the Fairbooru root, replacing the last argument with the path to your checkout. The script uses the packaged Angular app with simulated staff data. Set `JANNY_CHROMIUM` to a compatible browser executable if needed.
