// Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.
// Opt-in Tier 3 Shape 1 "Ghost Trap" full-containment canary session host fixture (ADR 0047 Gap D).
// Deploy into a dedicated Resource Group distinct from SIEM and production session-host RGs.
targetScope = 'resourceGroup'

@description('Azure region for the Ghost Trap fixture.')
param location string = resourceGroup().location

@description('Location for global Activity Log Alert rules.')
param activityLogAlertLocation string = 'global'

@description('Prefix applied to Ghost Trap resource names (lowercase alphanumeric and hyphens, 3-16 chars).')
@minLength(3)
@maxLength(16)
param namePrefix string = 'avd-sec'

@description('Ghost Trap entry mode: ModeA (CA-locked canary Entra user + startVMOnConnect) or ModeB (control-plane & Stage 3 timer drill fixture).')
@allowed([
  'ModeA'
  'ModeB'
])
param trapMode string = 'ModeB'

@description('Hard Stage 3 Snap-Shut timer window in minutes (15..30).')
@minValue(15)
@maxValue(30)
param snapShutMinutes int = 15

@description('UTC daily auto-shutdown fallback time (HHmm, 4 digits) backing up the Automation Snap-Shut timer.')
@minLength(4)
@maxLength(4)
param autoShutdownTimeUtc string = '2300'

@description('Deploy a dedicated isolated Log Analytics workspace and AMA XPath DCR (never shares the 0.05 GB/day lab workspace).')
param deployDedicatedWorkspace bool = true

@description('Daily ingestion quota in GB/day for the dedicated Ghost Trap workspace.')
param dedicatedWorkspaceDailyQuotaGb string = '0.25'

@description('Retention in days for the dedicated Ghost Trap workspace (30..90).')
@minValue(30)
@maxValue(90)
param dedicatedWorkspaceRetentionDays int = 30

@description('Address space for the dedicated zero-peered Ghost Trap VNet.')
param trapVnetAddressPrefix string = '10.250.0.0/24'

@description('Address prefix for the single Ghost Trap subnet.')
param trapSubnetAddressPrefix string = '10.250.0.0/26'

@description('Deploy the optional trap NIC and VM (false by default for zero compute/disk deployment until explicitly opted in).')
param deployTrapVm bool = false

@description('VM SKU used when deployTrapVm is true.')
param vmSize string = 'Standard_D2s_v5'

@description('OS disk storage account type used when deployTrapVm is true.')
@allowed([
  'Standard_LRS'
  'StandardSSD_LRS'
])
param osDiskStorageAccountType string = 'Standard_LRS'

@description('Local administrator username used when deployTrapVm is true.')
param adminUsername string = 'gtadmin'

@description('Local administrator password required only when deployTrapVm is true.')
@secure()
param adminPassword string = ''

@description('Optional Action Group resource IDs attached to Ghost Trap Activity Log Alerts.')
param actionGroupIds array = []

@description('Install Microsoft Entra ID join extension (AADLoginForWindows) when deployTrapVm is true.')
param enableEntraJoinExtension bool = true

@description('Register the optional trap VM as an AVD session host via DSC when deployTrapVm is true.')
param enableAvdHostRegistration bool = false

@description('AVD host pool registration token required when deployTrapVm and enableAvdHostRegistration are true.')
@secure()
param hostPoolRegistrationToken string = ''

@description('Optional gallery artifact URI override for the AVD session-host registration DSC configuration package (defaults to the active cloud storage endpoint).')
param avdArtifactsLocation string = ''

var uniqueSuffix = substring(uniqueString(subscription().subscriptionId, resourceGroup().id, namePrefix, 'ghost-trap'), 0, 8)
var commonTags = {
  'avd-security-canary': 'true'
  'avd-siem-role': 'canary-ghost-trap'
  'avd-scaling-exclude': 'true'
  'avd-containment-exclude': 'true'
}

var actionGroupReceivers = [
  for agId in actionGroupIds: {
    actionGroupId: agId
  }
]

var ghostTrapAlertOps = [
  'Microsoft.Compute/virtualMachines/start/action'
  'Microsoft.Compute/virtualMachines/runCommand/action'
  'Microsoft.Compute/virtualMachines/extensions/write'
]

