targetScope = 'subscription'

@description('Prefix for subscription diagnostic setting name.')
@minLength(3)
@maxLength(16)
param namePrefix string = 'avd-sec'

@description('Resource ID of the capped Log Analytics workspace.')
param logAnalyticsWorkspaceId string

@description('Optional resource ID of the cold-lake storage account (empty to skip Blob export of Activity logs).')
param coldLakeStorageAccountId string = ''

var diagSettingName = '${namePrefix}-sub-activity'

var logCategories = [
  { category: 'Administrative', enabled: true }
  { category: 'Security', enabled: true }
  { category: 'ServiceHealth', enabled: true }
  { category: 'Alert', enabled: true }
  { category: 'Recommendation', enabled: true }
  { category: 'Policy', enabled: true }
  { category: 'Autoscale', enabled: true }
  { category: 'ResourceHealth', enabled: true }
]

resource subscriptionActivityDiagnostics 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  name: diagSettingName
  properties: !empty(coldLakeStorageAccountId)
    ? {
        workspaceId: logAnalyticsWorkspaceId
        storageAccountId: coldLakeStorageAccountId
        logs: logCategories
      }
    : {
        workspaceId: logAnalyticsWorkspaceId
        logs: logCategories
      }
}

output diagnosticSettingId string = subscriptionActivityDiagnostics.id
