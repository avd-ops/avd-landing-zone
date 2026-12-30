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

@description('Explicit operator attestation confirming tenant Defender portal and Sentinel Data Lake state before enabling Sentinel.')
param attestDefenderPortalState bool = false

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

@description('Deploy the LRS cold-lake storage account (insights-* Azure Monitor exports, shared keys off, networkAcls Deny).')
param enableColdLake bool = true

@description('Create optional raw-logs staging container inside the cold-lake storage account (off by default).')
param enableRawLogsContainer bool = false

@description('Also export subscription Azure Activity logs to the cold-lake Blob account.')
param exportActivityToBlob bool = true

@description('Create optional compacted-parquet container and write-once custom RBAC role.')
param enableCompactedParquetContainer bool = false

@description('Optional principal ID assigned the ABAC-conditioned write-once role on compacted-parquet.')
param compactionPrincipalId string = ''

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

@description('Existing enabled Activity Log Alert rules in the subscription (including Service Health and Resource Health).')
param existingActivityLogAlerts int = 0

@description('Preflight ceiling for Activity Log Alert rules before deployment (Azure hard limit is 100).')
param activityLogAlertCeiling int = 80

@description('Whether Billing Account Reader access verified the 5 GB/mo PAYG allowance during preflight.')
param billingAccountReadAccess bool = false

@description('Fail deployment when Billing Account Reader access is unavailable (default warns and tightens via preflight rather than blocking).')
param blockOnUnverifiedBillingRead bool = false

@description('Commercial-only capabilities verified as available when targeting usgov.')
param usgovSupportedCapabilities array = []

@description('Optional Action Group resource IDs for Activity Log Alerts.')
param actionGroupIds array = []

@description('Deploy the opt-in Honey Key Vault canary deception module (ADR 0047 Gap D).')
param enableCanaryDeception bool = false

@description('Deploy an opt-in empty Honey Host Pool canary with 4 $0 Activity Log Alerts inside canaryDeception (ADR 0047 Gap D Tier 1 Shape 2).')
param enableHoneyHostPool bool = false

@description('Deploy an opt-in narrow AMA XPath Data Collection Rule collecting Security Event ID 4663 inside canaryDeception (ADR 0047 Gap D Tier 2 Shape 3).')
param enableInSessionCanaryDcr bool = false

@description('Deploy the opt-in Tier 3 Shape 1 Ghost Trap full-containment canary session host fixture (ADR 0047 Gap D).')
param enableCanaryGhostTrap bool = false

@description('Dedicated resource group name for the Ghost Trap fixture (must differ from siemResourceGroupName and containmentResourceGroupName).')
param ghostTrapResourceGroupName string = ''

@description('Ghost Trap entry mode: ModeA (CA-locked canary Entra user + startVMOnConnect) or ModeB (control-plane and Stage 3 timer drill fixture).')
@allowed([
  'ModeA'
  'ModeB'
])
param ghostTrapMode string = 'ModeB'

@description('Hard Stage 3 Snap-Shut timer window in minutes (15..30).')
@minValue(15)
@maxValue(30)
param ghostTrapSnapShutMinutes int = 15

@description('Deploy the optional Ghost Trap NIC and VM inside the isolated Ghost Trap resource group.')
param deployGhostTrapVm bool = false

@description('VM SKU used when deployGhostTrapVm is true.')
param ghostTrapVmSize string = 'Standard_D2s_v5'

@description('OS disk storage account type used when deployGhostTrapVm is true.')
@allowed([
  'Standard_LRS'
  'StandardSSD_LRS'
])
param ghostTrapOsDiskType string = 'Standard_LRS'

@description('Local administrator username used when deployGhostTrapVm is true.')
param ghostTrapAdminUsername string = 'gtadmin'

@description('Local administrator password required only when deployGhostTrapVm is true.')
@secure()
param ghostTrapAdminPassword string = ''

