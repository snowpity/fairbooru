# Fairbooru archive access

**Art access rolls out in two stages on development.** Pairing the approved Janny origin and development token on disk 3 enables live lead permissions. Verified Workspace members can still sign in. Only a fresh Google login with an active Art appointment can open private artwork or make changes. Older sessions, other members and failed lookups have public access only. Volunteer endpoints return 404 and the worker does not claim invitations or send recovery messages.

After relay approval, [activate volunteer access](unraid-deployment.md#art-access-and-invitation-email) to restrict Google sign-in to current leads and admit invited volunteers separately. Neither stage falls back to legacy v1 grants.

## Manage the Art team

1. A Janny administrator adds a prospective lead in Admin Tools. The lead signs into Janny with their Snowpity Google account. After the roster shows the verified identity, a verified administrator assigns **Art** in the existing role picker. Assignment is global. Janny administrators need their own Art appointment to sign into Fairbooru as leads.
2. Art leads sign into Fairbooru through Google and receive all five capabilities. Other contributors, including staff without Art, need an invitation. Public registration stays closed. Existing accounts with the same email are never automatically linked or converted. If delivery fails because an address is already in use, verify the intended identity independently and use a separate volunteer address.
3. In **Art → Development**, invite a volunteer and choose only the required capabilities. Private viewing covers the entire eligible archive. Only administrators can grant publishing and deletion. Search the roster by name or email and review its change history. Delivery status means the relay accepted the message. Confirm receipt separately.
4. The volunteer opens the invitation within 72 hours, chooses a display name and password and signs in directly with Fairbooru. Recovery links expire after 30 minutes. Each link works once. If a link is incomplete, reopen the original email with JavaScript enabled. For a failed or expired invitation, confirm the address, correct delivery problems and select **Resend**.
5. For seasonal offboarding, select the volunteers and confirm deactivation. An administrator handles accounts with elevated grants. Pending links and existing sessions lose access at the next check. Reinstatement requires a new invitation and a new selection of grants. Removing a lead's Art role ends lead access. Both actions preserve artwork attribution.

Anyone can browse eligible published assets. Use **Include private** or search for `[private]` with private viewing permission. The website rechecks the current assignment once per signed-in request. During a Janny outage it serves public results without granting access to private assets or changes. API keys remain public-only.

See the [v2 service contract](../specs/003-invited-artists/contracts/janny.md), [verification and recovery checklist](../specs/003-invited-artists/quickstart.md) and [deployment runbook](unraid-deployment.md).

## Configure identity and grants

1. Use one **Internal** OAuth web client in the Mare Fair Google Workspace organization. For each target, set `APP_ORIGIN` to `https://dev.fairbooru.org` or `https://fairbooru.org` and leave `FAIRBOORU_BASE_PATH` empty. After verifying HTTPS for that hostname, register the exact callback `https://dev.fairbooru.org/auth/google/callback` or `https://fairbooru.org/auth/google/callback`. Set the matching `GOOGLE_WORKSPACE_REDIRECT_URI`, shared `GOOGLE_WORKSPACE_CLIENT_ID` and comma-separated `GOOGLE_WORKSPACE_HOSTED_DOMAINS` in each target’s non-secret configuration. Both deployment identities read `GOOGLE_WORKSPACE_CLIENT_SECRET` from the single `fairbooru-google-workspace-client-secret` entry in the existing `janny-keys` vault. See the [Unraid deployment runbook](unraid-deployment.md). Never put the client secret in Git or a host `.env`. Sign-in requires Google's verified `hd` claim. Missing settings leave sign-in disabled.
2. The browser starts a CSRF-protected `POST /auth/google`. A verified Google subject binds to a stable local user ID, not an email address. Legacy sessions, seed passwords and API keys cannot authenticate a website member. Local account state and required TOTP still apply. The session expires no later than one hour or the verified ID token expiry, whichever is earlier. Workspace suspension can take effect at the next reauthentication; this is not instantaneous Google-side revocation.
3. For an existing local account, an operator independently verifies **both** the intended local ID and the Google issuer/subject, then uses `Philomena.Users.bind_workspace_subject(local_id, subject)` from trusted administrative maintenance. Do not select or link privileged users by email. Conflicting unbound legacy emails may need this explicit step. A member can retrieve only their own issuer/subject at `GET /account/binding` after full sign-in; share it with authorized operators, not in tickets or logs. The Art role requires verification in Janny itself.
4. Set `FAIRBOORU_JANNY_ORIGIN` to the dedicated HTTPS origin (no path, query or embedded credentials) and store `FAIRBOORU_JANNY_TOKEN` in the corresponding prefixed secret in `janny-keys`. Rotate the credential on both services. Do not log request/response bodies, query keys, private URLs or OAuth codes at the edge. [Legacy v1 contract](../specs/001-workspace-asset-access/contracts/grants.md).

For both Unraid environments, the external `APP_ORIGIN` is origin-only and
the public base path is `/` (runtime value empty). Register only the callback
that matches the environment; see the [Unraid deployment runbook](unraid-deployment.md)
for the required DNS and Caddy setup order.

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
