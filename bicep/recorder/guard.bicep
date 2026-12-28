// =====================================================================
// Guard scope for detached sandbox runs
// Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.
// SUPERSEDED (ADR 0066): Superseded for benchmark and FederalAVD lab runs by avd-benchmark/infra/guard/.
//
// Deployed at SUBSCRIPTION scope in the dedicated non-batchable plumbing/guard subscription.
// Holds the detached runner identity (id-avdlz-runner), the approvals store (approvals
// container, Storage Blob Data Reader only for the runner), and aa-avdlz-guard (Layer 4).
// =====================================================================

targetScope = 'subscription'

metadata name = 'AVD detached sandbox guard scope'
metadata description = 'Isolated guard resource group for detached sandbox runner identity, approvals store, and Layer 4 stop runbook.'

@description('Region for the guard scope.')
param location string = deployment().location

@description('Guard resource group name.')
param resourceGroupName string = 'rg-avdlz-guard'

@description('Guard approvals storage account name.')
@minLength(3)
@maxLength(24)
param storageAccountName string

@description('Object ID of the operator who approves batches, runs gates, and clears holds.')
param operatorPrincipalId string

@description('Principal type of the operator.')
@allowed([
  'User'
  'Group'
  'ServicePrincipal'
])
param operatorPrincipalType string = 'User'

@description('Pinned raw GitHub URL of scripts/automation/Invoke-AvdDetachedGuardStop.ps1.')
param guardRunbookUri string

@description('Extra tags merged onto the guard resource group and resources.')
param tags object = {}

var guardTags = union(tags, {
  'avdlz-component': 'detached-guard'
  standing: 'true'
})

resource rg 'Microsoft.Resources/resourceGroups@2024-03-01' = {
  name: resourceGroupName
  location: location
  tags: guardTags
}

module guard 'guard-resources.bicep' = {
  name: 'avdlz-detached-guard'
  scope: rg
  params: {
    location: location
    storageAccountName: storageAccountName
    operatorPrincipalId: operatorPrincipalId
    operatorPrincipalType: operatorPrincipalType
    guardRunbookUri: guardRunbookUri
    tags: guardTags
  }
}

output resourceGroupName string = rg.name
output storageAccountName string = guard.outputs.storageAccountName
output storageAccountId string = guard.outputs.storageAccountId
output runnerIdentityId string = guard.outputs.runnerIdentityId
output runnerPrincipalId string = guard.outputs.runnerPrincipalId
output runnerClientId string = guard.outputs.runnerClientId
output guardAutomationAccount string = guard.outputs.guardAutomationAccount
output guardPrincipalId string = guard.outputs.guardPrincipalId