@description('Install Entra ID join extension (AADLoginForWindows) when deployGhostTrapVm is true.')
param enableGhostTrapEntraJoin bool = true

@description('Register the optional Ghost Trap VM as an AVD session host via DSC when deployGhostTrapVm is true.')
param enableGhostTrapAvdRegistration bool = false

@description('AVD host pool registration token required when deployGhostTrapVm and enableGhostTrapAvdRegistration are true.')
@secure()
param ghostTrapHostPoolRegistrationToken string = ''

@description('Deploy the opt-in deterministic, non-LLM L1 single-host containment module (ADR 0047 Gap A).')
param enablePreauthorizedContainment bool = false

@description('Dedicated session-host resource group name for opt-in canary and L1 containment resources.')
param containmentResourceGroupName string = ''

@description('Authoritative kill switch for L1 containment stored in Automation Variable (safe-off false).')
param containmentEnabled bool = false

@description('Minutes for the drain/clearing evaluation window (by default, retainQuarantineNsgOnAutoRevert = true keeps the quarantine NSG attached until human release or verified clearing).')
@minValue(5)
@maxValue(60)
param containmentAutoRevertMinutes int = 15

@description('Retain the quarantine NSG on timed auto-revert expiry unless explicit human release or verified false-positive clearing criteria are supplied (Wave 3 ADR 0047 amendment).')
param retainQuarantineNsgOnAutoRevert bool = true

@description('Explicit flag indicating IMDS NSG blocking (AzurePlatformIMDS vs literal 169.254.169.254/32) has completed Class B lab verification (AVD-T11).')
param imdsBlockLabVerified bool = false

@description('Minimum healthy available session hosts required before isolating one host.')
@minValue(1)
@maxValue(100)
param containmentMinAvailableHosts int = 1

@description('Resource group names allowed in scope for L1 single-host containment.')
param containmentAllowedResourceGroups array = []

@description('Canonical ARM resource ID of the target AVD host pool for L1 containment.')
param containmentHostPoolResourceId string = ''

@description('Deny intra-subnet session-host east-west lateral traffic by default (AVD-T12).')
param denySessionHostEastWest bool = true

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
var deployNearZeroSiem = enableNearZeroSiem && !empty(siemResourceGroupName)
var targetContainmentRg = !empty(containmentResourceGroupName) ? containmentResourceGroupName : siemResourceGroupName
var deployCanaryDeception = enableCanaryDeception && !empty(targetContainmentRg)
var deployPreauthorizedContainment = enablePreauthorizedContainment && !empty(targetContainmentRg)
var ghostTrapRgValid = !enableCanaryGhostTrap || (!empty(ghostTrapResourceGroupName) && toLower(ghostTrapResourceGroupName) != toLower(siemResourceGroupName) && toLower(ghostTrapResourceGroupName) != toLower(targetContainmentRg))
var ghostTrapIsolationGuard = ghostTrapRgValid
  ? true
  : fail('enableCanaryGhostTrap=true requires a dedicated ghostTrapResourceGroupName distinct from siemResourceGroupName and containmentResourceGroupName.')
var deployCanaryGhostTrap = enableCanaryGhostTrap && ghostTrapIsolationGuard
// ARM validates module resourceGroup() scope expressions even when a conditional module's condition is false;
// keep raw params in deploy* guards above while supplying non-empty fallback scope names to disabled modules.
var fallbackScopeRg = !empty(siemResourceGroupName)
  ? siemResourceGroupName
  : (!empty(containmentResourceGroupName)
      ? containmentResourceGroupName
      : (!empty(ghostTrapResourceGroupName)
          ? ghostTrapResourceGroupName
          : (!empty(sentinelResourceGroupName) ? sentinelResourceGroupName : 'rg-unused-placeholder')))
