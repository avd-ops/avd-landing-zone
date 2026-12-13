using '../bicep/main.bicep'

param costProfile = 'lab'
param cloudProfile = 'commercial'
param namePrefix = 'avd-sec-nz'
param enableSentinel = false
param enableNearZeroSiem = true
param siemResourceGroupName = 'rg-avd-sec-nz-lab'
param dailyQuotaGb = '0.05'
param workspaceRetentionDays = 31
param enableColdLake = true
param enableRawLogsContainer = false
param exportActivityToBlob = true
param enableCompactedParquetContainer = false
param enableActivityLogAlerts = true