var adminPasswordGuard = (!deployTrapVm || !empty(adminPassword))
  ? true
  : fail('deployTrapVm=true requires a non-empty secure adminPassword.')
var avdRegTokenGuard = (!deployTrapVm || !enableAvdHostRegistration || !empty(hostPoolRegistrationToken))
  ? true
  : fail('enableAvdHostRegistration=true with deployTrapVm=true requires a non-empty secure hostPoolRegistrationToken.')
var effectiveAvdArtifactsLocation = !empty(avdArtifactsLocation)
  ? avdArtifactsLocation
  : 'https://wvdportalstorageblob.blob.${environment().suffixes.storage}/galleryartifacts/Configuration_1.0.02714.342.zip'

// Born-quarantined Open NSG: allows only AVD reverse-connect, Entra, Azure Monitor, and KMS.
resource openNsg 'Microsoft.Network/networkSecurityGroups@2023-11-01' = {
  name: 'nsg-${namePrefix}-gt-open'
  location: location
  tags: commonTags
  properties: {
    securityRules: [
      {
        name: 'Deny-All-Inbound'
        properties: {
          priority: 4000
          direction: 'Inbound'
          access: 'Deny'
          protocol: '*'
          sourceAddressPrefix: '*'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '*'
        }
      }
      {
        name: 'Allow-WVD-Outbound-443'
        properties: {
          priority: 100
          direction: 'Outbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: '*'
          sourcePortRange: '*'
          destinationAddressPrefix: 'WindowsVirtualDesktop'
          destinationPortRange: '443'
        }
      }
      {
        name: 'Allow-AAD-Outbound-443'
        properties: {
          priority: 110
          direction: 'Outbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: '*'
          sourcePortRange: '*'
          destinationAddressPrefix: 'AzureActiveDirectory'
          destinationPortRange: '443'
        }
      }
      {
        name: 'Allow-AzureMonitor-Outbound-443'
        properties: {
          priority: 120
          direction: 'Outbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: '*'
          sourcePortRange: '*'
          destinationAddressPrefix: 'AzureMonitor'
          destinationPortRange: '443'
        }
      }
      {
        name: 'Allow-KMS-Outbound-1688'
        properties: {
          priority: 130
          direction: 'Outbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: '*'
          sourcePortRange: '*'
          destinationAddressPrefix: 'Internet'
          destinationPortRange: '1688'
        }
      }
      {
        name: 'Deny-Storage-Outbound'
        properties: {
          priority: 3960
          direction: 'Outbound'
          access: 'Deny'
          protocol: '*'
          sourceAddressPrefix: '*'
          sourcePortRange: '*'
          destinationAddressPrefix: 'Storage'
          destinationPortRange: '*'
        }
      }
      {
        name: 'Deny-AzureCloud-443-Outbound'
        properties: {
          priority: 3970
          direction: 'Outbound'
          access: 'Deny'
          protocol: 'Tcp'
          sourceAddressPrefix: '*'
          sourcePortRange: '*'
          destinationAddressPrefix: 'AzureCloud'
          destinationPortRange: '443'
        }
      }
      {
        name: 'Deny-VirtualNetwork-Outbound'
        properties: {
          priority: 3980
          direction: 'Outbound'
          access: 'Deny'
          protocol: '*'
          sourceAddressPrefix: '*'
          sourcePortRange: '*'
          destinationAddressPrefix: 'VirtualNetwork'
          destinationPortRange: '*'
        }
      }
      {
        name: 'Deny-Internet-Outbound'
        properties: {
          priority: 4000
          direction: 'Outbound'
          access: 'Deny'
          protocol: '*'
          sourceAddressPrefix: '*'
          sourcePortRange: '*'
          destinationAddressPrefix: 'Internet'
          destinationPortRange: '*'
        }
      }
    ]
  }
}

