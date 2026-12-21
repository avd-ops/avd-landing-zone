// =====================================================================
// Cloud-native AVD Landing Zone — orchestration
// Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.
//
// One opinionated path: Entra ID-joined, Intune-enrolled session hosts,
// Entra Kerberos for FSLogix, private-by-default PaaS, and everything —
// including session host registration and FSLogix config — declared here.
// No domain controllers, no post-deploy scripts, no runtime downloads from
// GitHub. See docs/design-decisions.md for how this differs from the
// Microsoft AVD Landing Zone Accelerator.
//
// Deployed at SUBSCRIPTION scope into a dedicated AVD landing zone
// subscription (subscription-vending model).
// =====================================================================

targetScope = 'subscription'

metadata name = 'Cloud-native AVD landing zone'
metadata description = 'Entra ID-only, Intune-managed, private-by-default Azure Virtual Desktop landing zone for greenfield deployments.'

// ---------- Core ----------
@description('Short workload prefix (lowercase letters/digits, 2-8 chars). Resource names derive from this.')
@minLength(2)
@maxLength(8)
param namePrefix string

@description('Environment. Drives naming and a few safe-by-default toggles.')
@allowed([
  'dev'
  'test'
  'prod'
])
param environmentName string

@description('Optional sandbox batch ID (for example b20261116-1425). Included in resource group and non-length-constrained resource names and the avdlz-batch-id tag when set.')
param batchId string = ''

@description('Azure region for all regional resources.')
param location string = deployment().location

@description('Target Azure cloud environment (commercial or usgov).')
@allowed([
  'commercial'
  'usgov'
])
param cloud string = 'commercial'

@description('Compliance profile applied to the landing zone (standard or itar-cui).')
@allowed([
  'standard'
  'itar-cui'
])
param complianceProfile string = (cloud == 'usgov' ? 'itar-cui' : 'standard')

@description('Extra tags merged onto every resource group and resource.')
param tags object = {}

// ---------- Identity (Entra ID) ----------
@description('Object ID of the Entra ID security group whose members get the desktop (Desktop Virtualization User, VM User Login, SMB Share Contributor).')
param avdUsersGroupObjectId string

@description('Object ID of the Entra ID security group of AVD operators (VM Administrator Login, SMB Share Elevated Contributor, Key Vault Secrets User).')
param avdAdminsGroupObjectId string

@description('Object ID of the Azure Virtual Desktop service principal in this tenant (app ID 9cdead84-a844-4324-93f2-b2e6bb768d07). Needed for autoscale and Start VM on Connect. deploy.sh looks it up for you.')
param avdServicePrincipalObjectId string

@description('Enroll session hosts in Microsoft Intune as part of the Entra join.')
param enrollInIntune bool = true

// ---------- Connectivity ----------
@description('Standalone = self-contained spoke with NAT Gateway egress and local private DNS zones. HubPeered = peer to an existing hub, force egress through its firewall, use its DNS.')
@allowed([
  'Standalone'
  'HubPeered'
])
param connectivityMode string = 'Standalone'

@description('Address space for the AVD spoke VNet.')
param spokeAddressPrefix string = '10.100.0.0/22'

@description('Session host subnet (inside the spoke). /23 = ~500 hosts.')
param sessionHostSubnetPrefix string = '10.100.0.0/23'

@description('Private endpoint subnet (inside the spoke).')
param privateEndpointSubnetPrefix string = '10.100.2.0/27'

@description('Add the golden image build subnets to this spoke (build/specs/image-pipeline-spec.md). Only the image build environment needs them; off by default.')
param deployImageBuildSubnets bool = false

@description('Image build VM subnet (inside the spoke).')
param imageBuildSubnetPrefix string = '10.100.2.128/27'

@description('Image build container subnet, delegated to Azure Container Instances (inside the spoke).')
param imageBuildAciSubnetPrefix string = '10.100.2.160/27'

@description('HubPeered only: resource ID of the hub VNet.')
param hubVnetResourceId string = ''

@description('HubPeered only: create the hub-to-spoke side of the peering too. Requires Network Contributor on the hub VNet for the deploying identity.')
param createHubToSpokePeering bool = true

@description('HubPeered only: private IP of the hub firewall/NVA. 0.0.0.0/0 from the session host subnet is routed here.')
param hubFirewallPrivateIp string = ''

@description('Custom DNS servers for the spoke (e.g. hub firewall DNS proxy or Private DNS Resolver inbound IP). Empty = Azure-provided DNS.')
param dnsServers array = []

@description('Resource IDs of EXISTING, centrally managed private DNS zones: { file: \'...\', keyVault: \'...\', avd: \'...\' }. Leave empty to create zones locally and link them to the spoke (Standalone).')
param centralPrivateDnsZoneResourceIds object = {}

@description('Optional brownfield hook: resource ID of an existing subnet for session hosts. Must be paired with existingPrivateEndpointSubnetId to skip creating the spoke VNet. Customer owns egress, NSGs, peering, DNS, and blue/green IP headroom.')
param existingSessionHostSubnetId string = ''

@description('Optional brownfield hook: resource ID of an existing subnet for Private Endpoints. Must be paired with existingSessionHostSubnetId to skip creating the spoke VNet.')
param existingPrivateEndpointSubnetId string = ''

@description('Optional brownfield hook: resource ID of an existing Log Analytics workspace. Must be region and cloud compatible with the AVD Insights DCR; customer owns retention and RBAC/ITAR read scope.')
param existingLogAnalyticsWorkspaceId string = ''

@description('Optional brownfield hook: UNC path (\\\\server\\share) of an existing customer-owned FSLogix profile share. Skips creating the storage resource group, profile storage account, and Azure Files backup; customer owns encryption, private endpoints, identity auth, NTFS ACLs, and backup.')
param existingProfileShareUncPath string = ''

@description('Use Private Link for the AVD host pool connection (session hosts reach the AVD service privately; clients still connect over the internet).')
param enableAvdPrivateLink bool = true

// ---------- Session hosts ----------
@description('Number of session hosts.')
@minValue(0)
@maxValue(200)
param sessionHostCount int = 2

@description('Session host VM size. Memory-optimized E-series by default: multi-session hosts run out of memory before CPU (8 GiB per vCPU, against 4 on D-series). Check vCPU quota (the Easv5 family) and zonal availability first.')
param sessionHostVmSize string = 'Standard_E4as_v5'

