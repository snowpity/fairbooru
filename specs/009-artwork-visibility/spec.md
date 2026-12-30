# Choose who can see artwork

## Starting point

Fairbooru stored visibility on each image. The archive required a separate action by image ID to publish a [file or reviewed import](../008-booru-import/spec.md). The labels looked like bracketed tags. This change puts publication beside the artwork and on both submission forms. It keeps the existing [Art grants](../../docs/archive-access.md), source review, private media controls and read-only APIs.

## Acceptance

1. **P1 — Change visibility on the image.** A publisher who can view a private image sees **Make public** beside its status. Opening the confirmation leaves it private. Only **Confirm publication** makes it public. **Make private** works in one step. Someone who loses access sees a receipt without private details. A stale submission cannot invert the new state.
2. **P1 — Publish in one submission.** File upload and Derpibooru review both start with **Private** selected. Uploaders with publishing access can choose **Public**, check the publication confirmation and select **Publish artwork**. An import still requires independent permission to reuse the work. Once the server accepts the submission, the uploader can close the tab. No follow-up click or browser task is needed. Missing confirmation, invalid visibility or revoked permission must leave no new public image.
3. **P2 — Find artwork by visibility.** The site shows plain public and private labels. Searching for private alone or with other tags returns only eligible images for an authorized viewer. A search for private jet stays an ordinary tag search. Old bracketed links and JSON labels remain compatible. Editing tags, aliases or implications can never publish artwork.

No new role, invite path, API mutation or storage setting is required. The change never publishes an existing image automatically.
