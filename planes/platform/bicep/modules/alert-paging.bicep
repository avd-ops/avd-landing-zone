// Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.
targetScope = 'resourceGroup'

@description('Secondary platform-management Azure region for failure-isolated alert paging.')
param location string = resourceGroup().location

@description('Location for global Azure Monitor resources (Action Groups, Activity Log Alerts, Alert Processing Rules).')
param globalLocation string = 'global'

@description('Short lowercase prefix for paging resources (2-12 alphanumeric/hyphen chars).')
@minLength(2)
@maxLength(12)
param namePrefix string = 'avd'

@description('Cloud profile aligned with avd-assess C19 cloud environments.')
@allowed([
  'commercial'
  'usgov'
])
param cloudProfile string = 'commercial'

@description('Storage redundancy tier (LRS stays in the $0-$2/mo baseline; RAGRS requires allowPaidRagrs = true).')
@allowed([
  'LRS'
  'RAGRS'
])
param storageReplicationType string = 'LRS'

@description('Allow paid RA-GRS storage outside the $0-$2/mo LRS baseline.')
param allowPaidRagrs bool = false

@description('Default network ACL action on isolated Storage and Key Vault (Allow for VNet-free $0-$2/mo Flex Consumption; Deny requires subnets or IPs).')
@allowed([
  'Allow'
  'Deny'
])
param storageNetworkDefaultAction string = 'Allow'

@description('Allowed operator/runner CIDR prefixes when tightening storage/KV network ACLs or App Service SCM.')
param allowedOperatorIpPrefixes array = []

@description('Allowed VNet subnet resource IDs for Storage and Key Vault network ACLs.')
param allowedSubnetIds array = []

@description('Python runtime version pinned for Flex Consumption apps (shared avd-hcl Python bundle).')
@allowed([
  '3.12'
])
param pythonRuntimeVersion string = '3.12'

@description('Durable Task Hub name hosted on stpaginghub.')
param durableTaskHubName string = 'PagingHub'

@description('Always-ready instance count for HTTP triggers (0 in $0-$2/mo v1 baseline; >0 requires allowPaidAlwaysReady).')
@minValue(0)
@maxValue(5)
param alwaysReadyHttpInstances int = 0

@description('Allow paid always-ready Flex Consumption instances outside the $0 compute tier.')
param allowPaidAlwaysReady bool = false

@description('Strictly OSS primary/secondary notification channel type.')
@allowed([
  'mattermost'
  'matrix'
  'zulip'
  'ntfy'
  'none'
])
param chatChannelType string = 'ntfy'

@description('Allowlisted subscription IDs permitted inside func-paging-intake alertTargetIDs.')
param allowedSubscriptionIds array

@description('Entra client ID for func-paging-intake UseAadAuth.')
param intakeEntraClientId string

@description('Entra App Registration object ID owned by the deploying caller for ag-paging-webhook aadAuth (avoids AadWebhookResourceNotOwnedByCaller).')
param intakeEntraSpObjectId string

@description('Dedicated Entra audience URI for func-paging-intake.')
param intakeEntraAudience string = 'api://func-paging-intake'

@description('Entra client ID for func-paging-ack Easy Auth.')
param ackEntraClientId string

@description('Dedicated Entra audience URI for func-paging-ack.')
param ackEntraAudience string = 'api://func-paging-ack'

@description('Entra security group object IDs permitted on func-paging-ack.')
param ackAllowedGroupIds array = []

@description('Entra responder object IDs permitted on func-paging-ack.')
param ackAllowedIdentityIds array = []

@description('Entra client ID for func-paging-guard UseAadAuth.')
param guardEntraClientId string

@description('Entra App Registration object ID owned by the deploying caller for ag-paging-budget-stop aadAuth (avoids AadWebhookResourceNotOwnedByCaller).')
param guardEntraSpObjectId string

@description('Dedicated Entra audience URI for func-paging-guard (distinct from intakeEntraAudience).')
param guardEntraAudience string = 'api://func-paging-guard'

@description('Allowlisted Entra caller app IDs (Azure Monitor Action Group / first-party app IDs).')
param azureMonitorAllowedAppIds array

@description('Current 32-hex Key Vault secret version ID for /secrets/ack-hmac.')
param ackHmacCurrentVersion string = ''

@description('Allowlisted 32-hex Key Vault secret version IDs for /secrets/ack-hmac.')
param ackHmacAllowedVersions array = []

@description('Current 32-hex Key Vault secret version ID for /secrets/ack-csrf.')
param ackCsrfCurrentVersion string = ''

@description('Allowlisted 32-hex Key Vault secret version IDs for /secrets/ack-csrf.')
param ackCsrfAllowedVersions array = []

@description('Current 32-hex Key Vault secret version ID for /secrets/webhook-ntfy.')
param webhookNtfyCurrentVersion string = ''

@description('Current 32-hex Key Vault secret version ID for /secrets/webhook-chat.')
param webhookChatCurrentVersion string = ''

@description('Enable Key Vault purge protection (false in lab teardown; true for always-on reference).')
param enableKeyVaultPurgeProtection bool = false

@description('Key Vault soft-delete retention days (7 minimum in lab, 90 in always-on reference).')
@minValue(7)
@maxValue(90)
param keyVaultSoftDeleteRetentionDays int = 7

@description('Fallback free email receivers for ag-paging-fallback-free.')
param fallbackEmailAddresses array = []

@description('Fallback free Azure app push receivers for ag-paging-fallback-free.')
param fallbackPushEmails array = []

@description('Budget warn/stop email receivers (defaults to fallbackEmailAddresses when empty).')
param budgetEmailAddresses array = []

@description('Enable optional US PSTN SMS/Voice fallback Action Group (countryCode = 1 unless allowPaidNonUsPstn = true).')
param enablePstnFallback bool = false

@description('Allow non-US countryCode PSTN receivers outside US free limits.')
param allowPaidNonUsPstn bool = false

@description('SMS receivers ({ name, countryCode, phoneNumber }) when enablePstnFallback = true.')
param pstnSmsReceivers array = []

@description('Voice receivers ({ name, countryCode, phoneNumber }) when enablePstnFallback = true.')
param pstnVoiceReceivers array = []

@description('Monthly paging RG warning budget threshold in USD.')
param budgetWarnAmount int = 1

@description('Monthly paging RG hard-stop budget threshold in USD (must exceed budgetWarnAmount).')
param budgetStopAmount int = 2

@description('Monthly budget start date in YYYY-MM-01T00:00:00Z UTC format.')
param budgetStartDate string

@description('Optional Application Insights connection string (set only via isolated staging-telemetry module).')
param stagingAppInsightsConnectionString string = ''

@description('Optional resource tags.')
param tags object = {}

// Preconditions matching avd-ops Decision 0040 and avd-hcl guardrails.
var guardRagrs = (storageReplicationType != 'RAGRS' || allowPaidRagrs)
  ? true
  : fail('RAGRS replication sits outside the $0-$2/mo LRS baseline unless allowPaidRagrs = true.')
