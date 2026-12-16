targetScope = 'resourceGroup'

@description('Optional Entra user object ID for initial configuration and secret migration. Remove the five grants explicitly after staging.')
param operatorPrincipalId string = ''

var suffix = uniqueString(resourceGroup().id)

// Resolve the deployed identities here. The administrator supplies no VM or publisher IDs.
resource vm 'Microsoft.Compute/virtualMachines@2024-07-01' existing = {
  name: 'fairbooru-vm'
}

resource development 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' existing = {
  name: 'fairbooru-dev-publisher'
}

resource production 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' existing = {
  name: 'fairbooru-prod-publisher'
}

module vaults 'modules/vault-access.bicep' = [for prefix in ['dev', 'prod']: {
  name: 'fairbooru-${prefix}-vault-access'
  params: {
    vaultName: 'kv-fb-${prefix}-${suffix}'
    vmPrincipalId: vm.identity.principalId
    operatorPrincipalId: operatorPrincipalId
  }
}]

module storage 'modules/storage-access.bicep' = {
  name: 'fairbooru-storage-access'
  params: {
    accountName: 'fb${suffix}'
    vmPrincipalId: vm.identity.principalId
    developmentPrincipalId: development.properties.principalId
    productionPrincipalId: production.properties.principalId
    operatorPrincipalId: operatorPrincipalId
  }
}