var sentinelScopeRg = !empty(sentinelResourceGroupName) ? sentinelResourceGroupName : fallbackScopeRg
var nearZeroSiemScopeRg = !empty(siemResourceGroupName) ? siemResourceGroupName : fallbackScopeRg
var containmentScopeRg = !empty(targetContainmentRg) ? targetContainmentRg : fallbackScopeRg
var ghostTrapScopeRg = !empty(ghostTrapResourceGroupName) ? ghostTrapResourceGroupName : fallbackScopeRg
var plannedActivityLogAlerts = ((deployNearZeroSiem && enableActivityLogAlerts) ? 4 : 0) + (deployCanaryDeception ? 3 : 0) + ((deployCanaryDeception && enableHoneyHostPool) ? 4 : 0) + (deployCanaryGhostTrap ? 3 : 0)
var unsupportedCandidates = [
  'sentinel'
  'office-activity'
  'auxiliary-logs'
  'prompt-shields'
]
var unsupportedInCloud = cloudProfile == 'usgov'
  ? filter(unsupportedCandidates, cap => !contains(usgovSupportedCapabilities, cap))
  : []
var sentinelCanDeploy = (enableSentinel && !defenderPortalLinked && !sentinelDataLakeAttached && attestDefenderPortalState && !empty(sentinelResourceGroupName) && !empty(logAnalyticsWorkspaceId) && !(cloudProfile == 'usgov' && !contains(usgovSupportedCapabilities, 'sentinel')))
  ? true
  : (enableSentinel
      ? fail('Refusing enableSentinel=true: defenderPortalLinked/sentinelDataLakeAttached active, attestDefenderPortalState=false, or sentinel unavailable in usgov.')
      : false)
var alertHeadroomGuard = (existingActivityLogAlerts + plannedActivityLogAlerts) > activityLogAlertCeiling
  ? fail('Subscription Activity Log Alert count plus planned rules exceeds activityLogAlertCeiling.')
  : true
var billingReadGuard = (blockOnUnverifiedBillingRead && !billingAccountReadAccess)
  ? fail('blockOnUnverifiedBillingRead=true requires billingAccountReadAccess=true.')
  : true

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
  scope: resourceGroup(sentinelScopeRg)
  params: {
    logAnalyticsWorkspaceId: logAnalyticsWorkspaceId
    namePrefix: namePrefix
  }
}

