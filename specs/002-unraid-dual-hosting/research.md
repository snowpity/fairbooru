# Research: Isolated Fairbooru development and production

## Decisions

### Separate GitHub Environments and Azure identities

- **Decision:** Use GitHub Environments named `development` and `production`, with a separate Entra federated identity per environment. Only the deployment job receives `id-token: write`; production reviewers approve the job before it runs.
- **Rationale:** GitHub OIDC tokens for jobs that reference an Environment use an environment-specific subject. Microsoft Entra matches the subject exactly and case-sensitively. Separate client identities allow different role assignments per environment.
- **Alternatives considered:** Azure client secrets (rejected because long-lived credentials are unnecessary); one shared identity (rejected to keep separate environment trust).
- **Sources:** [GitHub OIDC reference](https://docs.github.com/en/actions/reference/security/oidc), [OIDC with Azure](https://docs.github.com/en/actions/how-tos/secure-your-work/security-harden-deployments/oidc-in-azure), [Microsoft GitHub OIDC guide](https://learn.microsoft.com/en-us/azure/developer/github/connect-from-azure-openid-connect).
- **Operator gate:** The repository may use a name-based or immutable OIDC subject depending on repository settings/date. Configure Entra's federated subject to match the actual claim; do not infer it from the environment name alone.

### Shared Key Vault with explicit RBAC scope

- **Decision:** Reuse `janny-keys` with separate Entra identities and secret prefixes. Development uses `shared-rbac-vault-wide`. Confirm the production role scope separately.
- **Rationale:** The operator chose vault-wide RBAC for simpler administration. Development can read production and unrelated secrets once assigned that role. Name prefixes limit fetcher requests only.
- **Alternatives considered:** `shared-rbac-secret-scope` limits access through individual secret assignments. A dedicated vault requires separate provisioning.
- **Sources:** [Key Vault RBAC guide](https://learn.microsoft.com/en-us/azure/key-vault/general/rbac-guide), [Azure CLI `az keyvault secret download`](https://learn.microsoft.com/en-us/cli/azure/keyvault/secret?view=azure-cli-latest), [azure/login](https://github.com/Azure/login).
- **Operator gate:** The existing vault name is `janny-keys`. Verify OIDC trust, the selected Key Vault role assignments and CLI availability before rollout. Missing prerequisites stop deployment.

### Secret-file handling on the runner

- **Decision:** Use `az keyvault secret download --file` to keep values out of the console and shell command arguments. Create temporary and final files under restrictive permissions, reject empty/multiline values, atomically replace target-specific service files, and never write values to GitHub outputs or artifacts.
- **Rationale:** GitHub warns that masking is not guaranteed. Capturing the CLI's JSON output in logs or printing `az keyvault secret show` is unsafe. The temporary file approach avoids putting values in shell variables.
- **Alternatives considered:** `.env` fallback, workflow outputs/artifacts, or printing then redacting secrets are rejected.
- **Sources:** [Azure CLI secret commands](https://learn.microsoft.com/en-us/cli/azure/keyvault/secret?view=azure-cli-latest), [GitHub secure use](https://docs.github.com/en/actions/reference/security/secure-use).

### Shared Google Workspace OAuth client secret

- **Decision:** Both environments read only the single unprefixed secret `fairbooru-google-workspace-client-secret` from the existing `janny-keys` vault. All other Fairbooru secrets retain the target prefix. Both environments use the same public Google OAuth client ID but keep their distinct callback URIs.
- **Rationale:** The user explicitly said separate Google Workspace secrets are not needed. Both targets reference the same Google credential while all other secret names remain prefixed.
- **Access requirement:** Both identities need access to the shared secret. A vault-wide grant already includes it. For individual role assignments, include the shared secret explicitly.

### Docker bridge host-gateway ports with a verified Caddy route

- **Decision:** Bind development web to `172.17.0.1:8091` and production web to `172.17.0.1:8092`, with a required `FAIRBOORU_CADDY_REACHABILITY_CONFIRMED=true` gate before deployment. Do not configure an external Docker network or an exact outer Caddy route in this repository change.
- **Rationale:** Read-only host evidence reports the existing Caddy container at `172.17.0.4` on Docker's `bridge` network with host gateway `172.17.0.1`; its current Caddyfile already uses the `172.17.0.1` host-gateway pattern for other service routes. A Caddy request to gateway port 81 returned connection refused because nothing listened there. The scaffold's loopback-bound 8091/8092 listeners were not reachable through that established pattern. Bind only the host gateway address; never use `0.0.0.0` or the LAN address. Keep the explicit per-Fairbooru route confirmation gate until ports 8091/8092 are verified.
- **Alternatives considered:** Attaching Fairbooru web to an assumed user-defined network (rejected; none was confirmed); binding to loopback (rejected; the observed Caddy-to-host gateway pattern cannot reach it); binding to a LAN/public address (rejected because it broadens reachability); changing/restarting the existing Caddy container or its live config (requires separate approval).
- **Source:** Coordinator-provided read-only Crucible evidence in the task context; this session did not inspect or mutate the live Caddyfile or host.

### Appdata bind mounts and storage gates

- **Decision:** Bind PostgreSQL, OpenSearch, and Valkey directly to `data/postgres`, `data/opensearch`, and `data/valkey` under `/mnt/user/appdata/fairbooru-dev` or `/mnt/user/appdata/fairbooru-prod`. Warn below 20 GiB free on the appdata filesystem and block below 10 GiB. If legacy target named volumes are detected in Docker, stop and require an operator-planned migration rather than starting an empty database.
- **Rationale:** Unraid named volumes use Docker storage, and the user specifically requires durable files under each appdata directory. The read-only dashboard observation reported Docker vDisk 73% used, 32 GiB RAM, and 21.5 GiB free memory at that point in time. The runtime disk gate checks the mounted appdata filesystem; it cannot accurately infer total Docker vDisk capacity from inside the runner container, so Docker vDisk remains an operator dashboard check.
- **Alternatives considered:** Compose named volumes (rejected because they store service state under Docker storage); automatic data copy from old named volumes (rejected as an unapproved migration that risks database/search integrity).
- **Operator gate:** Confirm actual appdata filesystem capacity and perform any legacy named-volume migration with a separate backup/restore plan before deployment. Only after migration integrity is verified should an operator separately approve removal of stale legacy volumes; deployment itself never copies or removes them.

### Shared private R2 bucket

- **Decision:** The operator chose one private Fairbooru bucket in place of the original two-bucket plan. Keep each target's separate appdata, private network and Key Vault credentials.
- **Rationale:** Compose project names give each target a stable object prefix (`fairbooru-dev/` or `fairbooru-prod/`) without another host setting. Applying it at the storage boundary keeps logical keys and public URLs unchanged. Local development continues to use unprefixed keys.
- **Access:** Regular R2 keys scope object access to buckets. Separate app/worker and web credentials by target and enforce narrower permissions independently of the application. Web must have read-only access to public asset directories and no access to archive images. This deployment does not refresh temporary credentials.
- **Operator gate:** Follow the [storage upgrade procedure](../../docs/unraid-deployment.md#shared-private-r2-bucket) to handle older rollback targets, inventory existing objects and verify access before activation. The repository change provides no live R2 evidence.

## Validation constraints

Local tests use synthetic secrets and a fake Docker CLI. They validate artifact shape, environment prefixing and placeholder rejection, host-gateway-only bindings, and fail-closed behavior, but cannot prove the Crucible runner's Azure CLI/OIDC readiness, live secret-level Key Vault permissions, Caddy-to-host reachability, DNS, or TLS.
