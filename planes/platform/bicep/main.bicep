// Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.
targetScope = 'subscription'

@description('Secondary platform-management Azure region for failure-isolated alert paging.')
param location string = deployment().location

@description('Target Azure cloud profile aligned with avd-assess C19 cloud environments.')
@allowed([
  'commercial'
  'usgov'
])
param cloudProfile string = 'commercial'

@description('Existing resource group name in the secondary platform-management region.')
param resourceGroupName string

@description('Short lowercase prefix for paging resources (2-12 alphanumeric/hyphen chars).')
@minLength(2)
@maxLength(12)
param namePrefix string = 'avd'

@description('Storage redundancy tier (LRS stays in the $0-$2/mo baseline; RAGRS requires allowPaidRagrs = true).')
@allowed([
  'LRS'
  'RAGRS'
])
param storageReplicationType string = 'LRS'

@description('Allow paid RA-GRS storage outside the $0-$2/mo LRS baseline.')
param allowPaidRagrs bool = false

@description('Default network ACL action on isolated Storage and Key Vault.')
@allowed([
  'Allow'
  'Deny'
])
param storageNetworkDefaultAction string = 'Allow'

@description('Allowed operator/runner CIDR prefixes for Storage, Key Vault, and App Service SCM.')
param allowedOperatorIpPrefixes array = []

@description('Allowed VNet subnet resource IDs for Storage and Key Vault network ACLs.')
param allowedSubnetIds array = []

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

@description('Entra App Registration object ID owned by the deploying caller for ag-paging-webhook aadAuth.')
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

@description('Entra App Registration object ID owned by the deploying caller for ag-paging-budget-stop aadAuth.')
param guardEntraSpObjectId string

@description('Dedicated Entra audience URI for func-paging-guard (distinct from intakeEntraAudience).')
param guardEntraAudience string = 'api://func-paging-guard'

@description('Allowlisted Entra caller app IDs (Azure Monitor Action Group / first-party app IDs).')
param azureMonitorAllowedAppIds array

@description('Fallback free email receivers for ag-paging-fallback-free.')
param fallbackEmailAddresses array = []

@description('Fallback free Azure app push receivers for ag-paging-fallback-free.')
param fallbackPushEmails array = []

@description('Enable optional US PSTN SMS/Voice fallback Action Group (countryCode = 1 unless allowPaidNonUsPstn = true).')
param enablePstnFallback bool = false

@description('Allow non-US countryCode PSTN receivers outside US free limits.')
param allowPaidNonUsPstn bool = false

@description('SMS receivers when enablePstnFallback = true.')
param pstnSmsReceivers array = []

@description('Voice receivers when enablePstnFallback = true.')
param pstnVoiceReceivers array = []

@description('Enable Key Vault purge protection (false in lab; true in always-on reference).')
param enableKeyVaultPurgeProtection bool = false

@description('Key Vault soft-delete retention days (7 minimum in lab, 90 in always-on reference).')
@minValue(7)
@maxValue(90)
param keyVaultSoftDeleteRetentionDays int = 7

@description('Monthly paging RG warning budget threshold in USD.')
param budgetWarnAmount int = 1

@description('Monthly paging RG hard-stop budget threshold in USD (must exceed budgetWarnAmount).')
param budgetStopAmount int = 2

@description('Monthly budget start date in YYYY-MM-01T00:00:00Z UTC format.')
param budgetStartDate string

@description('Enable isolated temporary Application Insights + Log Analytics for Proving Checks 1b/2/5.')
param enableStagingTelemetry bool = false

@description('Enable isolated $10/mo staging budget for proving runs.')
param enableStagingBudget bool = false

@description('Isolated resource group name for staging Log Analytics, App Insights, and $10/mo budget (distinct from resourceGroupName).')
param stagingResourceGroupName string = ''

@description('Log Analytics daily cap in GB/day for staging telemetry.')
param stagingDailyQuotaGb string = '0.1'

@description('Optional resource tags.')
param tags object = {}

var guardRgName = !empty(resourceGroupName)
  ? true
  : fail('resourceGroupName is required.')

