// Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.
// Opt-in deterministic, non-LLM L1 single-host containment module (ADR 0047 Gap A).
// Deploy against a dedicated session-host resource group containing session-host VMs/NICs only.
targetScope = 'resourceGroup'

@description('Azure region for the Quarantine NSG and Automation Account.')
param location string = resourceGroup().location

@description('Prefix applied to containment resources (lowercase alphanumeric and hyphens, 3-16 chars).')
@minLength(3)
@maxLength(16)
param namePrefix string = 'avd-sec'

@description('Authoritative kill switch stored as an Automation Variable (defaults false = safe off).')
param containmentEnabled bool = false

@description('Minutes for the drain/clearing evaluation window; by default (retainQuarantineNsgOnAutoRevert = true), the quarantine NSG stays attached until human release or verified clearing.')
@minValue(5)
@maxValue(60)
param autoRevertMinutes int = 15

@description('Retain the quarantine NSG on timed auto-revert expiry unless explicit human release or verified false-positive clearing criteria are supplied (Wave 3 ADR 0047 amendment).')
param retainQuarantineNsgOnAutoRevert bool = true

@description('Explicit flag indicating IMDS NSG blocking (AzurePlatformIMDS vs literal 169.254.169.254/32) has completed Class B lab verification (AVD-T11).')
param imdsBlockLabVerified bool = false

@description('Minimum healthy available session hosts required before isolating one host.')
@minValue(1)
@maxValue(100)
param minAvailableHosts int = 1

@description('Monthly Automation Basic job-minute circuit breaker (reserves 100 of 500 free min/mo for reverts).')
@minValue(50)
@maxValue(450)
param monthlyJobMinutesBudget int = 400

@description('JSON array of resource group names in scope for L1 isolation and revert.')
param allowedResourceGroupNames array = []

@description('Canonical ARM resource ID of the target AVD host pool.')
param hostPoolResourceId string = ''

var uniqueSuffix = substring(uniqueString(subscription().subscriptionId, resourceGroup().id, namePrefix, 'containment'), 0, 8)
var quarantineNsgName = 'nsg-${namePrefix}-quarantine'
var automationAccountName = 'aa-${namePrefix}-contain-${uniqueSuffix}'
var stateAutomationAccountName = 'aa-${namePrefix}-state-${uniqueSuffix}'
var effectiveAllowedRgs = empty(allowedResourceGroupNames) ? [resourceGroup().name] : allowedResourceGroupNames

