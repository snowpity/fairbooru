# Feature Specification: Workspace identity and archive access

**Feature directory**: `specs/001-workspace-asset-access` | **Created**: 2026-12-08 | **Status**: Approved scope

## Baseline and scope

The [inherited archive](../../docs/architecture.md) has local passwords, role-based writes, eventually consistent discovery and directly served media. Fairbooru instead separates **membership** (who can sign in), **grants** (which archive actions a member may take) and **publication** (what anyone can see). This change neither deploys infrastructure nor guarantees preservation of the original submitted bytes.

## User Scenarios & Testing

### User Story 1 - Sign in without requesting a staff role (P1)

A verified member of an allowed Mare Fair Google Workspace can sign in, retain their local identity and attribution, and obtain their own stable binding reference. They do not need a Janny entry. An unmanaged account, an expired sign-in, a disabled local account or an incomplete required second factor cannot act as an authenticated member. Knowing a staff email never grants the corresponding account. Passwords and pre-cutover sessions cannot sign anyone in.

### User Story 2 - Submit and curate independently (P1)

A member with create permission can submit an asset and get confirmation, without being shown the private asset. To edit, publish, unpublish, delete or restore an existing private asset, a member needs **both** access to private assets and permission for that action. A local administrator or original uploader has no exemption. Tag input, file upload, imports, aliasing and implications cannot change publication. Missing or conflicting legacy labels are not evidence of publication. No archive action permanently purges a file.

### User Story 3 - Browse published material without a staff service (P1)

A visitor, including an API-key client, can read eligible public content. Hidden, deleted, filtered and unpublished assets must not be disclosed by metadata, counts, discovery, embedded previews or bytes. The JSON API does not expose staff mutations or private reads. Cached search matches are not proof of visibility. After unpublishing, an existing full, download or thumbnail URL is rechecked on its next request, including partial downloads and requests for headers only.

### Edge cases

An unrostered member signs in during a Janny outage; public reads still work. A private viewer loses their grant between two requests while their session remains valid. A create-only member cannot follow a confirmation to private bytes. A public asset may still be hidden by moderation. A local name, email or numeric account ID cannot stand in for the verified external subject.

## Requirements

- **FR-001:** Verify the managed Google identity before issuing a bounded website session. Enforce existing account-state and TOTP restrictions. Support explicit binding to stable local IDs without privileged email auto-linking.
- **FR-002:** Assign the five independent grants only in Janny. Resolve staff access from the verified issuer/subject for the current website request. An absent, unavailable or invalid grant response gives no permission; never store grants in a session or positive cache across requests.
- **FR-003:** Each asset has exactly one authoritative publication state, initially private. Display/search labels `[private]` and `[public]` reflect that state only. Tag mutations cannot change it.
- **FR-004:** Scope data and counts to the current viewer on every exposed surface, including gallery, featured, random, feed, embed and direct reads. API-key access is public-only. A missing or unreadable asset must not expose private metadata.
- **FR-005:** Read physical bytes only after a current authorization decision. Public and private responses must not create reusable grants. Prevent origin and stale-cache bypass; document deployment prerequisites and a fail-closed rollback.
- **FR-006:** For an existing target, require both the relevant website action grant and access to that target. An eligible public asset requires the action grant alone; a private asset (including a private archive tombstone) also requires `view_private`. Knowing an ID or being the uploader is not access. Creating a new private asset is the sole exception. Unpublishing a public asset may succeed without private read; the actor gains no access to its new state.
- **FR-007:** Preserve inherited public functionality that can be isolated from asset data. Public rules and the theme catalog must work without Janny, global counters, privileged history or automatic asset expansion. Other routes need individual compatibility decisions, not wholesale exposure or retirement.

## Success Criteria

Every allow/deny case in the [acceptance matrix](quickstart.md) has a verifiable outcome. Revoking a grant or unpublishing changes the very next request without sign-out or reindexing. A contributor can verify these cases with synthetic accounts and art, without live Google, Janny or archive data. The [wire contract](contracts/grants.md) is identical on both sides.