var guardAlwaysReady = (alwaysReadyHttpInstances == 0 || allowPaidAlwaysReady)
  ? true
  : fail('alwaysReadyHttpInstances > 0 incurs continuous compute spend unless allowPaidAlwaysReady = true.')
var guardAudience = (intakeEntraAudience != guardEntraAudience)
  ? true
  : fail('guardEntraAudience must be distinct from intakeEntraAudience.')
var guardBudgetOrder = (budgetWarnAmount < budgetStopAmount)
  ? true
  : fail('budgetWarnAmount must be strictly less than budgetStopAmount.')
var guardNetDeny = (storageNetworkDefaultAction != 'Deny' || (length(allowedSubnetIds) + length(allowedOperatorIpPrefixes)) > 0)
  ? true
  : fail('storageNetworkDefaultAction = Deny requires at least one allowedSubnetIds or allowedOperatorIpPrefixes entry.')
var guardSlash31 = empty(filter(allowedOperatorIpPrefixes, p => endsWith(p, '/31')))
  ? true
  : fail('/31 CIDR blocks are rejected by Azure Storage network rules; expand to /30 or /32.')
var guardNonUsPstn = (!enablePstnFallback || allowPaidNonUsPstn || empty(filter(concat(pstnSmsReceivers, pstnVoiceReceivers), r => string(r.countryCode) != '1')))
  ? true
  : fail('PSTN fallback requires US countryCode = 1 unless allowPaidNonUsPstn = true.')
var guardIntakeIdentity = (!empty(intakeEntraClientId) && !empty(intakeEntraSpObjectId))
  ? true
  : fail('intakeEntraClientId and intakeEntraSpObjectId are required.')
var guardAckIdentity = (!empty(ackEntraClientId))
  ? true
  : fail('ackEntraClientId is required.')
var guardGuardIdentity = (!empty(guardEntraClientId) && !empty(guardEntraSpObjectId))
  ? true
  : fail('guardEntraClientId and guardEntraSpObjectId are required.')
var guardMonitorApps = !empty(azureMonitorAllowedAppIds)
  ? true
  : fail('azureMonitorAllowedAppIds must contain at least one caller Entra app ID.')
var guardSubs = !empty(allowedSubscriptionIds)
  ? true
  : fail('allowedSubscriptionIds must contain at least one subscription UUID.')

var allGuardsPassed = guardRagrs && guardAlwaysReady && guardAudience && guardBudgetOrder && guardNetDeny && guardSlash31 && guardNonUsPstn && guardIntakeIdentity && guardAckIdentity && guardGuardIdentity && guardMonitorApps && guardSubs

var cleanPrefix = toLower(replace(namePrefix, '-', ''))
var suffix = substring(uniqueString(subscription().subscriptionId, resourceGroup().id, namePrefix, cloudProfile), 0, 6)
var stHubName = take('st${cleanPrefix}hub${suffix}', 24)
var stAckName = take('st${cleanPrefix}ack${suffix}', 24)
var stOpsName = take('st${cleanPrefix}ops${suffix}', 24)
var kvName = take('kv-${namePrefix}-pg-${suffix}', 24)

var aspIntakeName = 'asp-${namePrefix}-pg-in-${suffix}'
var aspAckName = 'asp-${namePrefix}-pg-ak-${suffix}'
var aspGuardName = 'asp-${namePrefix}-pg-gd-${suffix}'

var intakeAppName = 'func-${namePrefix}-paging-intake-${suffix}'
var ackAppName = 'func-${namePrefix}-paging-ack-${suffix}'
var guardAppName = 'func-${namePrefix}-paging-guard-${suffix}'

var storageSku = storageReplicationType == 'RAGRS' ? 'Standard_RAGRS' : 'Standard_LRS'
var storageSuffix = environment().suffixes.storage
var kvDnsSuffix = environment().suffixes.keyvaultDns
var loginEndpoint = environment().authentication.loginEndpoint
var aadIssuer = '${loginEndpoint}${subscription().tenantId}/v2.0'

var baseTags = union(tags, {
  workload: 'avd-alert-paging'
  'managed-by': 'bicep'
  'cloud-profile': cloudProfile
})

var storageIpRules = [
  for ip in allowedOperatorIpPrefixes: {
    value: endsWith(ip, '/32') ? substring(ip, 0, length(ip) - 3) : ip
    action: 'Allow'
  }
]

var kvIpRules = [
  for ip in allowedOperatorIpPrefixes: {
    value: ip
  }
]

var vnetRules = [
  for sid in allowedSubnetIds: {
    id: sid
    action: 'Allow'
  }
]

var kvVnetRules = [
  for sid in allowedSubnetIds: {
    id: sid
  }
]

var effBudgetEmails = !empty(budgetEmailAddresses) ? budgetEmailAddresses : fallbackEmailAddresses

// Azure built-in RBAC role definition IDs (immutable across Azure clouds).
var roleStorageBlobOwner = 'b7e6dc6d-f1e8-4753-8033-0f276bb0955b'
var roleStorageBlobContributor = 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'
var roleStorageQueueProcessor = '8a0f0c08-91a1-4084-bc3d-661d67233fed'
var roleStorageQueueSender = 'c6a89b2d-59bc-44d0-9896-0f6e12d7b80a'
var roleStorageTableContributor = '0a9a7e1f-b9d0-4cc4-a60d-0319b160aaa3'
var roleKvDataUser = '4633458b-17de-408a-b874-0445c86b69e6'

// -----------------------------------------------------------------------------
// Isolated StorageV2 Accounts (allowSharedKeyAccess: false)

resource stHub 'Microsoft.Storage/storageAccounts@2023-05-01' = if (allGuardsPassed) {
  name: stHubName
  location: location
  sku: {
    name: storageSku
  }
  kind: 'StorageV2'
  tags: union(baseTags, { 'avd-paging-role': 'stpaginghub' })
  properties: {
    accessTier: 'Hot'
    allowBlobPublicAccess: false
    allowSharedKeyAccess: false
    defaultToOAuthAuthentication: true
    minimumTlsVersion: 'TLS1_2'
    supportsHttpsTrafficOnly: true
    networkAcls: {
      defaultAction: storageNetworkDefaultAction
      bypass: 'AzureServices'
      ipRules: storageIpRules
      virtualNetworkRules: vnetRules
    }
  }
}

resource stAck 'Microsoft.Storage/storageAccounts@2023-05-01' = {
  name: stAckName
  location: location
  sku: {
    name: storageSku
  }
  kind: 'StorageV2'
  tags: union(baseTags, { 'avd-paging-role': 'stpagingack' })
  properties: {
    accessTier: 'Hot'
    allowBlobPublicAccess: false
    allowSharedKeyAccess: false
    defaultToOAuthAuthentication: true
    minimumTlsVersion: 'TLS1_2'
    supportsHttpsTrafficOnly: true
    networkAcls: {
      defaultAction: storageNetworkDefaultAction
      bypass: 'AzureServices'
      ipRules: storageIpRules
      virtualNetworkRules: vnetRules
    }
  }
}

