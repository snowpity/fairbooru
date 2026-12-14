# Key Vault secret contract

Each GitHub Environment has a separate OIDC identity and uses the existing
`janny-keys` vault. Environment-specific secrets use different prefixes:
`fairbooru-development-` and `fairbooru-production-`. The Google Workspace
OAuth client secret is the sole shared-name exception:
`fairbooru-google-workspace-client-secret`. The two targets share one
[private R2 bucket](../../../docs/unraid-deployment.md#shared-private-r2-bucket).
Keep separate credentials for each environment and role. App/worker need
read/write access under the target's object prefix. Web needs read-only access
to that target's public asset directories. Key Vault secret names and R2 object
prefixes use different conventions.

| Secret suffix (prefix per target) | Runtime variable        | Destination             |
| --------------------------------- | ----------------------- | ----------------------- |
| `secret-key-base`                 | `SECRET_KEY_BASE`       | app/worker              |
| `database-url`                    | `DATABASE_URL`          | app/worker              |
| `anonymous-name-salt`             | `ANONYMOUS_NAME_SALT`   | app/worker              |
| `password-pepper`                 | `PASSWORD_PEPPER`       | app/worker              |
| `otp-secret-key`                  | `OTP_SECRET_KEY`        | app/worker              |
| `smtp-username`                   | `SMTP_USERNAME`         | app/worker              |
| `smtp-password`                   | `SMTP_PASSWORD`         | app/worker              |
| `s3-access-key-id`                | `AWS_ACCESS_KEY_ID`     | app/worker (R2 write)   |
| `s3-secret-access-key`            | `AWS_SECRET_ACCESS_KEY` | app/worker (R2 write)   |
| `postgres-password`               | `POSTGRES_PASSWORD`     | PostgreSQL only         |
| `web-s3-access-key-id`            | `AWS_ACCESS_KEY_ID`     | web only (R2 read-only) |
| `web-s3-secret-access-key`        | `AWS_SECRET_ACCESS_KEY` | web only (R2 read-only) |

| Unprefixed shared secret name              | Runtime variable                 | Destination                                                      |
| ------------------------------------------ | -------------------------------- | ---------------------------------------------------------------- |
| `fairbooru-google-workspace-client-secret` | `GOOGLE_WORKSPACE_CLIENT_SECRET` | `.google-workspace.secrets.env`, app/worker in both environments |

Optional integration keys (secondary R2, Janny, camo, hCaptcha, Tumblr) are
retrieved only when listed by suffix in that GitHub Environment's
`FAIRBOORU_OPTIONAL_KEY_VAULT_SECRETS` variable. The two secondary-R2 keys must
appear together. Empty, multiline, malformed, or placeholder values fail
retrieval. Missing required keys fail deployment. No host `.env` fallback is
permitted.

For the [development Art rollout](../../../docs/unraid-deployment.md#art-access-and-invitation-email),
disk 3 requires `janny-token` as the sole optional suffix alongside the
seven core sign-in secrets. Workspace SMTP relay access uses the approved
outbound IP. No SMTP username, password or R2 keys are requested.

Before Key Vault access, the deployer requires an approved authorization-mode
decision and verifies the live vault mode read-only after OIDC login. See the
operator decision in `docs/unraid-deployment.md`; no access-mode change or role
grant is performed by this contract.

GitHub Environment variables hold only non-secret identity/configuration IDs:
`AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID`,
`FAIRBOORU_KEY_VAULT_NAME`, `FAIRBOORU_KEY_VAULT_SECRET_PREFIX`,
`FAIRBOORU_KEY_VAULT_ACCESS_MODE`, and
`FAIRBOORU_KEY_VAULT_ACCESS_APPROVED`. Use separate OIDC identity values and
prefixes for `development` and `production`; for shared-vault modes the name is
`janny-keys`. Do not store application secret values in GitHub.

For `shared-rbac-vault-wide`, the development role request is **Reader** and
**Key Vault Secrets User** at the `janny-keys` vault scope. This permits
reading all current and future secrets in the vault, including production
credentials and `service-account-information`. Access Policies also allow
vault-wide reads. The selected mode never expands the fetcher’s list of names.
For `shared-rbac-secret-scope`, grant individual secret reads for the matching
target and the shared Google secret, plus vault metadata read access.
Verify effective role scope separately. The vault metadata check distinguishes
RBAC from Access Policies only.

Placeholder entries may be created with value `__FAIRBOORU_FILL_ME__`, but the
fetcher intentionally rejects that sentinel until replaced.