@description('Session host name prefix (max 11 chars; a 3-digit index is appended to stay within the 15-char Windows limit).')
@maxLength(11)
param sessionHostNamePrefix string = take('${toLower(replace(namePrefix, '-', ''))}${take(environmentName, 1)}sh', 11)

@description('Availability zones to spread session hosts across. Empty array = regional (no zones).')
param availabilityZones int[] = [
  1
  2
  3
]

@description('Marketplace image for session hosts. Replace with an Azure Compute Gallery image when you have an image pipeline.')
param sessionHostImage object = {
  publisher: 'MicrosoftWindowsDesktop'
  offer: 'office-365'
  sku: 'win11-24h2-avd-m365'
  version: 'latest'
}

@description('Azure Compute Gallery image version resource ID for session hosts, from the image pipeline (build/specs/image-pipeline-spec.md section 6.1). A version, never a definition or latest, so nothing changes software silently. Empty: the marketplace image above.')
param sessionHostImageId string = ''

@description('Host generation for blue/green rotation: empty keeps the original host names; a or b gives take(sessionHostNamePrefix, 10) + the generation, so the two generations never collide. Only the rotation script changes it.')
@allowed([
  ''
  'a'
  'b'
])
param sessionHostGeneration string = ''

@description('The host pool tags the rotation script owns (avdlz-image, avdlz-generation, avdlz-image-next, avdlz-image-previous, avdlz-rotation). deploy.sh passes the pool\'s current values so a deployment keeps them; nothing else sets them.')
param hostPoolStateTags object = {}

@description('Maximum sessions per host (breadth-first). Size to your workload.')
param maxSessionLimit int = 8

@description('Enable encryption at host. Requires the Microsoft.Compute/EncryptionAtHost feature on the subscription (deploy.sh registers it).')
param encryptionAtHost bool = true

@description('Break-glass local administrator name. Day-to-day admin access is via Entra ID (VM Administrator Login).')
param localAdminUsername string = 'avdbreakglass'

@description('Break-glass local administrator password, applied when a host is created and stored in Key Vault. deploy.sh generates a random one unless AVD_LOCAL_ADMIN_PASSWORD is set; never commit it.')
@secure()
@minLength(14)
param localAdminPassword string

@description('RDP properties for the host pool. Defaults: Entra SSO on; drive, COM and USB redirection off.')
param rdpProperties string = 'enablerdsaadauth:i:1;targetisaadjoined:i:1;drivestoredirect:s:;usbdevicestoredirect:s:;redirectcomports:i:0;redirectsmartcards:i:1;redirectprinters:i:1;redirectclipboard:i:1;redirectwebauthn:i:1;audiomode:i:0;audiocapturemode:i:1;camerastoredirect:s:*;use multimon:i:1'

@description('Mark the host pool as a validation pool (gets AVD service updates first). Recommended for non-prod.')
param validationEnvironment bool = environmentName != 'prod'

// ---------- Profiles (FSLogix on Azure Files) ----------
@description('Premium Azure Files redundancy. ZRS where the region supports it.')
@allowed([
  'Premium_LRS'
  'Premium_ZRS'
])
param profileStorageSku string = 'Premium_ZRS'

@description('Provisioned size of the profile share in GiB. On Premium, IOPS and throughput scale with this number.')
@minValue(100)
param profileShareQuotaGiB int = 1024

@description('Maximum size of each FSLogix profile container in MiB.')
param fslogixProfileSizeMiB int = 30720

@description('Back up the profile share with Azure Backup.')
param enableProfileBackup bool = true

@description('Daily backup retention for the profile share, in days.')
param profileBackupRetentionDays int = 30

@description('Profile backup tier (build/specs/recovery-spec.md). Snapshot: snapshots kept in the share, lost with it. Vaulted: copies kept in the Recovery Services vault, the offsite copy; Azure Backup then needs storage account key access, so the profile storage account allows it (SMB stays Kerberos-only).')
@allowed([
  'Snapshot'
  'Vaulted'
])
param profileBackupTier string = 'Snapshot'

// ---------- Scaling ----------
@description('Start a deallocated session host when a user connects (Start VM on Connect). Off: users can only connect while the scaling plan keeps hosts running, and hosts run longer (cost).')
param startVmOnConnect bool = true

@description('Time zone for the autoscale schedule (Windows time zone ID).')
param scalingTimeZone string = 'UTC'

// ---------- Operations & governance ----------
@description('Log Analytics retention in days.')
param logRetentionDays int = 90

@description('Daily ingestion quota in GB for the AVD Insights Log Analytics workspace as a decimal string (-1 = uncapped).')
param logDailyQuotaGb string = '-1'

@description('Collect User Input Delay per Process(*) every 30s in the AVD Insights DCR. Set false in dev/lab to trim Perf ingestion while keeping User Input Delay per Session(*) and all alert counters.')
param collectProcessInputDelay bool = true

@description('Email addresses for alerts and budget notifications.')
param alertEmailAddresses string[] = []

@description('Monthly budget for the subscription in billing currency. 0 = no budget.')
param monthlyBudgetAmount int = 0

@description('Deny intra-subnet east-west traffic between session hosts (ADR 0047).')
param denySessionHostEastWest bool = true

@description('In Standalone mode, enforce default-deny outbound NSG rules allowing required AVD service tags and private endpoints only (ADR 0047).')
param restrictSessionHostEgress bool = false

@description('Budget start date (first of a month, yyyy-MM-01). Required when monthlyBudgetAmount > 0. Keep it fixed across deployments.')
param budgetStartDate string = ''

// ---------- Auto shutdown (decision 0011) ----------
@description('Deploy the auto-shutdown runbook: it stops the session hosts on a schedule and stops or locks them when the budget is exceeded.')
param enableAutoShutdown bool = true

@description('Time to stop the session hosts on the scheduled days (HH:mm, in autoShutdownTimeZone). Empty = no scheduled stop (the scaling plan still scales down).')
param autoShutdownTime string = ''

@description('Days the scheduled stop runs.')
param autoShutdownDays string[] = [
  'Monday'
  'Tuesday'
  'Wednesday'
  'Thursday'
  'Friday'
  'Saturday'
  'Sunday'
]

@description('Windows time zone name for autoShutdownTime.')
param autoShutdownTimeZone string = scalingTimeZone

@description('What the scheduled stop does: Stop deallocates idle hosts; Lock keeps every host off until Resume.')
@allowed([
  'Stop'
  'Lock'
])
param autoShutdownScheduleAction string = 'Stop'

