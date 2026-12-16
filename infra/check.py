"""Check the generated infrastructure and access templates before any Azure operation."""

import argparse
import json
import sys


DEPLOYMENT = "Microsoft.Resources/deployments"
ASSIGNMENT = "Microsoft.Authorization/roleAssignments"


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
    assert vault["accessPolicies"] == []
    federation = one(environment, "Microsoft.ManagedIdentity/userAssignedIdentities/federatedIdentityCredentials")
    assert "snowpity@113935248/fairbooru@1488588876:environment:" in federation["properties"]["subject"]


def storage_checks(storage):
    account = one(storage, "Microsoft.Storage/storageAccounts")
    assert account["sku"]["name"] == "Standard_LRS"
    assert account["properties"]["supportsHttpsTrafficOnly"]
    assert not account["properties"]["allowBlobPublicAccess"] and not account["properties"]["allowSharedKeyAccess"]
    containers = one(storage, "Microsoft.Storage/storageAccounts/blobServices/containers")
    assert containers["properties"]["publicAccess"] == "None"
    assert containers["copy"]["count"] == "[length(variables('containerNames'))]"
    assert "variables('containerNames')[copyIndex()]" in containers["name"]
    assert sorted(storage["variables"]["containerNames"]) == sorted(expected_grants())

    expiring = {
        f"{prefix}-{path}" for prefix in ("dev", "prod")
        for path in ("releases/releases/", "status/", "backups/")
    }
    policy = one(storage, "Microsoft.Storage/storageAccounts/managementPolicies")
    rule, = policy["properties"]["policy"]["rules"]
    assert rule["enabled"] and set(rule["definition"]["filters"]["prefixMatch"]) == expiring
    assert rule["definition"]["actions"]["baseBlob"]["delete"]["daysAfterModificationGreaterThan"] == 7


def expected_grants():
    reader, contributor = "[variables('reader')]", "[variables('contributor')]"
    operator = "[parameters('operatorPrincipalId')]"
    expected = {"bootstrap": (reader, operator, contributor)}
    for prefix, environment in (("dev", "development"), ("prod", "production")):
        publisher = f"[parameters('{environment}PrincipalId')]"
        expected[f"{prefix}-config"] = (reader, operator, contributor)
        expected[f"{prefix}-releases"] = (reader, publisher, contributor)
        expected[f"{prefix}-status"] = (contributor, publisher, reader)
        expected[f"{prefix}-backups"] = (contributor, "", "")
    return expected


def role_definition(role_id):
    return f"[subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '{role_id}')]"


def check_assignment(resource, scope, principal, role, principal_type, optional=False):
    assert resource["type"] == ASSIGNMENT
    assert resource["scope"] == f"[{scope}]"
    assert resource["name"] == f"[guid({scope}, {principal}, {role})]"
    assert resource.get("condition") == (f"[not(empty({principal}))]" if optional else None)
    assert resource["properties"] == {
        "principalId": f"[{principal}]",
        "principalType": principal_type,
        "roleDefinitionId": f"[{role}]",
    }


def vault_access_checks(vault):
    roles = vault["variables"]
    assert roles["secretUser"] == role_definition("4633458b-17de-408a-b874-0445c86b69e6")
    assert roles["secretOfficer"] == role_definition("b86a8fe4-44ce-4948-aee5-eccb2c155cd7")
    runtime, operator = vault["resources"]
    scope = "resourceId('Microsoft.KeyVault/vaults', parameters('vaultName'))"
    check_assignment(runtime, scope, "parameters('vmPrincipalId')", "variables('secretUser')", "ServicePrincipal")
    check_assignment(operator, scope, "parameters('operatorPrincipalId')", "variables('secretOfficer')", "User", True)


