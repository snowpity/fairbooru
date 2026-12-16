# Operate Fairbooru on Azure

**Migration state at handoff** — The Azure workflow is gated off by default.
Crucible may still be serving development and the apex maintenance page.
Merging this change retires automatic releases to the old host. It does not
provision Azure, change DNS, enable email or launch production.

## Provision once

1. Confirm sponsorship funding, budget coverage and access with Snowpity.
   Follow the [infrastructure checks and Bicep deployment](azure-infrastructure.md).
   Have a group administrator [assign data access](azure-infrastructure.md#assign-data-access)
   before running the migration commands.
   Keep the deploy name and resource group `fairbooru` in East US. Use a single VM
   and stay within the $85 monthly operating target. Escalate projected excess
   or a VM change to the organization before provisioning.
2. Use a trusted Linux operator terminal with Azure CLI, Python 3.11+, Git, a
   private memory-backed `/dev/shm` and no shell tracing or CLI debug output.
   Confirm the active subscription, tenant, group outputs and managed identity.
   Generate the [offline recovery key](azure-backup.md). Review the exact Git
   revision. The bootstrap installs privileged code from **committed HEAD**.
   Run from a clean, reviewed checkout of current `master`.
3. Read the existing Google **client ID** from the current deployment or Google
   Cloud. Keep the secret in Key Vault. Prepare the two new vaults and initial
   configurations using the same subscription, operator and public key variables
   as in the linked instructions.

```
set -euo pipefail
git fetch origin master
test "$(git rev-parse HEAD)" = "$(git rev-parse origin/master)"
test -z "$(git status --porcelain)"
read -rp 'Workspace OAuth client ID: ' client
operator_command=(python3 -B scripts/azure/provision.py --subscription "$subscription")
"${operator_command[@]}" transfer
"${operator_command[@]}" configure --client-id "$client"
"${operator_command[@]}" install --backup-recipient "$recipient"
```

`transfer` reads metadata and copies only the [allowlisted Fairbooru
names](../scripts/azure/provision.py) for each environment from `janny-keys`.
The only unprefixed exception to the environment naming rule is
`fairbooru-google-workspace-client-secret`. Disabled and absent entries are
reported. Matching values are skipped. A differing destination stops the copy.
Previously used alternatives can be archived in the new vault without activating
them. Leave the old vault and Janny App Service references intact. Coordinate
rotation of the shared Google secret and mirrored development Janny token.

`configure` fills [development](../docker/azure/dev.env.example) and
[production](../docker/azure/prod.env.example) settings, deriving database user
and name from each credential pair. Expect a PostgreSQL URI with URL-encoded
credentials, host `postgres` and default port. A missing production database
leaves the sample defaults pending validation. The first publish creates
`runtime.env` and a content-addressed `versions/<sha256>.env` in each private
config container. Repetition preserves existing live files. To change settings,
validate a reviewed copy with `contract.check_config`, upload the version first
and then explicitly replace `runtime.env` in the same container. Dispatch a new
release. The host retains each active configuration for reboot.

`install` verifies the committed bootstrap archive by SHA-256 on the VM. It uses
administrator Run Command once after cloud-init finishes. The command installs
the fixed host services, starts traffic accounting, prints the VM WireGuard
public key and leaves Caddy off. If setup failed part way, inspect the VM
before retrying. Check `cloud-init status --long`, `fairbooru-check-data`,
`/var/lib/fairbooru-bootstrap.complete` and `systemctl list-timers 'fairbooru-*'`.
Use Azure VM Run Command for root instructions in this guide. No inbound SSH
rule is required. Avoid recording keys, credentials or container environment
output in command logs.

Guard changes to `scripts/azure`, `docker/azure` or `infra` separately from normal
image releases. Review and install an updated trusted host bundle out of band
before relying on new host behavior. Pause the release timer and wait for an
idle service before replacing installed code. Preserve the old bundle, vault
versions, `/etc/fairbooru*`, usage state and the mounted data disk. Never run a
publisher-provided script, Compose file or VM command.

## Configure GitHub

Use [GitHub Environments](https://github.com/snowpity/fairbooru/settings/environments)
with selected deployment branches limited to `master`. Compare each OIDC
subject with the immutable owner and repository IDs in the Bicep template.
Check that neither publisher inherits broad permissions or access to any vault.

| Environment variable           | development           | production                  |
| ------------------------------ | --------------------- | --------------------------- |
| `AZURE_TENANT_ID`              | Approved tenant       | Same tenant                 |
| `AZURE_SUBSCRIPTION_ID`        | Approved subscription | Same subscription           |
| `FAIRBOORU_AZURE_CLIENT_ID`    | `developmentClientId` | `productionClientId`        |
| `FAIRBOORU_STORAGE_ACCOUNT`    | `storageAccountName`  | `storageAccountName`        |
| `FAIRBOORU_PRODUCTION_ENABLED` | Unused                | `false` until launch review |

Keep `FAIRBOORU_AZURE_READY` unset or false at the repository level until the
staging checks below pass. Use the new publisher names. The old `AZURE_CLIENT_ID`
and shared vault settings have no role in this workflow. GitHub builds only a
successful push revision at the current head of `master`. It reads the three
private GHCR images by digest and uploads OCI archives and a final manifest.
The host checks target, freshness, archive checksums, architecture, revision,
image IDs and health. Deployment requests expire after 15 minutes if unclaimed.
The host records attempts, retries failed status delivery, and keeps the active
and previous application image tags. Re-dispatch a failed job with a fresh
run or attempt after correcting the cause. Check host state if polling timed out.

## Move development without simultaneous writers

1. Prepare the [disk 3 bridge and secret import](azure-network.md). Keep storage
   exclusively on `/mnt/disk3/fairbooru`. Use an empty development database and
   empty queues. Freeze uploads, drain work, back up the original deployment
   and stop the old app, worker, media and inner web services before final
   inventory and pairing. Keep S3Proxy and the shared outer proxy running.
   Disable the former application runner. If the development prefix contains
   media, preserve it and reconcile IDs with the operator before activation.
   Never delete objects to make the check pass. Verify the private relay on both
   sides, the VM metadata firewall and the systemd meter. Remove temporary
   migration permissions and vault IP exceptions as described in the infrastructure guide.
2. Confirm an active Workspace callback at
   `https://dev.fairbooru.org/auth/google/callback`, domain `snowpity.org`,
   the existing Janny service token and `FAIRBOORU_ART_LEADS=true`. Keep
   `FAIRBOORU_ART_ACCESS=false`, `FAIRBOORU_WORKSPACE_RELAY=false` and
   `SMTP_RELAY=mail.invalid`. Never authorize delivery using the old home IP.
3. On the VM run `touch /etc/fairbooru/dev-approved`. Set the repository
   variable `FAIRBOORU_AZURE_READY=true`. Dispatch **Fairbooru Azure deployment**
   from `master` for development. Later successful master builds request automatic
   development deployments. The initial setup loads the SQL structure and
   creates indexes. The host also checks signed object upload, metadata, ranges,
   deletion and live Janny access. Health checks include JS and CSS.
4. Verify `curl -fsS http://127.0.0.1:8091/sessions/new`, validate the installed
   Caddyfile and exercise host routing locally on a test port with a temporary
   config or a trusted staging certificate. Check private services and HTTP
   denial, network separation and loss/recovery of WireGuard. Confirm an
   [encrypted backup and restore drill](azure-backup.md) before cutover.
   Test CPU, RAM, disk and simultaneous indexing. Development has half the CPU
   share weight of production. Under pressure set `dev-hold` in `/etc/fairbooru`,
   touch `/srv/fairbooru/guard/dev-paused`, drain work and stop the development
   project. Leave the production project and meter running.
5. Enable the validated host proxy with `systemctl enable --now caddy`. At the
   approved cutover, point **only** the existing `dev` and `@` A records at
   `publicIpAddress`. Preserve mail, verification and unrelated records.
   Public certificate issuance may require the new DNS answers. Verify
   authoritative answers, independent resolvers, HTTPS and certificate names.
   Expect development sign-in 200 and apex maintenance 503. Check Google
   sign-in/out and permission revocation, then submit a disposable image as
   an authorized lead. Check thumbnails, tag editing, publication, private
   reversal, denied anonymous full and range reads, and cleanup. Never expose
   a real private asset as a test.
6. Retain the previous deployment and original configuration for seven days.
   After documented acceptance and rollback verification, retire the old
   Fairbooru identity's vault-wide grants and obsolete environment variables.
   Remove only the obsolete application services after the retention window.
   Preserve the private store, bridge, other Crucible sites and Janny.

**On an incident**, set the target `-hold` flag to block reconciliation, pause
development or remove `/srv/fairbooru/guard/prod-enabled`, and check
`journalctl -u fairbooru-release -u fairbooru-meter -u fairbooru-backup`.
An unsuccessful preflight leaves the application running. A failed pre-migration
backup restores the prior application. Once migration begins, an `interrupted`
marker blocks automatic restart on an unknown schema. Verify compatibility or
restore the matching backup into an isolated database, check media consistency,
then recover the matching configuration and image IDs from `active.json` or
`previous.json`. Clear the marker only after verifying the database, search
indexes, queue state and running images. Rehearse before cutover.

To reverse DNS, first stop the Azure writers, snapshot any new records and
objects and reconcile post-cutover changes. Restore the original A records and
verified application release on Crucible. Never allow both deployments to write
the same prefix. Guard against stale DNS until the previous TTL expires.
A tunnel interruption can leave an in-flight upload pending. Confirm source
retention and object state before restarting the app or asking for resubmission.

## Production launch is independent

Keep apex maintenance until the organization supplies an approved private bucket.
The current activation policy accepts an R2 S3 endpoint, HTTPS port 443, region
`auto` and `fairbooru-prod/`. A different provider needs a reviewed endpoint
policy and signed compatibility checks. Confirm separate write and web read
credentials. Deny web access to private archive objects at the store. A bucket-wide
read key alone fails that requirement. Verify an independent database, independent
production Janny service authorization for the apex origin, production Google
callback, backup recovery and capacity. Verify that production cannot read any
development keys, storage, networks or data. Neither application may reach IMDS.
The VM administrator remains trusted across both environments.

Require independent reviewers and prevent self-review on the production
environment. Set `FAIRBOORU_PRODUCTION_ENABLED=true` only once prerequisites
are verified. A trusted operator must create `/etc/fairbooru/prod-approved`
and `/etc/fairbooru/promote-<development-run-id>-<attempt>` after checking the
healthy development release summary. Dispatch production with that exact
development release ID including the attempt. It must still be active at the
current master revision. The host tags the same three verified Docker image IDs,
runs the private production storage check and validates port 8092. Remove the
per-release approval after use. Only then create `/srv/fairbooru/guard/prod-enabled`
and verify the public site. Remove that file to immediately restore maintenance.

Volunteer access and delivery remain separate. Before changing both flags
together, confirm Janny supports the selected origin. Have the Workspace
administrator authorize the Azure outbound address and `fairbooru@snowpity.org`.
Verify TLS, sender acceptance, a controlled invitation and recovery. Keep the
flags off until the administrator approves the test.