resource stOps 'Microsoft.Storage/storageAccounts@2023-05-01' = {
  name: stOpsName
  location: location
  sku: {
    name: storageSku
  }
  kind: 'StorageV2'
  tags: union(baseTags, { 'avd-paging-role': 'stpagingops' })
  properties: {
    accessTier: 'Hot'
    allowBlobPublicAccess: false
    allowSharedKeyAccess: false
    defaultToOAuthAuthentication: true
    minimumTlsVersion: 'TLS1_2'
    supportsHttpsTrafficOnly: true
    networkAcls: {
      defaultAction: storageNetworkDefaultAction
      bypass: 'AzureServices'
      ipRules: storageIpRules
      virtualNetworkRules: vnetRules
    }
  }
}

// Containers, queues, and tables
resource stHubBlobSvc 'Microsoft.Storage/storageAccounts/blobServices@2023-05-01' = {
  parent: stHub
  name: 'default'
}

var hubContainerNames = [
  'deploy-intake'
  'azure-webjobs-hosts'
  'azure-webjobs-secrets'
  '${toLower(durableTaskHubName)}-leases'
]

resource hubContainers 'Microsoft.Storage/storageAccounts/blobServices/containers@2023-05-01' = [
  for cname in hubContainerNames: {
    parent: stHubBlobSvc
    name: cname
    properties: {
      publicAccess: 'None'
    }
  }
]

resource stHubQueueSvc 'Microsoft.Storage/storageAccounts/queueServices@2023-05-01' = {
  parent: stHub
  name: 'default'
}

resource hubQueues 'Microsoft.Storage/storageAccounts/queueServices/queues@2023-05-01' = [
  for qname in ['ack-events', 'ack-events-poison']: {
    parent: stHubQueueSvc
    name: qname
  }
]

resource stHubTableSvc 'Microsoft.Storage/storageAccounts/tableServices@2023-05-01' = {
  parent: stHub
  name: 'default'
}

resource hubTables 'Microsoft.Storage/storageAccounts/tableServices/tables@2023-05-01' = [
  for tname in [
    'IncidentLocks'
    'ResolvedTombstones'
    '${durableTaskHubName}Instances'
    '${durableTaskHubName}History'
    '${durableTaskHubName}Partitions'
  ]: {
    parent: stHubTableSvc
    name: tname
  }
]

resource stAckBlobSvc 'Microsoft.Storage/storageAccounts/blobServices@2023-05-01' = {
  parent: stAck
  name: 'default'
}

resource ackContainers 'Microsoft.Storage/storageAccounts/blobServices/containers@2023-05-01' = [
  for cname in ['deploy-ack', 'azure-webjobs-hosts', 'azure-webjobs-secrets']: {
    parent: stAckBlobSvc
    name: cname
    properties: {
      publicAccess: 'None'
    }
  }
]

resource stAckTableSvc 'Microsoft.Storage/storageAccounts/tableServices@2023-05-01' = {
  parent: stAck
  name: 'default'
}

resource ackNoncesTable 'Microsoft.Storage/storageAccounts/tableServices/tables@2023-05-01' = {
  parent: stAckTableSvc
  name: 'AckNonces'
}

resource stOpsBlobSvc 'Microsoft.Storage/storageAccounts/blobServices@2023-05-01' = {
  parent: stOps
  name: 'default'
}

resource opsContainers 'Microsoft.Storage/storageAccounts/blobServices/containers@2023-05-01' = [
  for cname in ['deploy-guard', 'azure-webjobs-hosts', 'azure-webjobs-secrets']: {
    parent: stOpsBlobSvc
    name: cname
    properties: {
      publicAccess: 'None'
    }
  }
]

resource stOpsTableSvc 'Microsoft.Storage/storageAccounts/tableServices@2023-05-01' = {
  parent: stOps
  name: 'default'
}

resource opsTables 'Microsoft.Storage/storageAccounts/tableServices/tables@2023-05-01' = [
  for tname in ['OnCallSchedule', 'OnCallOverrides', 'CircuitBreakerState']: {
    parent: stOpsTableSvc
    name: tname
  }
]

// -----------------------------------------------------------------------------
// Key Vault (Standard, RBAC-only, exact secret-ID assignments)

resource keyVault 'Microsoft.KeyVault/vaults@2023-07-01' = {
  name: kvName
  location: location
  tags: baseTags
  properties: {
    tenantId: subscription().tenantId
    sku: {
      family: 'A'
      name: 'standard'
    }
    enableRbacAuthorization: true
    enableSoftDelete: true
    softDeleteRetentionInDays: keyVaultSoftDeleteRetentionDays
    enablePurgeProtection: enableKeyVaultPurgeProtection ? true : null
    publicNetworkAccess: 'Enabled'
    networkAcls: {
      defaultAction: storageNetworkDefaultAction
      bypass: 'AzureServices'
      ipRules: kvIpRules
      virtualNetworkRules: kvVnetRules
    }
  }
}

var kvVaultUri = 'https://${keyVault.name}.${kvDnsSuffix}/'

// -----------------------------------------------------------------------------
// Three Isolated Flex Consumption Plans (FC1, Linux)

resource aspIntake 'Microsoft.Web/serverfarms@2024-11-01' = {
  name: aspIntakeName
  location: location
  kind: 'functionapp'
  sku: {
    tier: 'FlexConsumption'
    name: 'FC1'
  }
  tags: union(baseTags, { 'avd-paging-role': 'intake' })
  properties: {
    reserved: true
  }
}

resource aspAck 'Microsoft.Web/serverfarms@2024-11-01' = {
  name: aspAckName
  location: location
  kind: 'functionapp'
  sku: {
    tier: 'FlexConsumption'
    name: 'FC1'
  }
  tags: union(baseTags, { 'avd-paging-role': 'ack' })
  properties: {
    reserved: true
  }
}

resource aspGuard 'Microsoft.Web/serverfarms@2024-11-01' = {
  name: aspGuardName
  location: location
  kind: 'functionapp'
  sku: {
    tier: 'FlexConsumption'
    name: 'FC1'
  }
  tags: union(baseTags, { 'avd-paging-role': 'guard' })
  properties: {
    reserved: true
  }
}

// -----------------------------------------------------------------------------
// Three Split-Surface Python Flex Consumption Apps (512 MB, always-ready = 0)

var scmAllowedRules = [
  for ip in allowedOperatorIpPrefixes: {
    name: 'allow-op-${take(uniqueString(ip), 6)}'
    action: 'Allow'
    priority: 100 + indexOf(allowedOperatorIpPrefixes, ip)
    ipAddress: ip
  }
]

var intakeAlwaysReady = alwaysReadyHttpInstances > 0
  ? [
      {
        name: 'http'
        instanceCount: alwaysReadyHttpInstances
      }
    ]
  : []
var ackAlwaysReady = alwaysReadyHttpInstances > 0
  ? [
      {
        name: 'http'
        instanceCount: alwaysReadyHttpInstances
      }
    ]
  : []

