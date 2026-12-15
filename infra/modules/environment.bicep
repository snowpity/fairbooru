param location string
param suffix string
@allowed(['development', 'production'])
param environment string
param vmPrincipalId string
param subnetId string
param operatorPrincipalId string
param operatorIpv4 string

var prefix = environment == 'development' ? 'dev' : 'prod'
var secretUser = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '4633458b-17de-408a-b874-0445c86b69e6')
var secretOfficer = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', 'b86a8fe4-44ce-4948-aee5-eccb2c155cd7')

resource vault 'Microsoft.KeyVault/vaults@2023-07-01' = {
  name: 'kv-fb-${prefix}-${suffix}'
  location: location
  properties: {
    tenantId: tenant().tenantId
    sku: {
      family: 'A'
      name: 'standard'
    }
    enableRbacAuthorization: true
    accessPolicies: []
    enableSoftDelete: true
    softDeleteRetentionInDays: 90
    enablePurgeProtection: true
    publicNetworkAccess: 'Enabled'
    networkAcls: {
      bypass: 'None'
      defaultAction: 'Deny'
      virtualNetworkRules: [
        {
          id: subnetId
        }
      ]
      ipRules: empty(operatorIpv4) ? [] : [
        {
          value: '${operatorIpv4}/32'
        }
      ]
    }
  }
}

resource runtime 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(vault.id, vmPrincipalId, secretUser)
  scope: vault
  properties: {
    principalId: vmPrincipalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: secretUser
  }
}

resource operator 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (!empty(operatorPrincipalId)) {
  name: guid(vault.id, operatorPrincipalId, secretOfficer)
  scope: vault
  properties: {
    principalId: operatorPrincipalId
    principalType: 'User'
    roleDefinitionId: secretOfficer
  }
}

resource publisher 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: 'fairbooru-${prefix}-publisher'
  location: location
}

// This repository uses GitHub's immutable owner and repository ID subject format.
resource federation 'Microsoft.ManagedIdentity/userAssignedIdentities/federatedIdentityCredentials@2023-01-31' = {
  parent: publisher
  name: 'github-${environment}'
  properties: {
    issuer: 'https://token.actions.githubusercontent.com'
    subject: 'repo:snowpity@113935248/fairbooru@1488588876:environment:${environment}'
    audiences: ['api://AzureADTokenExchange']
  }
}

output publisherPrincipalId string = publisher.properties.principalId
output publisherClientId string = publisher.properties.clientId
output vaultName string = vault.name