// Seal NSG attached during Stage 3 Snap-Shut: denies all inbound and all outbound including WVD and IMDS.
resource sealNsg 'Microsoft.Network/networkSecurityGroups@2023-11-01' = {
  name: 'nsg-${namePrefix}-gt-seal'
  location: location
  tags: commonTags
  properties: {
    securityRules: [
      {
        name: 'Deny-All-Inbound'
        properties: {
          priority: 4000
          direction: 'Inbound'
          access: 'Deny'
          protocol: '*'
          sourceAddressPrefix: '*'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '*'
        }
      }
      {
        name: 'Deny-IMDS-Outbound'
        properties: {
          priority: 3990
          direction: 'Outbound'
          access: 'Deny'
          protocol: '*'
          sourceAddressPrefix: '*'
          sourcePortRange: '*'
          destinationAddressPrefix: '169.254.169.254/32'
          destinationPortRange: '*'
        }
      }
      {
        name: 'Deny-WVD-Outbound'
        properties: {
          priority: 3995
          direction: 'Outbound'
          access: 'Deny'
          protocol: '*'
          sourceAddressPrefix: '*'
          sourcePortRange: '*'
          destinationAddressPrefix: 'WindowsVirtualDesktop'
          destinationPortRange: '*'
        }
      }
      {
        name: 'Deny-Internet-Outbound'
        properties: {
          priority: 4000
          direction: 'Outbound'
          access: 'Deny'
          protocol: '*'
          sourceAddressPrefix: '*'
          sourcePortRange: '*'
          destinationAddressPrefix: 'Internet'
          destinationPortRange: '*'
        }
      }
      {
        name: 'Deny-VirtualNetwork-Outbound'
        properties: {
          priority: 4010
          direction: 'Outbound'
          access: 'Deny'
          protocol: '*'
          sourceAddressPrefix: '*'
          sourcePortRange: '*'
          destinationAddressPrefix: 'VirtualNetwork'
          destinationPortRange: '*'
        }
      }
    ]
  }
}

// Separate, zero-peered VNet with a single subnet and zero UDRs.
resource ghostTrapVnet 'Microsoft.Network/virtualNetworks@2023-11-01' = {
  name: 'vnet-${namePrefix}-gt-${uniqueSuffix}'
  location: location
  tags: commonTags
  properties: {
    addressSpace: {
      addressPrefixes: [
        trapVnetAddressPrefix
      ]
    }
    subnets: [
      {
        name: 'snet-ghost-trap'
        properties: {
          addressPrefix: trapSubnetAddressPrefix
          networkSecurityGroup: {
            id: openNsg.id
          }
          privateEndpointNetworkPolicies: 'Disabled'
        }
      }
    ]
  }
}

// Dedicated isolated Log Analytics workspace so verbose 4688/4104 never exhausts the 0.05 GB/day lab workspace.
resource ghostTrapLogAnalytics 'Microsoft.OperationalInsights/workspaces@2022-10-01' = if (deployDedicatedWorkspace) {
  name: 'law-${namePrefix}-gt-${uniqueSuffix}'
  location: location
  tags: commonTags
  properties: {
    sku: {
      name: 'PerGB2018'
    }
    retentionInDays: dedicatedWorkspaceRetentionDays
    workspaceCapping: {
      dailyQuotaGb: json(dedicatedWorkspaceDailyQuotaGb)
    }
    features: {
      enableLogAccessUsingOnlyResourcePermissions: true
    }
  }
}

resource ghostTrapDcr 'Microsoft.Insights/dataCollectionRules@2022-06-01' = if (deployDedicatedWorkspace) {
  name: 'dcr-${namePrefix}-gt-telemetry'
  location: location
  kind: 'Windows'
  tags: commonTags
  properties: {
    description: 'One-way AMA XPath collection (4688, 4663, 4104) into the isolated Ghost Trap workspace. Untrusted raw capture: human-only out-of-band inspection.'
    dataSources: {
      windowsEventLogs: [
        {
          name: 'gt-security-events'
          streams: [
            'Microsoft-Event'
          ]
          xPathQueries: [
            'Security!*[System[(EventID=4688 or EventID=4663)]]'
          ]
        }
        {
          name: 'gt-powershell-4104'
          streams: [
            'Microsoft-Event'
          ]
          xPathQueries: [
            'Microsoft-Windows-PowerShell/Operational!*[System[(EventID=4104)]]'
          ]
        }
      ]
    }
    destinations: {
      logAnalytics: [
        {
          name: 'gt-law'
          workspaceResourceId: ghostTrapLogAnalytics.id
        }
      ]
    }
    dataFlows: [
      {
        streams: [
          'Microsoft-Event'
        ]
        destinations: [
          'gt-law'
        ]
      }
    ]
  }
}

