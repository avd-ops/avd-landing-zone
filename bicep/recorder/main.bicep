// =====================================================================
// Run store for the run recorder (build/specs/run-recorder-spec.md section 6.3)
// Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.
// SUPERSEDED (ADR 0066): Superseded for benchmark and FederalAVD lab runs by avd-benchmark/infra/guard/.
//
// Durable log storage for one subscription, set up once by
// scripts/ops/Initialize-AvdRunStore.ps1 and reused by every recorded run.
// Its own resource group, outside every landing zone, so a landing zone's
// cleanup never touches it. Nothing here deletes data: the lifecycle rule
// only moves run folders to cheaper tiers (spec R9).
//
// Deployed at SUBSCRIPTION scope. Not part of main.bicep.
// =====================================================================

targetScope = 'subscription'

metadata name = 'AVD landing zone run store'
metadata description = 'Storage account for recorded runs, with Entra-only access and tiering that never deletes.'

@description('Region for the run store.')
param location string = deployment().location

@description('Resource group for the run store, independent of any landing zone name prefix.')
param resourceGroupName string = 'avdlz-runs-rg'

@description('Storage account name (Initialize-AvdRunStore.ps1 derives it from the subscription).')
@minLength(3)
@maxLength(24)
param storageAccountName string

@description('Object ID of the operator who records runs: Storage Blob Data Contributor on this account only.')
param operatorPrincipalId string

@description('Principal type of the operator.')
@allowed([
  'User'
  'Group'
  'ServicePrincipal'
])
param operatorPrincipalType string = 'User'

@description('What teardown does with a run folder by default: Keep (default), Ask or Delete (only after a verified copy).')
@allowed([
  'Keep'
  'Ask'
  'Delete'
])
param teardownLogs string = 'Keep'

@description('The operator\'s private companion repository (owner/repo) for copies, or empty.')
param privateRepo string = ''

@description('Send the subscription Activity Log to the run store, so it outlives the 90 days Azure keeps it.')
param exportActivityLog bool = true

@description('Deadline teardown for sandbox batches (decision 0021): the runbook\'s raw URL at a commit SHA or a v* tag. Empty = no deadline teardown.')
param deadlineRunbookUri string = ''

@description('Optional principal ID of the detached runner identity (id-avdlz-runner) granted least-privilege non-deleting blob access on active run/batch prefixes.')
param runnerPrincipalId string = ''

@description('Extra tags merged onto the resource group and the storage account.')
param tags object = {}

var storeTags = union(tags, {
  'avdlz-component': 'recorder'
  'avdlz-teardown-logs': teardownLogs
  'avdlz-private-repo': empty(privateRepo) ? 'none' : privateRepo
})

resource rg 'Microsoft.Resources/resourceGroups@2024-03-01' = {
  name: resourceGroupName
  location: location
  tags: storeTags
}

module store 'store.bicep' = {
  name: 'avdlz-runs-store'
  scope: rg
  params: {
    location: location
    storageAccountName: storageAccountName
    operatorPrincipalId: operatorPrincipalId
    operatorPrincipalType: operatorPrincipalType
    tags: storeTags
  }
}

// Deadline teardown (decision 0021): an Automation account that tears down a batch group whose
// runner is gone. Its identity may read resource groups, delete them and deallocate VMs, nothing
// else, at subscription scope (a landing zone's groups don't exist until it deploys); the runbook
// only acts on rg-<prefix>-<env>-* and never on this resource group.
var hasDeadline = !empty(deadlineRunbookUri)

module deadline 'deadline.bicep' = if (hasDeadline) {
  name: 'avdlz-runs-deadline'
  scope: rg
  params: {
    location: location
    tags: storeTags
    storageAccountName: store.outputs.storageAccountName
    runbookUri: deadlineRunbookUri
  }
}

