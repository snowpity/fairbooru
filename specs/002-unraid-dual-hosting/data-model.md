# Deployment data model

## Environment

| Canonical field                  | Constraint / invariant                                                                                                                                 | Development                                                         | Production                                                           |
| -------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------- | -------------------------------------------------------------------- |
| `Environment.targetId`           | Exactly `development` or `production`                                                                                                                  | `development`                                                       | `production`                                                         |
| `Environment.composeProject`     | Fixed project name for this target                                                                                                                     | `fairbooru-dev`                                                     | `fairbooru-prod`                                                     |
| `Environment.hostStateDirectory` | Fixed appdata path; never shared                                                                                                                       | `/mnt/user/appdata/fairbooru-dev`                                   | `/mnt/user/appdata/fairbooru-prod`                                   |
| `Environment.publicHostname`     | Exact requested HTTPS root hostname                                                                                                                    | `dev.fairbooru.org`                                                 | `fairbooru.org`                                                      |
| `Environment.publicBasePath`     | Empty string (root URL)                                                                                                                                | Empty                                                               | Empty                                                                |
| `Environment.privateSubnet`      | Operator-selected, unique Docker `/24`                                                                                                                 | Separate dev subnet                                                 | Different prod subnet                                                |
| `Environment.webAddress`         | Static address inside that target's private subnet                                                                                                     | Dev web IP                                                          | Different prod web IP                                                |
| `Environment.persistentVolumes`  | Bind-mounted host directories under the matching appdata root; never Docker named volumes                                                              | `data/postgres`, `data/opensearch`, `data/valkey` under dev appdata | Same three subpaths under prod appdata                               |
| `Environment.keyVault`           | Existing RBAC-enabled `janny-keys` vault; environment-specific prefix and OIDC identity                                                                | Shared vault, `fairbooru-development-` prefix, dev identity         | Shared vault, `fairbooru-production-` prefix, separate prod identity |
| `Environment.r2Bucket`           | One private Fairbooru bucket with separate credentials per role and target                                                                             | Shared bare bucket name                                             | Same bare bucket name                                                |
| `Environment.objectPrefix`       | Compose project name followed by a slash for every managed media key                                                                                   | `fairbooru-dev/`                                                    | `fairbooru-prod/`                                                    |
| `Environment.approval`           | Trusted `master` revision                                                                                                                              | Push or manual dispatch                                             | Protected Environment and `FAIRBOORU_PRODUCTION_ENABLED=true`        |
| `Environment.hostGatewayBinding` | Web is published only to Docker bridge host gateway, not all interfaces or the LAN address                                                             | `172.17.0.1:8091`                                                   | `172.17.0.1:8092`                                                    |
| `Environment.caddyRoute`         | Existing outer Caddy may proxy to the matching host endpoint only after Caddy-to-gateway reachability is verified and the exact Caddy edit is approved | Candidate `172.17.0.1:8091`                                         | Candidate `172.17.0.1:8092`                                          |
| `Environment.appdataFreeSpace`   | Warn below 20 GiB; block below 10 GiB before image pulls/service changes                                                                               | Measured on target's appdata filesystem at dispatch                 | Measured on target's appdata filesystem at dispatch                  |

## KeyVaultAccessDecision

| Canonical field                                    | Constraint / invariant                                                                                                                               |
| -------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------- |
| `KeyVaultAccessDecision.vaultName`                 | Existing `janny-keys` for all shared modes; approved environment-specific name only in dedicated-vault mode                                          |
| `KeyVaultAccessDecision.mode`                      | Exactly `shared-rbac-vault-wide`, `shared-access-policy-broad`, `shared-rbac-secret-scope`, or `dedicated-vault-rbac`                                |
| `KeyVaultAccessDecision.approved`                  | Must equal `true` before Azure login; unset/false fails deployment preflight                                                                         |
| `KeyVaultAccessDecision.authorizationModeVerified` | After OIDC login and before secret downloads, Azure CLI vault metadata must match the selected mode                                                  |
| `KeyVaultAccessDecision.existingSecretDisposition` | `service-account-information` value is not read/moved/deleted by this scaffold; broad access requires the operator to explicitly accept its exposure |

