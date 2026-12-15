// Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.
targetScope = 'resourceGroup'

@description('Location for global Alert Processing Rules.')
param globalLocation string = 'global'

@description('Prefix applied to workload bridge resources.')
@minLength(2)
@maxLength(12)
param namePrefix string = 'avd'

@description('Action Group resource ID on the platform-management paging stamp receiving workload alerts (ag-paging-webhook).')
param pagingWebhookActionGroupId string

@description('Action Group resource ID on the platform-management paging stamp receiving workload budget-stop triggers (ag-paging-budget-stop).')
param pagingBudgetStopActionGroupId string

@description('Fallback free Action Group resource ID preserved for Sev0/Sev1 on workload budget halt.')
param pagingFallbackFreeActionGroupId string

@description('Monthly workload paging-hook stop budget cap in USD.')
param workloadBudgetStopAmount int = 2

@description('Monthly budget start date in YYYY-MM-01T00:00:00Z UTC format.')
param budgetStartDate string

@description('Optional resource tags.')
param tags object = {}

var baseTags = union(tags, {
  workload: 'avd-alert-paging-bridge'
  'managed-by': 'bicep'
})

// Disabled until ag-paging-budget-stop enables it on breach; keeps workload alerts cleanly detached.
resource aprWorkloadHalt 'Microsoft.AlertsManagement/actionRules@2021-08-08' = {
  name: 'apr-${namePrefix}-workload-budget-halt'
  location: globalLocation
  tags: baseTags
  properties: {
    enabled: false
    description: 'Suppresses workload paging webhook action groups when workload budget threshold trips.'
    scopes: [
      resourceGroup().id
    ]
    actions: [
      {
        actionType: 'RemoveAllActionGroups'
      }
    ]
  }
}

resource aprWorkloadFallback 'Microsoft.AlertsManagement/actionRules@2021-08-08' = {
  name: 'apr-${namePrefix}-workload-budget-halt-fallback'
  location: globalLocation
  tags: baseTags
  properties: {
    enabled: false
    description: 'Preserves free Sev0/Sev1 fallback delivery for onboarded workload RG.'
    scopes: [
      resourceGroup().id
    ]
    conditions: [
      {
        field: 'Severity'
        operator: 'Equals'
        values: [
          'Sev0'
          'Sev1'
        ]
      }
    ]
    actions: [
      {
        actionType: 'AddActionGroups'
        actionGroupIds: [
          pagingFallbackFreeActionGroupId
        ]
      }
    ]
  }
}

// Routes Sev0-Sev2 alerts in this workload RG to the central platform-management paging webhook.
resource aprWorkloadRoute 'Microsoft.AlertsManagement/actionRules@2021-08-08' = {
  name: 'apr-${namePrefix}-route-to-paging'
  location: globalLocation
  tags: baseTags
  properties: {
    enabled: true
    description: 'Routes workload RG Sev0-Sev2 alerts to platform-management ag-paging-webhook.'
    scopes: [
      resourceGroup().id
    ]
    conditions: [
      {
        field: 'Severity'
        operator: 'Equals'
        values: [
          'Sev0'
          'Sev1'
          'Sev2'
        ]
      }
    ]
    actions: [
      {
        actionType: 'AddActionGroups'
        actionGroupIds: [
          pagingWebhookActionGroupId
        ]
      }
    ]
  }
}

resource workloadBudgetStop 'Microsoft.Consumption/budgets@2023-11-01' = {
  name: 'budget-${namePrefix}-workload-paging-stop'
  properties: {
    category: 'Cost'
    amount: workloadBudgetStopAmount
    timeGrain: 'Monthly'
    timePeriod: {
      startDate: budgetStartDate
    }
    notifications: {
      Actual_GreaterThan_100_Percent: {
        enabled: true
        operator: 'GreaterThan'
        threshold: 100
        thresholdType: 'Actual'
        contactEmails: []
        contactGroups: [
          pagingBudgetStopActionGroupId
        ]
      }
    }
  }
}

output workloadRouteAprId string = aprWorkloadRoute.id
output workloadBudgetId string = workloadBudgetStop.id