var canaryRuleName = 'alert-${namePrefix}-paging-canary'
var guardAlertName = 'alert-${namePrefix}-guard-job-failure'
var intakeHttp5xxAlertName = 'alert-${namePrefix}-intake-http5xx'
var ackHttp5xxAlertName = 'alert-${namePrefix}-ack-http5xx'
var intakeHttp401AlertName = 'alert-${namePrefix}-intake-http401'
var stopActivityAlertName = 'alert-${namePrefix}-paging-stop-action'
var deleteActivityAlertName = 'alert-${namePrefix}-paging-delete-action'

var healthRuleIdsCsv = join([
  resourceId('Microsoft.Insights/metricAlerts', intakeHttp5xxAlertName)
  resourceId('Microsoft.Insights/metricAlerts', ackHttp5xxAlertName)
  resourceId('Microsoft.Insights/metricAlerts', intakeHttp401AlertName)
  resourceId('Microsoft.Insights/activityLogAlerts', stopActivityAlertName)
  resourceId('Microsoft.Insights/activityLogAlerts', deleteActivityAlertName)
], ',')

var aprIdsCsv = join([
  resourceId('Microsoft.AlertsManagement/actionRules', 'apr-budget-halt')
  resourceId('Microsoft.AlertsManagement/actionRules', 'apr-budget-halt-fallback')
], ',')

resource funcIntake 'Microsoft.Web/sites@2024-11-01' = {
  name: intakeAppName
  location: location
  kind: 'functionapp,linux'
  identity: {
    type: 'SystemAssigned'
  }
  tags: union(baseTags, { 'avd-paging-role': 'intake' })
  properties: {
    serverFarmId: aspIntake.id
    httpsOnly: true
    publicNetworkAccess: 'Enabled'
    functionAppConfig: {
      deployment: {
        storage: {
          type: 'blobContainer'
          value: 'https://${stHub.name}.blob.${storageSuffix}/deploy-intake'
          authentication: {
            type: 'SystemAssignedIdentity'
          }
        }
      }
      runtime: {
        name: 'python'
        version: pythonRuntimeVersion
      }
      scaleAndConcurrency: {
        maximumInstanceCount: 3
        instanceMemoryMB: 512
        alwaysReady: intakeAlwaysReady
      }
    }
    siteConfig: {
      minTlsVersion: '1.2'
      scmMinTlsVersion: '1.2'
      ipSecurityRestrictionsDefaultAction: 'Deny'
      scmIpSecurityRestrictionsDefaultAction: 'Deny'
      ipSecurityRestrictions: [
        {
          name: 'allow-azure-monitor'
          action: 'Allow'
          priority: 100
          tag: 'ServiceTag'
          ipAddress: 'AzureMonitor'
        }
      ]
      scmIpSecurityRestrictions: scmAllowedRules
      appSettings: concat([
        {
          name: 'AzureWebJobsStorage__accountName'
          value: stHub.name
        }
        {
          name: 'HUB_STORAGE_ACCOUNT'
          value: stHub.name
        }
        {
          name: 'ACK_STORAGE_ACCOUNT'
          value: stAck.name
        }
        {
          name: 'OPS_STORAGE_ACCOUNT'
          value: stOps.name
        }
        {
          name: 'KEY_VAULT_URI'
          value: kvVaultUri
        }
        {
          name: 'DURABLE_TASK_HUB_NAME'
          value: durableTaskHubName
        }
        {
          name: 'ALLOWED_SUBSCRIPTION_IDS'
          value: join(allowedSubscriptionIds, ',')
        }
        {
          name: 'AZURE_TENANT_ID'
          value: subscription().tenantId
        }
        {
          name: 'INTAKE_ENTRA_CLIENT_ID'
          value: intakeEntraClientId
        }
        {
          name: 'INTAKE_ENTRA_AUDIENCE'
          value: intakeEntraAudience
        }
        {
          name: 'AZURE_MONITOR_ALLOWED_APP_IDS'
          value: join(azureMonitorAllowedAppIds, ',')
        }
        {
          name: 'CANARY_ALERT_RULE_ID'
          value: resourceId('Microsoft.Insights/metricAlerts', canaryRuleName)
        }
        {
          name: 'ACK_BASE_URL'
          value: 'https://${funcAck.properties.defaultHostName}/api/ack'
        }
        {
          name: 'CHAT_CHANNEL_TYPE'
          value: chatChannelType
        }
        {
          name: 'ACK_HMAC_CURRENT_VERSION'
          value: ackHmacCurrentVersion
        }
        {
          name: 'ACK_HMAC_ALLOWED_VERSIONS'
          value: join(ackHmacAllowedVersions, ',')
        }
        {
          name: 'WEBHOOK_NTFY_CURRENT_VERSION'
          value: webhookNtfyCurrentVersion
        }
        {
          name: 'WEBHOOK_CHAT_CURRENT_VERSION'
          value: webhookChatCurrentVersion
        }
        {
          name: 'AZURE_CLOUD_SUFFIX_TABLE'
          value: 'table.${storageSuffix}'
        }
        {
          name: 'AZURE_CLOUD_SUFFIX_QUEUE'
          value: 'queue.${storageSuffix}'
        }
      ], empty(stagingAppInsightsConnectionString) ? [] : [
        {
          name: 'APPLICATIONINSIGHTS_CONNECTION_STRING'
          value: stagingAppInsightsConnectionString
        }
      ])
    }
  }
}

resource funcIntakeAuth 'Microsoft.Web/sites/config@2024-11-01' = {
  parent: funcIntake
  name: 'authsettingsV2'
  properties: {
    globalValidation: {
      requireAuthentication: true
      unauthenticatedClientAction: 'Return401'
    }
    identityProviders: {
      azureActiveDirectory: {
        enabled: true
        registration: {
          clientId: intakeEntraClientId
          openIdIssuer: aadIssuer
        }
        validation: {
          allowedAudiences: [
            intakeEntraAudience
          ]
          defaultAuthorizationPolicy: {
            allowedApplications: azureMonitorAllowedAppIds
          }
        }
      }
    }
    login: {
      tokenStore: {
        enabled: false
      }
    }
    platform: {
      enabled: true
    }
  }
}

