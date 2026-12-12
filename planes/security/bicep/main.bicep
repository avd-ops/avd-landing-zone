targetScope = 'subscription'

@description('Cost profile controlling Defender pricing tier and Policy enforcement mode.')
@allowed([
  'lab'
  'enterprise'
])
param costProfile string = 'lab'

@description('Target Azure cloud profile aligned with avd-assess C19 cloud-environments.json.')
@allowed([
  'commercial'
  'usgov'
])
param cloudProfile string = 'commercial'

@description('Azure region for subscription-scoped deployment metadata and policy assignment identity.')
param location string = deployment().location

@description('Prefix applied to policy assignment and rule names (lowercase alphanumeric and hyphens, 3-16 chars).')
@minLength(3)
@maxLength(16)
param namePrefix string = 'avd-sec'

@description('Defender for Cloud pricing override. In lab, Auto leaves existing subscription plans untouched (read-only); Free explicitly sets Free; Standard is only permitted when costProfile is enterprise.')
@allowed([
  'Auto'
  'Free'
  'Standard'
])
param defenderTierOverride string = 'Auto'

@description('Enable Defender for Storage On-Upload Malware Scanning (incurs per-GB scan cost). Off by default.')
param enableStorageMalwareScanning bool = false

@description('Resource IDs or scopes excluded from Deny policy assignments.')
param policyNotScopes array = []

@description('Deploy Microsoft Sentinel AVD analytics rules onto an existing Sentinel-onboarded Log Analytics workspace.')
param enableSentinel bool = false

@description('Resource ID of the existing Sentinel-onboarded Log Analytics workspace.')
param logAnalyticsWorkspaceId string = ''

@description('Set true by preflight only when the workspace is already linked to the unified Defender portal (blocks Sentinel opt-in).')
param defenderPortalLinked bool = false

@description('Set true by preflight when Sentinel Data Lake is already attached in the tenant/region (blocks Sentinel opt-in).')
param sentinelDataLakeAttached bool = false

@description('Deploy the Phase A near-zero SIEM foundation (capped Log Analytics workspace, cold Blob lake, and $0 Activity Log Alert).')
param enableNearZeroSiem bool = false

@description('Existing resource group name holding the Phase A near-zero SIEM workspace and cold-lake storage.')
param siemResourceGroupName string = ''

@description('Log Analytics daily cap in GB/day as a decimal string (0.05 default in lab).')
param dailyQuotaGb string = '0.05'

@description('Log Analytics workspace default retention in days.')
@minValue(30)
@maxValue(730)
param workspaceRetentionDays int = 31

@description('Deploy the LRS cold-lake storage account (raw-logs container, shared keys off, networkAcls Deny).')
param enableColdLake bool = true

@description('Also export subscription Azure Activity logs to the cold-lake Blob account.')
param exportActivityToBlob bool = true

@description('Create optional compacted-parquet container and write-once custom RBAC role.')
param enableCompactedParquetContainer bool = false

@description('Days before moving compacted Parquet block blobs to Cool tier (>= 30).')
@minValue(30)
param coolAfterDays int = 30

@description('Allowed operator/compute CIDR or IPv4 addresses for the cold-lake storage firewall.')
param allowedOperatorIpPrefixes array = []

@description('Subnet resource IDs allowed via Service Endpoints on the cold-lake storage account.')
param allowedSubnetIds array = []

@description('Resource instance rules for same-tenant compute access to the cold-lake storage account.')
param allowedResourceInstanceIds array = []

@description('Deploy baseline $0 Azure Activity Log Alert for administrative security changes.')
param enableActivityLogAlerts bool = true

@description('Optional Action Group resource IDs for Activity Log Alerts.')
param actionGroupIds array = []

// In lab, Auto never writes to Microsoft.Security/pricings (avoids downgrading existing paid plans).
// Standard is never allowed in lab; only enterprise (or explicit Free) writes Defender plans.
var deployDefenderPlans = costProfile == 'enterprise'
  ? true
  : (defenderTierOverride == 'Free')