resource ghostTrapHostPool 'Microsoft.DesktopVirtualization/hostPools@2024-04-03' = {
  name: 'hp-${namePrefix}-gt-${uniqueSuffix}'
  location: location
  tags: commonTags
  properties: {
    hostPoolType: 'Pooled'
    loadBalancerType: 'BreadthFirst'
    preferredAppGroupType: 'Desktop'
    startVMOnConnect: trapMode == 'ModeA'
    maxSessionLimit: 1
    validationEnvironment: false
    publicNetworkAccess: 'Disabled'
  }
}

resource ghostTrapAppGroup 'Microsoft.DesktopVirtualization/applicationGroups@2024-04-03' = {
  name: 'ag-${namePrefix}-gt-${uniqueSuffix}'
  location: location
  tags: commonTags
  properties: {
    applicationGroupType: 'Desktop'
    hostPoolArmPath: ghostTrapHostPool.id
  }
}

resource ghostTrapWorkspace 'Microsoft.DesktopVirtualization/workspaces@2024-04-03' = {
  name: 'ws-${namePrefix}-gt-${uniqueSuffix}'
  location: location
  tags: commonTags
  properties: {
    applicationGroupReferences: [
      ghostTrapAppGroup.id
    ]
    publicNetworkAccess: 'Disabled'
  }
}

resource ghostTrapHostPoolDiagnostics 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = if (deployDedicatedWorkspace) {
  name: '${namePrefix}-gt-hp-diag'
  scope: ghostTrapHostPool
  properties: {
    workspaceId: ghostTrapLogAnalytics.id
    logs: [
      {
        category: 'Connection'
        enabled: true
      }
      {
        category: 'Error'
        enabled: true
      }
      {
        category: 'Checkpoint'
        enabled: true
      }
      {
        category: 'Management'
        enabled: true
      }
    ]
  }
}

resource ghostTrapNic 'Microsoft.Network/networkInterfaces@2023-11-01' = if (deployTrapVm) {
  name: 'nic-${namePrefix}-gt'
  location: location
  tags: commonTags
  properties: {
    networkSecurityGroup: {
      id: openNsg.id
    }
    ipConfigurations: [
      {
        name: 'ipconfig1'
        properties: {
          privateIPAllocationMethod: 'Dynamic'
          subnet: {
            id: ghostTrapVnet.properties.subnets[0].id
          }
        }
      }
    ]
  }
}

// Isolated Entra-joined trap VM with SystemAssigned identity and ZERO Azure RBAC role assignments.
resource ghostTrapVm 'Microsoft.Compute/virtualMachines@2024-07-01' = if (deployTrapVm && adminPasswordGuard) {
  name: 'vm-${namePrefix}-gt'
  location: location
  tags: commonTags
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    hardwareProfile: {
      vmSize: vmSize
    }
    osProfile: {
      computerName: take('gt${uniqueSuffix}', 15)
      adminUsername: adminUsername
      adminPassword: adminPassword
      windowsConfiguration: {
        provisionVMAgent: true
        enableAutomaticUpdates: true
      }
    }
    storageProfile: {
      imageReference: {
        publisher: 'MicrosoftWindowsDesktop'
        offer: 'windows-11'
        sku: 'win11-23h2-avd'
        version: 'latest'
      }
      osDisk: {
        name: 'osdisk-${namePrefix}-gt'
        createOption: 'FromImage'
        deleteOption: 'Detach'
        managedDisk: {
          storageAccountType: osDiskStorageAccountType
        }
      }
    }
    networkProfile: {
      networkInterfaces: [
        {
          id: ghostTrapNic.id
          properties: {
            primary: true
          }
        }
      ]
    }
  }
}

// Last-resort daily auto-shutdown backstop complementing the bounded Automation Snap-Shut timer.
resource ghostTrapAutoShutdown 'Microsoft.DevTestLab/schedules@2018-09-15' = if (deployTrapVm && adminPasswordGuard) {
  name: 'shutdown-computevm-vm-${namePrefix}-gt'
  location: location
  tags: commonTags
  properties: {
    status: 'Enabled'
    taskType: 'ComputeVmShutdownTask'
    dailyRecurrence: {
      time: autoShutdownTimeUtc
    }
    timeZoneId: 'UTC'
    notificationSettings: {
      status: 'Disabled'
    }
    targetResourceId: ghostTrapVm.id
  }
}