var guardStagingIsolation = (!enableStagingTelemetry && !enableStagingBudget) || (!empty(stagingResourceGroupName) && stagingResourceGroupName != resourceGroupName && enableStagingBudget)
  ? true
  : fail('enableStagingTelemetry/enableStagingBudget require a distinct stagingResourceGroupName and enableStagingBudget = true so staging telemetry cannot trip the $2/mo paging circuit breaker.')

var stagingEnabled = guardRgName && guardStagingIsolation && (enableStagingTelemetry || enableStagingBudget)

// Bootstrap Key Vault-free first so secrets can be populated cleanly, or wire App Insights only when staging is isolated.
module alertPaging 'modules/alert-paging.bicep' = {
  name: '${namePrefix}-alert-paging'
  scope: resourceGroup(resourceGroupName)
  params: {
    location: location
    namePrefix: namePrefix
    cloudProfile: cloudProfile
    storageReplicationType: storageReplicationType
    allowPaidRagrs: allowPaidRagrs
    storageNetworkDefaultAction: storageNetworkDefaultAction
    allowedOperatorIpPrefixes: allowedOperatorIpPrefixes
    allowedSubnetIds: allowedSubnetIds
    alwaysReadyHttpInstances: alwaysReadyHttpInstances
    allowPaidAlwaysReady: allowPaidAlwaysReady
    chatChannelType: chatChannelType
    allowedSubscriptionIds: allowedSubscriptionIds
    intakeEntraClientId: intakeEntraClientId
    intakeEntraSpObjectId: intakeEntraSpObjectId
    intakeEntraAudience: intakeEntraAudience
    ackEntraClientId: ackEntraClientId
    ackEntraAudience: ackEntraAudience
    ackAllowedGroupIds: ackAllowedGroupIds
    ackAllowedIdentityIds: ackAllowedIdentityIds
    guardEntraClientId: guardEntraClientId
    guardEntraSpObjectId: guardEntraSpObjectId
    guardEntraAudience: guardEntraAudience
    azureMonitorAllowedAppIds: azureMonitorAllowedAppIds
    enableKeyVaultPurgeProtection: enableKeyVaultPurgeProtection
    keyVaultSoftDeleteRetentionDays: keyVaultSoftDeleteRetentionDays
    fallbackEmailAddresses: fallbackEmailAddresses
    fallbackPushEmails: fallbackPushEmails
    enablePstnFallback: enablePstnFallback
    allowPaidNonUsPstn: allowPaidNonUsPstn
    pstnSmsReceivers: pstnSmsReceivers
    pstnVoiceReceivers: pstnVoiceReceivers
    budgetWarnAmount: budgetWarnAmount
    budgetStopAmount: budgetStopAmount
    budgetStartDate: budgetStartDate
    tags: tags
  }
}

module stagingTelemetry 'modules/staging-telemetry.bicep' = if (stagingEnabled) {
  name: '${namePrefix}-paging-staging'
  scope: resourceGroup(stagingResourceGroupName)
  params: {
    location: location
    namePrefix: namePrefix
    stagingDailyQuotaGb: stagingDailyQuotaGb
    budgetStartDate: budgetStartDate
    budgetWarnActionGroupId: '${subscription().id}/resourceGroups/${resourceGroupName}/providers/Microsoft.Insights/actionGroups/ag-paging-budget-warn'
    tags: tags
  }
}

output cloudProfile string = cloudProfile
output namePrefix string = namePrefix
output intakeAppName string = alertPaging.outputs.intakeAppName
output ackAppName string = alertPaging.outputs.ackAppName
output guardAppName string = alertPaging.outputs.guardAppName
output hubStorageName string = alertPaging.outputs.hubStorageName
output ackStorageName string = alertPaging.outputs.ackStorageName
output opsStorageName string = alertPaging.outputs.opsStorageName
output keyVaultName string = alertPaging.outputs.keyVaultName
output webhookActionGroupId string = alertPaging.outputs.webhookActionGroupId
output fallbackFreeActionGroupId string = alertPaging.outputs.fallbackFreeActionGroupId
output budgetStopActionGroupId string = alertPaging.outputs.budgetStopActionGroupId
output actionGroupNames array = alertPaging.outputs.actionGroupNames
output stagingWorkspaceId string = stagingEnabled ? stagingTelemetry!.outputs.workspaceId : ''
