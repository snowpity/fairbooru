param location string
param accountName string
param vmPrincipalId string
param developmentPrincipalId string
param productionPrincipalId string
param operatorPrincipalId string

var reader = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '2a2b9908-6ea1-4ae2-8e65-a410df84e7d1')
var contributor = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', 'ba92f5b4-2d11-453d-a403-e96b0029c9fe')

resource account 'Microsoft.Storage/storageAccounts@2023-05-01' = {
  name: accountName
  location: location
  kind: 'StorageV2'
  sku: {
    name: 'Standard_LRS'
  }
  properties: {
    accessTier: 'Hot'
    minimumTlsVersion: 'TLS1_2'
    supportsHttpsTrafficOnly: true
    allowBlobPublicAccess: false
    allowSharedKeyAccess: false
    defaultToOAuthAuthentication: true
    publicNetworkAccess: 'Enabled'
  }
}

resource blobs 'Microsoft.Storage/storageAccounts/blobServices@2023-05-01' = {
  parent: account
  name: 'default'
  properties: {
    isVersioningEnabled: false
    deleteRetentionPolicy: {
      enabled: false
    }
  }
}

// Each row defines exactly one container. A missing principal receives no assignment.
var grants = [
  { name: 'bootstrap', vmRole: reader, principal: operatorPrincipalId, role: contributor }
  { name: 'dev-config', vmRole: reader, principal: operatorPrincipalId, role: contributor }
  { name: 'prod-config', vmRole: reader, principal: operatorPrincipalId, role: contributor }
  { name: 'dev-releases', vmRole: reader, principal: developmentPrincipalId, role: contributor }
  { name: 'prod-releases', vmRole: reader, principal: productionPrincipalId, role: contributor }
  { name: 'dev-status', vmRole: contributor, principal: developmentPrincipalId, role: reader }
  { name: 'prod-status', vmRole: contributor, principal: productionPrincipalId, role: reader }
  { name: 'dev-backups', vmRole: contributor, principal: '', role: '' }
  { name: 'prod-backups', vmRole: contributor, principal: '', role: '' }
]

resource containers 'Microsoft.Storage/storageAccounts/blobServices/containers@2023-05-01' = [for grant in grants: {
  parent: blobs
  name: grant.name
  properties: {
    publicAccess: 'None'
  }
}]

resource runtime 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for (grant, i) in grants: {
  name: guid(containers[i].id, vmPrincipalId, grant.vmRole)
  scope: containers[i]
  properties: {
    principalId: vmPrincipalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: grant.vmRole
  }
}]

resource client 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for (grant, i) in grants: if (!empty(grant.principal)) {
  name: guid(containers[i].id, grant.principal, grant.role)
  scope: containers[i]
  properties: {
    principalId: grant.principal
    principalType: grant.principal == operatorPrincipalId ? 'User' : 'ServicePrincipal'
    roleDefinitionId: grant.role
  }
}]

resource cleanup 'Microsoft.Storage/storageAccounts/managementPolicies@2023-05-01' = {
  parent: account
  name: 'default'
  properties: {
    policy: {
      rules: [
        {
          name: 'expire-after-seven-days'
          enabled: true
          type: 'Lifecycle'
          definition: {
            filters: {
              blobTypes: ['blockBlob']
              prefixMatch: [
                'dev-releases/releases/'
                'prod-releases/releases/'
                'dev-status/'
                'prod-status/'
                'dev-backups/'
                'prod-backups/'
              ]
            }
            actions: {
              baseBlob: {
                delete: {
                  daysAfterModificationGreaterThan: 7
                }
              }
            }
          }
        }
      ]
    }
  }
}

output storageAccountName string = account.name
