@description('Location for newly created monitoring resources')
param location string

@description('Application Insights connection string. Use DISABLED to disable telemetry, provide a value to reuse an existing component, or leave empty to create one.')
param appInsightsConnectionString string = ''

@description('Application Insights name when creating a component')
param applicationInsightsName string

@description('Existing Log Analytics workspace resource ID. Leave empty to create one with Application Insights.')
param existingLogAnalyticsWorkspaceResourceId string = ''

@description('Log Analytics workspace name when creating one')
param logAnalyticsWorkspaceName string

@description('Log Analytics retention in days')
@minValue(30)
@maxValue(730)
param logAnalyticsRetentionInDays int = 30

@description('Tags applied to created monitoring resources')
param tags object = {}

var isDisabled = toUpper(appInsightsConnectionString) == 'DISABLED'
var shouldCreateApplicationInsights = empty(appInsightsConnectionString)
var shouldCreateWorkspace = shouldCreateApplicationInsights && empty(existingLogAnalyticsWorkspaceResourceId)

resource logAnalyticsWorkspace 'Microsoft.OperationalInsights/workspaces@2022-10-01' = if (shouldCreateWorkspace) {
  name: logAnalyticsWorkspaceName
  location: location
  tags: tags
  properties: {
    sku: {
      name: 'PerGB2018'
    }
    retentionInDays: logAnalyticsRetentionInDays
  }
}

var logAnalyticsWorkspaceResourceId = shouldCreateWorkspace
  ? logAnalyticsWorkspace.id
  : existingLogAnalyticsWorkspaceResourceId

resource applicationInsights 'Microsoft.Insights/components@2020-02-02' = if (shouldCreateApplicationInsights) {
  name: applicationInsightsName
  location: location
  tags: tags
  kind: 'web'
  properties: {
    Application_Type: 'web'
    WorkspaceResourceId: logAnalyticsWorkspaceResourceId
  }
}

output connectionString string = shouldCreateApplicationInsights
  ? (applicationInsights.?properties.ConnectionString ?? '')
  : (isDisabled ? '' : appInsightsConnectionString)
output applicationInsightsName string = shouldCreateApplicationInsights ? applicationInsights.name : ''
output logAnalyticsWorkspaceResourceId string = logAnalyticsWorkspaceResourceId
