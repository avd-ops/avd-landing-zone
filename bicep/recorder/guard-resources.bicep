// =====================================================================
// Guard resources (guard.bicep in this folder): approvals store, detached runner identity,
// and Layer 4 guard stop Automation account.
// Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.
// SUPERSEDED (ADR 0066): Superseded for benchmark and FederalAVD lab runs by avd-benchmark/infra/guard/.
// =====================================================================

param location string
param storageAccountName string
param operatorPrincipalId string
param operatorPrincipalType string
param guardRunbookUri string
param tags object

// Built-in roles (public, well-known GUIDs).
var blobDataContributor = 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'
var blobDataReader = '2a2b9908-6ea1-4ae2-8e65-a410df84e7d1'

resource runnerIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: 'id-avdlz-runner'
  location: location
  tags: tags
}

resource sa 'Microsoft.Storage/storageAccounts@2023-05-01' = {
  name: storageAccountName
  location: location
  tags: tags
  kind: 'StorageV2'
  sku: {
    name: 'Standard_LRS'
  }
  properties: {
    accessTier: 'Hot'
    allowSharedKeyAccess: false
    allowBlobPublicAccess: false
    minimumTlsVersion: 'TLS1_2'
    supportsHttpsTrafficOnly: true
    defaultToOAuthAuthentication: true
    publicNetworkAccess: 'Enabled'
  }
}

resource blob 'Microsoft.Storage/storageAccounts/blobServices@2023-05-01' = {
  parent: sa
  name: 'default'
  properties: {
    deleteRetentionPolicy: {
      enabled: true
      days: 14
    }
    containerDeleteRetentionPolicy: {
      enabled: true
      days: 14
    }
    isVersioningEnabled: false
  }
}

resource approvals 'Microsoft.Storage/storageAccounts/blobServices/containers@2023-05-01' = {
  parent: blob
  name: 'approvals'
  properties: {
    publicAccess: 'None'
  }
}

resource operatorApprovalsAccess 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(approvals.id, operatorPrincipalId, blobDataContributor)
  scope: approvals
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', blobDataContributor)
    principalId: operatorPrincipalId
    principalType: operatorPrincipalType
  }
}

// Detached runner reads approval.json only; cannot write approvals, gates, holds, or probe canaries.
resource runnerApprovalsReader 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(approvals.id, runnerIdentity.id, blobDataReader)
  scope: approvals
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', blobDataReader)
    principalId: runnerIdentity.properties.principalId
    principalType: 'ServicePrincipal'
  }
}

resource automation 'Microsoft.Automation/automationAccounts@2023-11-01' = {
  name: 'aa-avdlz-guard'
  location: location
  tags: tags
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    sku: {
      name: 'Basic'
    }
    disableLocalAuth: true
    encryption: {
      keySource: 'Microsoft.Automation'
    }
  }
}

resource guardRunbook 'Microsoft.Automation/automationAccounts/runbooks@2023-11-01' = {
  parent: automation
  name: 'Invoke-AvdDetachedGuardStop'
  location: location
  tags: tags
  properties: {
    runbookType: 'PowerShell'
    description: 'Layer 4 hard stop for detached ACI container groups, isolated in the guard subscription.'
    logProgress: false
    logVerbose: false
    publishContentLink: {
      uri: guardRunbookUri
    }
  }
}

output storageAccountName string = sa.name
output storageAccountId string = sa.id
output runnerIdentityId string = runnerIdentity.id
output runnerPrincipalId string = runnerIdentity.properties.principalId
output runnerClientId string = runnerIdentity.properties.clientId
output guardAutomationAccount string = automation.name
output guardPrincipalId string = automation.identity.principalId
