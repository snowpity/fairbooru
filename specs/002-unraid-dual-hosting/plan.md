# Implementation Plan: Isolated Fairbooru development and production

**Date**: 2026-12-13 | **Spec**: [spec.md](spec.md) | **Feature directory**: `specs/002-unraid-dual-hosting`

## Summary

Implement automatic development releases and protected manual production
releases for two isolated Fairbooru Compose projects on Crucible: development
at `dev.fairbooru.org` and production at `fairbooru.org`. GitHub-hosted runners
build and publish digest-pinned images from the triggering commit. Only the
existing `fairbooru-dev` self-hosted runner handles deployments; production
uses a protected GitHub Environment. Both GitHub
Environments use the existing `janny-keys` vault with separate OIDC identities,
secret prefixes, and an explicit access mode per target. Each target has its own
appdata directory, database, OpenSearch and Valkey. The R2 configuration shares one
private Fairbooru R2 bucket, with separate credentials and an automatic
object prefix derived from each Compose project name.

The existing Unraid Caddy container remains the TLS/public edge. Fairbooru web
containers will bind only to Docker bridge host gateway `172.17.0.1`, on port
8091 for development and port 8092 for production. Read-only host evidence
reports Caddy at `172.17.0.4` on `bridge`, with `172.17.0.1` as the gateway and
existing Caddy routes using that gateway. The scaffold does not edit or apply
the live Caddyfile, change DNS, read secrets, deploy, or provision Azure. It
requires the operator to verify the two Fairbooru ports from Caddy before
setting the host-side reachability gate. Missing routing, runner Azure CLI,
OIDC or Key Vault prerequisites must stop deployment; there is no secret-bearing
`.env` fallback. Azure VM resources/templates from the superseded plan are
removed from this feature branch.

## Technical Context

- **Repository baseline:** `.github/workflows/deploy.yml` currently fails
  closed. The existing app is root-path capable (`config/runtime.exs` defaults
  `FAIRBOORU_BASE_PATH` to an empty string); the production web image serves
  Caddy on container port 80. The prior Unraid deploy files are deleted in the
  current worktree but available in the base revision as implementation
  reference.
- **Host evidence:** Read-only coordinator evidence confirms the existing
  `fairbooru-dev` runner is online with labels `self-hosted`, `Linux`, `X64`,
  Docker socket and both Fairbooru appdata mounts. Existing Caddy is
  on Docker's `bridge` network and binds `192.168.4.67:80/443`; its Caddyfile
  includes `mlptg.net` and `numget.net` vhosts. No user-defined proxy network
  was confirmed. Do not remove or rewrite existing vhosts.
- **Host unknowns gated by preflight:** Whether the existing bridge Caddy
  container can reach the selected host-gateway ports, current DNS/TLS/NAT,
  runner Azure CLI presence, OIDC federation, vault names, and secret
  existence/permissions are not verified. The operator sets
  `FAIRBOORU_CADDY_REACHABILITY_CONFIRMED=true` only after independently
  testing both gateway ports; this repository does not attach Caddy to a network
  or edit its live configuration.
- **Workflow:** pushes to `master` automatically select development;
  `workflow_dispatch` supports a validated target choice on `master`. Build
  and publish run on `ubuntu-latest`; deploy runs on `[self-hosted,
fairbooru-dev]` with the selected GitHub Environment. The deploy job alone
  gets `id-token: write` and package read. The
  `production` Environment must require reviewers and restrict deployment to
  trusted refs; `FAIRBOORU_PRODUCTION_ENABLED=true` is set only after those
  rules are in place and remains unset/false until then. Build and deploy use
  the exact event SHA. The artifact contains three image digests, the revision,
  an empty base path and the target's object prefix without a trailing slash.
- **Storage:** Preflight validates `FAIRBOORU_OBJECT_PREFIX` against the selected
  Compose project. The application and inner Caddy use `fairbooru-dev/` or
  `fairbooru-prod/` for every managed media key. Preserve local Compose keys
  and user-facing URLs. Never retry at the bucket root or in the other target.
