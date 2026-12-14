# Feature Specification: Isolated Fairbooru development and production

**Feature directory**: `specs/002-unraid-dual-hosting` | **Created**: 2026-12-13 | **Status**: Draft

**Input**: “lets just switch gears to getting this and production hosted on my Crucible server… Please get a dev and prod environment setup there. dev.fairbooru.org and fairbooru.org.”

## Baseline and scope

- **Baseline:** The merged deployment workflow supports manual Unraid deployment at the legacy development path. Read-only host evidence reports an existing Unraid Caddy container on Docker's `bridge` network at `172.17.0.4`, bound to host LAN address `192.168.4.67` on ports 80/443, with host gateway `172.17.0.1` and existing `mlptg.net` and `numget.net` vhosts. The Caddyfile uses the host-gateway pattern for other services. A running `fairbooru-dev` runner with Docker socket and both Fairbooru appdata mounts is present and labeled `self-hosted`, `Linux`, and `X64`. Fairbooru's gateway ports and the complete active Caddyfile have not been verified.
- **Change:** Provide a reviewed, repeatable way for the operator to host distinct development and production environments on Crucible, reachable at `dev.fairbooru.org` and `fairbooru.org`. Deployments use the exact requested source revision; production requires an explicit approval.
- **Unchanged:** Cloudflare R2 remains the standard private image origin and Azure Key Vault the application-secret store. No Janny bucket is reused. No live Unraid container, host configuration, Caddy route, DNS record, credential, secret value, or Azure resource is changed by repository preparation.

## User Scenarios & Testing (mandatory)

### User Story 1 - Keep development and production isolated (Priority: P1)

As the Fairbooru operator, I can maintain and deploy a development environment separately from production on Crucible, so testing changes does not overwrite production data or services.

**Acceptance scenarios:**

1. **Given** both environments are configured, **when** a development deployment is requested, **then** only `dev.fairbooru.org` is updated and development database, search, queue, and application state remain separate from production.
2. **Given** both environments are configured, **when** either environment is stopped or updated, **then** the other environment's containers, volumes, and stored state are not removed or modified.
3. **Given** host routing or environment configuration is missing or ambiguous, **when** deployment preflight runs, **then** it fails before changing either environment.
4. **Given** the same relative media key on both targets, **when** either target reads, writes or deletes that key, **then** it uses only its own prefix. A missing object stays missing even if the same key exists at the bucket root or under the other prefix.
5. **Given** development selects disk 3, **when** network isolation or the storage probe fails, **then** the previous release stays running and no migration begins.

### User Story 2 - Protect production releases and credentials (Priority: P1)

As the operator, I can publish a reviewed revision to production only after the production approval step, while runtime secrets remain in the designated secret manager rather than repository files or build artifacts.

**Acceptance scenarios:**

1. **Given** a push to trusted `master` or a trusted manual deployment request identifies an exact source revision, **when** development is selected automatically for the push or production approval is granted, **then** deployment uses only images built from that revision.
2. **Given** the Key Vault identity, OIDC trust, or secret-read permission is absent or invalid, **when** either deployment preflight requests runtime configuration, **then** the deployment fails closed, does not fall back to a host `.env` containing secrets, and emits no secret values.
3. **Given** pull-request validation runs, **when** it completes, **then** it does not execute on the Crucible self-hosted runner or access application secrets; a `master` push is the distinct trusted trigger for automatic development deployment.

### User Story 3 - Reach each environment at its requested hostname (Priority: P2)

As an authorized Fairbooru user, I can reach development at `dev.fairbooru.org` and production at `fairbooru.org` over HTTPS after the operator has explicitly configured and verified DNS and the existing proxy.

**Acceptance scenarios:**

1. **Given** the operator has approved and configured the two proxy routes and DNS records, **when** a user visits either hostname, **then** the request reaches only its matching Fairbooru environment and receives a valid HTTPS response.
2. **Given** DNS or the existing proxy configuration has not been inspected and approved, **when** repository preparation completes, **then** no live route or DNS change is made and the required operator action is documented.

### Edge cases

- One target is configured while the other is incomplete; the incomplete target must not fall back to the other target's paths, secrets, or state.
- The production approval is declined or absent; production remains unchanged.
- OIDC login succeeds but Key Vault secret retrieval fails, returns an empty value, or returns malformed content; no Compose update occurs and values are not printed.
- R2 prefixes separate application operations in one private bucket. Ordinary bucket-wide keys can still access both prefixes. A vault-wide deployment role can also read credentials stored for other services.
- If the active release predates object prefixes, preflight blocks enabling storage because a rollback could write unprefixed objects. Upgrade development first with sign-in-only mode still enabled.
- The existing Caddy host-gateway pattern is known, but Fairbooru's specific gateway ports are unverified; deployment remains blocked until those are checked and any route changes are reviewed.

## Requirements (mandatory)

