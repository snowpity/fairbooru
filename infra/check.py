"""Check the generated ARM template before any Azure operation."""

import json
import sys


def resources(template, kind):
    return [entry for entry in template["resources"] if entry["type"] == kind]


def one(template, kind):
    item, = resources(template, kind)
    return item


def host_checks(host):
    public_ip = one(host, "Microsoft.Network/publicIPAddresses")
    assert public_ip["sku"]["name"] == "Standard"
    assert public_ip["properties"]["publicIPAllocationMethod"] == "Static"
    firewall = one(host, "Microsoft.Network/networkSecurityGroups")
    web, vpn, deny = [rule["properties"] for rule in firewall["properties"]["securityRules"]]
    assert web["direction"] == vpn["direction"] == deny["direction"] == "Inbound"
    assert web["access"] == vpn["access"] == "Allow"
    assert web["protocol"] == "Tcp" and web["destinationPortRanges"] == ["80", "443"]
    assert vpn["protocol"] == "Udp" and vpn["destinationPortRange"] == "51820"
    assert "/32" in vpn["sourceAddressPrefix"] and "crucibleIpv4" in vpn["sourceAddressPrefix"]
    assert deny["access"] == "Deny" and deny["destinationPortRange"] == "*"
    subnet, = one(host, "Microsoft.Network/virtualNetworks")["properties"]["subnets"]
    assert firewall["name"] in subnet["properties"]["networkSecurityGroup"]["id"]
    assert not subnet["properties"]["defaultOutboundAccess"]

    vm = one(host, "Microsoft.Compute/virtualMachines")
    assert vm["name"] == "fairbooru-vm" and vm["identity"] == {"type": "SystemAssigned"}
    assert vm["properties"]["osProfile"]["linuxConfiguration"]["disablePasswordAuthentication"]
    data, = vm["properties"]["storageProfile"]["dataDisks"]
    assert data["lun"] == 0 and data["deleteOption"] == "Detach"
    disk = one(host, "Microsoft.Compute/disks")
    assert disk["name"] in data["managedDisk"]["id"]
    assert disk["properties"]["diskSizeGB"] == 64 and disk["properties"]["networkAccessPolicy"] == "DenyAll"


def vault_checks(environment):
    vault = one(environment, "Microsoft.KeyVault/vaults")["properties"]
    assert vault["enableRbacAuthorization"] and vault["enablePurgeProtection"]
    assert vault["networkAcls"]["defaultAction"] == "Deny" and vault["networkAcls"]["bypass"] == "None"
    assignments = resources(environment, "Microsoft.Authorization/roleAssignments")
    assert len(assignments) == 2
    for role in assignments:
        assert "Microsoft.KeyVault/vaults" in role["scope"]
        assert role["properties"]["principalId"] in (
            "[parameters('vmPrincipalId')]", "[parameters('operatorPrincipalId')]"
        )
    federation = one(environment, "Microsoft.ManagedIdentity/userAssignedIdentities/federatedIdentityCredentials")
    assert "snowpity@113935248/fairbooru@1488588876:environment:" in federation["properties"]["subject"]


def storage_checks(storage):
    account = one(storage, "Microsoft.Storage/storageAccounts")
    assert account["sku"]["name"] == "Standard_LRS"
    assert account["properties"]["supportsHttpsTrafficOnly"]
    assert not account["properties"]["allowBlobPublicAccess"] and not account["properties"]["allowSharedKeyAccess"]
    assert one(storage, "Microsoft.Storage/storageAccounts/blobServices/containers")["properties"]["publicAccess"] == "None"
    roles = resources(storage, "Microsoft.Authorization/roleAssignments")
    assert len(roles) == 2 and all("blobServices/containers" in role["scope"] for role in roles)

    reader, contributor = "[variables('reader')]", "[variables('contributor')]"
    operator = "[parameters('operatorPrincipalId')]"
    expected = {"bootstrap": (reader, operator, contributor)}
    expiring = set()
    for prefix, environment in (("dev", "development"), ("prod", "production")):
        publisher = f"[parameters('{environment}PrincipalId')]"
        expected[f"{prefix}-config"] = (reader, operator, contributor)
        expected[f"{prefix}-releases"] = (reader, publisher, contributor)
        expected[f"{prefix}-status"] = (contributor, publisher, reader)
        expected[f"{prefix}-backups"] = (contributor, "", "")
        expiring.update([f"{prefix}-releases/releases/", f"{prefix}-status/", f"{prefix}-backups/"])
    grants = storage["variables"]["grants"]
    assert len(grants) == len(expected)
    assert {g["name"]: (g["vmRole"], g["principal"], g["role"]) for g in grants} == expected
    policy = one(storage, "Microsoft.Storage/storageAccounts/managementPolicies")
    rule, = policy["properties"]["policy"]["rules"]
    assert rule["enabled"] and set(rule["definition"]["filters"]["prefixMatch"]) == expiring
    assert rule["definition"]["actions"]["baseBlob"]["delete"]["daysAfterModificationGreaterThan"] == 7


def check(template):
    assert template["parameters"]["vmSize"]["defaultValue"] == "Standard_B2as_v2"
    assert template["parameters"]["budgetAlertEmail"]["defaultValue"] == ""
    budget = one(template, "Microsoft.Consumption/budgets")
    assert budget["properties"]["amount"] == 85 and "budgetAlertEmail" in budget["condition"]
    assert not resources(template, "Microsoft.Authorization/roleAssignments")
    modules = resources(template, "Microsoft.Resources/deployments")
    host, environment, storage = [item["properties"]["template"] for item in modules]
    assert not resources(host, "Microsoft.Authorization/roleAssignments")
    host_checks(host)
    vault_checks(environment)
    storage_checks(storage)


if __name__ == "__main__":
    if not __debug__:
        sys.exit("Run checks without Python optimization")
    check(json.load(sys.stdin))
    print("Azure template checks passed")
