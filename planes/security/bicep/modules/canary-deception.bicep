// Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.
// Opt-in Honey Key Vault canary deception module (ADR 0047 Gap D).
// Control-plane Activity Log Alerts are $0; AuditEvent diagnostics are opt-in and separately metered.
targetScope = 'resourceGroup'

@description('Azure region for the Honey Key Vault.')
param location string = resourceGroup().location

@description('Location for global Activity Log Alert rules.')
param activityLogAlertLocation string = 'global'

@description('Prefix applied to canary resource names (lowercase alphanumeric and hyphens, 3-16 chars).')
@minLength(3)
@maxLength(16)
param namePrefix string = 'avd-sec'

@description('Enable Key Vault purge protection (false in lab for clean teardown; true in enterprise).')
param enablePurgeProtection bool = false

@description('Optional Log Analytics workspace resource ID for AuditEvent diagnostics (opt-in; incurs ingestion outside control-plane $0 default).')
param logAnalyticsWorkspaceId string = ''

@description('Optional cold-lake storage account resource ID for AuditEvent diagnostics (opt-in; Platform Logs Data Processed is not capped by dailyQuotaGb).')
param coldLakeStorageAccountId string = ''

@description('Optional Action Group resource IDs attached to canary Activity Log Alerts.')
param actionGroupIds array = []

var cleanPrefix = toLower(replace(namePrefix, '-', ''))
var uniqueSuffix = substring(uniqueString(subscription().subscriptionId, resourceGroup().id, namePrefix, 'canary'), 0, 8)
var canaryVaultName = take('kv${cleanPrefix}cn${uniqueSuffix}', 24)
var enableDiagnostics = !empty(logAnalyticsWorkspaceId) || !empty(coldLakeStorageAccountId)

var actionGroupReceivers = [
  for agId in actionGroupIds: {
    actionGroupId: agId
  }
]

var canaryAlertOps = [
  'Microsoft.KeyVault/vaults/write'
  'Microsoft.KeyVault/vaults/secrets/write'
  'Microsoft.KeyVault/vaults/delete'
]

resource canaryVault 'Microsoft.KeyVault/vaults@2023-07-01' = {
  name: canaryVaultName
  location: location
  tags: {
    'avd-security-canary': 'true'
    'avd-siem-role': 'canary'
  }
  properties: {
    tenantId: subscription().tenantId
    sku: {
      family: 'A'
      name: 'standard'
    }
    enableRbacAuthorization: true
    enableSoftDelete: true
    softDeleteRetentionInDays: 7
    enablePurgeProtection: enablePurgeProtection ? true : null
    publicNetworkAccess: 'Enabled'
  }
}

resource canaryDiagnostics 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = if (enableDiagnostics) {
  name: '${namePrefix}-canary-audit'
  scope: canaryVault
  properties: {
    workspaceId: !empty(logAnalyticsWorkspaceId) ? logAnalyticsWorkspaceId : null
    storageAccountId: !empty(coldLakeStorageAccountId) ? coldLakeStorageAccountId : null
    logs: [
      {
        category: 'AuditEvent'
        enabled: true
      }
    ]
  }
}

resource canaryActivityAlerts 'Microsoft.Insights/activityLogAlerts@2020-10-01' = [
  for (op, i) in canaryAlertOps: {
    name: '${namePrefix}-canary-kv-alert-${i}'
    location: activityLogAlertLocation
    tags: {
      'avd-security-canary': 'true'
      'avd-siem-role': 'canary'
    }
    properties: {
      enabled: true
      description: 'Detects ${op} targeting the Honey Key Vault canary at $0 control-plane alert cost.'
      scopes: [
        canaryVault.id
      ]
      condition: {
        allOf: [
          {
            field: 'category'
            equals: 'Administrative'
          }
          {
            field: 'operationName'
            equals: op
          }
        ]
      }
      actions: {
        actionGroups: actionGroupReceivers
      }
    }
  }
]

output canaryVaultId string = canaryVault.id
output canaryVaultName string = canaryVault.name
output canaryAlertIds array = [for (op, i) in canaryAlertOps: canaryActivityAlerts[i].id]