- **Development alternative:** `docker/unraid/development-storage.yml` connects
  app and worker to the internal S3Proxy network. The preparation script keeps
  credential copies on disk 3. Probe signed writes, archive reads and deletion
  before downtime. Record the overlay with the installed revision for rollback.
  See the [runbook](../../docs/unraid-deployment.md#development-storage-on-disk-3).
- **Azure OIDC:** Separate Entra federated identities and environment-scoped
  non-secret identifiers for development and production. Both identities use
  the existing `janny-keys` vault. Development uses `shared-rbac-vault-wide`.
  A vault-wide grant allows access to all values in the vault. Preflight
  requires `FAIRBOORU_KEY_VAULT_ACCESS_APPROVED=true` and an explicit
  `FAIRBOORU_KEY_VAULT_ACCESS_MODE` before Azure login. After login, the fetcher
  uses read-only `az keyvault show` to verify the configured authorization mode
  before downloading any secret. The vault uses Azure RBAC and
  contains an unrelated `service-account-information` secret; the
  fetcher never reads that secret. The runner must already have Azure CLI and
  reach the vault endpoint. Key Vault secret downloads are redirected to temporary
  files, validated as non-empty single-line values, and atomically assembled
  into service-scoped mode-600 files under the target appdata directory.
- **Compose:** One reviewed `docker/unraid/compose.yml`, invoked with distinct
  project names and appdata directories. PostgreSQL, OpenSearch and Valkey use
  host bind mounts at `data/postgres`, `data/opensearch`, and `data/valkey`
  under each target appdata directory; they are not stored in Docker's vDisk.
  Private subnets isolate each target's service traffic.
  Compose `env_file` uses raw format (Compose 2.30+). App/worker receive the
  application secret file and separate shared-Google secret file; PostgreSQL
  and web each receive only their own service-scoped secret file. Web binds
  only to Docker bridge host gateway ports 8091/8092; no Fairbooru service
  binds a LAN/public interface.
- **Validation:** Synthetic Bash tests cover OIDC/Key Vault file generation,
  failure behavior, appdata free-space warning/failure, legacy named-volume
  migration blocking, missing access approval, vault-mode mismatch,
  environment separation, release pinning, and rollback.
  Docker Compose model tests verify host-gateway-only web bindings,
  separate appdata bind paths, private networks, and secret scoping. Workflow YAML/static checks
  verify automatic development on master push, manual production target,
  exact event commit and protected production job.
  Deployment success, Caddy routing, DNS, TLS and Key Vault access require
  operator-approved live validation and are not claimed by local tests.

## Constitution Check

### Fairbooru change contracts

| Boundary                | Evidence / design decision                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                          |
| ----------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Actor and visibility    | No archive authorization behavior changes. Public traffic remains through existing Caddy, the per-environment web proxy and Phoenix; R2 remains private. App, PostgreSQL and R2 write credentials are not passed to web. The fetcher requests only target-prefixed names and one shared Google secret. The development identity can read other values if granted vault-wide access. Denied deployment cases include missing OIDC, Key Vault permission/secret, unconfirmed Caddy-to-host route or host config; the target environment is unchanged. |
| Context and interface   | No Phoenix context, controller, JSON API, or OpenAPI contract changes. The workflow deploys development on `master` pushes and permits manual `development`/`production` dispatch; release manifest and Key Vault environment mappings are documented under `contracts/`.                                                                                                                                                                                                                                                                           |
| SQL and existing assets | Each target has separate PostgreSQL, OpenSearch and Valkey bind directories. The change requires no schema updates. Inventory and back up existing media before any separately approved copy. Deployment never migrates R2 objects. Keep development in sign-in-only mode while upgrading an older unprefixed release so rollback cannot write at the bucket root.                                                                                                                                                                                  |
| Media lifecycle         | Preserve `Archive.fetch/2` authorization and same-origin `/img/...` routes. Scope all reads, writes and deletions to the target prefix. Verify web's read-only access to its public asset directories and denial of archive reads independently of the application. See the [R2 runbook](../../docs/unraid-deployment.md#shared-private-r2-bucket).                                                                                                                                                                                                 |
| Tags and discovery      | N/A: no tag, search mapping, index, filter, or relationship behavior changes. Each environment's OpenSearch state is separate.                                                                                                                                                                                                                                                                                                                                                                                                                      |
| Verification            | Tests use synthetic secrets and fake Docker/Azure CLIs; no real art or credential values. Local tests cover missing access approval and vault-mode mismatch but cannot prove live `janny-keys` authorization mode, the existing secret's disposition, Azure OIDC/RBAC permissions, Caddy reachability, DNS or TLS. Those remain explicit operator decisions and checks.                                                                                                                                                                             |

No Fairbooru application or archive-policy exception is proposed.

## Project Structure

- `.github/workflows/deploy.yml` — manual target validation, digest build/artifact, protected target deploy.
- `.github/workflows/production.yml` — point the web image build at the Unraid inner Caddyfile.
- `.gitignore`, `.dockerignore` — keep local non-secret and Key Vault runtime env files out of source control and all Docker build contexts.
- `docker/unraid/compose.yml` — shared two-target Compose template with isolated state and secret mounts.
- `config/runtime.exs` and `lib/philomena_media/` — resolve keys at the storage boundary using the managed release prefix.
- `docker/unraid/Caddyfile` — inner HTTP-only Caddy configuration; TLS and domain routing stay in the existing outer Caddy.
- `scripts/unraid/fetch-key-vault-secrets.sh` — OIDC-authenticated Azure CLI secret download to target-scoped files.
- `scripts/unraid/deploy.sh` — target preflight, exact-digest rollout, migration ordering, health check, and rollback.
- `docs/unraid-deployment.md` — setup and operator gates; explicitly no live host/DNS edits by this change.
- `README.md`, `docs/architecture.md`, `docs/archive-access.md`, `docs/archive-media-delivery.md` — update hosting and callback guidance.
- Remove superseded `.azure/`, `infra/`, `scripts/azure/`, Azure deployment docs/tests, and `docker/fairbooru/`.
- `test/deployment/unraid-deploy-test.sh`, `test/deployment/unraid-compose-test.py` — synthetic focused validation.
- `specs/002-unraid-dual-hosting/` — this plan, research, model, contracts, quickstart and tasks.

## Design and verification artifacts

- `research.md` records OIDC, Key Vault role, runner and secret-file handling decisions.
- `data-model.md` defines environments, releases, isolated state and secret-file ownership.
- `contracts/release-manifest.md` defines the non-secret digest manifest.
- `contracts/key-vault-secrets.md` defines target-vault secret names and service scoping.
- `quickstart.md` describes safe local checks and the boundary between local validation and separately approved live operations.
- `tasks.md` tracks implementation and focused verification.

Sequencing: remove stale Azure deployment documentation/templates; install
Compose and prefixed Key Vault fetching; add the target-specific deployment
controller and tests; enable automatic dev on master push and protected manual
production dispatch; update operator docs; run local tests. Live activation is
not a task in this plan.

## Complexity Tracking

| Addition                                 | Why it is necessary                                                                                                                                   | Simpler alternative rejected                                                                                                                                                                            |
| ---------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Shared deployment runner for two targets | Only the verified existing Crucible runner is available; environment protection and separate OIDC identities scope cloud access.                      | Requiring a new production runner would leave the requested same-server production environment unusable. The shared host remains a common trust boundary and is documented as such.                     |
| Shared vault access decision gate        | Reuses `janny-keys` but requires an explicit approved mode before Azure login; RBAC modes check `enableRbacAuthorization` before any secret download. | Automatically assuming Access Policies are safely prefix-scoped could expose `service-account-information`; silently converting auth mode or creating a vault would be an unapproved Azure mutation.    |
| Docker bridge host-gateway ports         | Follows the existing Caddy upstream pattern without conflicting with its 80/443 host bindings or exposing Fairbooru on all interfaces.                | A user-defined Caddy network is unverified; binding to loopback did not match the observed Caddy gateway pattern. Both selected ports still require a Caddy reachability check before route activation. |
