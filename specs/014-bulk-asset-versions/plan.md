# Storage and access

## Batch intake

The browser computes SHA-512 one file at a time. A batch and its per-file receipts live in the environment's database. The batch belongs to one user. Each request checks current upload permission. A duplicate tag edit also checks edit permission and current visibility while holding the image lock. Existing limits, image validation, filters and audit paths apply.

An initial transfer inserts the private image, asset relationship and receipt in the same transaction. The server checks the digest computed from the file. After commit, the existing uploader persists the file and schedules thumbnails. A retry can resume processing from stored bytes or repeat a lost file transfer against the same row. A stalled transfer can be retried after 15 minutes. New WebP and AVIF processors generate PNG previews and leave the originals intact.

## Read and review

The first image ID is also the asset ID. Existing images join an asset on their first replacement. Lock the asset while allocating versions. Maintain separate pointers for completed work and public work. Failed or superseded processing cannot replace a working version. Search, gallery positions and counts resolve one version per asset for the current view. Individual links still check authorization, moderation and filters.

The internal review state allows two initial tags only on private unfinished artwork. Marking ready needs the usual complete tags, artist checks and edit permission. Recheck those rules at publication. See the [website and build contracts](../../docs/archive-access.md) and [public API](../../openapi.yaml).

## Release

Apply the additive migration before serving requests with the new web and media images. Deploy to development first. Check a synthetic batch, replacement and withdrawal there before production promotion and the corresponding Janny Help release. An older web app does not understand review states or version selection. Keep writes closed during rollback and retain version records and objects.
