// Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.
// Opt-in canary deception module (ADR 0047 Gap D):
// - Tier 1: Honey Key Vault (default on) + optional empty Honey Host Pool ($0 Activity Log Alerts).
// - Tier 2: Optional narrow AMA XPath DCR collecting EventID=4663 for in-session decoy lures.
// Control-plane Activity Log Alerts are $0; AuditEvent diagnostics and DCR ingestion are opt-in and separately metered.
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

@description('Deploy an opt-in empty Honey Host Pool canary with 4 $0 Activity Log Alerts (ADR 0047 Gap D Tier 1 Shape 2).')
param enableHoneyHostPool bool = false

@description('Deploy an opt-in narrow AMA XPath Data Collection Rule collecting Security Event ID 4663 (ADR 0047 Gap D Tier 2 Shape 3).')
param enableInSessionCanaryDcr bool = false

@description('Optional Log Analytics workspace resource ID receiving Event ID 4663 from the in-session canary DCR.')
param inSessionCanaryLogAnalyticsWorkspaceId string = ''

var cleanPrefix = toLower(replace(namePrefix, '-', ''))
var uniqueSuffix = substring(uniqueString(subscription().subscriptionId, resourceGroup().id, namePrefix, 'canary'), 0, 8)
var canaryVaultName = take('kv${cleanPrefix}cn${uniqueSuffix}', 24)
var enableDiagnostics = !empty(logAnalyticsWorkspaceId) || !empty(coldLakeStorageAccountId)
var deployInSessionCanaryDcr = enableInSessionCanaryDcr && !empty(inSessionCanaryLogAnalyticsWorkspaceId)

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

var honeyHostPoolAlertOps = [
  'Microsoft.DesktopVirtualization/hostPools/write'
  'Microsoft.DesktopVirtualization/hostPools/sessionHosts/write'
  'Microsoft.DesktopVirtualization/hostPools/delete'
  'Microsoft.DesktopVirtualization/hostPools/retrieveRegistrationToken/action'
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

resource honeyHostPool 'Microsoft.DesktopVirtualization/hostPools@2024-04-03' = if (enableHoneyHostPool) {
  name: 'hp-${namePrefix}-cn-${uniqueSuffix}'
  location: location
  tags: {
    'avd-security-canary': 'true'
    'avd-siem-role': 'canary'
  }
  properties: {
    hostPoolType: 'Pooled'
    loadBalancerType: 'BreadthFirst'
    preferredAppGroupType: 'Desktop'
    startVMOnConnect: false
    maxSessionLimit: 1
    validationEnvironment: false
    publicNetworkAccess: 'Disabled'
  }
}

resource honeyHostPoolAlerts 'Microsoft.Insights/activityLogAlerts@2020-10-01' = [
  for (op, i) in honeyHostPoolAlertOps: if (enableHoneyHostPool) {
    name: '${namePrefix}-canary-hp-alert-${i}'
    location: activityLogAlertLocation
    tags: {
      'avd-security-canary': 'true'
      'avd-siem-role': 'canary'
    }
    properties: {
      enabled: true
      description: 'Detects ${op} targeting the empty Honey Host Pool canary at $0 control-plane alert cost.'
      scopes: [
        honeyHostPool.id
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

// Bound EventID=4663 volume by applying the NTFS SACL strictly to the decoy directory (Event Log XPath 1.0 lacks path wildcards).
resource inSessionCanaryDcr 'Microsoft.Insights/dataCollectionRules@2022-06-01' = if (deployInSessionCanaryDcr) {
  name: 'dcr-${namePrefix}-canary-sacl'
  location: location
  kind: 'Windows'
  tags: {
    'avd-security-canary': 'true'
    'avd-siem-role': 'canary'
  }
  properties: {
    description: 'Narrow AMA XPath rule collecting Windows Security Event ID 4663 for in-session decoy lure read monitoring (ADR 0047 Gap D Tier 2).'
    dataSources: {
      windowsEventLogs: [
        {
          name: 'canary-sacl-4663'
          streams: [
            'Microsoft-Event'
          ]
          xPathQueries: [
            'Security!*[System[(EventID=4663)]]'
          ]
        }
      ]
    }
    destinations: {
      logAnalytics: [
        {
          name: 'canary-law'
          workspaceResourceId: inSessionCanaryLogAnalyticsWorkspaceId
        }
      ]
    }
    dataFlows: [
      {
        streams: [
          'Microsoft-Event'
        ]
        destinations: [
          'canary-law'
        ]
      }
    ]
  }
}

var honeyHostPoolAlertIdList = [for (op, i) in honeyHostPoolAlertOps: enableHoneyHostPool ? honeyHostPoolAlerts[i].id : '']

output canaryVaultId string = canaryVault.id
output canaryVaultName string = canaryVault.name
output canaryAlertIds array = [for (op, i) in canaryAlertOps: canaryActivityAlerts[i].id]
output honeyHostPoolId string = enableHoneyHostPool ? honeyHostPool.id : ''
output honeyHostPoolName string = enableHoneyHostPool ? honeyHostPool.name : ''
output honeyHostPoolAlertIds array = enableHoneyHostPool ? honeyHostPoolAlertIdList : []
output inSessionCanaryDcrId string = deployInSessionCanaryDcr ? inSessionCanaryDcr.id : ''
