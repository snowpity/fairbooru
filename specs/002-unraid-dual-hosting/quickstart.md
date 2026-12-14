# Quickstart: validate dual Unraid deployment scaffolding

These are local/synthetic checks only. They do not connect to Crucible, Azure,
Key Vault, Cloudflare or DNS, and do not deploy.

The first development run can serve a static setup page while access approval
is off. Confirm this job separately from a full archive deployment. Verify that
production never selects it, and that replacing a setup page leaves any existing
release and unrelated containers intact.

## Prerequisites

- Bash (Git Bash on Windows is sufficient for the shell tests).
- Python 3 and Docker Compose 2.30+ for Compose raw-env parsing.
- The repo checkout at the feature branch.

## Run focused validation

```sh
bash -n scripts/unraid/fetch-key-vault-secrets.sh scripts/unraid/deploy.sh test/deployment/unraid-deploy-test.sh
bash test/deployment/unraid-deploy-test.sh
python test/deployment/unraid-compose-test.py
python test/deployment/unraid-workflow-test.py
git diff --check
```

The shell test uses a fake Azure CLI and fake Docker CLI with synthetic values.
It proves prefixed Key Vault values reach only their service-scoped files and
the single shared Google OAuth secret is fetched under one name for both targets,
missing OIDC/Key Vault configuration or access approval, vault-mode mismatch,
unconfirmed Caddy reachability, and malformed/missing/placeholder secrets fail
before deployment, releases match the triggering SHA, production remains
gated, and failed health checks do not delete appdata state.
The Compose test uses synthetic environment files and checks both project
names, private state, distinct bind mounts under each appdata directory,
host-gateway-only web ports, and service secret scoping.

Use the same synthetic bucket name for both targets. Confirm that the workflow
sets `FAIRBOORU_OBJECT_PREFIX` to the matching Compose project name and that
app, worker and web agree. Check rejection of a mismatched or missing prefix,
a manual host override and a storage-enabled rollback to an older release
without a prefix. Test the same relative key in each target and verify that
local Compose still uses the unprefixed key.

For disk 3, the synthetic deployment test checks seven required secret reads,
disabled web credentials, the optional paired Janny configuration, internal
network enforcement and rollback with the saved overlay. It simulates a failed
probe before app shutdown. A live deployment must verify the actual store.

The Art rollout cases exercise the paired opt-ins, disabled rollback, one
additional Janny token read, no SMTP credentials and failures of both candidate
checks. Run `mix test test/philomena/mailer/workspace_relay_test.exs` inside
the test app container for simulated TLS and message handling. The disposable
storage integration also evaluates the production mail configuration.
Actual invitation delivery requires a separate approved recipient check.

Preflight also warns below 20 GiB free on the appdata filesystem, stops below
10 GiB, and refuses to deploy if legacy named volumes for the target are still
present. It never copies or deletes old volumes. A one-time root helper in the
stateful service images sets only the bind-directory ownership; it does not
recursively rewrite existing file ownership. Confirm migrated directory
ownership before using pre-existing appdata data.

The workflow check verifies master-push and manual development/production
triggers and confines `id-token: write` to the deploy job. Master pushes select
development; manual dispatch can select production. The deploy job uses
`fairbooru-dev`; builds stay on GitHub-hosted `ubuntu-latest`. Production also requires a target
Environment with review protection and `FAIRBOORU_PRODUCTION_ENABLED=true`;
without the variable, preflight fails before Azure login or Docker service
changes.

Synthetic checks cover `shared-rbac-secret-scope` and `shared-rbac-vault-wide`.
Both require RBAC metadata before any download. The vault-wide case also
checks approval, 12 development names, the shared Google secret and health
requests for the rendered Phoenix asset URLs. Actual role scope and live
asset delivery require separate verification.

## Original scaffolding verification

- `bash -n scripts/unraid/fetch-key-vault-secrets.sh scripts/unraid/deploy.sh test/deployment/unraid-deploy-test.sh` — passed.
- `bash test/deployment/unraid-deploy-test.sh` — passed with synthetic Azure CLI and Docker CLI; includes shared-vault environment prefixes, placeholder/missing/malformed secret rejection, missing OIDC identity, unconfirmed Caddy-to-host reachability, production gate, appdata storage checks, and rollback.
- `python test/deployment/unraid-compose-test.py` — passed; Compose model verified with synthetic secrets and environment values.
- `python test/deployment/unraid-workflow-test.py` — passed; verifies master-push development routing, manual target choice, and deploy-only OIDC permission.
- Local documentation links and `git diff --check` — passed.
- This original synthetic run included no live Unraid, Caddy, DNS, Key Vault, R2 or deployment validation.

## Before enabling media

The operator subsequently confirmed Workspace sign-in on development. Live
R2 storage remains unverified. Keep sign-in-only mode through the first
prefix-aware development upgrade. On a later release follow the
[disk 3 instructions](../../docs/unraid-deployment.md#development-storage-on-disk-3)
for development or the [shared R2 checklist](../../docs/unraid-deployment.md#shared-private-r2-bucket).

For each target confirm the GitHub Environment identities, variables and
protections, Azure CLI/OIDC/Key Vault permissions, host `.env` files, a unique
private subnet for each environment, and Caddy's reachability to the Docker
bridge host gateway. Inspect the complete active Caddyfile before drafting any
route. The exact Caddy edit and DNS changes require their own approval.
Preflight expects `FAIRBOORU_WEB_BIND_IP=172.17.0.1` and keeps the separate
route-confirmed flag false until both `172.17.0.1:8091` and `:8092` are verified
from Caddy.