@description('What a budget alert does: Lock keeps every host off until someone runs Resume; Stop deallocates idle hosts; None = no budget trigger. Needs the budget (monthlyBudgetAmount, budgetStartDate, alertEmailAddresses).')
@allowed([
  'Lock'
  'Stop'
  'None'
])
param autoShutdownBudgetAction string = 'Lock'

@description('Percentage of the monthly budget (actual cost) that triggers autoShutdownBudgetAction.')
@minValue(1)
@maxValue(1000)
param autoShutdownBudgetPercent int = 100

@description('Where Automation downloads the runbook from. deploy.sh pins it to the commit being deployed (AVD_RUNBOOK_URI).')
param autoShutdownRunbookUri string = 'https://raw.githubusercontent.com/avd-ops/avd-landing-zone/master/scripts/automation/Invoke-AvdPowerAction.ps1'

// ---------- Operator jumpbox (decision 0019) ----------
@description('Add an operator jumpbox: a small Linux or Windows Server VM in the spoke with the Cloud Shell toolchain, reached in the browser through Azure Bastion Developer (no charge, no public IP). Off by default. Bastion Developer exists only in some regions (Get-AvdBastionDeveloperRegion).')
param deployJumpbox bool = false

@description('Jumpbox subnet (inside the spoke).')
param jumpboxSubnetPrefix string = '10.100.2.32/28'

@description('Jumpbox operating system: Linux (Ubuntu 24.04, the default) or Windows (Windows Server 2025).')
@allowed([
  'Linux'
  'Windows'
])
param jumpboxOs string = 'Linux'

@description('Jumpbox VM size. Empty: the smallest burstable size with room for PowerShell and the Az modules, Standard_B2als_v2 (2 vCPUs, 4 GiB) for Linux and Standard_B2as_v2 (8 GiB) for Windows.')
param jumpboxVmSize string = ''

@description('Daily stop of the jumpbox (HHmm, in autoShutdownTimeZone). It always has one unless jumpboxKeepRunningUntil is set (avd-second-brain decision 0017).')
param jumpboxAutoShutdownTime string = '2000'

@description('Keep the jumpbox running past its daily stop until this UTC time (yyyy-MM-ddTHH:mmZ), recorded on the avdlz-keep-running-until tag of the VM. Empty: the daily stop applies.')
param jumpboxKeepRunningUntil string = ''

@description('The jumpbox VM already exists (deploy.sh sets it). Then only its daily stop and tags are updated: Azure refuses a change to the custom data and admin password of an existing VM.')
param jumpboxExists bool = false

@description('Password of the local account on the jumpbox. Random per deployment and applied only when the VM is created; nobody knows it. scripts/ops/Connect-AvdJumpbox.ps1 sets a one-time password on each connect.')
@secure()
param jumpboxAdminPassword string = newGuid()

@description('Enable Microsoft Defender for Cloud plans (Servers P2, Storage, Key Vault) on the subscription.')
param enableDefenderForCloud bool = true

@description('Deploy the subscription-wide pieces: the policy guardrails (when enablePolicyGuardrails) and the activity log export. One landing zone per subscription owns them; a second one beside it (parameters/test.bicepparam) sets this to false.')
param deploySubscriptionSettings bool = true

@description('Assign the landing zone\'s Azure Policy guardrails (allowed locations, tag inheritance) to the subscription.')
param enablePolicyGuardrails bool = true

@description('Recovery region (build/specs/recovery-spec.md): a second region the guardrails also allow, for restores and recovery tests. Empty: none, and the guardrails allow only location.')
param recoveryLocation string = ''

@description('Allowed regions for resources and resource groups when policy guardrails are on. Defaults to centralus, northcentralus, southcentralus, and eastus2 (plus location and recoveryLocation) for non-prod commercial deployments, or location plus recoveryLocation for prod and US Gov.')
param allowedLocations string[] = union(
  [location],
  empty(recoveryLocation) ? [] : [recoveryLocation],
  environmentName != 'prod' && cloud == 'commercial'
    ? ['centralus', 'northcentralus', 'southcentralus', 'eastus2']
    : []
)

@description('Optional multi-pool, multi-workspace, multi-app-group, Private Link and Private DNS topology manifest (JSON object). Empty = single host pool, app group and workspace using the top-level parameters.')
param topology object = {}

// ---------- Estate tripwires (avd-swarm/docs/tripwires.md) ----------
@description('Deploy estate tripwires: a decoy secret in Key Vault (when tripwireSecretName is set) and a free Activity Log alert on storage key listing (when allowSharedKeyAccess is false). Off by default.')
param deployTripwires bool = false

@description('Caller-chosen name for the decoy Key Vault secret when deployTripwires is true. Stored as a secure parameter so deployment history does not show the name; empty = no decoy secret.')
@secure()
param tripwireSecretName string = ''

@description('Evaluation frequency in minutes for the optional Key Vault tripwire scheduled query alert (0 = no scheduled query rule; 5, 15, or 30 = deploy alert).')
@allowed([
  0
  5
  15
  30
])
param tripwireAlertMinutes int = 0

// =====================================================================
// Derived values
// =====================================================================
var cleanPrefix = toLower(replace(namePrefix, '-', ''))
// The same condition as the budget in modules/governance.bicep.
var deployBudget = monthlyBudgetAmount > 0 && !empty(budgetStartDate) && !empty(alertEmailAddresses)
var autoShutdownOnBudget = enableAutoShutdown && deployBudget && autoShutdownBudgetAction != 'None'
var allowStorageSharedKey = enableProfileBackup && profileBackupTier == 'Vaulted'
// Built-in roles for the runbook's identity (Microsoft's role definitions).
var roleIds = {
  desktopVirtualizationContributor: '082f0a83-3be5-4ba1-904c-961cca79b387'
  desktopVirtualizationPowerOnOffContributor: '40c5ff49-9181-41f8-ae61-143b0e78555e'
  tagContributor: '4a9ae827-6dc8-4573-8ac7-8239d42aa03f'
}
var cleanBatchId = toLower(trim(batchId))
var baseName = empty(cleanBatchId) ? '${cleanPrefix}-${environmentName}' : '${cleanPrefix}-${environmentName}-${cleanBatchId}'
var uniq = uniqueString(subscription().id, cleanPrefix, environmentName, location)

