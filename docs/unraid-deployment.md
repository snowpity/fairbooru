# Fairbooru deployment on Crucible Unraid

> **Legacy application host.** These workflow instructions describe the deployment at
> [c1a62eaa](https://github.com/snowpity/fairbooru/tree/c1a62eaa).
> The [Azure workflow](azure-deployment.md) replaces automatic Crucible releases.
> Keep the established host available through cutover and retain its configuration for
> seven days afterward. The [private development store](azure-network.md) remains on disk 3.

## First development deployment

Until the development Environment has `FAIRBOORU_KEY_VAULT_ACCESS_APPROVED=true`,
a trusted `master` push or manual development run serves a static setup page at
`172.17.0.1:8091` on Crucible. It skips an existing application release.
This job needs no application credentials or access to the vault. The image build
runs separately. A successful setup page does not verify Phoenix, R2 or sign-in.

Before enabling the full release, verify Caddy can reach the private endpoint,
the proxy address, dev configuration, Azure roles, and populated secret names.
On the first application deployment, the release script retires only the labelled
setup container after database setup and before the web service starts.
The production target has no placeholder deployment.

### Test Workspace sign-in before configuring mail and R2

The operator confirmed Google Workspace sign-in on development. R2 storage
and production activation remain separate rollout steps.

For an empty development archive, set `FAIRBOORU_SIGN_IN_ONLY=true` in the
development host configuration. Set `S3_HOST=storage.invalid`,
`S3_BUCKET=disabled` and `SMTP_RELAY=mail.invalid`. Supply a sender address.
Omit `FAIRBOORU_JANNY_ORIGIN` and leave optional secret retrieval empty.
The deployment rejects this setting in production.

This starts the normal Phoenix release with a persistent development database.
The runner uses OIDC to read the five application and database settings
(`secret-key-base`, `database-url`, `anonymous-name-salt`, `password-pepper`,
`otp-secret-key`), `postgres-password` and the shared Google secret. Mail and
storage use disabled credentials. No staff grants are provided. Only test
sign-in and browsing. For development media, switch to
[disk 3](#development-storage-on-disk-3) or complete the
[shared R2 setup](#shared-private-r2-bucket) with mail and the full secret set.

On the first approved deployment, a pending proxy address
(`FAIRBOORU_CADDY_TRUSTED_IP=REPLACE_WITH_CONFIRMED_CADDY_PEER_IP`) triggers
a temporary probe on the planned development network. It reports the source
address seen from outer Caddy and removes its temporary resources. Confirm the
measured address and the port 8091 route before setting the host's proxy and
reachability values. The release preflight still checks both settings.

## Target environments

The requested target is two independent Fairbooru environments on the Crucible
Unraid server:

| Environment | Public hostname     | Appdata directory                  | Compose project  | Automatic R2 key prefix |
| ----------- | ------------------- | ---------------------------------- | ---------------- | ----------------------- |
| Development | `dev.fairbooru.org` | `/mnt/user/appdata/fairbooru-dev`  | `fairbooru-dev`  | `fairbooru-dev/`        |
| Production  | `fairbooru.org`     | `/mnt/user/appdata/fairbooru-prod` | `fairbooru-prod` | `fairbooru-prod/`       |

Both use the public root path. The standard storage configuration shares one
private R2 bucket. Development can use an isolated S3Proxy on disk 3 instead.
Application secrets use the
existing `janny-keys` Azure Key Vault with environment-prefixed secret names,
retrieved through separate GitHub OIDC identities. There is no fallback to a
host `.env` containing secrets.

Read-only host evidence reported an Unraid 7.2.4 server at LAN address
`192.168.4.67`, an existing Caddy container binding host ports 80/443, Caddy
on Docker's `bridge` network at `172.17.0.4` with host gateway
`172.17.0.1`, configuration under `/mnt/user/caddy`, and Caddy state under
`/mnt/user/appdata/caddy`. Existing `mlptg.net` and `numget.net` vhosts must be
preserved. The repository has one self-hosted runner registration labelled
`fairbooru-dev`; the current runner container is named `fairbooru-dev` and has
the Docker socket plus both `/mnt/user/appdata/fairbooru-dev` and
`/mnt/user/appdata/fairbooru-prod` mounted. Do not register another runner.
The runner is reported online with labels `self-hosted`, `Linux`, and `X64`.
A read-only dashboard observation reported 32 GiB RAM,
21.5 GiB free memory, and the Docker vDisk at 73% used at that time; these
values can change and are not deployment guarantees.

The workflow uses existing runner mounts, appdata roots, outer Caddy routes,
DNS and Azure resources. The static page can run before the application
credentials are ready. A full deployment checks the target configuration,
runner access and gateway settings before Azure login. It retrieves required
secrets before starting the application services.

## Deployment and trust model

`.github/workflows/deploy.yml` runs on pushes to `master` and on
`workflow_dispatch` from `master`. Push-triggered runs always select
development; manual dispatch can select either target. The build job runs on
GitHub-hosted runners and publishes immutable app, inner Caddy/web, and
media-processor image digests from the exact triggering commit. Its short-lived
artifact contains a [release manifest](../specs/002-unraid-dual-hosting/contracts/release-manifest.md)
with three image digests, the full commit SHA, an empty public base path and
the target's object prefix. After a successful rollout the controller saves
this manifest as `active-release.env` in the target's appdata directory.

Pull-request validation and image builds run on GitHub-hosted runners without
Key Vault access. The development setup and application deployment jobs use
the existing `[self-hosted, fairbooru-dev]` runner on Crucible. Only the
application deployment job requests an OIDC token.

Development uses the `development` GitHub Environment and is deployed
automatically on `master` pushes. Production uses the
`production` Environment, which must be configured with required reviewers,
prevent-self-review, and a `master` deployment branch rule before use. The
development and production jobs share the same Unraid host and Docker socket;
Compose projects and data are isolated, but this host is a shared trust
boundary. Only trusted deployment workflows may execute on the runner.
Keep production disabled until an independent review gate is configured and
tested. Setting the environment flag alone does not enforce reviewer approval.

Both appdata paths must be mounted into the existing runner container at the
same absolute paths. Read-only evidence reports these mounts are present; this
scaffold does not recreate or edit the runner container.

## Azure Key Vault and GitHub OIDC prerequisites

Use the existing RBAC-enabled Key Vault named `janny-keys`; do not create a
second vault or another runner for Fairbooru. Use the separate Entra federated
identity registered for each GitHub Environment. The runner needs Azure CLI
2.30+ and HTTPS access to `janny-keys`. Development installs a temporary CLI
when missing. Production requires a preinstalled CLI.

Set these **non-secret identifiers/configuration values** in each GitHub
Environment's variables:

| Variable                               | Purpose                                                                                                  |
| -------------------------------------- | -------------------------------------------------------------------------------------------------------- |
| `AZURE_CLIENT_ID`                      | That environment's Entra federated identity                                                              |
| `AZURE_TENANT_ID`                      | Entra tenant                                                                                             |
| `AZURE_SUBSCRIPTION_ID`                | Subscription containing `janny-keys`                                                                     |
| `FAIRBOORU_KEY_VAULT_NAME`             | `janny-keys` in both environments                                                                        |
| `FAIRBOORU_KEY_VAULT_ACCESS_MODE`      | `shared-rbac-vault-wide` for development. Select an approved mode below for production.                  |
| `FAIRBOORU_KEY_VAULT_ACCESS_APPROVED`  | Keep unset/false until the access-model decision and corresponding permissions are explicitly approved   |
| `FAIRBOORU_KEY_VAULT_SECRET_PREFIX`    | `fairbooru-development-` for `development`; `fairbooru-production-` for `production`                     |
| `FAIRBOORU_OPTIONAL_KEY_VAULT_SECRETS` | Optional comma-separated suffixes to retrieve, e.g. `camo-key,janny-token`                               |
| `FAIRBOORU_PRODUCTION_ENABLED`         | Set to `true` only in `production` after required protection rules are configured; otherwise unset/false |

In addition, set `FAIRBOORU_PRODUCTION_ENABLED=true` in the `production`
Environment only after required reviewers, prevent-self-review, and the
`master` deployment branch restriction have been configured. An absent
production environment variable makes the repository deployment preflight
fail closed, including when GitHub auto-creates an Environment on first use.
Keep this variable unset until those GitHub controls are active.

### Required Key Vault access decision

Development uses `shared-rbac-vault-wide` on the existing RBAC-enabled
`janny-keys` vault in `janny-tools`. The requested roles for the
`fairbooru-development` service principal are [Reader](https://learn.microsoft.com/en-us/azure/role-based-access-control/built-in-roles/general#reader)
for the vault metadata check and [Key Vault Secrets User](https://learn.microsoft.com/en-us/azure/key-vault/general/rbac-guide)
for secret values, both at the vault resource scope. An Azure administrator
must confirm the assignments. The workflow does not grant any roles.

**Vault-wide access lets this identity read all secrets in the vault**,
including production credentials and `service-account-information`.
The fetcher requests only the target names and the shared Google secret.
Those name checks do not limit the identity’s Azure permissions.
Choose and approve the production identity’s scope separately.

Other supported modes are available for deployments with different permissions.

- `shared-rbac-secret-scope` uses `janny-keys` with **Key Vault Secrets User**
  on individual target secrets and the shared Google secret.
- `dedicated-vault-rbac` requires an explicitly configured, RBAC-enabled vault
  with access to the required secrets.
- `shared-access-policy-broad` applies only if `janny-keys` uses Access
  Policies. Its secret read access is also vault-wide.

Every mode requires permission to read vault metadata. Preflight checks
`FAIRBOORU_KEY_VAULT_ACCESS_APPROVED=true` and the selected mode before
Azure login. Before downloading any secret, the fetcher checks the vault’s
authorization model. This check cannot verify the scope of a role assignment.
Confirm that scope separately with the administrator.

Configure each Entra federation for the exact GitHub repository and Environment
subject: `repo:<owner>/<repo>:environment:development` and
`repo:<owner>/<repo>:environment:production` (or the immutable subject form
actually emitted by this repository). The issuer is
`https://token.actions.githubusercontent.com` and the
audience is `api://AzureADTokenExchange`. The subject format may be name-based
or immutable depending on repository settings; verify the actual emitted
`sub` claim rather than guessing it. Use separate identities for
`development` and `production`. Verify vault firewall and endpoint reachability from Crucible.

No Azure client secret or Fairbooru application secret belongs in GitHub
variables, GitHub secrets, repository files, image build arguments, or build
artifacts. If OIDC, Azure CLI, vault permissions, network reachability, or any
required secret is missing, preflight fails closed. Do not substitute `.env`
secret values or another vault.

The fetcher downloads each value directly to a temporary file with restrictive
permissions, rejects empty/multiline values, stages the complete set, then
atomically replaces each service-scoped file:

- `.secrets.env` for app/worker only;
- `.google-workspace.secrets.env` for the one shared Google client secret, app/worker only;
- `.postgres.secrets.env` for PostgreSQL only; and
- `.web.secrets.env` for the web proxy's read-only R2 credential or disabled values in sign-in-only and disk 3 modes.

The files live inside the corresponding target appdata directory with mode
`0600`. The workflow never prints their values or uploads them. They remain on
the host for service recreation; container inspection and Docker socket access
are therefore privileged operations.

### Key Vault secret names

Use the existing `janny-keys` vault. Prefix every secret suffix below with
`fairbooru-development-` for development or `fairbooru-production-` for
production. Values are separate per environment. Do not change any existing
Janny secret. Keep separate R2 credentials for each environment and each
role (app/worker and read-only web). Share only the Fairbooru bucket across
targets. Keep Janny storage and credentials separate.

| Purpose                                  | Secret name                                                                                                            |
| ---------------------------------------- | ---------------------------------------------------------------------------------------------------------------------- |
| Phoenix secret                           | `secret-key-base`                                                                                                      |
| Database connection URL                  | `database-url`                                                                                                         |
| Anonymous salt, password pepper, OTP key | `anonymous-name-salt`, `password-pepper`, `otp-secret-key`                                                             |
| SMTP user/password                       | `smtp-username`, `smtp-password`                                                                                       |
| App/worker R2 write credentials          | `s3-access-key-id`, `s3-secret-access-key`                                                                             |
| Web R2 read-only credentials             | `web-s3-access-key-id`, `web-s3-secret-access-key`                                                                     |
| PostgreSQL password                      | `postgres-password`                                                                                                    |
| Shared Google OAuth client secret        | `fairbooru-google-workspace-client-secret` (same secret for both targets)                                              |
| Optional integrations                    | `alt-s3-access-key-id`, `alt-s3-secret-access-key`, `camo-key`, `janny-token`, `hcaptcha-secret-key`, `tumblr-api-key` |

For example, the development Phoenix key is
`fairbooru-development-secret-key-base`; the production key is
`fairbooru-production-secret-key-base`. The Google client secret is shared at
the application level and is not environment-prefixed.

### Placeholder secrets to fill

The required set consists of 12 names per environment plus the single shared
`fairbooru-google-workspace-client-secret`. Both deployment identities need
access to that shared secret. Keep the other 24 names environment-specific.
Check for existing entries by name before adding a missing one. Never replace
an existing value with a placeholder. For new names, the operator can use
`__FAIRBOORU_FILL_ME__` during setup. The fetcher rejects that marker and
reports the name to fill before starting services.

Optional integration suffixes should be created only when the integration is
enabled. List selected suffixes (comma-separated, without the environment
prefix) in that GitHub Environment's `FAIRBOORU_OPTIONAL_KEY_VAULT_SECRETS`;
the fetcher adds the appropriate prefix. The two `alt-s3-*` names must be
selected together. In per-secret RBAC mode, include a grant for each optional
secret the target uses.

`PGUSER`, `PGDATABASE`,
OAuth client IDs, callback URLs, mail relay host, and R2 endpoint/bucket names
are non-secret settings in the target `.env`.

## Non-secret host configuration

The operator creates one non-secret `.env` in each appdata directory. Do not
paste secret values into it. If the existing development `.env` has secrets,
do not print, copy, or commit it; migrate values to its Key Vault out of band.
The deployment preflight rejects known secret-key names in `.env`.

The table shows standard R2 settings. For development with disabled cloud
endpoints, use the overrides in the [disk 3 instructions](#development-storage-on-disk-3).

| Key                                                                                             | Development                                                   | Production                                            |
| ----------------------------------------------------------------------------------------------- | ------------------------------------------------------------- | ----------------------------------------------------- |
| `APP_ORIGIN`                                                                                    | `https://dev.fairbooru.org`                                   | `https://fairbooru.org`                               |
| `FAIRBOORU_BASE_PATH`                                                                           | Empty                                                         | Empty                                                 |
| `SITE_DOMAINS`, `CDN_HOST`                                                                      | `dev.fairbooru.org`                                           | `fairbooru.org`                                       |
| `GOOGLE_WORKSPACE_CLIENT_ID`                                                                    | Same public Workspace OAuth client ID for both                | Same public Workspace OAuth client ID for both        |
| `GOOGLE_WORKSPACE_REDIRECT_URI`                                                                 | `https://dev.fairbooru.org/auth/google/callback`              | `https://fairbooru.org/auth/google/callback`          |
| `FAIRBOORU_PROJECT_NAME`                                                                        | `fairbooru-dev`                                               | `fairbooru-prod`                                      |
| `FAIRBOORU_PRIVATE_SUBNET`                                                                      | Unique Docker `/24` selected after network inspection         | Different unique Docker `/24`                         |
| `FAIRBOORU_WEB_IP`                                                                              | Static web IP inside development subnet                       | Static web IP inside production subnet                |
| `FAIRBOORU_WEB_BIND_IP`                                                                         | `172.17.0.1` (Docker bridge host gateway)                     | `172.17.0.1` (Docker bridge host gateway)             |
| `FAIRBOORU_WEB_PORT`                                                                            | `8091`                                                        | `8092`                                                |
| `FAIRBOORU_CADDY_TRUSTED_IP`                                                                    | Caddy peer IP/CIDR seen by inner web after route verification | Same confirmed source where applicable                |
| `FAIRBOORU_CADDY_REACHABILITY_CONFIRMED`                                                        | `true` only after a separate Caddy-to-host route test         | `true` only after a separate Caddy-to-host route test |
| `PGUSER`, `PGDATABASE`                                                                          | Development database name/user                                | Different production database name/user               |
| `S3_REGION`, `S3_SCHEME`, `S3_PORT`                                                             | `auto`, `https`, `443`                                        | `auto`, `https`, `443`                                |
| `S3_HOST`, `S3_BUCKET`                                                                          | Private R2 account endpoint and shared Fairbooru bucket name  | Same endpoint and bucket name                         |
| `MAILER_ADDRESS`, `SMTP_RELAY`, `GOOGLE_WORKSPACE_CLIENT_ID`, `GOOGLE_WORKSPACE_HOSTED_DOMAINS` | Environment's non-secret settings                             | Environment's non-secret settings                     |

Use the same Google Workspace OAuth client ID and one shared Key Vault client
secret value for both targets. Register
both redirect URIs on the OAuth client. The host `.env` files keep distinct
redirect URIs because the hostnames differ.

`FAIRBOORU_PRIVATE_SUBNET` must not overlap any existing Crucible Docker
network or the other Fairbooru target. `FAIRBOORU_WEB_IP` must be available in
that subnet. The web service binds its published host port only to Docker's
bridge host gateway `172.17.0.1`; do not change it to `0.0.0.0` or the LAN
address. The current Caddy container is reported at `172.17.0.4`, and the
existing Caddyfile uses the `172.17.0.1` host-gateway pattern for other
services. Keep the explicit route-confirmation gate until the Fairbooru ports
have been checked from Caddy.

## Compose and storage isolation

`docker/unraid/compose.yml` is shared by both targets, but the deployment
script supplies fixed project names and appdata paths. PostgreSQL, OpenSearch
and Valkey use bind mounts under each target's appdata directory:

| Service    | Development path                                  | Production path                                    |
| ---------- | ------------------------------------------------- | -------------------------------------------------- |
| PostgreSQL | `/mnt/user/appdata/fairbooru-dev/data/postgres`   | `/mnt/user/appdata/fairbooru-prod/data/postgres`   |
| OpenSearch | `/mnt/user/appdata/fairbooru-dev/data/opensearch` | `/mnt/user/appdata/fairbooru-prod/data/opensearch` |
| Valkey     | `/mnt/user/appdata/fairbooru-dev/data/valkey`     | `/mnt/user/appdata/fairbooru-prod/data/valkey`     |

These are real host directories, not Docker named volumes, so database/index/
queue data stays outside Docker's vDisk. The deploy script creates the
directories under the selected appdata root and sets the directory ownership
required by each image without recursively changing ownership of existing
files. No service state is stored in the repository checkout. The web service
binds container port 80 to `172.17.0.1:8091` for development or
`172.17.0.1:8092` for production; it does not bind to `0.0.0.0` or the LAN
address. App, worker,
media processing, database, search and queue remain on their target's private
Docker network. The inner Caddy serves HTTP on port 80; the existing outer
Caddy owns public TLS on ports 80/443.

The existing Caddy container is reported on Docker's `bridge` network. Whether
it can reach the Fairbooru listeners on the host gateway is not yet verified.
The host-gateway route pattern exists in the current Caddyfile for other
services, but Fairbooru must be tested separately. The deployment preflight requires
`FAIRBOORU_CADDY_REACHABILITY_CONFIRMED=true`, which the operator may set only
after confirming Caddy can reach `172.17.0.1:8091` and `172.17.0.1:8092`. If
either route is unreachable, keep deployments disabled and obtain approval for
another host-gateway-based design rather than widening the host binding.

Preflight checks the free space on the target appdata filesystem: below 20 GiB
it warns, and below 10 GiB it blocks deployment. This is a conservative floor,
not a sizing estimate; verify actual PostgreSQL/OpenSearch needs and all other
Unraid shares before activation. Monitor Docker vDisk separately in Unraid:
the runner cannot reliably infer the host vDisk's overall capacity from its
container namespace. The reported 73% usage is a point-in-time observation,
not an automated preflight measurement. Container logs remain on Docker's
storage and have per-container rotation limits.

The prior Compose template used named volumes such as
`fairbooru-dev-postgres`, which reside in Docker storage. Before enabling the
new bind-mount deployment, preflight checks for those legacy volume names and
stops if any are found. It does not copy, delete, or migrate them. The operator
must separately plan and approve a verified data migration into the
corresponding appdata `data/` directories, confirm database/index integrity,
and then explicitly remove only the migrated legacy volumes before deployment.
Never start the new stack against empty bind directories while expecting the
old database to be present, and never let this deploy script perform the
migration or cleanup.

## Development storage on disk 3

Use only on `dev.fairbooru.org` after a prefix-aware release is active. In
the development host `.env` set `FAIRBOORU_LOCAL_STORAGE=true` and remove
`FAIRBOORU_SIGN_IN_ONLY` or set it to `false`. Keep `S3_HOST=storage.invalid`,
`S3_BUCKET=disabled` and initially `SMTP_RELAY=mail.invalid`. Omit `ALT_S3_BUCKET`.
Leave the other host settings intact. This mode uses the same seven Key Vault
values as sign-in-only mode. For staff uploads, set
`FAIRBOORU_JANNY_ORIGIN=https://janny-tools-aqajdeb9cyhueydv.eastus-01.azurewebsites.net`
in the host `.env` and set
`FAIRBOORU_OPTIONAL_KEY_VAULT_SECRETS=janny-token` in the development
GitHub Environment. Otherwise omit both settings.

With these paired settings the deployment tests the v2 service before downtime.
Leave both invitation flags off and keep `SMTP_RELAY=mail.invalid` to test
leads first. Sign out and back in with Google after an [Art appointment](archive-access.md).
The session binds to the current appointment. Removing Art immediately denies
protected requests. Reappointment requires another fresh login. Other Workspace
members retain ordinary sign-in and public browsing. No volunteer mail is sent.
To disconnect Janny entirely, remove the origin and optional secret together
with invitations disabled and redeploy.

Only app and worker join the existing internal `fairbooru-storage_default`
network and use S3Proxy at `http://store:8080`, bucket `fairbooru`, prefix
`fairbooru-dev/`. Web proxies protected archive requests to Phoenix. Its direct
object routes stay disabled. Bucket data and storage keys stay on disk 3,
outside appdata. The helper verifies the healthy store's image and writable
disk 3 mount and rejects nested mounts under `/state`. It checks the root-owned XFS directory
`/mnt/disk3/fairbooru/state/private` (`0700`) and its root-owned `identity` and
`credential` files (`0600`). It creates `0400` copies for UID 1000 under
`private/phoenix`, mounted read-only at `/run/fairbooru-storage`.

Before stopping the previous app or migrating, the deployment verifies a
signed synthetic PNG upload, archive HEAD, range reads and deletion. Failure
leaves the previous release running. This check grants no user permissions.
There is no automatic copy or fallback between disk 3 and R2.

### Art access and invitation email

Volunteer access and restrictive Google sign-in are opt-ins for disk 3 development only. Keep them off on the
first upgrade so the previous release is safe to restore. The first rollout
applies the volunteer account migration and records `FAIRBOORU_ART_RELEASE=false`
in `active-release.env`. It does not start the invitation worker.

Before activation, confirm that Janny serves the v2 contract, its service
token matches `fairbooru-development-janny-token` in Key Vault and the
development GitHub Environment has `FAIRBOORU_OPTIONAL_KEY_VAULT_SECRETS=janny-token`.
Authorize Crucible's outbound IP and the sender in the Workspace SMTP relay.
On a later release, set these values together in the development host `.env`.

```dotenv
FAIRBOORU_ART_ACCESS=true
FAIRBOORU_WORKSPACE_RELAY=true
FAIRBOORU_JANNY_ORIGIN=https://janny-tools-aqajdeb9cyhueydv.eastus-01.azurewebsites.net
SMTP_RELAY=smtp-relay.gmail.com
SMTP_PORT=587
MAILER_ADDRESS=fairbooru@snowpity.org
```

The eight Key Vault reads include Janny and the seven sign-in settings.
This relay uses IP authorization without SMTP credentials. The deployment
checks Janny authentication and a verified STARTTLS handshake with the approved
envelope sender before downtime. It resets the envelope without submitting
a recipient or message. A passing check does not prove inbox delivery.
Test an invitation and password reset with an approved test recipient.
Never paste links, tokens, email content or raw relay responses into logs.

To disable volunteer access, set both opt-ins to `false` and restore `SMTP_RELAY=mail.invalid`
together, then redeploy. Keeping the Janny pair preserves lead access. Automatic rollback requires both the current host
opt-in and the previous installed release's opt-in to restart the invitation
worker. If the two differ, reconcile the host settings with the disabled
state before any manual service recreation. Keep the disk 3 storage and
standard Workspace sign-in settings in place.

## Shared private R2 bucket

Configure the same private R2 endpoint and bare bucket name on both managed
targets. Keep public bucket access disabled. The workflow sets
`FAIRBOORU_OBJECT_PREFIX` to the exact Compose project name without a trailing
slash. Preflight checks this against the selected target and rejects a manual
prefix in the host `.env`. Leave `S3_BUCKET` free of paths. The application and
inner Caddy add the slash when resolving object keys. Public URLs stay the same.
Local Compose continues to use unprefixed keys in its S3 proxy.

| Browser path   | Object key under the target prefix              | Reader                      |
| -------------- | ----------------------------------------------- | --------------------------- |
| `/img/…`       | `images/…` including full files and derivatives | Phoenix after authorization |
| `/avatars/…`   | `avatars/…`                                     | Web                         |
| `/spns/…`      | `adverts/…`                                     | Web                         |
| `/badge-img/…` | `badges/…`                                      | Web                         |
| `/tag-img/…`   | `tags/…`                                        | Web                         |

For example, `/tag-img/sample.png` uses `fairbooru-dev/tags/sample.png` on
development and `fairbooru-prod/tags/sample.png` on production. Missing files
stay missing. No reader retries an unprefixed key or the other target's key.

**Credential scope matters.** Ordinary [R2 API tokens](https://developers.cloudflare.com/r2/api/tokens/)
grant object access at bucket scope.
Prefixes separate application operations but cannot restrict what a credential
holder can access directly. Restrict app/worker access to the target prefix
and web reads to its four public asset directories using provider-enforced
permissions or an equivalent enforcing intermediary. A bucket-wide read-only
key would also expose private archive images to web. Verify the effective
permissions before enabling media. Keep web away from archive objects, even
for published images. R2 supports [temporary credentials](https://developers.cloudflare.com/r2/api/s3/temporary-credentials/)
with narrower scope. This deployment has no mechanism to refresh session tokens.

**Upgrade development in two releases.** Keep `FAIRBOORU_SIGN_IN_ONLY=true`
and the disabled endpoints for the first deployment of the prefix-aware
images. Confirm that revision is healthy and recorded as the active release.
Enable storage only on a subsequent deployment. Its rollback target will
then understand the prefixes. Rolling back directly to an older unprefixed
release with storage enabled could write objects at the bucket root.

**Before switching storage**, inventory existing objects in the previous
location, the bucket root and both target prefixes. If any exist, identify
their owner and back them up before copying. Pause writes and workers, resolve
collisions, then copy only confirmed objects to the matching prefix and verify
counts and checksums. The deployment never moves objects automatically. Keep
the source intact for rollback. If rolling back after new writes, reconcile
those writes before restoring the prior key layout. Follow the
[media cutover checks](archive-media-delivery.md) using synthetic assets.

## Existing Caddy and DNS

Squarespace A records for `dev.fairbooru.org` and `fairbooru.org` point to
the public Crucible ingress. Outer Caddy listens on the LAN at
`192.168.4.67:80/443`. Keep the LAN address out of public DNS. Preserve the
existing `mlptg.net` and `numget.net` sites when changing the proxy.

The development route proxies to `172.17.0.1:8091`. The apex returns a
maintenance response (HTTP 503) until production is approved. The planned
production upstream is `172.17.0.1:8092`. Check the active Caddy configuration
and the actual HTTPS responses after any route change. A saved configuration
alone does not prove that the server has loaded it.

Before a full deployment, verify the gateway paths from outer Caddy and
confirm its source address at the inner proxy. Leave
`FAIRBOORU_CADDY_REACHABILITY_CONFIRMED` disabled if either route is unverified.
The development placeholder cannot verify the production upstream. Register
each Workspace OAuth callback only after checking its public TLS certificate.

## Manual deployment and verification

1. Confirm the GitHub runner is online and the production appdata path is
   mounted into that runner at `/mnt/user/appdata/fairbooru-prod`. Confirm
   Azure CLI 2.30+, Docker, and Compose 2.30+ are installed in the runner
   container. Confirm the Caddy host binding, the tested Caddy-to-host route,
   and operator-made non-secret `.env` values. Do not create/attach Docker
   networks or print `.env` or any runtime secret file.
2. Resolve and approve one Key Vault access decision above. Configure separate
   Azure OIDC identities, the selected vault authorization mode and access
   grants (including shared access to `fairbooru-google-workspace-client-secret`),
   and GitHub Environment variables. Keep
   `FAIRBOORU_KEY_VAULT_ACCESS_APPROVED` unset until the decision and
   permissions are finalized.
   Configure required reviewers and branch restrictions on `production`.
   OIDC subject must exactly match the claim emitted for that GitHub
   Environment.
3. Only after the Caddy-to-host port path has been verified, the exact Caddy
   edit is separately approved, and DNS, Key Vault, storage and runner prerequisites
   have been separately approved and configured, dispatch **Fairbooru Unraid
   deployment** from `master` and choose `development` or `production`.
   Production waits for its required reviewer approval. The build job publishes
   image digests; the deploy uses those digests and the exact dispatched SHA.
4. Verify the run SHA without printing secrets:

   ```sh
   gh run view <run-id> --json headSha,status,conclusion
   ```

   `headSha` must equal the full SHA selected when the workflow was dispatched.

5. After a successful deployment, inspect only service status and health:

   ```bash
   cd /mnt/user/appdata/fairbooru-dev || exit 1
   revision=$(awk -F= '$1 == "FAIRBOORU_RELEASE_REVISION" { print $2 }' \
     active-release.env)
   files=(-f "compose-$revision.yml")
   if grep -Fxq 'FAIRBOORU_DISK3_RELEASE=true' active-release.env; then
     files+=(-f "compose-$revision.yml.storage.yml")
   fi
   docker compose --project-name fairbooru-dev \
     --project-directory /mnt/user/appdata/fairbooru-dev \
     --env-file .env --env-file active-release.env \
     "${files[@]}" ps
   ```

   Use `fairbooru-prod` and `/mnt/user/appdata/fairbooru-prod` for production.
   Do not run `docker compose config` without `--quiet`, `docker inspect` on
   service environments, `env`, or commands that print secret files.

6. After separately approved DNS/TLS configuration, test each HTTPS hostname,
   Workspace sign-in, and protected archive media with synthetic fixtures.
   Follow the media authorization checks in
   [`archive-media-delivery.md`](archive-media-delivery.md); do not use real
   artwork or expose R2 object URLs.

**Rollback.** On a failed upgrade the controller restores the previous images
using `.previous-release.env` and that revision's saved Compose files.
For manual recovery after a failed upgrade, first verify `active-release.env`
still names the previous healthy revision. Use the status command above with
its exact files, replacing `ps` with
`up -d --no-deps --force-recreate --wait --wait-timeout 240 app worker mediaproc web`.
Stop if a required overlay is missing. Recheck health and storage afterward.

Never use `docker compose down -v`, remove appdata directories, or remove
legacy volumes before a separately planned and verified migration. Reuse
neither target's release files in the other, and do not test rollback by
deliberately breaking a live release. SQL/search migrations are not automatically reversed when
image digests are rolled back; schema changes must remain compatible with the
previous release.

## What to verify on each rollout

- Check that both reported appdata mounts remain writable in `fairbooru-dev`.
- Verify the Caddy gateway path, public DNS, router forwarding and TLS.
- Verify Azure CLI, OIDC login, the approved role assignments, vault access and required secret values through the workflow.
- Check the selected store, prefix, credential restrictions and OAuth callback with synthetic assets and accounts.
