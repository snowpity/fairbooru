# Fairbooru quick guides

Send the page that fits the task. Each PDF prints on one sheet of US Letter paper. The link at the bottom opens the corresponding production site.

| For                  | One-page guide                                                                                 |
| -------------------- | ---------------------------------------------------------------------------------------------- |
| New artists          | [Sign in, upload a file or import art from Derpibooru](../../output/pdf/fairbooru-artists.pdf) |
| Uploaders            | [Import folders, resume a batch and add versions](../../output/pdf/fairbooru-bulk.pdf)         |
| Archive users        | [Find, tag and change the visibility of artwork](../../output/pdf/fairbooru-artwork.pdf)       |
| Art leads and admins | [Invite artists and manage team access in Janny Tools](../../output/pdf/fairbooru-access.pdf)  |
| Website developers   | [Use the portal to preview art and pin versions](../../output/pdf/fairbooru-developers.pdf)    |

## Keeping the guides current

When labels, permissions, steps or styling change in Fairbooru or Janny Tools, update the affected page in the same release. The PDF files are ready to share directly. Recipients do not need the source repositories.

1. [Recapture the affected screens](capture/README.md) with the sample accounts and moon poster. Keep real people, private art, links from email and API keys out of the screenshots.
2. Edit the instructions in [build.py](build.py). Match the visible button labels. Keep each sheet to three short steps.
3. Rebuild from the Fairbooru repository root using Python with ReportLab, Pillow, fontTools and Brotli installed.

   ```sh
   python -m pip install reportlab pillow fonttools brotli
   python docs/guides/build.py
   ```

   To rebuild just the archive sheets, use `python docs/guides/build.py artists bulk artwork developers`. The access guide uses separate Janny Tools examples.

4. Check the affected PDFs at reading size. Verify the steps, example data, footer links and one-page layout. Commit the sources, screenshots and regenerated PDFs together.

The guides use the balloon, Fredoka and Nunito Sans from [Fairbooru's theme assets](../../assets/static/css/fairbooru). The full mascot illustrations come from `marefair.org/src/assets/mascots`. Keep that checkout alongside Fairbooru or point `MARE_FAIR_REPOS` at its parent folder.