resource ghostTrapAadJoin 'Microsoft.Compute/virtualMachines/extensions@2024-07-01' = if (deployTrapVm && adminPasswordGuard && enableEntraJoinExtension) {
  parent: ghostTrapVm
  name: 'AADLoginForWindows'
  location: location
  tags: commonTags
  properties: {
    publisher: 'Microsoft.Azure.ActiveDirectory'
    type: 'AADLoginForWindows'
    typeHandlerVersion: '2.0'
    autoUpgradeMinorVersion: true
  }
}

resource ghostTrapAmaExtension 'Microsoft.Compute/virtualMachines/extensions@2024-07-01' = if (deployTrapVm && adminPasswordGuard && deployDedicatedWorkspace) {
  parent: ghostTrapVm
  name: 'AzureMonitorWindowsAgent'
  location: location
  tags: commonTags
  properties: {
    publisher: 'Microsoft.Azure.Monitor'
    type: 'AzureMonitorWindowsAgent'
    typeHandlerVersion: '1.0'
    autoUpgradeMinorVersion: true
    enableAutomaticUpgrade: true
  }
}

resource ghostTrapDcrAssociation 'Microsoft.Insights/dataCollectionRuleAssociations@2022-06-01' = if (deployTrapVm && adminPasswordGuard && deployDedicatedWorkspace) {
  name: '${namePrefix}-gt-dcr-assoc'
  scope: ghostTrapVm
  properties: {
    description: 'Associates the Ghost Trap VM with the isolated AMA XPath DCR (4688, 4663, 4104).'
    dataCollectionRuleId: ghostTrapDcr.id
  }
}

resource ghostTrapAvdDsc 'Microsoft.Compute/virtualMachines/extensions@2024-07-01' = if (deployTrapVm && adminPasswordGuard && enableAvdHostRegistration && avdRegTokenGuard) {
  parent: ghostTrapVm
  name: 'Microsoft.PowerShell.DSC'
  location: location
  tags: commonTags
  dependsOn: [
    ghostTrapAadJoin
  ]
  properties: {
    publisher: 'Microsoft.Powershell'
    type: 'DSC'
    typeHandlerVersion: '2.77'
    autoUpgradeMinorVersion: true
    settings: {
      modulesUrl: effectiveAvdArtifactsLocation
      configurationFunction: 'Configuration.ps1\\AddSessionHost'
      properties: {
        hostPoolName: ghostTrapHostPool.name
        aadJoin: enableEntraJoinExtension
      }
    }
    protectedSettings: {
      properties: {
        registrationInfoToken: hostPoolRegistrationToken
      }
    }
  }
}

// Dedicated Ghost Trap Automation Account for deterministic Stage 3 Snap-Shut.
resource ghostTrapAutomation 'Microsoft.Automation/automationAccounts@2023-11-01' = {
  name: 'aa-${namePrefix}-gt-${uniqueSuffix}'
  location: location
  tags: commonTags
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    sku: {
      name: 'Basic'
    }
    disableLocalAuth: true
    publicNetworkAccess: true
  }
}

resource varSnapShutEnabled 'Microsoft.Automation/automationAccounts/variables@2023-11-01' = {
  parent: ghostTrapAutomation
  name: 'SnapShutEnabled'
  properties: {
    description: 'Authoritative kill switch for Ghost Trap Stage 3 Snap-Shut (safe-off false).'
    isEncrypted: false
    value: 'false'
  }
}

resource varSnapShutMinutes 'Microsoft.Automation/automationAccounts/variables@2023-11-01' = {
  parent: ghostTrapAutomation
  name: 'SnapShutMinutes'
  properties: {
    description: 'Bounded Stage 3 Snap-Shut window in minutes (15..30).'
    isEncrypted: false
    value: string(snapShutMinutes)
  }
}

resource varTrapMode 'Microsoft.Automation/automationAccounts/variables@2023-11-01' = {
  parent: ghostTrapAutomation
  name: 'TrapMode'
  properties: {
    description: 'Configured Ghost Trap entry mode (ModeA or ModeB).'
    isEncrypted: false
    value: '"${trapMode}"'
  }
}