var defaultStandardRdpProperties = 'enablerdsaadauth:i:1;targetisaadjoined:i:1;drivestoredirect:s:;usbdevicestoredirect:s:;redirectcomports:i:0;redirectsmartcards:i:1;redirectprinters:i:1;redirectclipboard:i:1;redirectwebauthn:i:1;audiomode:i:0;audiocapturemode:i:1;camerastoredirect:s:*;use multimon:i:1'
var defaultItarCuiRdpProperties = 'drivestoredirect:s:;usbdevicestoredirect:s:;redirectcomports:i:0;redirectclipboard:i:0;redirectprinters:i:0;redirectsmartcards:i:1;redirectwebauthn:i:1;audiomode:i:0;audiocapturemode:i:0;camerastoredirect:s:;use multimon:i:1;enablerdsaadauth:i:1;targetisaadjoined:i:1'
var effectiveRdpProperties = complianceProfile == 'itar-cui' && rdpProperties == defaultStandardRdpProperties
  ? defaultItarCuiRdpProperties
  : rdpProperties

var allTags = union(
  {
    workload: 'avd'
    environment: environmentName
    managedBy: 'bicep'
    landingZone: 'avd-cloud-native'
    cloud: cloud
    complianceProfile: complianceProfile
  },
  empty(cleanBatchId) ? {} : { 'avdlz-batch-id': cleanBatchId },
  tags
)

var names = {
  rgNetwork: 'rg-${baseName}-network'
  rgManagement: 'rg-${baseName}-management'
  rgStorage: 'rg-${baseName}-storage'
  rgControlPlane: 'rg-${baseName}-avd'
  rgHosts: 'rg-${baseName}-hosts'
  rgJumpbox: 'rg-${baseName}-jumpbox'
  vnet: 'vnet-${baseName}'
  logAnalytics: 'log-${baseName}'
  keyVault: take('kv${cleanPrefix}${environmentName}${uniq}', 24)
  storage: take('st${cleanPrefix}${environmentName}${uniq}', 24)
  recoveryVault: 'rsv-${baseName}'
  hostPool: 'vdpool-${baseName}'
  appGroup: 'vdag-${baseName}-desktop'
  workspace: 'vdws-${baseName}'
  scalingPlan: 'vdscaling-${baseName}'
  bastion: 'bas-${baseName}'
  jumpbox: 'vm-${baseName}-jumpbox'
}

var profileShareName = 'profiles'
var storageAccountResourceId = '/subscriptions/${subscription().subscriptionId}/resourceGroups/${names.rgStorage}/providers/Microsoft.Storage/storageAccounts/${names.storage}'
// Rotation (image pipeline spec section 6.1): the image and the names of this deployment's hosts.
var hostImageReference = empty(sessionHostImageId) ? sessionHostImage : { id: sessionHostImageId }
var hostNamePrefix = empty(sessionHostGeneration) ? sessionHostNamePrefix : '${take(sessionHostNamePrefix, 10)}${sessionHostGeneration}'
var rotationTagNames = [
  'avdlz-image'
  'avdlz-generation'
  'avdlz-image-next'
  'avdlz-image-previous'
  'avdlz-rotation'
]
var keptHostPoolStateTags = toObject(filter(items(hostPoolStateTags), t => contains(rotationTagNames, t.key) && !empty(t.value)), t => t.key, t => string(t.value))
var useCentralDns = !empty(centralPrivateDnsZoneResourceIds)
var useExistingNetwork = !empty(existingSessionHostSubnetId) && !empty(existingPrivateEndpointSubnetId)
var useExistingProfileShare = !empty(existingProfileShareUncPath)
var existingVnetResourceId = useExistingNetwork ? split(existingSessionHostSubnetId, '/subnets/')[0] : ''

// ---------- Topology & Private Link / DNS normalization ----------
var plConfig = topology.?privateLink ?? {}
var dnsConfig = plConfig.?dnsZones ?? {}
var existingFileZoneId = !empty(centralPrivateDnsZoneResourceIds.?file ?? '')
  ? string(centralPrivateDnsZoneResourceIds.file)
  : (string(dnsConfig.?file.?mode ?? '') == 'existing' && !empty(dnsConfig.?file.?resourceId ?? '') ? string(dnsConfig.file.resourceId) : '')
var existingKeyVaultZoneId = !empty(centralPrivateDnsZoneResourceIds.?keyVault ?? '')
  ? string(centralPrivateDnsZoneResourceIds.keyVault)
  : (string(dnsConfig.?keyVault.?mode ?? '') == 'existing' && !empty(dnsConfig.?keyVault.?resourceId ?? '') ? string(dnsConfig.keyVault.resourceId) : '')
var existingAvdZoneId = !empty(centralPrivateDnsZoneResourceIds.?avd ?? '')
  ? string(centralPrivateDnsZoneResourceIds.avd)
  : (string(dnsConfig.?avd.?mode ?? '') == 'existing' && !empty(dnsConfig.?avd.?resourceId ?? '') ? string(dnsConfig.avd.resourceId) : '')
var existingAvdGlobalZoneId = !empty(centralPrivateDnsZoneResourceIds.?avdGlobal ?? '')
  ? string(centralPrivateDnsZoneResourceIds.avdGlobal)
  : (string(dnsConfig.?avdGlobal.?mode ?? '') == 'existing' && !empty(dnsConfig.?avdGlobal.?resourceId ?? '') ? string(dnsConfig.avdGlobal.resourceId) : '')

var enableAvdConnectionPl = bool(plConfig.?enableConnectionPrivateEndpoint ?? enableAvdPrivateLink)
var enableAvdFeedPl = bool(plConfig.?enableFeedPrivateEndpoint ?? false)
var enableAvdGlobalPl = bool(plConfig.?enableGlobalPrivateEndpoint ?? false)
var defaultHpPublicNetworkAccess = string(plConfig.?hostPoolPublicNetworkAccess ?? (enableAvdConnectionPl ? 'EnabledForClientsOnly' : 'Enabled'))
var defaultWsPublicNetworkAccess = string(plConfig.?workspacePublicNetworkAccess ?? (enableAvdFeedPl ? 'Disabled' : 'Enabled'))

var rawWorkspaces = topology.?workspaces ?? []
var rawHostPools = topology.?hostPools ?? []
var rawAppGroups = topology.?appGroups ?? []