resource funcAck 'Microsoft.Web/sites@2024-11-01' = {
  name: ackAppName
  location: location
  kind: 'functionapp,linux'
  identity: {
    type: 'SystemAssigned'
  }
  tags: union(baseTags, { 'avd-paging-role': 'ack' })
  properties: {
    serverFarmId: aspAck.id
    httpsOnly: true
    publicNetworkAccess: 'Enabled'
    functionAppConfig: {
      deployment: {
        storage: {
          type: 'blobContainer'
          value: 'https://${stAck.name}.blob.${storageSuffix}/deploy-ack'
          authentication: {
            type: 'SystemAssignedIdentity'
          }
        }
      }
      runtime: {
        name: 'python'
        version: pythonRuntimeVersion
      }
      scaleAndConcurrency: {
        maximumInstanceCount: 2
        instanceMemoryMB: 512
        alwaysReady: ackAlwaysReady
      }
    }
    siteConfig: {
      minTlsVersion: '1.2'
      scmMinTlsVersion: '1.2'
      ipSecurityRestrictionsDefaultAction: 'Allow'
      scmIpSecurityRestrictionsDefaultAction: 'Deny'
      scmIpSecurityRestrictions: scmAllowedRules
      appSettings: [
        {
          name: 'AzureWebJobsStorage__accountName'
          value: stAck.name
        }
        {
          name: 'HUB_STORAGE_ACCOUNT'
          value: stHub.name
        }
        {
          name: 'ACK_STORAGE_ACCOUNT'
          value: stAck.name
        }
        {
          name: 'KEY_VAULT_URI'
          value: kvVaultUri
        }
        {
          name: 'AZURE_TENANT_ID'
          value: subscription().tenantId
        }
        {
          name: 'ACK_ENTRA_CLIENT_ID'
          value: ackEntraClientId
        }
        {
          name: 'ACK_ENTRA_AUDIENCE'
          value: ackEntraAudience
        }
        {
          name: 'ACK_ALLOWED_GROUP_IDS'
          value: join(ackAllowedGroupIds, ',')
        }
        {
          name: 'ACK_ALLOWED_IDENTITY_IDS'
          value: join(ackAllowedIdentityIds, ',')
        }
        {
          name: 'ACK_HMAC_CURRENT_VERSION'
          value: ackHmacCurrentVersion
        }
        {
          name: 'ACK_HMAC_ALLOWED_VERSIONS'
          value: join(ackHmacAllowedVersions, ',')
        }
        {
          name: 'ACK_CSRF_CURRENT_VERSION'
          value: ackCsrfCurrentVersion
        }
        {
          name: 'ACK_CSRF_ALLOWED_VERSIONS'
          value: join(ackCsrfAllowedVersions, ',')
        }
        {
          name: 'AZURE_CLOUD_SUFFIX_TABLE'
          value: 'table.${storageSuffix}'
        }
        {
          name: 'AZURE_CLOUD_SUFFIX_QUEUE'
          value: 'queue.${storageSuffix}'
        }
      ]
    }
  }
}

resource funcAckAuth 'Microsoft.Web/sites/config@2024-11-01' = {
  parent: funcAck
  name: 'authsettingsV2'
  properties: {
    globalValidation: {
      requireAuthentication: true
      unauthenticatedClientAction: 'RedirectToLoginPage'
    }
    identityProviders: {
      azureActiveDirectory: {
        enabled: true
        registration: {
          clientId: ackEntraClientId
          openIdIssuer: aadIssuer
        }
        validation: {
          allowedAudiences: [
            ackEntraAudience
          ]
          jwtClaimChecks: !empty(ackAllowedGroupIds)
            ? {
                allowedGroups: ackAllowedGroupIds
              }
            : null
        }
      }
    }
    login: {
      tokenStore: {
        enabled: false
      }
    }
    platform: {
      enabled: true
    }
  }
}

// Explicitly disable AppServiceHTTPLogs on func-paging-ack so ?sig=/&nonce= never hit HTTP logs.
resource funcAckLogs 'Microsoft.Web/sites/config@2024-11-01' = {
  parent: funcAck
  name: 'logs'
  properties: {
    httpLogs: {
      fileSystem: {
        enabled: false
      }
      azureBlobStorage: {
        enabled: false
      }
    }
  }
}

resource funcGuard 'Microsoft.Web/sites@2024-11-01' = {
  name: guardAppName
  location: location
  kind: 'functionapp,linux'
  identity: {
    type: 'SystemAssigned'
  }
  tags: union(baseTags, { 'avd-paging-role': 'guard' })
  properties: {
    serverFarmId: aspGuard.id
    httpsOnly: true
    publicNetworkAccess: 'Enabled'
    functionAppConfig: {
      deployment: {
        storage: {
          type: 'blobContainer'
          value: 'https://${stOps.name}.blob.${storageSuffix}/deploy-guard'
          authentication: {
            type: 'SystemAssignedIdentity'
          }
        }
      }
      runtime: {
        name: 'python'
        version: pythonRuntimeVersion
      }
      scaleAndConcurrency: {
        maximumInstanceCount: 1
        instanceMemoryMB: 512
        alwaysReady: []
      }
    }
    siteConfig: {
      minTlsVersion: '1.2'
      scmMinTlsVersion: '1.2'
      ipSecurityRestrictionsDefaultAction: 'Deny'
      scmIpSecurityRestrictionsDefaultAction: 'Deny'
      ipSecurityRestrictions: [
        {
          name: 'allow-azure-monitor'
          action: 'Allow'
          priority: 100
          tag: 'ServiceTag'
          ipAddress: 'AzureMonitor'
        }
      ]
      scmIpSecurityRestrictions: scmAllowedRules
      appSettings: concat([
        {
          name: 'AzureWebJobsStorage__accountName'
          value: stOps.name
        }
        {
          name: 'OPS_STORAGE_ACCOUNT'
          value: stOps.name
        }
        {
          name: 'AZURE_TENANT_ID'
          value: subscription().tenantId
        }
        {
          name: 'GUARD_ENTRA_CLIENT_ID'
          value: guardEntraClientId
        }
        {
          name: 'GUARD_ENTRA_AUDIENCE'
          value: guardEntraAudience
        }
        {
          name: 'AZURE_MONITOR_ALLOWED_APP_IDS'
          value: join(azureMonitorAllowedAppIds, ',')
        }
        {
          name: 'PAGING_RESOURCE_GROUP_ID'
          value: resourceGroup().id
        }
        {
          name: 'INTAKE_SITE_ID'
          value: resourceId('Microsoft.Web/sites', intakeAppName)
        }
        {
          name: 'ACK_SITE_ID'
          value: resourceId('Microsoft.Web/sites', ackAppName)
        }
        {
          name: 'PAGING_HEALTH_RULE_IDS'
          value: healthRuleIdsCsv
        }
        {
          name: 'PAGING_APR_IDS'
          value: aprIdsCsv
        }
        {
          name: 'BUDGET_STOP_ACTION_GROUP_ID'
          value: resourceId('Microsoft.Insights/actionGroups', 'ag-paging-budget-stop')
        }
        {
          name: 'AZURE_CLOUD_SUFFIX_TABLE'
          value: 'table.${storageSuffix}'
        }
        {
          name: 'AZURE_CLOUD_ARM_URL'
          value: environment().resourceManager
        }
      ], empty(stagingAppInsightsConnectionString) ? [] : [
        {
          name: 'APPLICATIONINSIGHTS_CONNECTION_STRING'
          value: stagingAppInsightsConnectionString
        }
      ])
    }
  }
}

resource funcGuardAuth 'Microsoft.Web/sites/config@2024-11-01' = {
  parent: funcGuard
  name: 'authsettingsV2'
  properties: {
    globalValidation: {
      requireAuthentication: true
      unauthenticatedClientAction: 'Return401'
    }
    identityProviders: {
      azureActiveDirectory: {
        enabled: true
        registration: {
          clientId: guardEntraClientId
          openIdIssuer: aadIssuer
        }
        validation: {
          allowedAudiences: [
            guardEntraAudience
          ]
          defaultAuthorizationPolicy: {
            allowedApplications: azureMonitorAllowedAppIds
          }
        }
      }
    }
    login: {
      tokenStore: {
        enabled: false
      }
    }
    platform: {
      enabled: true
    }
  }
}