resource deadlineRole 'Microsoft.Authorization/roleDefinitions@2022-04-01' = if (hasDeadline) {
  name: guid(subscription().id, 'avdlz-sandbox-deadline')
  properties: {
    roleName: 'AVD sandbox deadline teardown (${take(uniqueString(subscription().id), 8)})'
    description: 'Reads and deletes resource groups and deallocates VMs: the deadline teardown of sandbox batch groups (avd-landing-zone decision 0021).'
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

resource deadlineAccess 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (hasDeadline) {
  name: guid(subscription().id, 'avdlz-sandbox-deadline', 'assignment')
  properties: {
    roleDefinitionId: deadlineRole.id
    principalId: deadline!.outputs.principalId
    principalType: 'ServicePrincipal'
  }
}

// Activity Log categories that matter for a run: writes, deletes and their failures.
resource activityLog 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = if (exportActivityLog) {
  name: 'avdlz-runs-activity'
  properties: {
    storageAccountId: store.outputs.storageAccountId
    logs: [
      { category: 'Administrative', enabled: true }
      { category: 'Policy', enabled: true }
      { category: 'ResourceHealth', enabled: true }
      { category: 'ServiceHealth', enabled: true }
    ]
  }
}

var hasRunner = !empty(runnerPrincipalId)

// Least-privilege blob role for the detached runner on the central run store: read/write/add only,
// zero blob-delete permission and zero storage-account control-plane permissions.
resource runnerBlobRole 'Microsoft.Authorization/roleDefinitions@2022-04-01' = if (hasRunner) {
  name: guid(subscription().id, 'avdlz-runner-runstore-blob')
  properties: {
    roleName: 'AVD detached runner run-store access (${take(uniqueString(subscription().id), 8)})'
    description: 'Reads, writes, and appends blobs in the central run store without delete or control-plane access.'
    type: 'CustomRole'
    permissions: [
      {
        actions: []
        notActions: []
        dataActions: [
          'Microsoft.Storage/storageAccounts/blobServices/containers/blobs/read'
          'Microsoft.Storage/storageAccounts/blobServices/containers/blobs/write'
          'Microsoft.Storage/storageAccounts/blobServices/containers/blobs/add/action'
        ]
        notDataActions: []
      }
    ]
    assignableScopes: [
      subscription().id
    ]
  }
}

resource runnerBlobAccess 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (hasRunner) {
  name: guid(subscription().id, 'avdlz-runner-runstore-blob', runnerPrincipalId)
  properties: {
    roleDefinitionId: runnerBlobRole.id
    principalId: runnerPrincipalId
    principalType: 'ServicePrincipal'
    conditionVersion: '2.0'
    condition: '((!(ActionMatches{\'Microsoft.Storage/storageAccounts/blobServices/containers/blobs/write\'}) AND !(ActionMatches{\'Microsoft.Storage/storageAccounts/blobServices/containers/blobs/add/action\'})) OR (@Resource[Microsoft.Storage/storageAccounts/blobServices/containers:name] StringEquals \'runs\' OR @Resource[Microsoft.Storage/storageAccounts/blobServices/containers:name] StringEquals \'detached-logs\' OR (@Resource[Microsoft.Storage/storageAccounts/blobServices/containers:name] StringEquals \'records\' AND @Resource[Microsoft.Storage/storageAccounts/blobServices/containers/blobs:path] StringNotLike \'probe/*\' AND @Resource[Microsoft.Storage/storageAccounts/blobServices/containers/blobs:path] StringNotLike \'*/approval.json\' AND @Resource[Microsoft.Storage/storageAccounts/blobServices/containers/blobs:path] StringNotEquals \'approval.json\')))'
  }
}

var costManagementReaderRoleId = '72fafb9e-0641-4937-9268-a91bfd8191a3'

// Allows Start-AvdSpendRun inside ACI to include central run-store subscription costs in MTD cap checks.
resource runnerCostReader 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (hasRunner) {
  name: guid(subscription().id, 'avdlz-runner-cost-reader', runnerPrincipalId)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', costManagementReaderRoleId)
    principalId: runnerPrincipalId
    principalType: 'ServicePrincipal'
  }
}

output resourceGroupName string = rg.name
output storageAccountName string = store.outputs.storageAccountName
output storageAccountId string = store.outputs.storageAccountId
output blobEndpoint string = store.outputs.blobEndpoint
output deadlineAutomationAccount string = hasDeadline ? deadline!.outputs.automationAccountName : ''
output deadlinePrincipalId string = hasDeadline ? deadline!.outputs.principalId : ''