var anyWorkspaceGlobalPl = enableAvdGlobalPl || !empty(filter(rawWorkspaces, ws => bool(ws.?enableGlobalPrivateEndpoint ?? false)))
var deployFileZone = empty(existingFileZoneId) && !useExistingProfileShare
var deployKeyVaultZone = empty(existingKeyVaultZoneId)
var deployAvdZone = empty(existingAvdZoneId) && (!useCentralDns || enableAvdConnectionPl || enableAvdFeedPl)
var deployAvdGlobalZone = empty(existingAvdGlobalZoneId) && anyWorkspaceGlobalPl
var deployAnyLocalDns = deployFileZone || deployKeyVaultZone || deployAvdZone || deployAvdGlobalZone
var deployNetworkRg = !useExistingNetwork || deployAnyLocalDns
var deployJumpboxEffective = deployJumpbox && !useExistingNetwork

var primaryPool = !empty(rawHostPools) ? rawHostPools[0] : {}
var extraHostPools = length(rawHostPools) > 1 ? skip(rawHostPools, 1) : []
var primaryHostPoolName = !empty(primaryPool.?name ?? '')
  ? (startsWith(string(primaryPool.name), 'vdpool-') ? string(primaryPool.name) : 'vdpool-${baseName}-${primaryPool.name}')
  : names.hostPool
var primaryScalingPlanName = !empty(primaryPool.?name ?? '')
  ? (startsWith(string(primaryPool.name), 'vdpool-') ? replace(string(primaryPool.name), 'vdpool-', 'vdscaling-') : 'vdscaling-${baseName}-${primaryPool.name}')
  : names.scalingPlan

var primaryWorkspace = !empty(rawWorkspaces) ? rawWorkspaces[0] : {}
var extraWorkspacesRaw = length(rawWorkspaces) > 1 ? skip(rawWorkspaces, 1) : []
var primaryWorkspaceName = !empty(primaryWorkspace.?name ?? '')
  ? (startsWith(string(primaryWorkspace.name), 'vdws-') ? string(primaryWorkspace.name) : 'vdws-${baseName}-${primaryWorkspace.name}')
  : names.workspace

var primaryAppGroup = !empty(rawAppGroups) ? rawAppGroups[0] : {}
var primaryAppGroupName = !empty(primaryAppGroup.?name ?? '')
  ? (startsWith(string(primaryAppGroup.name), 'vdag-') ? string(primaryAppGroup.name) : 'vdag-${baseName}-${primaryAppGroup.name}')
  : names.appGroup
var extraAppGroupsExplicit = [
  for (ag, i) in (length(rawAppGroups) > 1 ? skip(rawAppGroups, 1) : []): {
    name: startsWith(string(ag.?name ?? 'ag-${i + 2}'), 'vdag-') ? string(ag.name) : 'vdag-${baseName}-${ag.?name ?? 'ag-${i + 2}'}'
    friendlyName: string(ag.?friendlyName ?? ag.?name ?? 'Desktop ${i + 2}')
    applicationGroupType: string(ag.?applicationGroupType ?? 'Desktop')
    hostPoolName: !empty(ag.?hostPoolName ?? '')
      ? (startsWith(string(ag.hostPoolName), 'vdpool-') ? string(ag.hostPoolName) : 'vdpool-${baseName}-${ag.hostPoolName}')
      : primaryHostPoolName
    workspaceName: !empty(ag.?workspaceName ?? '')
      ? (startsWith(string(ag.workspaceName), 'vdws-') ? string(ag.workspaceName) : 'vdws-${baseName}-${ag.workspaceName}')
      : primaryWorkspaceName
    usersGroupObjectId: string(ag.?usersGroupObjectId ?? '')
  }
]
var extraAppGroupsImplicit = [
  for (pool, i) in extraHostPools: {
    name: startsWith(string(pool.?name ?? 'pool-${i + 2}'), 'vdpool-')
      ? '${replace(string(pool.name), 'vdpool-', 'vdag-')}-desktop'
      : 'vdag-${baseName}-${pool.?name ?? 'pool-${i + 2}'}-desktop'
    friendlyName: string(pool.?friendlyName ?? pool.?name ?? 'Desktop ${i + 2}')
    applicationGroupType: 'Desktop'
    hostPoolName: startsWith(string(pool.?name ?? 'pool-${i + 2}'), 'vdpool-')
      ? string(pool.name)
      : 'vdpool-${baseName}-${pool.?name ?? 'pool-${i + 2}'}'
    workspaceName: primaryWorkspaceName
    usersGroupObjectId: ''
  }
]
var effectiveExtraAppGroups = !empty(rawAppGroups) ? extraAppGroupsExplicit : extraAppGroupsImplicit
var primaryWorkspaceExtraAgNames = map(
  filter(effectiveExtraAppGroups, a => a.workspaceName == primaryWorkspaceName),
  ag => ag.name
)
var effectiveExtraWorkspaces = [
  for (ws, i) in extraWorkspacesRaw: {
    name: startsWith(string(ws.?name ?? 'ws-${i + 2}'), 'vdws-') ? string(ws.name) : 'vdws-${baseName}-${ws.?name ?? 'ws-${i + 2}'}'
    friendlyName: string(ws.?friendlyName ?? ws.?name ?? 'Workspace ${i + 2}')
    publicNetworkAccess: string(ws.?publicNetworkAccess ?? defaultWsPublicNetworkAccess)
    enableFeedPrivateEndpoint: bool(ws.?enableFeedPrivateEndpoint ?? enableAvdFeedPl)
    enableGlobalPrivateEndpoint: bool(ws.?enableGlobalPrivateEndpoint ?? false)
    appGroupNames: map(
      filter(
        effectiveExtraAppGroups,
        a => a.workspaceName == (startsWith(string(ws.?name ?? 'ws-${i + 2}'), 'vdws-') ? string(ws.name) : 'vdws-${baseName}-${ws.?name ?? 'ws-${i + 2}'}')
      ),
      ag => ag.name
    )
  }
]

// =====================================================================
// 0. RESOURCE GROUPS — one per lifecycle
// =====================================================================
resource rgNetwork 'Microsoft.Resources/resourceGroups@2024-03-01' = if (deployNetworkRg) {
  name: names.rgNetwork
  location: location
  tags: allTags
}

resource rgManagement 'Microsoft.Resources/resourceGroups@2024-03-01' = {
  name: names.rgManagement
  location: location
  tags: allTags
}

resource rgStorage 'Microsoft.Resources/resourceGroups@2024-03-01' = if (!useExistingProfileShare) {
  name: names.rgStorage
  location: location
  tags: allTags
}