- **FR-001:** The operator can manage development and production as distinct environments on the same designated Crucible host.
- **FR-002:** Development uses `dev.fairbooru.org`; production uses `fairbooru.org`; both are planned as HTTPS root-host deployments.
- **FR-003:** Each environment has its own persistent application, database, search, and queue state under its matching `/mnt/user/appdata/fairbooru-{dev,prod}` directory. Database, search, and queue data use host bind mounts rather than Docker named volumes, so persistent state is not stored in the Docker vDisk. Deployment or teardown of one environment cannot delete or replace the other's state.
- **FR-004:** Use one private Fairbooru R2 bucket, separate from Janny. Deployment automatically prefixes every managed media key with `fairbooru-dev/` or `fairbooru-prod/` according to the target's Compose project. This includes archive originals, derivatives and public assets served by web. Keep credentials separate by environment and role, public URLs unchanged and local Compose keys unprefixed.
- **FR-005:** Application secrets are retrieved from Azure Key Vault through environment-specific GitHub OIDC trust. If identity, authorization, or retrieval is unavailable, the deployment fails closed without a secret-bearing `.env` fallback.
- **FR-006:** Keep secret values out of workflow logs, repository files, image build context and release artifacts. Restrict runtime credentials to the services that need them. Web receives only its read-only R2 credentials or disabled values.
- **FR-007:** Build and pull-request validation work runs on GitHub-hosted runners. Development may deploy automatically on pushes to `master`; production deploys only from trusted manual dispatch through its protected GitHub Environment.
- **FR-008:** A deployment is pinned to the exact source revision dispatched by the operator. Production requires approval through its protected deployment environment.
- **FR-009:** Deployment preflight verifies the selected target, host-side non-secret configuration, Key Vault access, required secrets, runner identity, Compose configuration, and host proxy prerequisites before changing services.
- **FR-010:** Repository preparation does not change Crucible containers or files, Caddy routes, DNS, Key Vault values, or Azure resources. Those actions require a separately approved, exact operator plan.
- **FR-011:** Before pulling images or starting services, deployment checks free space on the selected appdata filesystem, warns below 20 GiB, and fails below 10 GiB; it also refuses deployment if legacy named volumes for the target are detected until an operator migrates them.
- **FR-012:** Before Azure login or secret retrieval, deployment requires an explicit Key Vault access-mode approval marker. After login and before reading any secret value, it verifies the selected access mode matches the vault's authorization model.
- **FR-013:** Both environments retrieve the Google Workspace OAuth client secret from exactly one shared `janny-keys` secret named `fairbooru-google-workspace-client-secret`; other secrets remain environment-prefixed. The Google client ID may be shared, but callbacks remain specific to each hostname.
- **FR-014:** Development may use the isolated disk 3 S3Proxy bucket with the `fairbooru-dev/` prefix. Only app and worker receive storage access. Keep objects and S3Proxy credentials off appdata, disable R2, default to disabled mail and preserve Workspace and Janny authorization. Reject this mode in production.
- **FR-015:** On disk 3 development, require paired Art access and Workspace relay opt-ins, a compatible rollback release, Janny v2 authentication and a verified STARTTLS relay before starting invitation processing. Leave both features off after a failed activation or opt-out.

### Key entities (if applicable)

- **Environment:** One of development or production, with a hostname, independent persistent state, target-specific configuration, and target-specific Key Vault access.
- **Release:** The immutable application images associated with one full source revision, public base path and target-specific object prefix.
- **Runtime secret set:** The environment-specific values retrieved from Key Vault and made available only to the services that require them.
- **Proxy route:** The operator-approved mapping from one public hostname to exactly one environment's private web endpoint.

## Success Criteria (mandatory)

- **SC-001:** After either target is updated, the other target's application, stored information, and processing state remain unchanged.
- **SC-002:** Every successful release can be identified by the exact source revision selected by the operator; no production release is applied before its authorized approval.
- **SC-003:** Required runtime credentials are available to their intended services without their values appearing in build logs or downloadable build files.
- **SC-004:** If required credentials or identity are missing or invalid, release stops before changing running services and reports the missing prerequisite by name only.
- **SC-005:** After separately approved domain and ingress setup, each public hostname serves only its matching environment over HTTPS; before that approval, repository preparation makes no live routing or DNS changes.

## Assumptions and open decisions

- **Confirmed:** The intended host is the Crucible Unraid server; the requested public names are `dev.fairbooru.org` and `fairbooru.org`; the existing `fairbooru-dev` runner and Caddy container must not be modified during this repository task. Preserve the existing Caddy vhosts.
- **Confirmed:** Cloudflare R2 remains the cloud storage option. Application secret access must fail closed if OIDC or Azure Key Vault configuration cannot be established.
- **Confirmed:** Both targets use `janny-keys`, separate OIDC identities and the prefixes `fairbooru-development-` and `fairbooru-production-`. Google Workspace uses one shared OAuth client secret with distinct redirect URIs.
- **Development decision:** Use `shared-rbac-vault-wide` on the RBAC-enabled vault. The development identity can read every value in the vault once granted, including production and Janny secrets. Keep the fetcher limited to the selected prefix and shared Google secret. Confirm the actual role assignments and record approval separately.
- **Production decision:** Keep production disabled pending its own role scope, permissions and protected environment.
- **Storage decision:** The operator selects one private R2 bucket for cloud storage or [disk 3 for development](../../docs/unraid-deployment.md#development-storage-on-disk-3). Inventory existing keys before switching stores. Live R2 access remains unverified.
- **Open decision:** The complete active Caddyfile, bridge-container reachability to `172.17.0.1:8091/8092`, and TLS/DNS state are not verified. The operator must confirm the host-gateway route and separately approve exact live Caddy and DNS changes before activation.
- **Open decision:** The existing runner's exact GitHub runner labels, installed Azure CLI version, Docker Compose version, OIDC reachability, and writable appdata mounts must be verified before deployment is enabled.
- **Out of scope:** Provisioning Azure resources, reading or writing secrets, changing Unraid containers or Caddy, changing DNS, or deploying either environment.
