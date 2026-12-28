// =====================================================================
// Target sandbox RBAC for detached runs
// Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.
// SUPERSEDED (ADR 0066): Superseded for benchmark and FederalAVD lab runs by avd-benchmark/infra/guard/.
//
// Deployed at SUBSCRIPTION scope in each batchable sandbox subscription.
// Grants id-avdlz-runner Contributor + conditioned RBAC Administrator (cannot self-assign or
// assign excluded roles), grants aa-avdlz-guard stop-only rights on ACI container groups, and
// optionally grants central aa-avdlz-runs cross-subscription deadline teardown rights.
// =====================================================================

targetScope = 'subscription'

metadata name = 'AVD detached sandbox target RBAC'
metadata description = 'Target-subscription RBAC bindings for guard-hosted runner, Layer 4 stop, and cross-subscription Layer 3 deadline teardown.'

@description('Principal (object) ID of id-avdlz-runner in the guard subscription.')
param runnerPrincipalId string

@description('Principal (object) ID of aa-avdlz-guard SystemAssigned identity in the guard subscription.')
param guardPrincipalId string

@description('Optional principal (object) ID of central aa-avdlz-runs SystemAssigned identity when the run store is in the plumbing subscription.')
param deadlinePrincipalId string = ''

var contributorRoleId = 'b24988ac-6180-42a0-ab88-20f7382dd24c'
var rbacAdminRoleId = 'f58310d9-a9f6-439a-9e8d-f62e7b41a168'

// Matches contracts/runner-assignable-roles.json (storage blob data roles, Automation roles, and Contributor excluded).
var assignableRoleGuids = '082f0a83-3be5-4ba1-904c-961cca79b387, 40c5ff49-9181-41f8-ae61-143b0e78555e, 1d18fff3-a72a-46b5-b4a9-0b38a3cd7e63, 4a9ae827-6dc8-4573-8ac7-8239d42aa03f, acdd72a7-3385-48ef-bd42-f606fba81ae7, 9980e02c-c2be-4d73-94e8-173b1dc7cf3c, fb879df8-f326-4884-b1cf-06f3ad86be52, 1c0163c0-47e6-4577-8991-ea5c82e286e4, 4633458b-17de-408a-b874-0445c86b69e6, 0c867c2a-1d8c-454a-a3db-ab2ea1bdc8bb, a7264617-510b-434b-a828-9731dc254ea7'

var rbacCondition = '((!(ActionMatches{\'Microsoft.Authorization/roleAssignments/write\'})) OR (@Request[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {${assignableRoleGuids}} AND @Request[Microsoft.Authorization/roleAssignments:PrincipalType] ForAnyOfAnyValues:StringEqualsIgnoreCase {\'User\', \'Group\', \'ServicePrincipal\'} AND @Request[Microsoft.Authorization/roleAssignments:PrincipalId] ForAnyOfAllValues:GuidNotEquals {${runnerPrincipalId}})) AND ((!(ActionMatches{\'Microsoft.Authorization/roleAssignments/delete\'})) OR (@Resource[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {${assignableRoleGuids}} AND @Resource[Microsoft.Authorization/roleAssignments:PrincipalType] ForAnyOfAnyValues:StringEqualsIgnoreCase {\'User\', \'Group\', \'ServicePrincipal\'} AND @Resource[Microsoft.Authorization/roleAssignments:PrincipalId] ForAnyOfAllValues:GuidNotEquals {${runnerPrincipalId}}))'

resource runnerContributor 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(subscription().id, 'avdlz-runner-contributor', runnerPrincipalId)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', contributorRoleId)
    principalId: runnerPrincipalId
    principalType: 'ServicePrincipal'
  }
}

resource runnerRbacAdmin 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(subscription().id, 'avdlz-runner-rbac-admin', runnerPrincipalId)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', rbacAdminRoleId)
    principalId: runnerPrincipalId
    principalType: 'ServicePrincipal'
    conditionVersion: '2.0'
    condition: rbacCondition
  }
}

resource guardStopRole 'Microsoft.Authorization/roleDefinitions@2022-04-01' = {
  name: guid(subscription().id, 'avdlz-detached-guard-stop')
  properties: {
    roleName: 'AVD detached runner guard stop (${take(uniqueString(subscription().id), 8)})'
    description: 'Reads and stops ACI container groups for Layer 4 hard stop without delete access.'
    type: 'CustomRole'
    permissions: [
      {
        actions: [
          'Microsoft.ContainerInstance/containerGroups/read'
          'Microsoft.ContainerInstance/containerGroups/stop/action'
        ]
        notActions: []
      }
    ]
    assignableScopes: [
      subscription().id
    ]
  }
}

resource guardStopAccess 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(subscription().id, 'avdlz-detached-guard-stop', guardPrincipalId)
  properties: {
    roleDefinitionId: guardStopRole.id
    principalId: guardPrincipalId
    principalType: 'ServicePrincipal'
  }
}

var hasCrossSubDeadline = !empty(deadlinePrincipalId)

resource crossSubDeadlineRole 'Microsoft.Authorization/roleDefinitions@2022-04-01' = if (hasCrossSubDeadline) {
  name: guid(subscription().id, 'avdlz-sandbox-deadline-target')
  properties: {
    roleName: 'AVD sandbox cross-sub deadline teardown (${take(uniqueString(subscription().id), 8)})'
    description: 'Reads and deletes resource groups and deallocates VMs from central aa-avdlz-runs.'
    type: 'CustomRole'
    permissions: [
      {
        actions: [
          'Microsoft.Resources/subscriptions/resourceGroups/read'
          'Microsoft.Resources/subscriptions/resourceGroups/delete'
          'Microsoft.Compute/virtualMachines/read'
          'Microsoft.Compute/virtualMachines/deallocate/action'
        ]
        notActions: []
      }
    ]
    assignableScopes: [
      subscription().id
    ]
  }
}

resource crossSubDeadlineAccess 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (hasCrossSubDeadline) {
  name: guid(subscription().id, 'avdlz-sandbox-deadline-target', deadlinePrincipalId)
  properties: {
    roleDefinitionId: crossSubDeadlineRole.id
    principalId: deadlinePrincipalId
    principalType: 'ServicePrincipal'
  }
}