resource rgControlPlane 'Microsoft.Resources/resourceGroups@2024-03-01' = {
  name: names.rgControlPlane
  location: location
  tags: allTags
}

resource rgHosts 'Microsoft.Resources/resourceGroups@2024-03-01' = {
  name: names.rgHosts
  location: location
  tags: allTags
}

resource rgJumpbox 'Microsoft.Resources/resourceGroups@2024-03-01' = if (deployJumpboxEffective) {
  name: names.rgJumpbox
  location: location
  tags: allTags
}

// =====================================================================
// 1. GOVERNANCE — policy guardrails, Defender, budget, activity log
// =====================================================================
// Subscription-scope deployment names must be unique per subscription+region.
module governance 'modules/governance.bicep' = {
  name: take('avdlz-governance-${baseName}-${location}', 64)
  params: {
    location: location
    baseName: baseName
    logAnalyticsWorkspaceResourceId: monitoring.outputs.logAnalyticsWorkspaceResourceId
    enablePolicyGuardrails: enablePolicyGuardrails && deploySubscriptionSettings
    deployActivityLog: deploySubscriptionSettings
    allowedLocations: allowedLocations
    enableDefenderForCloud: enableDefenderForCloud
    monthlyBudgetAmount: monthlyBudgetAmount
    budgetStartDate: budgetStartDate
    alertEmailAddresses: alertEmailAddresses
    budgetActionGroupId: autoShutdownOnBudget ? autoShutdown!.outputs.budgetActionGroupId : ''
    budgetActionPercent: autoShutdownBudgetPercent
    cloud: cloud
    complianceProfile: complianceProfile
  }
}

// =====================================================================
// 2. MONITORING — Log Analytics, AVD Insights DCR, alerts
// =====================================================================
module monitoring 'modules/monitoring.bicep' = {
  name: 'avdlz-monitoring'
  scope: rgManagement
  params: {
    location: location
    tags: allTags
    baseName: baseName
    logAnalyticsName: names.logAnalytics
    retentionInDays: logRetentionDays
    dailyQuotaGb: logDailyQuotaGb
    collectProcessInputDelay: collectProcessInputDelay
    alertEmailAddresses: alertEmailAddresses
    deployTripwires: deployTripwires
    tripwireSecretName: tripwireSecretName
    tripwireAlertMinutes: tripwireAlertMinutes
    allowSharedKeyAccess: allowStorageSharedKey
    storageAccountResourceId: useExistingProfileShare ? '' : storageAccountResourceId
    existingLogAnalyticsWorkspaceId: existingLogAnalyticsWorkspaceId
  }
}

// =====================================================================
// 3. NETWORK — spoke, NSGs, explicit egress (NAT Gateway or hub firewall)
// =====================================================================
module network 'modules/network.bicep' = if (!useExistingNetwork) {
  name: 'avdlz-network'
  scope: rgNetwork
  params: {
    location: location
    tags: allTags
    vnetName: names.vnet
    addressPrefix: spokeAddressPrefix
    sessionHostSubnetPrefix: sessionHostSubnetPrefix
    privateEndpointSubnetPrefix: privateEndpointSubnetPrefix
    connectivityMode: connectivityMode
    hubVnetResourceId: hubVnetResourceId
    createHubToSpokePeering: createHubToSpokePeering
    hubFirewallPrivateIp: hubFirewallPrivateIp
    dnsServers: dnsServers
    logAnalyticsWorkspaceResourceId: monitoring.outputs.logAnalyticsWorkspaceResourceId
    availabilityZones: availabilityZones
    deployImageBuildSubnets: deployImageBuildSubnets
    imageBuildSubnetPrefix: imageBuildSubnetPrefix
    imageBuildAciSubnetPrefix: imageBuildAciSubnetPrefix
    deployJumpboxSubnet: deployJumpboxEffective
    jumpboxSubnetPrefix: jumpboxSubnetPrefix
    denySessionHostEastWest: denySessionHostEastWest
    restrictSessionHostEgress: restrictSessionHostEgress
  }
}

var effectiveSessionHostSubnetId = useExistingNetwork ? existingSessionHostSubnetId : network!.outputs.sessionHostSubnetResourceId
var effectivePrivateEndpointSubnetId = useExistingNetwork ? existingPrivateEndpointSubnetId : network!.outputs.privateEndpointSubnetResourceId

module privateDns 'modules/privateDns.bicep' = if (deployAnyLocalDns) {
  name: 'avdlz-private-dns'
  scope: rgNetwork
  params: {
    tags: allTags
    vnetResourceId: useExistingNetwork ? existingVnetResourceId : network!.outputs.vnetResourceId
    deployFileZone: deployFileZone
    deployKeyVaultZone: deployKeyVaultZone
    deployAvdZone: deployAvdZone
    deployAvdGlobalZone: deployAvdGlobalZone
    cloud: cloud
  }
}

var dnsZoneIds = {
  file: !empty(existingFileZoneId) ? existingFileZoneId : privateDns!.outputs.fileZoneResourceId
  keyVault: !empty(existingKeyVaultZoneId) ? existingKeyVaultZoneId : privateDns!.outputs.keyVaultZoneResourceId
  avd: !empty(existingAvdZoneId) ? existingAvdZoneId : (deployAvdZone ? privateDns!.outputs.avdZoneResourceId : '')
  avdGlobal: !empty(existingAvdGlobalZoneId) ? existingAvdGlobalZoneId : (deployAvdGlobalZone ? privateDns!.outputs.avdGlobalZoneResourceId : '')
}

// =====================================================================
// 4. KEY VAULT — break-glass credential, private only
// =====================================================================
module keyVault 'modules/keyVault.bicep' = {
  name: 'avdlz-keyvault'
  scope: rgManagement
  params: {
    location: location
    tags: allTags
    name: names.keyVault
    privateEndpointSubnetResourceId: effectivePrivateEndpointSubnetId
    privateDnsZoneResourceId: dnsZoneIds.keyVault
    logAnalyticsWorkspaceResourceId: monitoring.outputs.logAnalyticsWorkspaceResourceId
    adminsGroupObjectId: avdAdminsGroupObjectId
    localAdminUsername: localAdminUsername
    localAdminPassword: localAdminPassword
    deployTripwires: deployTripwires
    tripwireSecretName: tripwireSecretName
  }
}