// -----------------------------------------------------------------------------
// Isolated RBAC (Storage Subresources, Exact Key Vault Secret IDs, Least-Privilege Guard)

resource rbacIntakeHubBlob 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(stHub.id, funcIntake.id, roleStorageBlobOwner)
  scope: stHub
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roleStorageBlobOwner)
    principalId: funcIntake.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

resource rbacIntakeHubQueue 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(stHub.id, funcIntake.id, roleStorageQueueProcessor)
  scope: stHub
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roleStorageQueueProcessor)
    principalId: funcIntake.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

resource rbacIntakeHubTable 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(stHub.id, funcIntake.id, roleStorageTableContributor)
  scope: stHub
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roleStorageTableContributor)
    principalId: funcIntake.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

resource rbacIntakeAckNonce 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(stAck.id, funcIntake.id, roleStorageTableContributor)
  scope: stAck
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roleStorageTableContributor)
    principalId: funcIntake.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

resource rbacIntakeOpsTable 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(stOps.id, funcIntake.id, roleStorageTableContributor)
  scope: stOps
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roleStorageTableContributor)
    principalId: funcIntake.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

resource rbacAckOwnBlob 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(stAck.id, funcAck.id, roleStorageBlobContributor)
  scope: stAck
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roleStorageBlobContributor)
    principalId: funcAck.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

resource rbacAckOwnNonces 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(stAck.id, funcAck.id, roleStorageTableContributor)
  scope: stAck
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roleStorageTableContributor)
    principalId: funcAck.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

resource rbacAckHubQueueSend 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(stHub.id, funcAck.id, roleStorageQueueSender)
  scope: stHub
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roleStorageQueueSender)
    principalId: funcAck.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

resource rbacAckHubLockTable 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(stHub.id, funcAck.id, roleStorageTableContributor)
  scope: stHub
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roleStorageTableContributor)
    principalId: funcAck.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

resource rbacGuardOwnBlob 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(stOps.id, funcGuard.id, roleStorageBlobContributor)
  scope: stOps
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roleStorageBlobContributor)
    principalId: funcGuard.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

resource rbacGuardOwnTable 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(stOps.id, funcGuard.id, roleStorageTableContributor)
  scope: stOps
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roleStorageTableContributor)
    principalId: funcGuard.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

// Key Vault Secrets User assigned strictly per secret resource (zero vault-wide secrets/list).
resource kvSecrets 'Microsoft.KeyVault/vaults/secrets@2023-07-01' existing = [
  for sname in ['ack-hmac', 'ack-csrf', 'webhook-ntfy', 'webhook-chat']: {
    parent: keyVault
    name: sname
  }
]

resource rbacIntakeKvSecrets 'Microsoft.Authorization/roleAssignments@2022-04-01' = [
  for idx in [0, 2, 3]: {
    name: guid(keyVault.id, kvSecrets[idx].name, funcIntake.id, roleKvDataUser)
    scope: kvSecrets[idx]
    properties: {
      roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roleKvDataUser)
      principalId: funcIntake.identity.principalId
      principalType: 'ServicePrincipal'
    }
  }
]

resource rbacAckKvSecrets 'Microsoft.Authorization/roleAssignments@2022-04-01' = [
  for idx in [0, 1]: {
    name: guid(keyVault.id, kvSecrets[idx].name, funcAck.id, roleKvDataUser)
    scope: kvSecrets[idx]
    properties: {
      roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roleKvDataUser)
      principalId: funcAck.identity.principalId
      principalType: 'ServicePrincipal'
    }
  }
]

// Custom least-privilege role for func-paging-guard (no sites/write, sites/delete, or actionGroups/write).
resource guardCustomRole 'Microsoft.Authorization/roleDefinitions@2022-04-01' = {
  name: guid(resourceGroup().id, namePrefix, 'paging-guard-role')
  properties: {
    roleName: '${namePrefix}-paging-guard-stop-${suffix}'
    description: 'Least-privilege role allowing func-paging-guard to stop intake/ack, disable paging-health alerts, and enable apr-budget-halt.'
    type: 'CustomRole'
    permissions: [
      {
        actions: [
          'Microsoft.Web/sites/read'
          'Microsoft.Web/sites/stop/action'
          'Microsoft.Insights/activityLogAlerts/read'
          'Microsoft.Insights/activityLogAlerts/write'
          'Microsoft.Insights/metricAlerts/read'
          'Microsoft.Insights/metricAlerts/write'
          'Microsoft.AlertsManagement/actionRules/read'
          'Microsoft.AlertsManagement/actionRules/write'
        ]
        notActions: [
          'Microsoft.Web/sites/write'
          'Microsoft.Web/sites/delete'
          'Microsoft.Insights/actionGroups/write'
        ]
      }
    ]
    assignableScopes: [
      resourceGroup().id
    ]
  }
}