resource varSealNsgId 'Microsoft.Automation/automationAccounts/variables@2023-11-01' = {
  parent: ghostTrapAutomation
  name: 'SealNsgId'
  properties: {
    description: 'Canonical ARM resource ID of the Seal NSG attached during Stage 3 Snap-Shut.'
    isEncrypted: false
    value: '"${sealNsg.id}"'
  }
}

resource varHostPoolResourceId 'Microsoft.Automation/automationAccounts/variables@2023-11-01' = {
  parent: ghostTrapAutomation
  name: 'HostPoolResourceId'
  properties: {
    description: 'Canonical ARM resource ID of the Ghost Trap host pool.'
    isEncrypted: false
    value: '"${ghostTrapHostPool.id}"'
  }
}

resource varApplicationGroupResourceId 'Microsoft.Automation/automationAccounts/variables@2023-11-01' = {
  parent: ghostTrapAutomation
  name: 'ApplicationGroupResourceId'
  properties: {
    description: 'Canonical ARM resource ID of the Ghost Trap application group.'
    isEncrypted: false
    value: '"${ghostTrapAppGroup.id}"'
  }
}

resource ghostTrapRunbook 'Microsoft.Automation/automationAccounts/runbooks@2023-11-01' = {
  parent: ghostTrapAutomation
  name: 'rb-${namePrefix}-gt-snapshut'
  location: location
  tags: commonTags
  properties: {
    runbookType: 'PowerShell'
    logVerbose: false
    logProgress: false
    description: 'Deterministic Stage 3 Ghost Trap Snap-Shut runbook (ADR 0047 Gap D Tier 3).'
    draft: {}
  }
}

resource varSnapShutRunbookName 'Microsoft.Automation/automationAccounts/variables@2023-11-01' = {
  parent: ghostTrapAutomation
  name: 'SnapShutRunbookName'
  properties: {
    description: 'Runbook name scheduled for deterministic Stage 3 Ghost Trap Snap-Shut timers.'
    isEncrypted: false
    value: '"${ghostTrapRunbook.name}"'
  }
}

// Scoped scheduling role strictly limited to this Ghost Trap Automation Account.
resource ghostTrapScheduleRole 'Microsoft.Authorization/roleDefinitions@2022-04-01' = {
  name: guid(ghostTrapAutomation.id, '${namePrefix}-ghost-trap-scheduler')
  properties: {
    roleName: '${namePrefix}-ghost-trap-scheduler'
    description: 'Allows Ghost Trap Automation to schedule and inspect its own Stage 3 Snap-Shut timers.'
    type: 'CustomRole'
    permissions: [
      {
        actions: [
          'Microsoft.Automation/automationAccounts/schedules/write'
          'Microsoft.Automation/automationAccounts/schedules/delete'
          'Microsoft.Automation/automationAccounts/jobSchedules/write'
          'Microsoft.Automation/automationAccounts/jobs/read'
          'Microsoft.Automation/automationAccounts/variables/read'
        ]
        notActions: []
        dataActions: []
        notDataActions: []
      }
    ]
    assignableScopes: [
      ghostTrapAutomation.id
    ]
  }
}