var effectiveDefenderTier = costProfile == 'enterprise'
  ? (defenderTierOverride == 'Free' ? 'Free' : 'Standard')
  : 'Free'

var effectivePolicyEffect = costProfile == 'enterprise' ? 'Deny' : 'Audit'

var sentinelResourceGroupName = (!empty(logAnalyticsWorkspaceId) && length(split(logAnalyticsWorkspaceId, '/')) >= 5)
  ? split(logAnalyticsWorkspaceId, '/')[4]
  : ''
var sentinelCanDeploy = enableSentinel && !defenderPortalLinked && !sentinelDataLakeAttached && !empty(sentinelResourceGroupName) && !empty(logAnalyticsWorkspaceId)
var deployNearZeroSiem = enableNearZeroSiem && !empty(siemResourceGroupName)

module defenderPlans 'modules/defender-plans.bicep' = if (deployDefenderPlans) {
  name: '${namePrefix}-defender-plans'
  params: {
    pricingTier: effectiveDefenderTier
    enableStorageMalwareScanning: enableStorageMalwareScanning
  }
}

module policyAssignments 'modules/policy-assignments.bicep' = {
  name: '${namePrefix}-policy-assignments'
  params: {
    location: location
    namePrefix: namePrefix
    policyEffect: effectivePolicyEffect
    notScopes: policyNotScopes
  }
}

module sentinelAnalytics 'modules/sentinel-analytics.bicep' = if (sentinelCanDeploy) {
  name: '${namePrefix}-sentinel-analytics'
  scope: resourceGroup(sentinelResourceGroupName)
  params: {
    logAnalyticsWorkspaceId: logAnalyticsWorkspaceId
    namePrefix: namePrefix
  }
}

module nearZeroSiem 'modules/near-zero-siem.bicep' = if (deployNearZeroSiem) {
  name: '${namePrefix}-near-zero-siem'
  scope: resourceGroup(siemResourceGroupName)
  params: {
    location: location
    namePrefix: namePrefix
    dailyQuotaGb: dailyQuotaGb
    retentionInDays: workspaceRetentionDays
    enableColdLake: enableColdLake
    enableCompactedParquetContainer: enableCompactedParquetContainer
    coolAfterDays: coolAfterDays
    allowedOperatorIpPrefixes: allowedOperatorIpPrefixes
    allowedSubnetIds: allowedSubnetIds
    allowedResourceInstanceIds: allowedResourceInstanceIds
    enableActivityLogAlerts: enableActivityLogAlerts
    actionGroupIds: actionGroupIds
  }
}

module activityDiagnostics 'modules/activity-diagnostics.bicep' = if (deployNearZeroSiem) {
  name: '${namePrefix}-activity-diagnostics'
  params: {
    namePrefix: namePrefix
    logAnalyticsWorkspaceId: nearZeroSiem!.outputs.workspaceId
    coldLakeStorageAccountId: (enableColdLake && exportActivityToBlob) ? nearZeroSiem!.outputs.storageAccountId : ''
  }
}

output costProfile string = costProfile
output cloudProfile string = cloudProfile
output defenderPlansDeployed bool = deployDefenderPlans
output defenderTier string = deployDefenderPlans ? effectiveDefenderTier : 'Unchanged'
output policyEffect string = effectivePolicyEffect
output sentinelEnabled bool = sentinelCanDeploy
output policyAssignmentIds array = policyAssignments.outputs.assignmentIds
output nearZeroSiemEnabled bool = deployNearZeroSiem
output nearZeroSiemWorkspaceId string = deployNearZeroSiem ? nearZeroSiem!.outputs.workspaceId : ''
output nearZeroSiemStorageAccountId string = deployNearZeroSiem ? nearZeroSiem!.outputs.storageAccountId : ''
