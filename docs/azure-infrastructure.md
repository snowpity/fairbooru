# Provision the Fairbooru Azure resource group

Run from the repository root in Bash with Azure CLI, Bicep and OpenSSH. Use a
trusted operator account. The main deployment and resource group are both
`fairbooru`. An administrator applies `fairbooru-access` separately.
These steps create infrastructure only. Leave DNS pointing at the
working host through staging and the restore drill.

## Confirm funding and access

Check the organization's credit balance, renewal or expiry date, billing offer,
remaining commitments and any spending limit with the subscription's billing
owner. Check the [pricing calculator](https://azure.microsoft.com/pricing/calculator/)
for the actual agreement and region before creating resources. Include 730 hours
of Linux compute, two 64 GiB Standard SSD LRS disks plus transactions, one static
Standard IPv4 address, Standard LRS Blob capacity and operations, Key Vault
operations and outbound traffic. Include traffic to Crucible, visitors, and
off-host restores. Deallocating compute leaves storage and IP costs.

The default [Standard_B2as_v2](https://learn.microsoft.com/azure/virtual-machines/sizes/general-purpose/basv2-series)
has two vCPUs and 8 GiB shared between the stacks. Watch available CPU credits,
memory, disk space and latency under simultaneous indexing and media processing.
`Standard_D2as_v5` is an explicit cost increase and requires a new estimate and
quota check. There is one host and one locally redundant storage account. A host
outage affects both sites.

Check whether the billing offer supports
[resource group budgets](https://learn.microsoft.com/azure/cost-management-billing/costs/tutorial-acm-create-budgets).
A real `budgetAlertEmail` enables a monthly budget of **85 in the billing
currency**, with actual-cost alerts at 50%, 75%, 90% and 100%. Verify the
currency and recipient first. An empty email skips budget creation. If unsupported,
arrange manual billing reviews with the owner. Microsoft lists
[`Sponsored_2016-01-01` as unsupported](https://learn.microsoft.com/azure/cost-management-billing/costs/understand-cost-mgt-data).
For that offer leave the email blank and review costs in the sponsorship portal.
Alerts can lag usage by a day or more and never stop charges. The host traffic guard measures
network usage separately.

Have a subscription administrator create the group first. A Contributor on that
group can deploy `main.bicep`. It creates no role assignments. Until the separate
[access step](#assign-data-access) succeeds, the new identities have no grants
from this deployment and the operator cannot migrate secrets.
The optional budget also needs budget write permission. VM Run Command executes
as root, so restrict that permission to trusted administrators. Secret migration
requires separate, existing read access to the source vault. This deployment
does not change Janny Tools, its identities or its vault.

## Read-only preflight

Select the agreed subscription explicitly. Verify the returned tenant, user,
subscription and state. The following examples assume East US.

```
set -euo pipefail
az login --output none
az account list --query '[].{name:name,subscription:id,tenant:tenantId,state:state}' -o table
read -rp 'Approved subscription ID: ' subscription
az account set --subscription "$subscription"
az account show --query '{name:name,id:id,tenant:tenantId,user:user.name,state:state}' -o json
operator=$(az ad signed-in-user show --query id -o tsv)
[[ -n "$operator" ]]
rg=fairbooru
region=eastus
size=Standard_B2as_v2

az group exists --name "$rg"
az provider list --query "[?contains(['Microsoft.Network','Microsoft.Compute','Microsoft.Storage','Microsoft.ManagedIdentity','Microsoft.KeyVault','Microsoft.Consumption'],namespace)].[namespace,registrationState]" -o table
az vm list-skus --location "$region" --resource-type virtualMachines --size "$size" --all \
  --query "[?name=='$size'].{name:name,family:family,restrictions:restrictions,capabilities:capabilities}" -o json
az vm list-usage --location "$region" --query '[].{quota:name.value,used:currentValue,limit:limit}' -o table
az network list-usages --location "$region" -o table
az vm image show --location "$region" --urn Canonical:ubuntu-24_04-lts:server:latest \
  --query '{image:name,generation:hyperVGeneration}' -o json
az bicep build --file infra/main.bicep --stdout >/dev/null
az bicep build --file infra/access.bicep --stdout >/dev/null
```

Resolve missing providers with a subscription administrator. Consumption applies
only for budgets. Verify availability without region restrictions, Gen2 Trusted
Launch, SCSI support, at least two free vCPUs in **both** the selected family
and the regional total, and capacity for a public IP, VNet, subnet, NIC and
security group. Capacity can change after a successful check.

## Inspect the group and preview the deployment

After funding and access are confirmed, verify the group belongs to this deployment and contains only
expected resources. Stop on conflicting names, region or address space.

```
[[ $(az group show -n "$rg" --query location -o tsv) == "$region" ]]
az resource list -g "$rg" -o table
scope=$(az group show -n "$rg" --query id -o tsv)
az role assignment list --assignee "$operator" --scope "$scope" --include-groups --include-inherited -o table
```

Prepare a public RSA key accepted by Azure Linux provisioning. Cloud-init
disables SSH after provisioning. Supply one current public IPv4 address per
prompt, without `/32`. The
operator address allows access through the vault firewalls during migration.
Send the administrator your Entra user object ID (`$operator`) separately.
Keep the public SSH key for future deployments. Use the original
`budgetStartDate` for subsequent deployments.

```
read -rp 'Path to provisioning RSA .pub file: ' pubkey
[[ "$pubkey" == *.pub ]]
key=$(cat "$pubkey")
[[ "$key" == ssh-rsa\ * ]]
ssh-keygen -lf "$pubkey"
read -rp 'Crucible public IPv4 address: ' peer
read -rp 'Operator public IPv4 address: ' source
read -rp 'Approved budget email (blank to skip): ' email
[[ -n "$peer" && -n "$source" ]]
params=("adminSshPublicKey=$key" "crucibleIpv4=$peer" "vmSize=$size"
        "operatorIpv4=$source")
if [[ -n "$email" ]]; then
  params+=("budgetAlertEmail=$email" "budgetStartDate=$(date -u +%Y-%m-01)")
fi
deployment=(--resource-group "$rg" --name fairbooru --template-file infra/main.bicep --parameters "${params[@]}")
az deployment group validate "${deployment[@]}" --output none
az deployment group what-if "${deployment[@]}"
```

Review the [what-if output](https://learn.microsoft.com/azure/azure-resource-manager/bicep/deploy-what-if)
and the templates together. ARM can omit changes that depend on generated identities.
Expect one VM with a system-assigned identity, a dedicated 64 GiB data disk at
LUN 0, a static address and a `10.93.0.0/16` VNet. Inbound access permits
public TCP 80/443 and limits WireGuard UDP 51820 to the specified peer. Check the
two protected vaults, two federated identities, storage account, nine private
containers, lifecycle policy and optional budget. Reject unexpected
deletions, public access, wider grants or resource changes outside this group.

## Apply the reviewed changes and verify first boot

Only execute the next block after approving the estimate,
network rules and reviewed changes. The command bills the selected subscription.

```
az deployment group create "${deployment[@]}" --mode Incremental --output none
az deployment group show -g "$rg" -n fairbooru --query properties.outputs -o json
az vm run-command invoke -g "$rg" -n fairbooru-vm --command-id RunShellScript \
  --scripts 'set -eu
cloud-init status --wait
test -f /var/lib/fairbooru-bootstrap.complete
/usr/local/sbin/fairbooru-check-data
findmnt /srv/fairbooru
docker compose version
docker info --format "{{.DockerRootDir}}"
echo FAIRBOORU_HOST_READY' --query 'value[].message' -o tsv
```

Require the final marker, the data volume at `/srv/fairbooru` and Docker root at
`/srv/fairbooru/docker`. VM creation can finish before cloud-init. Investigate
`/var/log/cloud-init-output.log` through Run Command if needed. Never format a
disk to work around a failed mount. Caddy stays off until the operator installs
reviewed routing rules. Custom data runs only on first boot. Plan a reviewed
maintenance procedure for bootstrap changes on an existing VM.

| Deployment output                             | Use                                                       |
| --------------------------------------------- | --------------------------------------------------------- |
| `vmName`, `vmPrincipalId`                     | Select the host and verify its managed identity           |
| `publicIpAddress`                             | Stage WireGuard and test both routes before switching DNS |
| `storageAccountName`                          | Operator tools, host settings and both publishers         |
| `developmentVaultName`, `productionVaultName` | Migrate only the required secrets into each vault         |
| `developmentClientId`, `productionClientId`   | Corresponding GitHub environment's federated publisher    |

## Assign data access

A Snowpity administrator runs this once after provisioning, from the same
reviewed revision. Use an account with resource read, deployment and role
assignment write permissions on this group, such as a group Owner. No change
to the operator's Contributor role is required. Verify the subscription and
the operator's **user object ID** in Entra. Check any conditions on the
administrator's role. Use a distinct deployment name to preserve the main
outputs used by `provision.py`.

```
set -euo pipefail
read -rp 'Approved subscription ID: ' subscription
az account set --subscription "$subscription"
az account show --query '[name,id,tenantId]' -o table
az deployment group show -g fairbooru -n fairbooru --query properties.outputs -o json
az vm show -g fairbooru -n fairbooru-vm --query identity.principalId -o tsv
for publisher in fairbooru-{dev,prod}-publisher; do
  az identity show -g fairbooru -n "$publisher" --query '[clientId,principalId]' -o json
  az identity federated-credential list -g fairbooru --identity-name "$publisher" -o json
done
read -rp 'Verified migration operator object ID: ' operator
[[ "$operator" =~ ^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$ ]]
access=(-g fairbooru -n fairbooru-access --template-file infra/access.bicep
        --parameters "operatorPrincipalId=$operator")
az deployment group validate "${access[@]}" --output none
az deployment group what-if "${access[@]}"
```

Review [the access template](../infra/access.bicep) and the preview together.
Match the VM principal and both client IDs against the main outputs. Verify
each publisher has exactly its own GitHub environment credential.
Azure may defer resolving existing identities. Expect 15 standing assignments
and five temporary ones. The VM receives Secrets User on each Fairbooru vault.
The operator receives Secrets Officer on those two vaults and Blob Data
Contributor on `bootstrap`, `dev-config` and `prod-config`. Check the storage
matrix below. Reject any wider scopes or changes to the VM, network, identities
or data. After review, apply the assignments and allow time for propagation.

```
az deployment group create "${access[@]}" --mode Incremental --query properties.provisioningState -o tsv
az role assignment list --all --fill-principal-name false --query "[?resourceGroup=='fairbooru'].{principal:principalId,role:roleDefinitionName,scope:scope}" -o table
```

## Verify isolation and close temporary access

The VM can retrieve secrets from both Fairbooru vaults through the Key Vault
subnet endpoint. The vaults deny other addresses except an optional operator
`/32`. Both retain deleted secrets for 90 days with purge protection. The
storage endpoint accepts Entra authentication over HTTPS from hosted runners.
Anonymous blobs and shared keys are disabled.

| Scope                           | VM         | Matching GitHub publisher | Optional operator |
| ------------------------------- | ---------- | ------------------------- | ----------------- |
| `bootstrap`                     | Read       | None                      | Contribute        |
| `dev-config`, `prod-config`     | Read       | None                      | Contribute        |
| `dev-releases`, `prod-releases` | Read       | Contribute to own         | None              |
| `dev-status`, `prod-status`     | Contribute | Read own                  | None              |
| `dev-backups`, `prod-backups`   | Contribute | None                      | None              |

Read and contribute refer to the container-scoped
[Storage Blob Data Reader and Contributor roles](https://learn.microsoft.com/azure/role-based-access-control/built-in-roles/storage).
Contributor includes delete. No publisher receives VM control or vault roles.
Federation requires the repository's immutable owner and repository IDs plus
the matching GitHub environment. Protect both environments against untrusted
branches. Audit inherited permissions separately.

Lifecycle cleanup applies after seven days to backup and status blobs and the
`releases/` subtree of each release container. Root manifests survive. An older
manifest alone cannot recover expired images. Promotion uses the verified active
development images on the host. Rebuild and verify a fresh development release if
those images are unavailable.

Continue with [host installation and staging](azure-deployment.md). After the
trusted installer, vault migration and private storage bridge import finish,
clear `operatorIpv4` in the next reviewed main deployment. Omit
`operatorPrincipalId` on future access deployments. An incremental deployment
leaves existing grants in place. Have the administrator check each vault,
`bootstrap`, `dev-config` and `prod-config` using the full resource ID as
`$scope` in `az role assignment list --scope "$scope" --assignee-object-id "$operator" --fill-principal-name false --query '[].{assignment:id,role:roleDefinitionName,scope:scope}' -o json`.
Remove only the five temporary assignment IDs with
`az role assignment delete --ids "$assignmentId"` after
checking each principal, role and scope. Repeat the checks to confirm all five
grants are gone. Confirm both vault firewalls have no
operator exception. Recheck legacy shared-vault grants separately after cutover.
