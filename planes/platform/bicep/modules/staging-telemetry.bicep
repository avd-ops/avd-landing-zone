// Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.
targetScope = 'resourceGroup'

@description('Location for the isolated temporary staging Log Analytics and Application Insights resources.')
param location string = resourceGroup().location

@description('Short lowercase prefix for staging telemetry resources (2-12 alphanumeric/hyphen chars).')
@minLength(2)
@maxLength(12)
param namePrefix string = 'avd'

@description('Log Analytics daily cap in GB/day as a numeric string (>= 0.05; keeps Proving Check telemetry isolated).')
param stagingDailyQuotaGb string = '0.1'

@description('Monthly budget cap in USD for the isolated staging RG (default $10.00/mo during Proving Checks 1b/2/4/5).')
param stagingBudgetAmount int = 10

@description('Monthly budget start date in YYYY-MM-01T00:00:00Z UTC format.')
param budgetStartDate string

@description('Action Group resource ID receiving $10/mo staging budget warning alerts.')
param budgetWarnActionGroupId string

@description('Optional resource tags.')
param tags object = {}

var suffix = substring(uniqueString(subscription().subscriptionId, resourceGroup().id, namePrefix), 0, 6)
var baseTags = union(tags, {
  workload: 'avd-alert-paging-staging'
  'managed-by': 'bicep'
})

resource stagingLaw 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: 'law-${namePrefix}-pg-stg-${suffix}'
  location: location
  tags: baseTags
  properties: {
    sku: {
      name: 'PerGB2018'
    }
    retentionInDays: 30
    workspaceCapping: {
      dailyQuotaGb: json(stagingDailyQuotaGb)
    }
    publicNetworkAccessForIngestion: 'Enabled'
    publicNetworkAccessForQuery: 'Enabled'
  }
}

resource stagingAi 'Microsoft.Insights/components@2020-02-02' = {
  name: 'appi-${namePrefix}-pg-stg-${suffix}'
  location: location
  kind: 'web'
  tags: baseTags
  properties: {
    Application_Type: 'web'
    WorkspaceResourceId: stagingLaw.id
    RetentionInDays: 30
    DisableIpMasking: false
  }
}

resource stagingBudget 'Microsoft.Consumption/budgets@2023-11-01' = {
  name: 'budget-${namePrefix}-paging-staging'
  properties: {
    category: 'Cost'
    amount: stagingBudgetAmount
    timeGrain: 'Monthly'
    timePeriod: {
      startDate: budgetStartDate
    }
    notifications: {
      Actual_GreaterThan_80_Percent: {
        enabled: true
        operator: 'GreaterThan'
        threshold: 80
        thresholdType: 'Actual'
        contactEmails: []
        contactGroups: [
          budgetWarnActionGroupId
        ]
      }
      Actual_GreaterThan_100_Percent: {
        enabled: true
        operator: 'GreaterThan'
        threshold: 100
        thresholdType: 'Actual'
        contactEmails: []
        contactGroups: [
          budgetWarnActionGroupId
        ]
      }
    }
  }
}

output workspaceId string = stagingLaw.id
output appInsightsId string = stagingAi.id
output appInsightsConnectionString string = stagingAi.properties.ConnectionString
