# Azure deployment plan

## Architecture and trust

Adapt the Azure hosting direction from `46c0c876` to the current release.
[Infrastructure](../../infra/main.bicep) creates the network, VM, identities,
two vaults, private Blob containers and optional cost alerts. A separate
[administrator deployment](../../infra/access.bicep) resolves the existing
identities and grants only vault and container access. The VM's root
service is trusted across environments. Only root retrieves runtime secrets.
Each GitHub identity requests releases in one environment. The operator controls
host code, configuration and funding. The [release contract](../../scripts/azure/contract.py)
defines accepted names, syntax, revision and image checksums. Runtime state
consists of per-project bind mounts, local active and prior release metadata,
temporary credentials and the shared traffic ledger.

The [host service](../../scripts/azure/host.py) checks the request, imports
local images, verifies the provider and grants, checks database compatibility,
backs up, migrates and checks health. The [development network](../../docs/azure-network.md)
exposes only S3Proxy through two restricted relays. Production has no membership.
[Recovery](../../docs/azure-backup.md) uses encrypted per-environment archives.

The [workflow](../../.github/workflows/deploy.yml) selects a verified
development run for manual promotion. After a [one-time operator upgrade](../../docs/azure-deployment.md#enable-github-promotion-once),
the host independently checks GitHub's public run, job and branch records
against the configured operator and the exact requested build. The Azure
publisher's permissions and release manifest stay unchanged. A failed
verification leaves the current application running.

## Constitution review

- Preserve private-by-default submissions, same-origin media checks and Janny
  decisions. Existing Google sign-in remains available during development
  staging. Production requires live lead authorization with volunteer access off.
- Reuse Phoenix, Ecto, worker and media pipelines. No new schema or JSON API.
  The fresh database loads the structure dump. No automatic import or deletion.
- Treat the tunnel and vault as external trust boundaries. Reject missing or
  mismatched configuration. Keep mail and production inactive until reviewed.
- Exercise runtime and deployment contracts in CI. Separate offline proofs
  from the [live acceptance sequence](quickstart.md).
