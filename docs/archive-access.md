# Fairbooru archive access

**Sign-in is not a staff grant.** A verified member of an allowed Google Workspace can sign in without a Janny entry. Anonymous callers and API keys can read eligible published assets. The HTML archive defaults to published images so public browsing does not wait on Janny. Signed-in viewers can explicitly include private assets or search for `[private]`; direct private URLs also require `view_private`. A provider outage disables private access and changes, not membership or public reads.

## Configure identity and grants

1. Create a Google **Internal** OAuth web client in the Mare Fair Workspace organization. Register the exact **HTTPS** redirect URI `https://<app-host><base-path>/auth/google/callback` (for the Unraid development mount: `https://marefairdev.org/fairbooru/auth/google/callback`; use a dedicated synthetic tenant and HTTPS origin for staging). Set `GOOGLE_WORKSPACE_CLIENT_ID`, `GOOGLE_WORKSPACE_CLIENT_SECRET`, `GOOGLE_WORKSPACE_REDIRECT_URI` and comma-separated `GOOGLE_WORKSPACE_HOSTED_DOMAINS` outside source. Email domain matching is not a substitute for Google's verified `hd` claim. No settings means no fallback login.
2. The browser starts a CSRF-protected `POST /auth/google`. A verified Google subject binds to a stable local user ID, not an email address. Legacy sessions, seed passwords and API keys cannot authenticate a website member. Local account state and required TOTP still apply. The session expires no later than one hour or the verified ID token expiry, whichever is earlier. Workspace suspension can take effect at the next reauthentication; this is not instantaneous Google-side revocation.
3. For an existing local account, an operator independently verifies **both** the intended local ID and the Google issuer/subject, then uses `Philomena.Users.bind_workspace_subject(local_id, subject)` from trusted administrative maintenance. Do not select or link privileged users by email. Conflicting unbound legacy emails may need this explicit step. A member can retrieve only their own issuer/subject at `GET /account/binding` after full sign-in; share it with authorized operators, not in tickets or logs. Janny may be provisioned before the first visit if the issuer/subject is independently known.
4. Set `FAIRBOORU_JANNY_ORIGIN` to the dedicated HTTPS origin (no path, query or embedded credentials) and `FAIRBOORU_JANNY_TOKEN` from the service secret manager. Rotate the credential on both services. Do not log request/response bodies, query keys, private URLs or OAuth codes at the edge. [Wire contract](../specs/001-workspace-asset-access/contracts/grants.md).

For the manual Unraid workflow, the external `APP_ORIGIN` is origin-only and the
configured base path is added to the OAuth redirect. See the [deployment
runbook](unraid-deployment.md) for the exact development callback and host
configuration.

| Website capability | Effect; no other capability is implied                                                              |
| ------------------ | --------------------------------------------------------------------------------------------------- |
| `view_private`     | View private eligible metadata and media. Does not override hides, bans or filters.                 |
| `create_asset`     | Submit a private asset and receive a neutral receipt, not a preview.                                |
| `edit_tags`        | Change ordinary tags on an eligible asset. Cannot assign visibility labels, publish or unlock tags. |
| `publish_asset`    | Publish or unpublish. Does not restore hidden/deleted assets.                                       |
| `delete_asset`     | Reversibly delete or restore an archive deletion. No hard purge or implicit grant to download.      |

**An action grant is necessary, not sufficient, for an existing private asset.** The website resolves one fresh set of grants for the protected request. It checks the action and scopes the locked target to its current SQL visibility before changing anything. A public target requires the action grant; a private target also requires `view_private`, including when restoring an archive deletion. Search, personal hides, filters and moderation cannot be bypassed by submitting an ID. The write returns a neutral receipt, never private content.

Creation is the exception because there is no existing target. `create_asset` alone can submit privately; being the uploader does not give access to a later tag edit, publish, delete or restore. A publisher without `view_private` may **unpublish** an eligible public row. That succeeds without disclosing the new private row and does not let the publisher read or modify it on the next request. The [public API](../openapi.yaml) cannot perform any of these actions, even with a legacy administrator key or logged-in browser cookie.

## Cutover and rollback

Keep all public ingress closed during cutover. Back up metadata and privately held objects. Apply both migrations in order; old asset rows start private even if legacy tags suggest otherwise. The migration quarantines conflicting ordinary tag names without treating them as proof of publication. A curator must explicitly publish reviewed assets. Disable access to old app replicas, old session flows, caches and origins **before** reopening the new app. Complete the [media cutover](archive-media-delivery.md), including synthetic external checks against old full/download/thumbnail URLs, the primary bucket and every replica.

The [archive router](../lib/philomena_web/archive_router.ex) explicitly admits individual routes. The existing public site rules and theme catalog are available without Janny. The [compatibility inventory](archive-compatibility.md) separates unavailable features needing scoped adapters from capabilities the approved model explicitly forbids; unavailable is **not** a decision to retire a feature. The read-only asset catalog computes scoped counts in SQL; unsupported search expressions return an error, and unsupported stored hiding filters fail closed.

If validation or the provider fails, keep private operations denied. Roll back only with ingress closed and old storage/cache paths still blocked. An older app binary does not understand visibility; do **not** serve it against migrated data or reopen password login as an emergency bypass. The service cannot recall bytes a viewer has already downloaded. Returning live service, configuring Google/Janny, and purging CDN caches are separate operator actions.
