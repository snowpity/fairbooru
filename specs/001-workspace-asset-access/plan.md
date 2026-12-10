# Implementation Plan: Workspace archive access

## Summary and technical context

Keep PostgreSQL as the authority for local identities, asset publication and moderation; keep object bytes and Exq processing in their existing owners. Verify Google identity in the browser login flow. Resolve the whole grant set once per protected website request; check the action and the locked target's current visibility against that same set. Public reads and sign-in do not resolve staff privileges. Restore independently safe inherited reads through explicit routes and a metadata-free shared layout; never forward unmatched paths to the upstream router. See the [route inventory](../../docs/archive-compatibility.md).

## Constitution Check

| Boundary              | Decision                                                                                                                                                                                           |
| --------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Caller and visibility | Distinguish visitors, verified members with/without each grant, keyed API clients and internal workers. Neither a local role nor an API key is a website grant.                                    |
| Interface             | One TLS-only [service contract](contracts/grants.md). Google callback has distinct validation and account-state requirements. JSON describes public assets only.                                   |
| Data and writes       | Dedicated subject binding and constrained SQL visibility, private by default. Parameter casting and reserved-tag guards cannot assign publication. Keep the migration and structure dump together. |
| Read and delivery     | Check the current SQL asset and all applicable moderation/filters; count only eligible records. Media responses reauthorize, including HEAD and Range, never issue public object URLs.             |
| Verification          | [Acceptance matrix](quickstart.md) distinguishes isolated testing from real Google audience configuration, origin isolation and cache invalidation. Do not cut over until both are verified.       |

## Owning paths

`lib/philomena/users*` and `lib/philomena_web/user_auth.ex` own local identities and sessions; `lib/philomena/archive/` owns service authorization; `lib/philomena/archive.ex` owns scoped discovery. `lib/philomena/images*` owns asset changes. The archive web router and controllers expose only scoped operations; inherited controller modules are not evidence of a safe route. `docker/web/config/Caddyfile` and `docker/production/web/Caddyfile` must not bypass authorized reads. `openapi.yaml` describes the externally exposed public JSON.

## Operational boundary

See the [model](data-model.md), [design decisions](research.md) and [acceptance matrix](quickstart.md). A deployment is a separate operator action. A missing grant service disables private reads and writes, not public browsing or managed sign-in. If the media origin or old caches cannot be closed, keep the archive offline rather than restoring public file serving.