def storage_access_checks(storage):
    roles = storage["variables"]
    assert roles["reader"] == role_definition("2a2b9908-6ea1-4ae2-8e65-a410df84e7d1")
    assert roles["contributor"] == role_definition("ba92f5b4-2d11-453d-a403-e96b0029c9fe")
    expected = expected_grants()
    grants = roles["grants"]
    assert len(grants) == len(expected)
    assert {g["name"]: (g["vmRole"], g["principal"], g["role"]) for g in grants} == expected
    runtime, client = storage["resources"]
    assert runtime["copy"]["count"] == client["copy"]["count"] == "[length(variables('grants'))]"
    grant = "variables('grants')[copyIndex()]"
    scope = (
        "resourceId('Microsoft.Storage/storageAccounts/blobServices/containers', "
        f"parameters('accountName'), 'default', {grant}.name)"
    )
    check_assignment(runtime, scope, "parameters('vmPrincipalId')", f"{grant}.vmRole", "ServicePrincipal")
    client_type = f"[if(equals({grant}.principal, parameters('operatorPrincipalId')), 'User', 'ServicePrincipal')]"
    check_assignment(client, scope, f"{grant}.principal", f"{grant}.role", client_type, True)


def check_access(template):
    assert set(template["parameters"]) == {"operatorPrincipalId"}
    assert template["parameters"]["operatorPrincipalId"]["defaultValue"] == ""
    assert template["variables"]["suffix"] == "[uniqueString(resourceGroup().id)]"
    vaults, storage = template["resources"]
    for module in (vaults, storage):
        assert module["type"] == DEPLOYMENT and module["properties"]["mode"] == "Incremental"
        assert not {"scope", "subscriptionId", "resourceGroup"}.intersection(module)
        args = module["properties"]["parameters"]
        assert args["operatorPrincipalId"]["value"] == "[parameters('operatorPrincipalId')]"
        vm = args["vmPrincipalId"]["value"]
        assert vm.startswith("[reference(resourceId('Microsoft.Compute/virtualMachines', 'fairbooru-vm'), ")
        assert vm.endswith(".identity.principalId]")

    assert vaults["copy"]["count"] == "[length(createArray('dev', 'prod'))]"
    assert vaults["properties"]["parameters"]["vaultName"]["value"] == (
        "[format('kv-fb-{0}-{1}', createArray('dev', 'prod')[copyIndex()], variables('suffix'))]"
    )
    args = storage["properties"]["parameters"]
    assert args["accountName"]["value"] == "[format('fb{0}', variables('suffix'))]"
    for prefix, environment in (("dev", "development"), ("prod", "production")):
        publisher = args[f"{environment}PrincipalId"]["value"]
        assert publisher.startswith(
            f"[reference(resourceId('Microsoft.ManagedIdentity/userAssignedIdentities', 'fairbooru-{prefix}-publisher'), "
        )
        assert publisher.endswith(".principalId]")
    vault_access_checks(vaults["properties"]["template"])
    storage_access_checks(storage["properties"]["template"])


def check_contributor(template):
    assert "operatorPrincipalId" not in template.get("parameters", {})
    for resource in template["resources"]:
        kind = resource["type"].lower()
        assert not kind.startswith("microsoft.authorization/") and not kind.endswith("/roleassignments")
        if kind == DEPLOYMENT.lower():
            check_contributor(resource["properties"]["template"])
        if "resources" in resource:
            check_contributor(resource)


def check(template):
    assert template["parameters"]["vmSize"]["defaultValue"] == "Standard_B2as_v2"
    assert template["parameters"]["budgetAlertEmail"]["defaultValue"] == ""
    budget = one(template, "Microsoft.Consumption/budgets")
    assert budget["properties"]["amount"] == 85 and "budgetAlertEmail" in budget["condition"]
    check_contributor(template)
    modules = resources(template, DEPLOYMENT)
    host, environment, storage = [item["properties"]["template"] for item in modules]
    host_checks(host)
    vault_checks(environment)
    storage_checks(storage)


if __name__ == "__main__":
    if not __debug__:
        sys.exit("Run checks without Python optimization")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--access", action="store_true", help="validate the administrator's access template")
    validate = check_access if parser.parse_args().access else check
    validate(json.load(sys.stdin))
    print("Azure template checks passed")
