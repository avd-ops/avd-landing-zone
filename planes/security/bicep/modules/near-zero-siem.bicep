targetScope = 'resourceGroup'

@description('Azure region for the Log Analytics workspace and cold-lake storage account.')
param location string = resourceGroup().location

@description('Location for global Activity Log Alert rules.')
param activityLogAlertLocation string = 'global'

@description('Prefix applied to SIEM resources (lowercase alphanumeric and hyphens, 3-16 chars).')
@minLength(3)
@maxLength(16)
param namePrefix string = 'avd-sec'

@description('Log Analytics daily ingestion cap in GB/day as a decimal string (0.05 default in lab).')
param dailyQuotaGb string = '0.05'

@description('Log Analytics workspace default retention in days (31 in lab).')
@minValue(30)
@maxValue(730)
param retentionInDays int = 31

@description('Deploy the separated LRS Blob cold-lake storage account for Azure Monitor insights-* exports.')
param enableColdLake bool = true

@description('Create optional raw-logs staging container inside the cold-lake account (off by default; Azure Monitor writes natively to insights-activity-logs and insights-logs-*).')
param enableRawLogsContainer bool = false

@description('Create optional compacted-parquet container and write-once custom RBAC role.')
param enableCompactedParquetContainer bool = false

@description('Optional principal ID granted the write-once compaction role scoped by ABAC condition to compacted-parquet.')
param compactionPrincipalId string = ''

@allowed([
  'ServicePrincipal'
  'User'
  'Group'
  'ForeignGroup'
  'Device'
])
param compactionPrincipalType string = 'ServicePrincipal'

@description('Days before moving compacted Parquet block blobs to Cool tier (>= 30; never applied to raw-logs append blobs).')
@minValue(30)
param coolAfterDays int = 30

@description('Explicit operator/compute CIDR or IPv4 addresses allowed through the cold-lake storage firewall.')
param allowedOperatorIpPrefixes array = []

@description('Subnet resource IDs allowed via free Service Endpoints on the cold-lake storage account.')
param allowedSubnetIds array = []

@description('Resource instance rules (resourceId objects with tenantId/resourceId) for same-tenant compute access.')
param allowedResourceInstanceIds array = []

@description('Deploy baseline $0 Azure Activity Log Alerts for administrative security changes.')
param enableActivityLogAlerts bool = true

@description('Optional Action Group resource IDs attached to Activity Log Alerts.')
param actionGroupIds array = []

var cleanPrefix = toLower(replace(namePrefix, '-', ''))
var uniqueSuffix = substring(uniqueString(subscription().subscriptionId, resourceGroup().id, namePrefix), 0, 8)
var workspaceName = '${namePrefix}-law-${uniqueSuffix}'
var storageName = take('st${cleanPrefix}${uniqueSuffix}', 24)
var enableLifecycleCool = enableColdLake && enableCompactedParquetContainer && coolAfterDays >= 30

var ipRules = [
  for ip in allowedOperatorIpPrefixes: {
    value: ip
    action: 'Allow'
  }
]

var virtualNetworkRules = [
  for subnetId in allowedSubnetIds: {
    id: subnetId
    action: 'Allow'
  }
]

var actionGroupReceivers = [
  for agId in actionGroupIds: {
    actionGroupId: agId
  }
]

resource logAnalyticsWorkspace 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: workspaceName
  location: location
  tags: {
    'avd-siem-role': 'siem-workspace'
  }
  properties: {
    sku: {
      name: 'PerGB2018'
    }
    retentionInDays: retentionInDays
    workspaceCapping: {
      dailyQuotaGb: json(dailyQuotaGb)
    }
    features: {
      disableLocalAuth: true
    }
    publicNetworkAccessForIngestion: 'Enabled'
    publicNetworkAccessForQuery: 'Enabled'
  }
}

resource coldLakeStorage 'Microsoft.Storage/storageAccounts@2023-05-01' = if (enableColdLake) {
  name: storageName
  location: location
  tags: {
    'avd-siem-role': 'cold-lake'
  }
  sku: {
    name: 'Standard_LRS'
  }
  kind: 'StorageV2'
  properties: {
    accessTier: 'Hot'
    allowSharedKeyAccess: false
    allowBlobPublicAccess: false
    supportsHttpsTrafficOnly: true
    minimumTlsVersion: 'TLS1_2'
    networkAcls: {
      defaultAction: 'Deny'
      bypass: 'AzureServices'
      ipRules: ipRules
      virtualNetworkRules: virtualNetworkRules
      resourceAccessRules: allowedResourceInstanceIds
    }
  }
}

resource blobService 'Microsoft.Storage/storageAccounts/blobServices@2023-05-01' = if (enableColdLake) {
  parent: coldLakeStorage
  name: 'default'
}

