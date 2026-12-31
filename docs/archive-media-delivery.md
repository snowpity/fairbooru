# Archive media cutover

Archive URLs are same-origin `/img/...` **locators, not grants**. The app checks `Archive.fetch/2` before contacting the primary S3 origin on every GET or HEAD, including ranges and old view/download names. Old secret-bearing hidden paths are refused. The app does not sign client URLs, set CDN cookies, redirect to storage, or serve from the backup. The full file is the current stored representation, not necessarily the original submission.

[Azure](azure-deployment.md#production-launch-is-independent) uses `fairbooru-dev/` on Crucible disk 3 and `fairbooru-prod/` in a separate private R2 bucket. The [older Unraid deployment](unraid-deployment.md#shared-private-r2-bucket) supports both prefixes in one private Fairbooru bucket. Local Compose retains its unprefixed layout. Public URLs remain unchanged. Before enabling R2, check for pre-existing objects and follow the upgrade and migration steps in the runbook. There is no automatic migration or fallback to old keys.

## Before opening traffic

1. **Close the old paths first.** At every outer edge, install a deny **before cache lookup** for `/img` and `/images` on old media hosts and for raw object files on application hosts. Bypass caching for application `/img` including errors, HEAD and range requests; disable stale-on-error, shields, transformations and rules that override origin policy. Keep `/images/:id` HTML and the bundled site SVGs distinct from `/images/<date>/<id>/<file>`. Purge all earlier variants across hosts, tiers, query strings and aliases; confirm completion. A changed response header, origin rewrite or DNS record does not evict a hot cache.
2. **Make objects private.** Disable anonymous/list/website/custom-domain access to image keys on primary, replica, mirrors and backups. Remove legacy CDN read access and invalidate outstanding signed grants. Keep the Azure web service free of storage credentials. For legacy deployments serving public assets directly from storage, require separate web credentials restricted to those directories. A bucket-wide read-only key can still read private images. Verify the storage provider or enforcing intermediary denies web access to archive trees and cross-target objects. Keep app and R2 access on private service paths, never mount image objects under a static webroot, and cover any deployment-specific bucket paths, host aliases, resizers, image proxies and derived caches. Do not copy art to another public namespace.
3. **Enable only the protected path.** Load the new Caddy configuration and app together. `IMAGE_URL_ROOT` no longer selects a delivery host. Place `PhilomenaWeb.ArchiveMediaMethodPlug` **before** `Plug.MethodOverride` and `Plug.Head`; route the resulting GET `/img/*path` to `ArchiveMediaController.show/2`. Build `conn.assigns.actor` from the current host-only website session (including account, workspace and TOTP checks) and its effective viewer filter. Anonymous/public-only actors must not carry a workspace identity. Do not authenticate media via a query token, API key, CDN cookie or client-provided method header; do not redirect denied media to a login page.
4. **Gate release on synthetic checks.** From outside the trust boundary in an authorized staging environment, verify old hot URLs and direct origins cannot deliver bytes. Check same-origin full, download, thumbnail, HEAD and range requests before and immediately after hiding, unpublishing or revoking private access. Verify missing and denied requests disclose neither bytes nor range/size metadata. These checks are operator prerequisites, not evidence of a deployed policy.

**Rollback:** keep the outer deny, private origins and cache bypass in force. If policy, routing or storage cannot be verified, disable image delivery (including public assets) until repaired. Never restore the old CDN-to-bucket rewrite as a fallback. Already downloaded files and a transfer authorized before revocation cannot be recalled.

The [Unraid deployment runbook](unraid-deployment.md) describes the requested
hostnames and the separate approval required for live ingress/DNS changes. It
does not configure a live route or perform the origin/cache cutover.

The primary origin must support HEAD with length and ETag, and `If-Match` single-range GET with `206`, matching `Content-Range` and ETag. Each object request reads at most 1 MiB. Client HEAD ignores Range. GET supports one byte interval per request. No public validators are emitted.

## Temporary read failures

Media delivery, uploads and background downloads retire HTTP/1 connections that have been idle for more than 30 seconds on checkout. This limits reuse of connections that an intermediary may have silently dropped.

After checking access, the server retries a stalled or disconnected HEAD or range GET once against the same primary origin. The same rule applies to origin responses `408`, `429`, `500`, `502`, `503` and `504`. A provider `Retry-After` header skips the immediate retry. Each attempt has a 2.5-second connection timeout, a 4-second receive timeout and a 6-second request timeout. Every retried range keeps its original byte bounds and ETag. The server discards partial bytes from the failed attempt.

If the origin remains unavailable before any bytes are sent, authorized clients receive an empty `503` with `Retry-After: 5` and `Cache-Control: private, no-store`. A new request checks access again. Missing, denied and invalid representations still return an empty `404`. If the response has already started and a range cannot be recovered, the transfer aborts. The client must request the file again.

For diagnostics, count `Archive origin` warnings by method, transient error class and attempt number. A second warning for the same request means its retry also hit a transient failure. These messages omit object paths, request headers and provider response bodies.
