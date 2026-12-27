# Read-only developer access

An administrator grants one verified Snowpity developer access to all eligible unpublished art for the current site. The developer can browse it and use one personal key to build the website. Newly approved private images are included automatically. No email, collection, shared key, or Cloudflare change is required.

## Acceptance

- A verified developer signs in with Google. Searching for `[private]` lists private images. Search and direct downloads respect visibility, moderation, filters and hides. Developer access grants no upload, tagging, publishing, deletion or invitation rights.
- The developer generates a key on the account page. A build can list eligible assets and fetch the current full representation. Neither legacy API keys nor browser sessions can authorize the developer API.
- The next protected request after revocation fails for both the browser and the key. A fresh grant requires a new sign-in and key. An independent Art appointment remains valid. A missing or invalid staff response never reveals private artwork.

## Design and release

1. Release the Janny Tools change first. The existing environment credential selects the site. A separate `POST /internal/fairbooru/v2/developers/resolve` with Google issuer and subject returns exactly `active`, `version` and `grants`. An active decision needs a positive appointment ID and only `view_private`. The existing Art and volunteer resolver is unchanged.
2. Apply the Fairbooru migration and matching structure dump. PostgreSQL stores a single key digest per user with the Google subject, site, grant version and issue time. Replacement is atomic. On rollback keep the additive table until all new instances are gone. Revoke active grants before retiring the Janny controls.
3. [DeveloperKeys](../../lib/philomena/archive/developer_keys.ex) checks the current account and grant on every API request. [Archive](../../lib/philomena/archive.ex) uses SQL for both results and counts. [Media delivery](../../lib/philomena_web/controllers/archive_media_controller.ex) checks each file before reading the existing private object. No index, job, storage key or cache migration is needed.

See the [usage guide](../../docs/archive-access.md#read-artwork-for-website-builds) and [API contract](../../openapi.yaml). A revoked key cannot retrieve more data. Revocation cannot recall already built copies.

## Verification

Run the [key lifecycle](../../test/philomena/archive/developer_keys_test.exs), [Workspace](../../test/philomena_web/controllers/workspace_controller_test.exs), [account](../../test/philomena_web/controllers/developer_key_controller_test.exs) and [image API](../../test/philomena_web/controllers/developer_image_controller_test.exs) tests in the Compose app with `MIX_ENV=test`. The HTTP fixtures simulate Google, Janny and object storage. For a release check, use an authorized test staff member and synthetic art in development, compare browser and API visibility, revoke access, and repeat the reads. Never paste a key or private artwork in evidence.
