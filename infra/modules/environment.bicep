param location string
param suffix string
@allowed(['development', 'production'])
param environment string
param subnetId string
param operatorIpv4 string

var prefix = environment == 'development' ? 'dev' : 'prod'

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

output publisherClientId string = publisher.properties.clientId
output vaultName string = vault.name
