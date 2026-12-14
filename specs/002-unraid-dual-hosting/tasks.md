# Tasks: Isolated Fairbooru development and production

**Input**: `spec.md`, `plan.md` and the applicable feature contracts. Replace the examples below with executable tasks; do not keep empty phases.

Each task has one observable result and a real repo-relative path. Use sequential IDs, `[P]` only for truly independent work, and `[US1]` etc. for story tasks. Name the requirement or contract it verifies. Keep shared setup and prerequisites free of story labels.

## Phase 1: Setup

- [x] T001 [P] [FR-010] Remove the superseded Azure VM plan, Bicep, Azure scripts/tests, Azure operator guide, and Azure hosting references from `README.md`, `docs/architecture.md`, `docs/archive-access.md`, `docs/archive-media-delivery.md`, and `.github/workflows/production.yml`.
- [x] T002 [P] [FR-002, FR-003, FR-006] Add the Unraid inner Caddy configuration and shared Compose template in `docker/unraid/Caddyfile` and `docker/unraid/compose.yml`; use the root-path app behavior and target-specific Docker bridge host-gateway-only ports, and exclude `.env`/secret env files in `.gitignore` and `.dockerignore`.

## Phase 2: Foundational prerequisites

- [x] T003 [FR-005, FR-006, FR-013] Implement prefix-scoped Key Vault retrieval plus the single shared Google OAuth secret mapping to mode-600 service-scoped files in `scripts/unraid/fetch-key-vault-secrets.sh`; map names in `contracts/key-vault-secrets.md` and cite `Environment.keyVault`, `RuntimeSecretSet.keyVaultName`, `RuntimeSecretSet.secretPrefix`, `RuntimeSecretSet.environmentIdentity`, `RuntimeSecretSet.appFile`, `RuntimeSecretSet.postgresFile`, `RuntimeSecretSet.webFile`, `RuntimeSecretSet.value`, and `SharedGoogleOAuthSecret.secretName` in `data-model.md`.
- [x] T004 [FR-008, FR-009] Implement target/release/host preflight, exact digest validation, serialized migration/health rollout and previous-digest rollback in `scripts/unraid/deploy.sh`; cite `Environment.targetId`, `Environment.composeProject`, `Environment.hostStateDirectory`, `Environment.publicHostname`, `Environment.privateSubnet`, `Environment.caddyRoute`, `Release.appImageDigest`, `Release.webImageDigest`, `Release.mediaprocImageDigest`, `Release.sourceRevision`, and `Release.basePath` in `data-model.md`.
- [x] T005 [FR-003, FR-005, FR-006] Add synthetic Compose and deploy/Key Vault failure tests in `test/deployment/unraid-compose-test.py` and `test/deployment/unraid-deploy-test.sh`.

## Phase 3: User Story 1 - Keep development and production isolated (Priority: P1)

**Independent test**: With two synthetic appdata directories and two project-specific release manifests, run the target controller in fake-Docker mode for development; verify only the development path/project is touched, production markers and bind-mounted state remain unchanged, and unconfirmed Caddy-to-host gateway reachability fails before any service change.

- [x] T006 [US1] Define target-specific appdata paths, Compose projects, operator-supplied unique subnets, host-gateway bindings, and separate volumes in `docker/unraid/compose.yml` and `scripts/unraid/deploy.sh`; gate deployment on operator-confirmed Caddy reachability. Cite `Environment.targetId`, `Environment.composeProject`, `Environment.hostStateDirectory`, `Environment.privateSubnet`, `Environment.webAddress`, `Environment.hostGatewayBinding`, `Environment.persistentVolumes`, and `Environment.caddyRoute` in `data-model.md`.
- [x] T007 [US1] Cover cross-target isolation, bridge-gateway-only web bindings, the unconfirmed-route gate, and rollback-without-volume-deletion in `test/deployment/unraid-compose-test.py` and `test/deployment/unraid-deploy-test.sh`.
- [x] T013 [US1] Replace PostgreSQL/OpenSearch/Valkey named volumes with `Environment.persistentVolumes`, `PersistentData.postgresPath`, `PersistentData.opensearchPath`, and `PersistentData.valkeyPath` bind mounts in `docker/unraid/compose.yml`; add `Environment.appdataFreeSpace` warning/failure and `PersistentData.legacyVolumeMigration` gates in `scripts/unraid/deploy.sh`, with synthetic coverage in `test/deployment/unraid-compose-test.py` and `test/deployment/unraid-deploy-test.sh`.

