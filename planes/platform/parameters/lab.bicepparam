// Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.
using '../bicep/main.bicep'

param cloudProfile = 'commercial'
param resourceGroupName = 'rg-avd-paging-lab'
param namePrefix = 'avd'
param storageReplicationType = 'LRS'
param storageNetworkDefaultAction = 'Allow'
param alwaysReadyHttpInstances = 0
param chatChannelType = 'ntfy'
param allowedSubscriptionIds = [
  '00000000-0000-0000-0000-000000000001'
]
param intakeEntraClientId = '00000000-0000-0000-0000-000000000011'
param intakeEntraSpObjectId = '00000000-0000-0000-0000-000000000012'
param ackEntraClientId = '00000000-0000-0000-0000-000000000013'
param guardEntraClientId = '00000000-0000-0000-0000-000000000014'
param guardEntraSpObjectId = '00000000-0000-0000-0000-000000000015'
param azureMonitorAllowedAppIds = [
  '00000000-0000-0000-0000-000000000021'
]
param fallbackEmailAddresses = [
  'oncall@example.com'
]
param budgetWarnAmount = 1
param budgetStopAmount = 2
param budgetStartDate = '2026-12-01T00:00:00Z'
param enableStagingTelemetry = false
param enableStagingBudget = false