module nearZeroSiem 'modules/near-zero-siem.bicep' = if (deployNearZeroSiem) {
  name: '${namePrefix}-near-zero-siem'
  scope: resourceGroup(nearZeroSiemScopeRg)
  params: {
    location: location
    namePrefix: namePrefix
    dailyQuotaGb: dailyQuotaGb
    retentionInDays: workspaceRetentionDays
    enableColdLake: enableColdLake
    enableRawLogsContainer: enableRawLogsContainer
    enableCompactedParquetContainer: enableCompactedParquetContainer
    compactionPrincipalId: compactionPrincipalId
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

module canaryDeception 'modules/canary-deception.bicep' = if (deployCanaryDeception) {
  name: '${namePrefix}-canary-deception'
  scope: resourceGroup(containmentScopeRg)
  params: {
    location: location
    namePrefix: namePrefix
    enablePurgeProtection: costProfile == 'enterprise'
    actionGroupIds: actionGroupIds
    enableHoneyHostPool: enableHoneyHostPool
    enableInSessionCanaryDcr: enableInSessionCanaryDcr
    inSessionCanaryLogAnalyticsWorkspaceId: deployNearZeroSiem ? nearZeroSiem!.outputs.workspaceId : logAnalyticsWorkspaceId
  }
}

module preauthorizedContainment 'modules/preauthorized-containment.bicep' = if (deployPreauthorizedContainment) {
  name: '${namePrefix}-preauth-containment'
  scope: resourceGroup(containmentScopeRg)
  params: {
    location: location
    namePrefix: namePrefix
    containmentEnabled: containmentEnabled
    autoRevertMinutes: containmentAutoRevertMinutes
    retainQuarantineNsgOnAutoRevert: retainQuarantineNsgOnAutoRevert
    imdsBlockLabVerified: imdsBlockLabVerified
    minAvailableHosts: containmentMinAvailableHosts
    allowedResourceGroupNames: containmentAllowedResourceGroups
    hostPoolResourceId: containmentHostPoolResourceId
  }
}

module canaryGhostTrap 'modules/canary-ghost-trap.bicep' = if (deployCanaryGhostTrap) {
  name: '${namePrefix}-canary-ghost-trap'
  scope: resourceGroup(ghostTrapScopeRg)
  params: {
    location: location
    namePrefix: namePrefix
    trapMode: ghostTrapMode
    snapShutMinutes: ghostTrapSnapShutMinutes
    deployTrapVm: deployGhostTrapVm
    vmSize: ghostTrapVmSize
    osDiskStorageAccountType: ghostTrapOsDiskType
    adminUsername: ghostTrapAdminUsername
    adminPassword: ghostTrapAdminPassword
    enableEntraJoinExtension: enableGhostTrapEntraJoin
    enableAvdHostRegistration: enableGhostTrapAvdRegistration
    hostPoolRegistrationToken: ghostTrapHostPoolRegistrationToken
    actionGroupIds: actionGroupIds
  }
}

output costProfile string = costProfile
output cloudProfile string = cloudProfile
output defenderPlansDeployed bool = deployDefenderPlans
output defenderTier string = deployDefenderPlans ? effectiveDefenderTier : 'Unchanged'
output policyEffect string = effectivePolicyEffect
output sentinelEnabled bool = sentinelCanDeploy
output policyAssignmentIds array = policyAssignments.outputs.assignmentIds
output nearZeroSiemEnabled bool = deployNearZeroSiem && alertHeadroomGuard && billingReadGuard
output nearZeroSiemWorkspaceId string = deployNearZeroSiem ? nearZeroSiem!.outputs.workspaceId : ''
output nearZeroSiemStorageAccountId string = deployNearZeroSiem ? nearZeroSiem!.outputs.storageAccountId : ''
output nearZeroSiemRawLogsContainerName string = deployNearZeroSiem ? nearZeroSiem!.outputs.rawLogsContainerName : ''
output unsupportedInCloud array = unsupportedInCloud
output canaryDeceptionEnabled bool = deployCanaryDeception
output canaryVaultId string = deployCanaryDeception ? canaryDeception!.outputs.canaryVaultId : ''
output honeyHostPoolId string = deployCanaryDeception ? canaryDeception!.outputs.honeyHostPoolId : ''
output inSessionCanaryDcrId string = deployCanaryDeception ? canaryDeception!.outputs.inSessionCanaryDcrId : ''
output preauthorizedContainmentEnabled bool = deployPreauthorizedContainment
output eastWestIsolationEnabled bool = denySessionHostEastWest
output retainQuarantineNsgOnAutoRevert bool = retainQuarantineNsgOnAutoRevert
output imdsBlockLabVerified bool = imdsBlockLabVerified
output quarantineNsgId string = deployPreauthorizedContainment ? preauthorizedContainment!.outputs.quarantineNsgId : ''
output canaryGhostTrapEnabled bool = deployCanaryGhostTrap
output ghostTrapHostPoolId string = deployCanaryGhostTrap ? canaryGhostTrap!.outputs.ghostTrapHostPoolId : ''
output containmentRunbookName string = deployPreauthorizedContainment ? preauthorizedContainment!.outputs.containmentRunbookName : ''
output ghostTrapRunbookName string = deployCanaryGhostTrap ? canaryGhostTrap!.outputs.ghostTrapRunbookName : ''
output teardownManifest object = {
  logAnalyticsWorkspaces: concat(
    deployNearZeroSiem ? [nearZeroSiem!.outputs.workspaceId] : [],
    (deployCanaryGhostTrap && !empty(canaryGhostTrap!.outputs.ghostTrapLogAnalyticsWorkspaceId)) ? [canaryGhostTrap!.outputs.ghostTrapLogAnalyticsWorkspaceId] : []
  )
  storageAccounts: (deployNearZeroSiem && !empty(nearZeroSiem!.outputs.storageAccountId)) ? [nearZeroSiem!.outputs.storageAccountId] : []
  policyAssignments: policyAssignments.outputs.assignmentIds
  canaryKeyVaults: deployCanaryDeception ? [canaryDeception!.outputs.canaryVaultId] : []
  canaryHostPools: (deployCanaryDeception && !empty(canaryDeception!.outputs.honeyHostPoolId)) ? [canaryDeception!.outputs.honeyHostPoolId] : []
  canaryDcrs: concat(
    (deployCanaryDeception && !empty(canaryDeception!.outputs.inSessionCanaryDcrId)) ? [canaryDeception!.outputs.inSessionCanaryDcrId] : [],
    (deployCanaryGhostTrap && !empty(canaryGhostTrap!.outputs.ghostTrapDcrId)) ? [canaryGhostTrap!.outputs.ghostTrapDcrId] : []
  )
  activityLogAlerts: concat(
    deployNearZeroSiem ? nearZeroSiem!.outputs.activityLogAlertIds : [],
    deployCanaryDeception ? canaryDeception!.outputs.canaryAlertIds : [],
    deployCanaryDeception ? canaryDeception!.outputs.honeyHostPoolAlertIds : [],
    deployCanaryGhostTrap ? canaryGhostTrap!.outputs.ghostTrapAlertIds : []
  )
  quarantineNsgs: deployPreauthorizedContainment ? [preauthorizedContainment!.outputs.quarantineNsgId] : []
  automationSchedules: concat(
    deployPreauthorizedContainment ? [preauthorizedContainment!.outputs.automationAccountId, preauthorizedContainment!.outputs.stateAutomationAccountId] : [],
    deployCanaryGhostTrap ? [canaryGhostTrap!.outputs.ghostTrapAutomationAccountId] : []
  )
  ghostTrapVms: (deployCanaryGhostTrap && !empty(canaryGhostTrap!.outputs.ghostTrapVmId)) ? [canaryGhostTrap!.outputs.ghostTrapVmId] : []
  ghostTrapNics: (deployCanaryGhostTrap && !empty(canaryGhostTrap!.outputs.ghostTrapNicId)) ? [canaryGhostTrap!.outputs.ghostTrapNicId] : []
  ghostTrapDisks: (deployCanaryGhostTrap && !empty(canaryGhostTrap!.outputs.ghostTrapOsDiskId)) ? [canaryGhostTrap!.outputs.ghostTrapOsDiskId] : []
  ghostTrapHostPools: deployCanaryGhostTrap ? [canaryGhostTrap!.outputs.ghostTrapHostPoolId] : []
  ghostTrapAppGroups: deployCanaryGhostTrap ? [canaryGhostTrap!.outputs.ghostTrapAppGroupId] : []
  ghostTrapWorkspaces: deployCanaryGhostTrap ? [canaryGhostTrap!.outputs.ghostTrapWorkspaceId] : []
  ghostTrapVnets: deployCanaryGhostTrap ? [canaryGhostTrap!.outputs.ghostTrapVnetId] : []
  ghostTrapNsgs: deployCanaryGhostTrap ? [canaryGhostTrap!.outputs.openNsgId, canaryGhostTrap!.outputs.sealNsgId] : []
  customRbacRoles: concat(
    deployPreauthorizedContainment ? preauthorizedContainment!.outputs.roleAssignmentIds : [],
    deployCanaryGhostTrap ? canaryGhostTrap!.outputs.ghostTrapRoleAssignmentIds : [],
    deployPreauthorizedContainment ? preauthorizedContainment!.outputs.roleDefinitionIds : [],
    deployCanaryGhostTrap ? canaryGhostTrap!.outputs.ghostTrapRoleDefinitionIds : []
  )
}