resource rbacGuardIntakeStop 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(funcIntake.id, funcGuard.id, guardCustomRole.id)
  scope: funcIntake
  properties: {
    roleDefinitionId: guardCustomRole.id
    principalId: funcGuard.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

resource rbacGuardAckStop 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(funcAck.id, funcGuard.id, guardCustomRole.id)
  scope: funcAck
  properties: {
    roleDefinitionId: guardCustomRole.id
    principalId: funcGuard.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

// -----------------------------------------------------------------------------
// Native Action Groups (6 total)

resource agWebhook 'Microsoft.Insights/actionGroups@2023-01-01' = {
  name: 'ag-paging-webhook'
  location: globalLocation
  tags: baseTags
  properties: {
    groupShortName: 'pgwebhook'
    enabled: true
    webhookReceivers: [
      {
        name: 'intake-aad'
        serviceUri: 'https://${funcIntake.properties.defaultHostName}/api/alerts'
        useCommonAlertSchema: true
        useAadAuth: true
        objectId: intakeEntraSpObjectId
        identifierUri: intakeEntraAudience
        tenantId: subscription().tenantId
      }
    ]
  }
}

resource agFallbackFree 'Microsoft.Insights/actionGroups@2023-01-01' = {
  name: 'ag-paging-fallback-free'
  location: globalLocation
  tags: baseTags
  properties: {
    groupShortName: 'pgfallback'
    enabled: true
    emailReceivers: [
      for (email, idx) in fallbackEmailAddresses: {
        name: 'fb-email-${idx}'
        emailAddress: email
        useCommonAlertSchema: true
      }
    ]
    azureAppPushReceivers: [
      for (pemail, idx) in fallbackPushEmails: {
        name: 'fb-push-${idx}'
        emailAddress: pemail
      }
    ]
  }
}

resource agFallbackPstn 'Microsoft.Insights/actionGroups@2023-01-01' = if (enablePstnFallback) {
  name: 'ag-paging-fallback-pstn'
  location: globalLocation
  tags: baseTags
  properties: {
    groupShortName: 'pgpstn'
    enabled: true
    smsReceivers: [
      for sms in pstnSmsReceivers: {
        name: sms.name
        countryCode: sms.countryCode
        phoneNumber: sms.phoneNumber
      }
    ]
    voiceReceivers: [
      for voice in pstnVoiceReceivers: {
        name: voice.name
        countryCode: voice.countryCode
        phoneNumber: voice.phoneNumber
      }
    ]
  }
}

resource agCanary 'Microsoft.Insights/actionGroups@2023-01-01' = {
  name: 'ag-paging-canary'
  location: globalLocation
  tags: baseTags
  properties: {
    groupShortName: 'pgcanary'
    enabled: true
    webhookReceivers: [
      {
        name: 'canary-intake-aad'
        serviceUri: 'https://${funcIntake.properties.defaultHostName}/api/alerts'
        useCommonAlertSchema: true
        useAadAuth: true
        objectId: intakeEntraSpObjectId
        identifierUri: intakeEntraAudience
        tenantId: subscription().tenantId
      }
    ]
  }
}

resource agBudgetWarn 'Microsoft.Insights/actionGroups@2023-01-01' = {
  name: 'ag-paging-budget-warn'
  location: globalLocation
  tags: baseTags
  properties: {
    groupShortName: 'pgbgtwarn'
    enabled: true
    emailReceivers: [
      for (email, idx) in effBudgetEmails: {
        name: 'warn-email-${idx}'
        emailAddress: email
        useCommonAlertSchema: true
      }
    ]
  }
}

resource agBudgetStop 'Microsoft.Insights/actionGroups@2023-01-01' = {
  name: 'ag-paging-budget-stop'
  location: globalLocation
  tags: baseTags
  properties: {
    groupShortName: 'pgbgtstop'
    enabled: true
    emailReceivers: [
      for (email, idx) in effBudgetEmails: {
        name: 'stop-email-${idx}'
        emailAddress: email
        useCommonAlertSchema: true
      }
    ]
    webhookReceivers: [
      {
        name: 'guard-aad'
        serviceUri: 'https://${funcGuard.properties.defaultHostName}/api/guard/budget-stop'
        useCommonAlertSchema: true
        useAadAuth: true
        objectId: guardEntraSpObjectId
        identifierUri: guardEntraAudience
        tenantId: subscription().tenantId
      }
    ]
  }
}

// -----------------------------------------------------------------------------
// Alert Processing Rules (Budget Halt + PSTN Suppress-Canary/Resolved/Guard)

resource aprBudgetHalt 'Microsoft.AlertsManagement/actionRules@2021-08-08' = {
  name: 'apr-budget-halt'
  location: globalLocation
  tags: baseTags
  properties: {
    enabled: false
    description: 'Enabled by func-paging-guard on $2/mo breach to suppress ag-paging-webhook.'
    scopes: [
      resourceGroup().id
    ]
    actions: [
      {
        actionType: 'RemoveAllActionGroups'
      }
    ]
  }
}

resource aprBudgetHaltFallback 'Microsoft.AlertsManagement/actionRules@2021-08-08' = {
  name: 'apr-budget-halt-fallback'
  location: globalLocation
  tags: baseTags
  properties: {
    enabled: false
    description: 'Paired with apr-budget-halt to preserve free Sev0/Sev1 fallback delivery.'
    scopes: [
      resourceGroup().id
    ]
    conditions: [
      {
        field: 'Severity'
        operator: 'Equals'
        values: [
          'Sev0'
          'Sev1'
        ]
      }
    ]
    actions: [
      {
        actionType: 'AddActionGroups'
        actionGroupIds: [
          agFallbackFree.id
        ]
      }
    ]
  }
}

resource aprPstnFiredOnly 'Microsoft.AlertsManagement/actionRules@2021-08-08' = if (enablePstnFallback) {
  name: 'apr-paging-pstn-fired-only'
  location: globalLocation
  tags: baseTags
  properties: {
    enabled: true
    description: 'Route only Fired Sev0/Sev1 alerts (excluding canary and Guard-job-failure) to US PSTN.'
    scopes: [
      resourceGroup().id
    ]
    conditions: [
      {
        field: 'Severity'
        operator: 'Equals'
        values: [
          'Sev0'
          'Sev1'
        ]
      }
      {
        field: 'MonitorCondition'
        operator: 'Equals'
        values: [
          'Fired'
        ]
      }
      {
        field: 'AlertRuleName'
        operator: 'NotEquals'
        values: [
          canaryRuleName
          guardAlertName
        ]
      }
    ]
    actions: [
      {
        actionType: 'AddActionGroups'
        actionGroupIds: [
          agFallbackPstn.id
        ]
      }
    ]
  }
}

// -----------------------------------------------------------------------------
// Independent Health Metric Alerts + Dedicated Canary + Activity Log Alerts

resource alertIntakeHttp5xx 'Microsoft.Insights/metricAlerts@2018-03-01' = {
  name: intakeHttp5xxAlertName
  location: globalLocation
  tags: baseTags
  properties: {
    description: 'Out-of-band fallback alert when func-paging-intake exceeds 250 on-demand executions in PT5M (FC1 platform metric; HTTP 5xx requires staging App Insights).'
    severity: 1
    enabled: true
    scopes: [
      funcIntake.id
    ]
    evaluationFrequency: 'PT1M'
    windowSize: 'PT5M'
    criteria: {
      'odata.type': 'Microsoft.Azure.Monitor.SingleResourceMultipleMetricCriteria'
      allOf: [
        {
          name: 'IntakeOnDemandExecutions'
          metricName: 'OnDemandFunctionExecutionCount'
          metricNamespace: 'Microsoft.Web/sites'
          operator: 'GreaterThan'
          threshold: 250
          timeAggregation: 'Total'
          criterionType: 'StaticThresholdCriterion'
        }
      ]
    }
    actions: [
      {
        actionGroupId: agFallbackFree.id
      }
    ]
  }
}

resource alertAckHttp5xx 'Microsoft.Insights/metricAlerts@2018-03-01' = {
  name: ackHttp5xxAlertName
  location: globalLocation
  tags: baseTags
  properties: {
    description: 'Out-of-band fallback alert when func-paging-ack exceeds 250 on-demand executions in PT5M (FC1 platform metric; HTTP 5xx requires staging App Insights).'
    severity: 1
    enabled: true
    scopes: [
      funcAck.id
    ]
    evaluationFrequency: 'PT1M'
    windowSize: 'PT5M'
    criteria: {
      'odata.type': 'Microsoft.Azure.Monitor.SingleResourceMultipleMetricCriteria'
      allOf: [
        {
          name: 'AckOnDemandExecutions'
          metricName: 'OnDemandFunctionExecutionCount'
          metricNamespace: 'Microsoft.Web/sites'
          operator: 'GreaterThan'
          threshold: 250
          timeAggregation: 'Total'
          criterionType: 'StaticThresholdCriterion'
        }
      ]
    }
    actions: [
      {
        actionGroupId: agFallbackFree.id
      }
    ]
  }
}

resource alertIntakeHttp401 'Microsoft.Insights/metricAlerts@2018-03-01' = {
  name: intakeHttp401AlertName
  location: globalLocation
  tags: baseTags
  properties: {
    description: 'Out-of-band fallback alert when func-paging-intake on-demand execution units spike inside PT5M (FC1 platform metric; HTTP 401 requires staging App Insights).'
    severity: 2
    enabled: true
    scopes: [
      funcIntake.id
    ]
    evaluationFrequency: 'PT1M'
    windowSize: 'PT5M'
    criteria: {
      'odata.type': 'Microsoft.Azure.Monitor.SingleResourceMultipleMetricCriteria'
      allOf: [
        {
          name: 'IntakeOnDemandUnits'
          metricName: 'OnDemandFunctionExecutionUnits'
          metricNamespace: 'Microsoft.Web/sites'
          operator: 'GreaterThan'
          threshold: 5000000
          timeAggregation: 'Total'
          criterionType: 'StaticThresholdCriterion'
        }
      ]
    }
    actions: [
      {
        actionGroupId: agFallbackFree.id
      }
    ]
  }
}

resource alertGuardFailure 'Microsoft.Insights/metricAlerts@2018-03-01' = {
  name: guardAlertName
  location: globalLocation
  tags: baseTags
  properties: {
    description: 'Always-on out-of-band alert when func-paging-guard exceeds 100 on-demand executions in PT5M (FC1 platform metric; excluded from Guard stop).'
    severity: 1
    enabled: true
    scopes: [
      funcGuard.id
    ]
    evaluationFrequency: 'PT1M'
    windowSize: 'PT5M'
    criteria: {
      'odata.type': 'Microsoft.Azure.Monitor.SingleResourceMultipleMetricCriteria'
      allOf: [
        {
          name: 'GuardOnDemandExecutions'
          metricName: 'OnDemandFunctionExecutionCount'
          metricNamespace: 'Microsoft.Web/sites'
          operator: 'GreaterThan'
          threshold: 100
          timeAggregation: 'Total'
          criterionType: 'StaticThresholdCriterion'
        }
      ]
    }
    actions: [
      {
        actionGroupId: agFallbackFree.id
      }
    ]
  }
}

resource alertCanary 'Microsoft.Insights/metricAlerts@2018-03-01' = {
  name: canaryRuleName
  location: globalLocation
  tags: baseTags
  properties: {
    description: 'Disabled on-demand canary metric alert archiving directly to history without paging Primary.'
    severity: 3
    enabled: false
    scopes: [
      stHub.id
    ]
    evaluationFrequency: 'PT1M'
    windowSize: 'PT5M'
    criteria: {
      'odata.type': 'Microsoft.Azure.Monitor.SingleResourceMultipleMetricCriteria'
      allOf: [
        {
          name: 'CanaryPing'
          metricName: 'Availability'
          metricNamespace: 'Microsoft.Storage/storageAccounts'
          operator: 'LessThanOrEqual'
          threshold: 100
          timeAggregation: 'Average'
          criterionType: 'StaticThresholdCriterion'
        }
      ]
    }
    actions: [
      {
        actionGroupId: agCanary.id
      }
    ]
  }
}

// Activity Log Alerts: single top-level allOf + single operationName equals per rule (avd-landing-zone lesson 0049).
resource alertStopAction 'Microsoft.Insights/activityLogAlerts@2020-10-01' = {
  name: stopActivityAlertName
  location: globalLocation
  tags: baseTags
  properties: {
    enabled: true
    description: 'Out-of-band fallback alert when any paging Function App is stopped.'
    scopes: [
      resourceGroup().id
    ]
    condition: {
      allOf: [
        {
          field: 'category'
          equals: 'Administrative'
        }
        {
          field: 'operationName'
          equals: 'Microsoft.Web/sites/stop/action'
        }
      ]
    }
    actions: {
      actionGroups: [
        {
          actionGroupId: agFallbackFree.id
        }
      ]
    }
  }
}

resource alertDeleteAction 'Microsoft.Insights/activityLogAlerts@2020-10-01' = {
  name: deleteActivityAlertName
  location: globalLocation
  tags: baseTags
  properties: {
    enabled: true
    description: 'Out-of-band fallback alert when any paging Function App is deleted.'
    scopes: [
      resourceGroup().id
    ]
    condition: {
      allOf: [
        {
          field: 'category'
          equals: 'Administrative'
        }
        {
          field: 'operationName'
          equals: 'Microsoft.Web/sites/delete'
        }
      ]
    }
    actions: {
      actionGroups: [
        {
          actionGroupId: agFallbackFree.id
        }
      ]
    }
  }
}

// -----------------------------------------------------------------------------
// RG Budgets ($1.50 warn, $2.00 stop circuit breaker)

resource budgetWarn 'Microsoft.Consumption/budgets@2023-11-01' = {
  name: 'budget-${namePrefix}-paging-warn'
  properties: {
    category: 'Cost'
    amount: budgetWarnAmount
    timeGrain: 'Monthly'
    timePeriod: {
      startDate: budgetStartDate
    }
    notifications: {
      Actual_GreaterThan_75_Percent: {
        enabled: true
        operator: 'GreaterThan'
        threshold: 100
        thresholdType: 'Actual'
        contactEmails: effBudgetEmails
        contactGroups: [
          agBudgetWarn.id
        ]
      }
      Forecasted_GreaterThan_100_Percent: {
        enabled: true
        operator: 'GreaterThan'
        threshold: 100
        thresholdType: 'Forecasted'
        contactEmails: effBudgetEmails
        contactGroups: [
          agBudgetWarn.id
        ]
      }
    }
  }
}

resource budgetStop 'Microsoft.Consumption/budgets@2023-11-01' = {
  name: 'budget-${namePrefix}-paging-stop'
  properties: {
    category: 'Cost'
    amount: budgetStopAmount
    timeGrain: 'Monthly'
    timePeriod: {
      startDate: budgetStartDate
    }
    notifications: {
      Actual_GreaterThan_100_Percent: {
        enabled: true
        operator: 'GreaterThan'
        threshold: 100
        thresholdType: 'Actual'
        contactEmails: effBudgetEmails
        contactGroups: [
          agBudgetStop.id
        ]
      }
    }
  }
}

output intakeAppName string = funcIntake.name
output ackAppName string = funcAck.name
output guardAppName string = funcGuard.name
output hubStorageName string = stHub.name
output ackStorageName string = stAck.name
output opsStorageName string = stOps.name
output keyVaultName string = keyVault.name
output webhookActionGroupId string = agWebhook.id
output fallbackFreeActionGroupId string = agFallbackFree.id
output budgetStopActionGroupId string = agBudgetStop.id
output guardCustomRoleId string = guardCustomRole.id
output actionGroupNames array = concat([
  agWebhook.name
  agFallbackFree.name
  agCanary.name
  agBudgetWarn.name
  agBudgetStop.name
], enablePstnFallback ? [agFallbackPstn.name] : [])