resource ghostTrapScheduleAssignment 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(ghostTrapAutomation.id, 'ghost-trap-scheduler')
  scope: ghostTrapAutomation
  properties: {
    roleDefinitionId: ghostTrapScheduleRole.id
    principalId: ghostTrapAutomation.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

// Least-privilege Ghost Trap RG role: zero Entra/Graph, zero virtualMachines/delete, zero roleAssignments/write.
resource ghostTrapSnapShutRole 'Microsoft.Authorization/roleDefinitions@2022-04-01' = {
  name: guid(resourceGroup().id, '${namePrefix}-ghost-trap-snapshut')
  properties: {
    roleName: '${namePrefix}-ghost-trap-snapshut'
    description: 'Least-privilege Stage 3 Ghost Trap Snap-Shut (deallocate VM, disable startVMOnConnect, attach Seal NSG, manage tags only).'
    type: 'CustomRole'
    permissions: [
      {
        actions: [
          'Microsoft.Compute/virtualMachines/read'
          'Microsoft.Compute/virtualMachines/deallocate/action'
          'Microsoft.DesktopVirtualization/hostPools/read'
          'Microsoft.DesktopVirtualization/hostPools/write'
          'Microsoft.DesktopVirtualization/applicationGroups/read'
          'Microsoft.Network/networkInterfaces/read'
          'Microsoft.Network/networkInterfaces/write'
          'Microsoft.Network/networkSecurityGroups/join/action'
          'Microsoft.Resources/tags/read'
          'Microsoft.Resources/tags/write'
        ]
        notActions: []
        dataActions: []
        notDataActions: []
      }
    ]
    assignableScopes: [
      resourceGroup().id
    ]
  }
}

resource ghostTrapSnapShutRoleAssignment 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(resourceGroup().id, ghostTrapAutomation.id, 'ghost-trap-snapshut')
  scope: resourceGroup()
  properties: {
    roleDefinitionId: ghostTrapSnapShutRole.id
    principalId: ghostTrapAutomation.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

// Separate Application-Group-scoped role strictly limited to removing Canary user assignments.
resource ghostTrapAppGroupUnassignRole 'Microsoft.Authorization/roleDefinitions@2022-04-01' = {
  name: guid(resourceGroup().id, '${namePrefix}-ghost-trap-appgroup-unassign')
  properties: {
    roleName: '${namePrefix}-ghost-trap-appgroup-unassign'
    description: 'Read and delete Application Group RBAC assignments only during Mode A Stage 3 Snap-Shut.'
    type: 'CustomRole'
    permissions: [
      {
        actions: [
          'Microsoft.Authorization/roleAssignments/read'
          'Microsoft.Authorization/roleAssignments/delete'
        ]
        notActions: []
        dataActions: []
        notDataActions: []
      }
    ]
    assignableScopes: [
      resourceGroup().id
    ]
  }
}

resource ghostTrapAppGroupUnassignAssignment 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(ghostTrapAppGroup.id, ghostTrapAutomation.id, 'ghost-trap-appgroup-unassign')
  scope: ghostTrapAppGroup
  properties: {
    roleDefinitionId: ghostTrapAppGroupUnassignRole.id
    principalId: ghostTrapAutomation.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

// Three $0 Activity Log Alerts scoped strictly to the dedicated Ghost Trap resource group.
resource ghostTrapActivityAlerts 'Microsoft.Insights/activityLogAlerts@2020-10-01' = [
  for (op, i) in ghostTrapAlertOps: {
    name: '${namePrefix}-gt-alert-${i}'
    location: activityLogAlertLocation
    tags: commonTags
    properties: {
      enabled: true
      description: 'Detects ${op} inside the dedicated Ghost Trap resource group at $0 control-plane alert cost.'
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

var ghostTrapAlertIdList = [for (op, i) in ghostTrapAlertOps: ghostTrapActivityAlerts[i].id]

output ghostTrapVnetId string = ghostTrapVnet.id
output openNsgId string = openNsg.id
output sealNsgId string = sealNsg.id
output ghostTrapHostPoolId string = ghostTrapHostPool.id
output ghostTrapAppGroupId string = ghostTrapAppGroup.id
output ghostTrapWorkspaceId string = ghostTrapWorkspace.id
output ghostTrapLogAnalyticsWorkspaceId string = deployDedicatedWorkspace ? ghostTrapLogAnalytics.id : ''
output ghostTrapDcrId string = deployDedicatedWorkspace ? ghostTrapDcr.id : ''
output ghostTrapAutomationAccountId string = ghostTrapAutomation.id
output ghostTrapVmId string = deployTrapVm ? ghostTrapVm.id : ''
output ghostTrapNicId string = deployTrapVm ? ghostTrapNic.id : ''
output ghostTrapOsDiskId string = deployTrapVm ? resourceId('Microsoft.Compute/disks', 'osdisk-${namePrefix}-gt') : ''
output ghostTrapRunbookName string = ghostTrapRunbook.name
output ghostTrapRoleAssignmentIds array = [
  ghostTrapSnapShutRoleAssignment.id
  ghostTrapAppGroupUnassignAssignment.id
  ghostTrapScheduleAssignment.id
]
output ghostTrapRoleDefinitionIds array = [
  ghostTrapSnapShutRole.id
  ghostTrapAppGroupUnassignRole.id
  ghostTrapScheduleRole.id
]
output ghostTrapAlertIds array = ghostTrapAlertIdList