## PersistentData

| Canonical field                        | Constraint / invariant                                                                         |
| -------------------------------------- | ---------------------------------------------------------------------------------------------- |
| `PersistentData.postgresPath`          | `Environment.hostStateDirectory/data/postgres`; bind-mounted to `/var/lib/postgresql`          |
| `PersistentData.opensearchPath`        | `Environment.hostStateDirectory/data/opensearch`; bind-mounted to `/usr/share/opensearch/data` |
| `PersistentData.valkeyPath`            | `Environment.hostStateDirectory/data/valkey`; bind-mounted to `/data`                          |
| `PersistentData.storageBackend`        | Host bind mount only; no Docker named volume                                                   |
| `PersistentData.legacyVolumeMigration` | Existing target named volume causes a preflight failure; no automatic copy/delete              |

If legacy named volumes from an earlier deployment exist, preflight blocks. It
does not migrate/delete those volumes or automatically start the empty bind
mounts.

## Release

| Canonical field                | Constraint / invariant                                                                 |
| ------------------------------ | -------------------------------------------------------------------------------------- |
| `Release.appImageDigest`       | `ghcr.io/snowpity/fairbooru-app@sha256:` plus 64 lowercase hex characters              |
| `Release.webImageDigest`       | `ghcr.io/snowpity/fairbooru-web@sha256:` plus 64 lowercase hex characters              |
| `Release.mediaprocImageDigest` | `ghcr.io/snowpity/fairbooru-mediaproc@sha256:` plus 64 lowercase hex characters        |
| `Release.sourceRevision`       | Exactly the full 40-character lowercase commit SHA dispatched by the operator          |
| `Release.basePath`             | Empty string; both images are built for the public root URL                            |
| `Release.objectPrefix`         | `FAIRBOORU_OBJECT_PREFIX` equals `Environment.composeProject` without a trailing slash |

The manifest has no secrets. Candidate and active manifests are stored only in
the matching target's appdata.

## RuntimeSecretSet

| Canonical field                        | Constraint / invariant                                                                                                                  |
| -------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------- |
| `RuntimeSecretSet.keyVaultName`        | Existing vault name `janny-keys`                                                                                                        |
| `RuntimeSecretSet.secretPrefix`        | `fairbooru-development-` or `fairbooru-production-` selected from target, never user-defined                                            |
| `RuntimeSecretSet.environmentIdentity` | Target-specific OIDC principal with permissions determined by `KeyVaultAccessDecision.mode`. Vault-wide roles expose other secrets too. |
| `RuntimeSecretSet.appFile`             | Mode `0600`; app/worker only                                                                                                            |
| `RuntimeSecretSet.postgresFile`        | Mode `0600`; PostgreSQL password only                                                                                                   |
| `RuntimeSecretSet.webFile`             | Mode `0600`; R2 read-only credential only                                                                                               |
| `RuntimeSecretSet.value`               | Non-empty single-line UTF-8; never logged or emitted in artifacts                                                                       |

## SharedGoogleOAuthSecret

| Canonical field                             | Constraint / invariant                                                                                                      |
| ------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------- |
| `SharedGoogleOAuthSecret.keyVaultName`      | Existing `janny-keys` vault                                                                                                 |
| `SharedGoogleOAuthSecret.secretName`        | Exactly `fairbooru-google-workspace-client-secret`, without environment prefix                                              |
| `SharedGoogleOAuthSecret.environmentAccess` | Same secret value consumed by app/worker in both environments; both identities require access via their approved role scope |
| `SharedGoogleOAuthSecret.clientId`          | Same non-secret Google Workspace OAuth client ID in both host `.env` files                                                  |
| `SharedGoogleOAuthSecret.redirectUri`       | Environment-specific callback remains different: development and production hostnames each register their exact callback    |

The host `.env` contains non-secret operational settings only. Missing vault
identity, access, required secret, or malformed secret stops deployment; there
is no host `.env` secret fallback.