resource rawLogsContainer 'Microsoft.Storage/storageAccounts/blobServices/containers@2023-05-01' = if (enableColdLake && enableRawLogsContainer) {
  parent: blobService
  name: 'raw-logs'
  properties: {
    publicAccess: 'None'
  }
}

resource compactedParquetContainer 'Microsoft.Storage/storageAccounts/blobServices/containers@2023-05-01' = if (enableColdLake && enableCompactedParquetContainer) {
  parent: blobService
  name: 'compacted-parquet'
  properties: {
    publicAccess: 'None'
  }
}

// Lifecycle tierToCool applies strictly to compacted Parquet block blobs; raw-logs append blobs stay on Hot.
resource coldLakeLifecycle 'Microsoft.Storage/storageAccounts/managementPolicies@2023-05-01' = if (enableLifecycleCool) {
  parent: coldLakeStorage
  name: 'default'
  properties: {
    policy: {
      rules: [
        {
          enabled: true
          name: 'cool-compacted-parquet'
          type: 'Lifecycle'
          definition: {
            actions: {
              baseBlob: {
                tierToCool: {
                  daysAfterModificationGreaterThan: coolAfterDays
                }
              }
            }
            filters: {
              blobTypes: [
                'blockBlob'
              ]
              prefixMatch: [
                'compacted-parquet/'
              ]
            }
          }
        }
      ]
    }
  }
}

// Write-once compaction role: grants blobs/add/action without blobs/write (overwrite) or delete.
// Caveat: blobs/add/action also permits Append Block and Snapshot operations; pair with container-scoped ABAC and no secondary write role.
resource compactedWriteOnceRole 'Microsoft.Authorization/roleDefinitions@2022-04-01' = if (enableColdLake && enableCompactedParquetContainer) {
  name: guid(resourceGroup().id, '${namePrefix}-compacted-writeonce')
  properties: {
    roleName: '${namePrefix}-compacted-parquet-writeonce'
    description: 'Write-once compaction access on compacted-parquet without overwrite or delete permissions.'
    type: 'CustomRole'
    permissions: [
      {
        actions: []
        notActions: []
        dataActions: [
          'Microsoft.Storage/storageAccounts/blobServices/containers/blobs/add/action'
        ]
        notDataActions: [
          'Microsoft.Storage/storageAccounts/blobServices/containers/blobs/write'
          'Microsoft.Storage/storageAccounts/blobServices/containers/blobs/delete'
        ]
      }
    ]
    assignableScopes: [
      resourceGroup().id
    ]
  }
}

resource compactedWriteOnceAssignment 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (enableColdLake && enableCompactedParquetContainer && !empty(compactionPrincipalId)) {
  name: guid(coldLakeStorage.id, compactionPrincipalId, 'compacted-writeonce')
  scope: coldLakeStorage
  properties: {
    roleDefinitionId: compactedWriteOnceRole.id
    principalId: compactionPrincipalId
    principalType: compactionPrincipalType
    condition: '@Resource[Microsoft.Storage/storageAccounts/blobServices/containers:name] StringEquals \'compacted-parquet\''
    conditionVersion: '2.0'
  }
}

resource adminSecurityActivityAlert 'Microsoft.Insights/activityLogAlerts@2020-10-01' = if (enableActivityLogAlerts) {
  name: '${namePrefix}-admin-security-change'
  location: activityLogAlertLocation
  properties: {
    enabled: true
    description: 'Detects administrative RBAC, policy, and diagnostic changes at $0 alert rule cost.'
    scopes: [
      subscription().id
    ]
    condition: {
      allOf: [
        {
          field: 'category'
          equals: 'Administrative'
        }
        {
          anyOf: [
            {
              field: 'operationName'
              equals: 'Microsoft.Authorization/roleAssignments/write'
            }
            {
              field: 'operationName'
              equals: 'Microsoft.Authorization/policyAssignments/write'
            }
            {
              field: 'operationName'
              equals: 'Microsoft.Insights/diagnosticSettings/write'
            }
            {
              field: 'operationName'
              equals: 'Microsoft.Insights/diagnosticSettings/delete'
            }
          ]
        }
      ]
    }
    actions: {
      actionGroups: actionGroupReceivers
    }
  }
}

output workspaceId string = logAnalyticsWorkspace.id
output workspaceName string = logAnalyticsWorkspace.name
output storageAccountId string = enableColdLake ? coldLakeStorage.id : ''
output storageAccountName string = enableColdLake ? coldLakeStorage.name : ''
output rawLogsContainerName string = (enableColdLake && enableRawLogsContainer) ? rawLogsContainer.name : ''
output compactedContainerName string = (enableColdLake && enableCompactedParquetContainer) ? compactedParquetContainer.name : ''
output activityLogAlertId string = enableActivityLogAlerts ? adminSecurityActivityAlert.id : ''
