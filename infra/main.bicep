targetScope = 'resourceGroup'

@description('Single public IPv4 address of the Crucible WireGuard peer, without a subnet mask.')
@minLength(7)
@maxLength(15)
param crucibleIpv4 string

@description('Public SSH key for Azure Linux provisioning. The network denies inbound SSH.')
@secure()
@minLength(20)
@maxLength(4096)
param adminSshPublicKey string

@description('Use the burstable size unless sustained load and the higher cost are approved.')
@allowed([
  'Standard_B2as_v2'
  'Standard_D2as_v5'
])
param vmSize string = 'Standard_B2as_v2'

@description('Optional Entra user object ID for initial configuration and secret migration.')
param operatorPrincipalId string = ''

@description('Optional public IPv4 address for vault administration, without a subnet mask.')
@maxLength(15)
param operatorIpv4 string = ''

@description('Set only when the billing offer supports Cost Management budgets and notifications.')
param budgetAlertEmail string = ''

@description('First day of the budget month (YYYY-MM-01). Retain the original start date on updates.')
param budgetStartDate string = utcNow('yyyy-MM-01')

var location = resourceGroup().location
var suffix = uniqueString(resourceGroup().id)

module host 'modules/host.bicep' = {
  name: 'fairbooru-host'
  params: {
    location: location
    vmSize: vmSize
    adminSshPublicKey: adminSshPublicKey
    crucibleIpv4: crucibleIpv4
  }
}

module environments 'modules/environment.bicep' = [for environment in ['development', 'production']: {
  name: 'fairbooru-${environment}'
  params: {
    location: location
    suffix: suffix
    environment: environment
    vmPrincipalId: host.outputs.vmPrincipalId
    subnetId: host.outputs.subnetId
    operatorPrincipalId: operatorPrincipalId
    operatorIpv4: operatorIpv4
  }
}]

module storage 'modules/storage.bicep' = {
  name: 'fairbooru-storage'
  params: {
    location: location
    accountName: 'fb${suffix}'
    vmPrincipalId: host.outputs.vmPrincipalId
    developmentPrincipalId: environments[0].outputs.publisherPrincipalId
    productionPrincipalId: environments[1].outputs.publisherPrincipalId
    operatorPrincipalId: operatorPrincipalId
  }
}

resource budget 'Microsoft.Consumption/budgets@2023-11-01' = if (!empty(budgetAlertEmail)) {
  name: 'fairbooru-monthly'
  properties: {
    category: 'Cost'
    amount: 85
    timeGrain: 'Monthly'
    timePeriod: {
      startDate: '${budgetStartDate}T00:00:00Z'
    }
    notifications: toObject([50, 75, 90, 100], percent => 'actual${percent}', percent => {
      enabled: true
      operator: 'GreaterThanOrEqualTo'
      threshold: percent
      thresholdType: 'Actual'
      contactEmails: [budgetAlertEmail]
    })
  }
}

output vmName string = host.outputs.vmName
output vmPrincipalId string = host.outputs.vmPrincipalId
output publicIpAddress string = host.outputs.publicIpAddress
output storageAccountName string = storage.outputs.storageAccountName
output developmentVaultName string = environments[0].outputs.vaultName
output productionVaultName string = environments[1].outputs.vaultName
output developmentClientId string = environments[0].outputs.publisherClientId
output productionClientId string = environments[1].outputs.publisherClientId