// =====================================================================
// 5. PROFILE STORAGE — Premium Azure Files, Entra Kerberos, private only
// =====================================================================
module storage 'modules/storage.bicep' = if (!useExistingProfileShare) {
  name: 'avdlz-storage'
  scope: rgStorage
  params: {
    location: location
    tags: allTags
    name: names.storage
    skuName: profileStorageSku
    shareName: profileShareName
    shareQuotaGiB: profileShareQuotaGiB
    privateEndpointSubnetResourceId: effectivePrivateEndpointSubnetId
    privateDnsZoneResourceId: dnsZoneIds.file
    logAnalyticsWorkspaceResourceId: monitoring.outputs.logAnalyticsWorkspaceResourceId
    usersGroupObjectId: avdUsersGroupObjectId
    adminsGroupObjectId: avdAdminsGroupObjectId
    // Microsoft's Azure Files backup support matrix: the vaulted tier needs key access on the source account.
    allowSharedKeyAccess: enableProfileBackup && profileBackupTier == 'Vaulted'
  }
}

module backup 'modules/backup.bicep' = if (enableProfileBackup && !useExistingProfileShare) {
  name: 'avdlz-backup'
  scope: rgStorage
  params: {
    location: location
    tags: allTags
    vaultName: names.recoveryVault
    storageAccountResourceId: storage!.outputs.resourceId
    shareName: profileShareName
    retentionDays: profileBackupRetentionDays
    profileBackupTier: profileBackupTier
    logAnalyticsWorkspaceResourceId: monitoring.outputs.logAnalyticsWorkspaceResourceId
  }
}

// =====================================================================
// 6. AVD CONTROL PLANE — host pool(s), app group(s), workspace(s), autoscale
// =====================================================================
module additionalControlPlanePools 'modules/additionalPool.bicep' = [
  for (pool, i) in extraHostPools: {
    name: take('avdlz-control-plane-pool-${i + 2}', 64)
    scope: rgControlPlane
    params: {
      location: location
      tags: allTags
      baseName: baseName
      pool: pool
      defaultMaxSessionLimit: maxSessionLimit
      defaultRdpProperties: effectiveRdpProperties
      defaultValidationEnvironment: validationEnvironment
      defaultStartVmOnConnect: startVmOnConnect
      defaultScalingTimeZone: scalingTimeZone
      defaultEnableAvdPrivateLink: enableAvdConnectionPl
      defaultPublicNetworkAccess: defaultHpPublicNetworkAccess
      privateEndpointSubnetResourceId: effectivePrivateEndpointSubnetId
      avdPrivateDnsZoneResourceId: dnsZoneIds.avd
      logAnalyticsWorkspaceResourceId: monitoring.outputs.logAnalyticsWorkspaceResourceId
    }
  }
]

module controlPlane 'modules/controlPlane.bicep' = {
  name: 'avdlz-control-plane'
  scope: rgControlPlane
  dependsOn: [
    additionalControlPlanePools
  ]
  params: {
    location: location
    tags: allTags
    hostPoolName: primaryHostPoolName
    appGroupName: primaryAppGroupName
    workspaceName: primaryWorkspaceName
    scalingPlanName: primaryScalingPlanName
    maxSessionLimit: maxSessionLimit
    rdpProperties: effectiveRdpProperties
    validationEnvironment: validationEnvironment
    enableAvdPrivateLink: enableAvdConnectionPl
    privateEndpointSubnetResourceId: effectivePrivateEndpointSubnetId
    avdPrivateDnsZoneResourceId: dnsZoneIds.avd
    scalingTimeZone: scalingTimeZone
    startVmOnConnect: startVmOnConnect
    hostPoolStateTags: keptHostPoolStateTags
    logAnalyticsWorkspaceResourceId: monitoring.outputs.logAnalyticsWorkspaceResourceId
    usersGroupObjectId: avdUsersGroupObjectId
    avdServicePrincipalObjectId: avdServicePrincipalObjectId
    primaryPool: primaryPool
    primaryAppGroup: primaryAppGroup
    primaryWorkspace: primaryWorkspace
    defaultHostPoolPublicNetworkAccess: defaultHpPublicNetworkAccess
    defaultWorkspacePublicNetworkAccess: defaultWsPublicNetworkAccess
    enableAvdFeedPrivateLink: enableAvdFeedPl
    enableAvdGlobalPrivateLink: enableAvdGlobalPl
    avdGlobalPrivateDnsZoneResourceId: dnsZoneIds.avdGlobal
    additionalAppGroups: effectiveExtraAppGroups
    additionalWorkspaces: effectiveExtraWorkspaces
    primaryWorkspaceExtraAppGroupNames: primaryWorkspaceExtraAgNames
    cloud: cloud
    complianceProfile: complianceProfile
  }
}

// =====================================================================
// 7. SESSION HOSTS — Entra joined, Intune enrolled, Trusted Launch,
//    registered to the host pool and FSLogix-configured declaratively
// =====================================================================
var extraPoolHostSpecs = [
  for (pool, i) in extraHostPools: {
    count: int(pool.?sessionHostCount ?? sessionHostCount)
    namePrefix: !empty(pool.?sessionHostNamePrefix ?? '')
      ? take(string(pool.sessionHostNamePrefix), 11)
      : take('${cleanPrefix}${take(environmentName, 1)}p${i + 2}sh', 11)
    vmSize: string(pool.?sessionHostVmSize ?? sessionHostVmSize)
    availabilityZones: pool.?availabilityZones ?? availabilityZones
    imageReference: !empty(pool.?sessionHostImageId ?? '')
      ? { id: string(pool.sessionHostImageId) }
      : (pool.?sessionHostImage ?? hostImageReference)
    encryptionAtHost: bool(pool.?encryptionAtHost ?? encryptionAtHost)
    enrollInIntune: bool(pool.?enrollInIntune ?? enrollInIntune)
    fslogixProfileSizeMiB: int(pool.?fslogixProfileSizeMiB ?? fslogixProfileSizeMiB)
    hostPoolResourceId: '/subscriptions/${subscription().subscriptionId}/resourceGroups/${names.rgControlPlane}/providers/Microsoft.DesktopVirtualization/hostPools/${startsWith(string(pool.?name ?? 'pool'), 'vdpool-') ? string(pool.name) : 'vdpool-${baseName}-${pool.?name ?? 'pool'}'}'
  }
]

