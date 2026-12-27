# Mare Fair archive themes

## What changes

The mounted archive previously rendered the inherited blue theme. The [archive layout](../../lib/philomena_web/templates/layout/archive.html.slime) now gives visitors, artists and staff the same Mare Fair identity across search, galleries and account pages.

- A first visit shows Fair Flyer. The moon selects Soirée and the sun restores Fair Flyer. A browser can remember Soirée for one year on the current host and archive path. An absent or unknown preference opens Fair Flyer.
- Galleries use Scrapbook folder tabs, framed prints and a mascot sticker in either theme. Image labels identify public and private art in words. The existing image renderer handles previews and filtering.
- Both modes use the same desktop sidebar, display type and compact phone navigation. The balloon icon fits inside a square. The ornament stays entirely visible beneath the wordmark. Site Rules, including examples, important rules and anchored rules, have readable contrast in both modes.
- Grid captions reserve a line for credits and keep visibility intact even with long tags. Each image shows its description and categorized tags below the artwork. Tag counts and the search links use the same visibility rules as the archive. The inline editor uses the existing tag update endpoint and appears only with tag editing permission.
- Search for `[private]` or `[public]` in place of the former visibility controls. Developers retain the API key link. Signed-out visitors receive the public result set even if they send a theme cookie.

## Boundaries and checks

The archive views and styles own presentation. `Philomena.Archive.image_tag_counts/2` aggregates only eligible SQL records for the image’s tag links. [Archive permissions](../../docs/archive-access.md), search, downloads and API authorization stay with the existing server policies. No image, account, index or database changes are required. Artwork and fonts are [served locally](../../docs/theme-credits.md).

Run the mounted archive, path prefix and developer key controller tests in the Compose test environment and the archive browser tests in `assets`. Check both themes with long artist and character names at phone and desktop widths. Confirm each visibility label fits on one line. Verify keyboard access to the theme button, tag links, editor and account menu. Keep [the one-page guides](../../docs/guides/README.md) and Janny Tools Help in sync with the sample screens.