## Phase 4: User Story 2 - Protect production releases and credentials (Priority: P1)

**Independent test**: With fake Azure CLI/Docker and synthetic values, verify a missing OIDC/Key Vault value stops before Compose changes, no synthetic secret appears in captured output or artifacts, and a production request uses the exact workflow SHA only after the protected GitHub Environment gate.

- [x] T008 [P] [US2] Implement automatic development deployment on `master` pushes plus manual target selection, GitHub-hosted digest builds, exact-event-SHA manifest artifacts, a protected production Environment reference plus disabled-by-default enable gate, and deploy-only OIDC permissions in `.github/workflows/deploy.yml`; keep PR validation off the self-hosted runner. Cite `Environment.approval` and `Release.sourceRevision` in `data-model.md`.
- [x] T009 [US2] Test required prefixed Key Vault mappings, shared unprefixed Google secret in both environments, service-level file scoping, placeholder/malformed secret rejection, and no secret output in `test/deployment/unraid-deploy-test.sh`.
- [x] T014 [US2] Gate pre-login on `KeyVaultAccessDecision.approved` and `KeyVaultAccessDecision.mode` in `scripts/unraid/deploy.sh`; verify the actual vault authorization mode with a read-only metadata query before secret retrieval in `scripts/unraid/fetch-key-vault-secrets.sh`. Document the four supported modes and vault-wide exposure in `docs/unraid-deployment.md`. Test missing approval, mode mismatch and bounded lookups for `shared-rbac-vault-wide` in `test/deployment/unraid-deploy-test.sh`.

## Phase 5: User Story 3 - Reach each environment at its requested hostname (Priority: P2)

**Independent test**: Static documentation/config checks confirm the requested hostnames and separate host-gateway ports; no test or task edits the live Caddyfile or DNS or proposes exact Caddy syntax before inspecting the complete active file.

- [x] T010 [P] [US3] Document complete Caddyfile inspection and Caddy-to-`172.17.0.1` port verification prerequisites, DNS/TLS, OIDC/Key Vault setup, the shared private R2 bucket with target-specific prefixes, and separate approval before live changes in `docs/unraid-deployment.md`. Review the full active file before giving exact Caddy syntax. Cite `Environment.publicHostname`, `Environment.publicBasePath`, `Environment.hostGatewayBinding`, `Environment.r2Bucket`, `Environment.objectPrefix`, and `Environment.approval` in `data-model.md`.
- [x] T011 [P] [US3] Update root-path OAuth and archive delivery guidance for `dev.fairbooru.org` and `fairbooru.org` in `docs/archive-access.md` and `docs/archive-media-delivery.md`, without weakening R2 privacy or archive authorization.

## Final phase: Cross-cutting verification

- [x] T012 Run `bash -n`, `bash test/deployment/unraid-deploy-test.sh`, `python test/deployment/unraid-compose-test.py`, `python test/deployment/unraid-workflow-test.py`, and `git diff --check`; record local results and unverified live-host prerequisites in `specs/002-unraid-dual-hosting/quickstart.md`.

## Dependencies & Execution Order

- T001 and T002 are independent setup work.
- T003 must precede T004 because deployment must fetch secrets before Compose; T005 follows both to test the interfaces.
- T006/T007 depend on the shared Compose and deploy scaffolding (T002-T005).
- T008/T009 depend on T003-T005 so the workflow invokes the tested Key Vault/deploy contract.
- T010/T011 depend on the hostname and host-gateway port contract from T002/T006.
- T012 depends on all implementation and documentation tasks.
- First MVP slice: T002-T007, delivering isolated, fail-closed Unraid Compose environments with synthetic test coverage. User Story 2 adds trusted release delivery; User Story 3 adds operator-ready host routing guidance.

## Parallel execution examples

- T001 can run alongside T002 because the documentation cleanup and new Compose files are separate paths.
- T008 can run alongside T010/T011 after the shared target names and host-gateway ports are fixed; the workflow and docs are separate files.
- T005 can be authored alongside documentation updates, but must be run after T003/T004 exist.

## Implementation strategy

1. Remove obsolete Azure deployment changes and establish the shared root-path Compose model.
2. Implement Key Vault file retrieval, deployment preflight, digest rollout and tests before enabling any workflow path.
3. Add the manual workflow with environment-scoped OIDC and production approval, then update the runbook.
4. Run all synthetic local checks. Do not configure or apply Crucible Caddy/network, DNS, Key Vault, or live deployment actions in this implementation.
