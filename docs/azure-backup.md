# Encrypted database backups and recovery drills

The host backs up each active PostgreSQL database daily and immediately before
updating an existing release. A failed pre-migration backup blocks that update.
A first deployment has no active release to back up. Take and test a separate
source backup before importing data or changing DNS.

Each backup streams a custom-format `pg_dump` from the matching Compose project
into `age`. Only ciphertext reaches a temporary file on the mounted data volume.
Both processes must succeed before the VM uploads through its managed identity.
Look under `postgres/` in `dev-backups` or `prod-backups`. The filename carries
a UTC timestamp and random suffix. The daily timer runs at 05:15 UTC. Review
`journalctl -u fairbooru-backup.service -u fairbooru-release.service` for
failures, archive names and SHA256 digests. Retain a trusted copy of the success
records outside the VM and confirm a new blob appears for each active environment
every day.

For an immediate pre-cutover test, use Azure VM Run Command to run
`systemctl start fairbooru-backup.service` and inspect the resulting journal
entry. Require a new successful upload for the intended environment. Monitor
available temporary space, the 15-minute encryption timeout and the
[5,000 MiB single-upload limit](https://learn.microsoft.com/rest/api/storageservices/put-blob#remarks)
as the archive grows. Plan chunked uploads before reaching that limit.

These archives cover one database per environment. They exclude object data,
PostgreSQL cluster roles, vault values, release images, OpenSearch indexes and
Valkey jobs. Plan separate recovery for Crucible disk three and any production
bucket. Preserve the matching release, configuration version, role definitions,
vault versions and object snapshot identifiers with the recovery record. A new
search index can be rebuilt from PostgreSQL. Reconcile outstanding jobs separately.

## Prepare the recovery key before host installation

Generate a dedicated key on a secured recovery workstation outside the checkout.
Keep the private identity in organization-controlled secure storage with a
separately accessible recovery copy. The VM and GitHub receive no private key.
Use a classic X25519 recipient compatible with Ubuntu 24.04's age package.
Newer releases default to hybrid keys, so select classic mode when available.

```
set -euo pipefail
umask 077
read -rp 'New private identity path on protected storage: ' identity
options=()
if age-keygen --help 2>&1 | grep -q -- '-pq'; then
  options=(-pq=false)
fi
age-keygen "${options[@]}" -o "$identity"
recipient=$(age-keygen -y "$identity")
[[ "$recipient" =~ ^age1[a-z0-9]{58}$ ]]
printf '%s\n' "$recipient"
```

Only the public recipient goes to `provision.py install --backup-recipient`.
During rotation, retain old identities until every associated archive expires.

## Restore drill on an isolated workstation

Use an authorized recovery operator with **Storage Blob Data Reader** scoped
to the chosen backup container and read access to the deployment outputs. The
initial migration operator receives no backup access from the template. Verify
the tenant and subscription first.
Run in Bash from a protected scratch directory using Docker, age, Azure CLI
and `sha256sum`. Keep the source database and both live environments untouched.
Allow enough RAM for the restored data and indexes. Use the same PostgreSQL
major version and required extensions as the source.

```
set -euo pipefail
umask 077
az account show --query '{tenant:tenantId,subscription:id}' -o json
account=$(az deployment group show -g fairbooru -n fairbooru \
  --query properties.outputs.storageAccountName.value -o tsv)
container=dev-backups
auth=(--account-name "$account" --container-name "$container" --auth-mode login)
az storage blob list "${auth[@]}" --prefix postgres/ --query '[].name' -o tsv
read -rp 'Exact backup blob name for this drill: ' blob
read -rp 'Expected ciphertext SHA256 from the trusted backup record: ' digest
read -rp 'Protected private identity path: ' identity
[[ "$digest" =~ ^[0-9a-f]{64}$ ]]
scratch=$(mktemp -d)
archive="$scratch/postgres.dump.age"
az storage blob download "${auth[@]}" --name "$blob" --file "$archive" --output none
printf '%s  %s\n' "$digest" "$archive" | sha256sum --check

db=$(docker run --detach --rm --network none --tmpfs /var/lib/postgresql:rw,size=2g \
  -e POSTGRES_HOST_AUTH_METHOD=trust postgres:18.7-alpine)
trap 'docker stop "$db" >/dev/null' EXIT
for _ in {1..60}; do
  if docker exec "$db" pg_isready -h 127.0.0.1 -U postgres >/dev/null; then
    break
  fi
  sleep 1
done
docker exec "$db" createdb -U postgres drill
age --decrypt --identity "$identity" "$archive" |
  docker exec -i "$db" pg_restore --exit-on-error --no-owner --no-privileges \
    --username=postgres --dbname=drill
docker exec "$db" psql -U postgres -d drill -v ON_ERROR_STOP=1 \
  -c 'SELECT max(version) FROM schema_migrations' \
  -c 'SELECT count(*) FROM users' \
  -c 'SELECT count(*) FROM images'
docker stop "$db" >/dev/null
trap - EXIT
```

The disposable database uses trust authentication **only** inside a networkless
container with no published ports and no host mounts. For production, explicitly
select `prod-backups` and the corresponding recovery record. Compare migrations
and aggregate counts against the source snapshot, verify referenced object keys
privately, and record the tested archive, checksum, elapsed time and result.
Remove the encrypted scratch file according to the recovery workstation's policy.

Blob lifecycle cleanup starts after seven days. Local redundancy and encryption
cannot protect against account deletion or a compromised VM deleting archives.
Keep independent offline recovery copies if longer retention or stronger isolation
is needed. Before a real rollback, hold deployments and writes, preserve the
failed state, restore into a clean database, and pair it with the matching release
and object version. Verify sign-in, media, indexes and jobs before resuming traffic.
