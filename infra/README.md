# Fairbooru Azure resources

[Provisioning and access](../docs/azure-infrastructure.md) covers operator checks,
review and deployment. Continue with the [host rollout](../docs/azure-deployment.md)
and [database recovery drill](../docs/azure-backup.md) before switching DNS.

- `main.bicep` targets one existing resource group. A Contributor can provision it.
- `access.bicep` grants access to existing resources in a separate administrator deployment.
- `modules/host.bicep` provisions the VM, network and dedicated data disk.
- `cloud-init.sh` is embedded in VM custom data. Azure runs it on first boot.
- `modules/environment.bicep` creates a vault and GitHub OIDC identity per environment.
- `modules/storage.bicep` defines the private containers and retention.
- `modules/vault-access.bicep` and `modules/storage-access.bicep` define the access matrix.

Build the template without an Azure connection using the standalone Bicep CLI.

```
bicep build infra/main.bicep --stdout --no-restore | python3 -B infra/check.py
bicep build infra/access.bicep --stdout --no-restore | python3 -B infra/check.py --access
bash -n infra/cloud-init.sh
shellcheck infra/cloud-init.sh
```

Keep credentials, parameter files, compiled templates and backup artifacts outside the
checkout. The host installer runs separately after cloud-init finishes successfully.
