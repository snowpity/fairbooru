# Mare Fair archive themes

## What changes

The mounted archive previously rendered the inherited blue theme. The [archive layout](../../lib/philomena_web/templates/layout/archive.html.slime) now gives visitors, artists and staff the same Mare Fair identity across search, galleries and account pages.

- A first visit shows Fair Flyer. The moon selects Soirée and the sun restores Fair Flyer. A browser can remember Soirée for one year on the current host and archive path. An absent or unknown preference opens Fair Flyer.
- Galleries use Scrapbook folder tabs, framed prints and a mascot sticker in either theme. Image labels identify public and private art in words. The existing image renderer handles previews and filtering.
- A viewer with private access can change scope without losing the current gallery or ordinary search. Developers retain their Unpublished and API key links. Signed-out visitors receive the public result set even if they send a theme cookie.

## Boundaries and checks

The archive views and styles own presentation. [Archive permissions](../../docs/archive-access.md), search, downloads and API authorization stay with the existing server policies. No image, account, index or database changes are required. Artwork and fonts are [served locally](../../docs/theme-credits.md).

Run the mounted archive, path prefix and developer key controller tests in the Compose test environment and the archive browser tests in `assets`. Check both themes at phone and desktop widths with fixtures. Verify keyboard access to the theme button, private scope and account menu. Keep [the one-page guides](../../docs/guides/README.md) and Janny Tools Help in sync with the sample screens.
