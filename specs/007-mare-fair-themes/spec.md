# Evening Plum for the Mare Fair archive

## What changes

The previous Fair Flyer and Soirée design used a sidebar, display fonts and framed gallery prints. Evening Plum returns the [archive layout](../../lib/philomena_web/templates/layout/archive.html.slime) to Philomena's two header rows, Verdana text, compact blocks and square media grid. Plum, lavender and gold distinguish the site, with a balloon at home and Soirée in the footer.

- Every visitor sees the same dark plum palette, including during two-factor authentication. The archive ignores old appearance cookies and has no theme switch.
- Each thumbnail in search and galleries has one compact header showing its number, artist or subject, and an accessible globe or lock. Long credits truncate before the icon. The image page spells out Public or Private. The existing renderer handles previews and filtering.
- The archive uses consistent navigation and typography on phones and desktops. The balloon favicon keeps its proportions. Site Rules, including examples, important rules and anchored rules, have readable contrast on the plum background.
- The image page keeps full-size and download links, then the description and categorized tags below the artwork. Tag counts and the search links use the same visibility rules as the archive. The inline editor uses the existing tag update endpoint and appears only with tag editing permission.
- Search for `[private]` or `[public]` in place of the former visibility controls. Developers retain the API key link. Signed-out visitors receive the public result set even if they send a theme cookie.

## Boundaries and checks

The archive views and styles own presentation. `Philomena.Archive.image_tag_counts/2` aggregates only eligible SQL records for the image’s tag links. [Archive permissions](../../docs/archive-access.md), search, downloads and API authorization stay with the existing server policies. No image, account, index or database changes are required. Artwork and fonts are [served locally](../../docs/theme-credits.md).

Run the mounted archive, path prefix and developer key controller tests in the Compose test environment and the archive browser tests in `assets`. Check the layout with long artist and character names at phone and desktop widths. Confirm each visibility label fits on one line. Verify keyboard access to the tag links, editor and account menu. Keep [the one-page guides](../../docs/guides/README.md) and Janny Tools Help in sync with the sample screens.