resource quarantineNsg 'Microsoft.Network/networkSecurityGroups@2023-11-01' = {
  name: quarantineNsgName
  location: location
  tags: {
    'avd-siem-role': 'containment-quarantine'
  }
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

resource containmentAutomation 'Microsoft.Automation/automationAccounts@2023-11-01' = {
  name: automationAccountName
  location: location
  tags: {
    'avd-siem-role': 'containment-automation'
  }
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

resource varContainmentEnabled 'Microsoft.Automation/automationAccounts/variables@2023-11-01' = {
  parent: containmentAutomation
  name: 'ContainmentEnabled'
  properties: {
    description: 'Authoritative kill switch for L1 single-host containment (safe-off false).'
    isEncrypted: false
    value: containmentEnabled ? 'true' : 'false'
  }
}

resource varQuarantineNsgId 'Microsoft.Automation/automationAccounts/variables@2023-11-01' = {
  parent: containmentAutomation
  name: 'QuarantineNsgId'
  properties: {
    description: 'Canonical ARM resource ID of the quarantine NSG.'
    isEncrypted: false
    value: '"${quarantineNsg.id}"'
  }
}

resource varAutoRevertMinutes 'Microsoft.Automation/automationAccounts/variables@2023-11-01' = {
  parent: containmentAutomation
  name: 'QuarantineAutoRevertMinutes'
  properties: {
    description: 'Minutes for the drain/clearing evaluation window (host stays drained until L3 re-admission; NSG retained by default when RetainQuarantineNsgOnAutoRevert is true).'
    isEncrypted: false
    value: string(autoRevertMinutes)
  }
}

resource varRetainQuarantineNsgOnAutoRevert 'Microsoft.Automation/automationAccounts/variables@2023-11-01' = {
  parent: containmentAutomation
  name: 'RetainQuarantineNsgOnAutoRevert'
  properties: {
    description: 'When true (Wave 3 default), timed auto-revert expiry retains the quarantine NSG until explicit human release or verified false-positive clearing.'
    isEncrypted: false
    value: retainQuarantineNsgOnAutoRevert ? 'true' : 'false'
  }
}

resource varImdsBlockLabVerified 'Microsoft.Automation/automationAccounts/variables@2023-11-01' = {
  parent: containmentAutomation
  name: 'ImdsBlockLabVerified'
  properties: {
    description: 'Whether IMDS NSG blocking (AzurePlatformIMDS vs literal 169.254.169.254/32) has completed Class B lab verification (AVD-T11).'
    isEncrypted: false
    value: imdsBlockLabVerified ? 'true' : 'false'
  }
}

resource varMinAvailableHosts 'Microsoft.Automation/automationAccounts/variables@2023-11-01' = {
  parent: containmentAutomation
  name: 'MinAvailableHosts'
  properties: {
    description: 'Minimum healthy available session hosts required before isolating one host.'
    isEncrypted: false
    value: string(minAvailableHosts)
  }
}

resource varMonthlyBudget 'Microsoft.Automation/automationAccounts/variables@2023-11-01' = {
  parent: containmentAutomation
  name: 'MonthlyJobMinutesBudget'
  properties: {
    description: 'Monthly Automation Basic job-minute circuit breaker.'
    isEncrypted: false
    value: string(monthlyJobMinutesBudget)
  }
}

resource varAllowedRgs 'Microsoft.Automation/automationAccounts/variables@2023-11-01' = {
  parent: containmentAutomation
  name: 'AllowedResourceGroupNames'
  properties: {
    description: 'JSON array of resource groups in scope for L1 isolation/revert.'
    isEncrypted: false
    value: string(effectiveAllowedRgs)
  }
}

resource varHostPoolId 'Microsoft.Automation/automationAccounts/variables@2023-11-01' = {
  parent: containmentAutomation
  name: 'HostPoolResourceId'
  properties: {
    description: 'Canonical ARM resource ID of the target AVD host pool.'
    isEncrypted: false
    value: '"${hostPoolResourceId}"'
  }
}

// Separate, zero-runbook state-only Automation Account holding mutable quarantine state
// outside VM tags/write and isolated from config variables (Azure Automation lacks per-variable RBAC).
resource containmentRunbook 'Microsoft.Automation/automationAccounts/runbooks@2023-11-01' = {
  parent: containmentAutomation
  name: 'rb-${namePrefix}-host-containment'
  location: location
  tags: {
    'avd-siem-role': 'containment-automation'
  }
  properties: {
    runbookType: 'PowerShell'
    logVerbose: false
    logProgress: false
    description: 'Deterministic non-LLM L1 single-host containment and auto-revert runbook (ADR 0047).'
    draft: {}
  }
}

resource varContainmentRunbookName 'Microsoft.Automation/automationAccounts/variables@2023-11-01' = {
  parent: containmentAutomation
  name: 'ContainmentRunbookName'
  properties: {
    description: 'Runbook name scheduled for one-shot auto-revert jobs.'
    isEncrypted: false
    value: '"${containmentRunbook.name}"'
  }
}

resource containmentStateAutomation 'Microsoft.Automation/automationAccounts@2023-11-01' = {
  name: stateAutomationAccountName
  location: location
  tags: {
    'avd-siem-role': 'containment-state'
  }
  properties: {
    sku: {
      name: 'Basic'
    }
    disableLocalAuth: true
    publicNetworkAccess: true
  }
}

// Least-privilege custom role scoped strictly to this dedicated session-host resource group.
// Zero Entra/Graph, Microsoft.Authorization/*, Key Vault, Storage data, or VM delete/deallocate rights.
resource containmentRole 'Microsoft.Authorization/roleDefinitions@2022-04-01' = {
  name: guid(resourceGroup().id, '${namePrefix}-l1-host-containment')
  properties: {
    roleName: '${namePrefix}-l1-host-containment'
    description: 'Least-privilege deterministic L1 single-host containment (session host drain, NIC NSG swap, VM tags, RG-scoped alert verification only).'
    type: 'CustomRole'
    permissions: [
      {
        actions: [
          'Microsoft.DesktopVirtualization/hostPools/read'
          'Microsoft.DesktopVirtualization/hostPools/sessionHosts/read'
          'Microsoft.DesktopVirtualization/hostPools/sessionHosts/write'
          'Microsoft.Network/networkInterfaces/read'
          'Microsoft.Network/networkInterfaces/write'
          'Microsoft.Network/networkSecurityGroups/join/action'
          'Microsoft.Compute/virtualMachines/read'
          'Microsoft.Resources/tags/read'
          'Microsoft.Resources/tags/write'
          'Microsoft.AlertsManagement/alerts/read'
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

resource containmentRoleAssignment 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(resourceGroup().id, containmentAutomation.id, 'l1-host-containment')
  scope: resourceGroup()
  properties: {
    roleDefinitionId: containmentRole.id
    principalId: containmentAutomation.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

// Separate scheduling-only role scoped strictly to this Automation Account (for one-shot auto-revert).
resource containmentScheduleRole 'Microsoft.Authorization/roleDefinitions@2022-04-01' = {
  name: guid(resourceGroup().id, '${namePrefix}-l1-containment-scheduler')
  properties: {
    roleName: '${namePrefix}-l1-containment-scheduler'
    description: 'Allows L1 containment runbook to read variables and register one-shot auto-revert schedules on its own Automation Account.'
    type: 'CustomRole'
    permissions: [
      {
        actions: [
          'Microsoft.Automation/automationAccounts/schedules/write'
          'Microsoft.Automation/automationAccounts/schedules/delete'
          'Microsoft.Automation/automationAccounts/jobSchedules/write'
          'Microsoft.Automation/automationAccounts/jobs/read'
          'Microsoft.Automation/automationAccounts/usages/read'
          'Microsoft.Automation/automationAccounts/variables/read'
        ]
        notActions: []
        dataActions: []
        notDataActions: []
      }
    ]
    assignableScopes: [
      containmentAutomation.id
    ]
  }
}

resource containmentScheduleAssignment 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(containmentAutomation.id, 'l1-containment-scheduler')
  scope: containmentAutomation
  properties: {
    roleDefinitionId: containmentScheduleRole.id
    principalId: containmentAutomation.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

// Separate state-only role scoped strictly to the dedicated state Automation Account.
resource containmentStateRole 'Microsoft.Authorization/roleDefinitions@2022-04-01' = {
  name: guid(resourceGroup().id, '${namePrefix}-l1-containment-state')
  properties: {
    roleName: '${namePrefix}-l1-containment-state'
    description: 'Allows L1 containment runbook to manage mutable quarantine state variables strictly inside the isolated state Automation Account.'
    type: 'CustomRole'
    permissions: [
      {
        actions: [
          'Microsoft.Automation/automationAccounts/variables/read'
          'Microsoft.Automation/automationAccounts/variables/write'
          'Microsoft.Automation/automationAccounts/variables/delete'
        ]
        notActions: []
        dataActions: []
        notDataActions: []
      }
    ]
    assignableScopes: [
      containmentStateAutomation.id
    ]
  }
}

resource containmentStateAssignment 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(containmentStateAutomation.id, containmentAutomation.id, 'l1-containment-state')
  scope: containmentStateAutomation
  properties: {
    roleDefinitionId: containmentStateRole.id
    principalId: containmentAutomation.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

output quarantineNsgId string = quarantineNsg.id
output quarantineNsgName string = quarantineNsg.name
output automationAccountId string = containmentAutomation.id
output automationAccountName string = containmentAutomation.name
output automationPrincipalId string = containmentAutomation.identity.principalId
output stateAutomationAccountId string = containmentStateAutomation.id
output stateAutomationAccountName string = containmentStateAutomation.name
output containmentRoleDefinitionId string = containmentRole.id
output containmentScheduleRoleDefinitionId string = containmentScheduleRole.id
output containmentStateRoleDefinitionId string = containmentStateRole.id
output containmentRunbookName string = containmentRunbook.name
output roleAssignmentIds array = [
  containmentRoleAssignment.id
  containmentScheduleAssignment.id
  containmentStateAssignment.id
]
output roleDefinitionIds array = [
  containmentRole.id
  containmentScheduleRole.id
  containmentStateRole.id
]
output retainQuarantineNsgOnAutoRevert bool = retainQuarantineNsgOnAutoRevert
output imdsBlockLabVerified bool = imdsBlockLabVerified