module sessionHosts 'modules/sessionHosts.bicep' = {
  name: 'avdlz-session-hosts'
  scope: rgHosts
  params: {
    location: location
    tags: allTags
    count: int(primaryPool.?sessionHostCount ?? sessionHostCount)
    namePrefix: hostNamePrefix
    vmSize: string(primaryPool.?sessionHostVmSize ?? sessionHostVmSize)
    availabilityZones: primaryPool.?availabilityZones ?? availabilityZones
    imageReference: hostImageReference
    encryptionAtHost: bool(primaryPool.?encryptionAtHost ?? encryptionAtHost)
    subnetResourceId: effectiveSessionHostSubnetId
    enrollInIntune: bool(primaryPool.?enrollInIntune ?? enrollInIntune)
    localAdminUsername: localAdminUsername
    localAdminPassword: localAdminPassword
    hostPoolRegistrationToken: controlPlane.outputs.registrationToken
    hostPoolResourceId: controlPlane.outputs.hostPoolResourceId
    dataCollectionRuleResourceId: monitoring.outputs.avdInsightsDataCollectionRuleResourceId
    profileShareUncPath: useExistingProfileShare ? existingProfileShareUncPath : storage!.outputs.profileShareUncPath
    fslogixProfileSizeMiB: int(primaryPool.?fslogixProfileSizeMiB ?? fslogixProfileSizeMiB)
    usersGroupObjectId: avdUsersGroupObjectId
    adminsGroupObjectId: avdAdminsGroupObjectId
    avdServicePrincipalObjectId: avdServicePrincipalObjectId
    additionalPools: extraPoolHostSpecs
  }
}

module additionalSessionHosts 'modules/registerPoolHosts.bicep' = [
  for (pool, i) in extraHostPools: {
    name: take('avdlz-session-hosts-${i + 2}', 64)
    scope: rgHosts
    dependsOn: [
      sessionHosts
    ]
    params: {
      location: location
      tags: allTags
      count: extraPoolHostSpecs[i].count
      namePrefix: extraPoolHostSpecs[i].namePrefix
      hostPoolRegistrationToken: additionalControlPlanePools[i].outputs.registrationToken
      hostPoolResourceId: extraPoolHostSpecs[i].hostPoolResourceId
    }
  }
]

// =====================================================================
// 8. AUTO SHUTDOWN — runbook, schedule and budget triggers (decision 0011)
// =====================================================================
module autoShutdown 'modules/autoShutdown.bicep' = if (enableAutoShutdown) {
  name: 'avdlz-auto-shutdown'
  scope: rgManagement
  params: {
    location: location
    tags: allTags
    baseName: baseName
    namePrefix: cleanPrefix
    environmentName: environmentName
    logAnalyticsWorkspaceResourceId: monitoring.outputs.logAnalyticsWorkspaceResourceId
    runbookUri: autoShutdownRunbookUri
    scheduleTime: autoShutdownTime
    scheduleDays: autoShutdownDays
    timeZone: autoShutdownTimeZone
    scheduleAction: autoShutdownScheduleAction
    budgetAction: autoShutdownOnBudget ? autoShutdownBudgetAction : 'None'
  }
}

// The runbook drains and updates the host pool, and deallocates and tags the hosts.
module autoShutdownRbacControlPlane 'modules/autoShutdownRbac.bicep' = if (enableAutoShutdown) {
  name: 'avdlz-auto-shutdown-rbac-avd'
  scope: rgControlPlane
  params: {
    principalId: autoShutdown!.outputs.principalId
    roleDefinitionIds: [
      roleIds.desktopVirtualizationContributor
    ]
  }
}

module autoShutdownRbacHosts 'modules/autoShutdownRbac.bicep' = if (enableAutoShutdown) {
  name: 'avdlz-auto-shutdown-rbac-hosts'
  scope: rgHosts
  params: {
    principalId: autoShutdown!.outputs.principalId
    roleDefinitionIds: [
      roleIds.desktopVirtualizationPowerOnOffContributor
      roleIds.tagContributor
    ]
  }
}

// =====================================================================
// 9. OPERATOR JUMPBOX — opt-in, through Bastion Developer (decision 0019)
// =====================================================================
module bastion 'modules/bastionDeveloper.bicep' = if (deployJumpboxEffective) {
  name: 'avdlz-bastion'
  scope: rgNetwork
  params: {
    location: location
    tags: allTags
    name: names.bastion
    vnetResourceId: network!.outputs.vnetResourceId
    adminsGroupObjectId: avdAdminsGroupObjectId
  }
}

module jumpbox 'modules/jumpbox.bicep' = if (deployJumpboxEffective) {
  name: 'avdlz-jumpbox'
  scope: rgJumpbox
  params: {
    location: location
    tags: allTags
    vmName: names.jumpbox
    osType: jumpboxOs
    vmSize: !empty(jumpboxVmSize) ? jumpboxVmSize : (jumpboxOs == 'Windows' ? 'Standard_B2as_v2' : 'Standard_B2als_v2')
    subnetResourceId: network!.outputs.jumpboxSubnetResourceId
    encryptionAtHost: encryptionAtHost
    adminUsername: 'avdoperator'
    adminPassword: jumpboxAdminPassword
    autoShutdownTime: jumpboxAutoShutdownTime
    autoShutdownTimeZone: autoShutdownTimeZone
    keepRunningUntil: jumpboxKeepRunningUntil
    vmExists: jumpboxExists
    adminsGroupObjectId: avdAdminsGroupObjectId
  }
}

// ---------- Outputs ----------
output resourceGroups object = {
  network: deployNetworkRg ? rgNetwork.name : ''
  management: rgManagement.name
  storage: useExistingProfileShare ? '' : rgStorage.name
  controlPlane: rgControlPlane.name
  hosts: rgHosts.name
  jumpbox: deployJumpboxEffective ? names.rgJumpbox : ''
}
output hostPoolResourceId string = controlPlane.outputs.hostPoolResourceId
output workspaceResourceId string = controlPlane.outputs.workspaceResourceId
output storageAccountName string = useExistingProfileShare ? '' : storage!.outputs.name
output storageAccountResourceId string = useExistingProfileShare ? '' : storage!.outputs.resourceId
output keyVaultName string = keyVault.outputs.name
output logAnalyticsWorkspaceResourceId string = monitoring.outputs.logAnalyticsWorkspaceResourceId
output sessionHostNames string[] = sessionHosts.outputs.names
output jumpboxName string = deployJumpboxEffective ? names.jumpbox : ''
