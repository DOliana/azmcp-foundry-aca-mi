@description('Location for newly created resources')
param location string = resourceGroup().location

@description('Azure tenant ID')
param tenantId string = tenant().tenantId

@description('Client ID of the centrally provisioned Entra server application')
param entraServerClientId string

@description('Azure Container App name')
param containerAppName string = 'azure-mcp-server-obo'

@description('Container Apps environment name when creating an environment')
param containerAppsEnvironmentName string = '${containerAppName}-env'

@description('Existing Container Apps environment resource ID. Leave empty to create one.')
param existingContainerAppsEnvironmentResourceId string = ''

@description('Infrastructure subnet resource ID for a newly created Container Apps environment')
param infrastructureSubnetResourceId string = ''

@description('Whether a newly created Container Apps environment is internal')
param internalContainerAppsEnvironment bool = false

@description('Whether a newly created Container Apps environment is zone redundant')
param zoneRedundant bool = false

@description('Whether the Container App ingress is externally reachable')
param externalIngress bool = true

@description('Ingress IP security restrictions')
param ipSecurityRestrictions array = []

@description('SystemAssigned or UserAssigned')
@allowed([
  'SystemAssigned'
  'UserAssigned'
])
param managedIdentityType string = 'UserAssigned'

@description('Resource ID of a centrally supplied user-assigned managed identity')
param userAssignedManagedIdentityResourceId string = ''

@description('Client ID of a centrally supplied user-assigned managed identity')
param userAssignedManagedIdentityClientId string = ''

@description('Principal ID of a centrally supplied user-assigned managed identity')
param userAssignedManagedIdentityPrincipalId string = ''

@description('Managed identity token exchange audience. Leave empty to derive it from the target Azure cloud.')
param tokenExchangeAudienceOverride string = ''

@description('Azure MCP namespaces to enable when allNamespaces is false')
param namespaces array = [
  'storage'
]

@description('Enable all Azure MCP namespaces')
param allNamespaces bool = false

@description('Keep Azure MCP tools read-only')
param readOnly bool = true

@description('Azure MCP Server container image')
param containerImage string = 'mcr.microsoft.com/azure-sdk/azure-mcp:latest'

@description('Number of CPU cores allocated to the container')
param cpuCores string = '0.25'

@description('Amount of memory allocated to the container')
param memorySize string = '0.5Gi'

@description('Minimum number of replicas')
@minValue(0)
param minReplicas int = 1

@description('Maximum number of replicas')
@minValue(1)
param maxReplicas int = 3

@description('Application Insights connection string. Use DISABLED to disable, provide an existing value, or leave empty to create monitoring resources.')
param appInsightsConnectionString string = ''

@description('Application Insights name when creating a component')
param applicationInsightsName string = '${containerAppName}-insights'

@description('Existing Log Analytics workspace resource ID. Leave empty to create one.')
param existingLogAnalyticsWorkspaceResourceId string = ''

@description('Log Analytics workspace name when creating one')
param logAnalyticsWorkspaceName string = '${containerAppName}-logs'

@description('Log Analytics retention in days')
param logAnalyticsRetentionInDays int = 30

@description('Azure MCP telemetry opt-in')
param azureMcpCollectTelemetry bool = false

@description('Azure MCP log level')
@allowed([
  'Trace'
  'Debug'
  'Information'
  'Warning'
  'Error'
  'Critical'
  'None'
])
param azureLogLevel string = 'Information'

@description('Tags applied to created resources')
param tags object = {}

var usesSystemAssignedIdentity = managedIdentityType == 'SystemAssigned'
var tokenExchangeAudience = !empty(tokenExchangeAudienceOverride)
  ? tokenExchangeAudienceOverride
  : environment().name == 'AzureUSGovernment'
    ? 'api://AzureADTokenExchangeUSGov'
    : environment().name == 'AzureChinaCloud'
      ? 'api://AzureADTokenExchangeChina'
      : 'api://AzureADTokenExchange'
var federatedCredentialIssuer = '${environment().authentication.loginEndpoint}${tenantId}/v2.0'

module monitoring '../modules/application-insights.bicep' = {
  name: 'monitoring-deployment'
  params: {
    location: location
    appInsightsConnectionString: appInsightsConnectionString
    applicationInsightsName: applicationInsightsName
    existingLogAnalyticsWorkspaceResourceId: existingLogAnalyticsWorkspaceResourceId
    logAnalyticsWorkspaceName: logAnalyticsWorkspaceName
    logAnalyticsRetentionInDays: logAnalyticsRetentionInDays
    tags: tags
  }
}

module acaInfrastructure '../modules/aca-infrastructure.bicep' = {
  name: 'obo-aca-deployment'
  params: {
    location: location
    containerAppName: containerAppName
    environmentName: containerAppsEnvironmentName
    existingEnvironmentResourceId: existingContainerAppsEnvironmentResourceId
    infrastructureSubnetResourceId: infrastructureSubnetResourceId
    internalEnvironment: internalContainerAppsEnvironment
    zoneRedundant: zoneRedundant
    externalIngress: externalIngress
    ipSecurityRestrictions: ipSecurityRestrictions
    managedIdentityType: managedIdentityType
    userAssignedManagedIdentityResourceId: userAssignedManagedIdentityResourceId
    userAssignedManagedIdentityClientId: userAssignedManagedIdentityClientId
    userAssignedManagedIdentityPrincipalId: userAssignedManagedIdentityPrincipalId
    outgoingAuthStrategy: 'UseOnBehalfOf'
    azureAdTenantId: tenantId
    azureAdClientId: entraServerClientId
    azureAdInstance: environment().authentication.loginEndpoint
    tokenExchangeAudience: tokenExchangeAudience
    namespaces: namespaces
    allNamespaces: allNamespaces
    readOnly: readOnly
    containerImage: containerImage
    cpuCores: cpuCores
    memorySize: memorySize
    minReplicas: minReplicas
    maxReplicas: maxReplicas
    appInsightsConnectionString: monitoring.outputs.connectionString
    azureMcpCollectTelemetry: azureMcpCollectTelemetry
    azureLogLevel: azureLogLevel
    tags: tags
  }
}

output AUTHENTICATION_MODEL string = 'OnBehalfOf'
output AZURE_TENANT_ID string = tenantId
output AZURE_SUBSCRIPTION_ID string = subscription().subscriptionId
output AZURE_RESOURCE_GROUP string = resourceGroup().name
output AZURE_LOCATION string = location
output ENTRA_APP_SERVER_CLIENT_ID string = entraServerClientId
output CONTAINER_APP_URL string = acaInfrastructure.outputs.containerAppUrl
output CONTAINER_APP_NAME string = acaInfrastructure.outputs.containerAppName
output CONTAINER_APP_PRINCIPAL_ID string = acaInfrastructure.outputs.managedIdentityPrincipalId
output CONTAINER_APP_MANAGED_IDENTITY_CLIENT_ID string = acaInfrastructure.outputs.managedIdentityClientId
output AZURE_CONTAINER_APP_ENVIRONMENT_ID string = acaInfrastructure.outputs.containerAppEnvironmentId
output APPLICATION_INSIGHTS_NAME string = monitoring.outputs.applicationInsightsName
output LOG_ANALYTICS_WORKSPACE_RESOURCE_ID string = monitoring.outputs.logAnalyticsWorkspaceResourceId
output FEDERATED_CREDENTIAL_ISSUER string = federatedCredentialIssuer
output FEDERATED_CREDENTIAL_SUBJECT string = acaInfrastructure.outputs.managedIdentityPrincipalId
output FEDERATED_CREDENTIAL_AUDIENCE string = tokenExchangeAudience
output POST_DEPLOYMENT_ACTION_REQUIRED bool = usesSystemAssignedIdentity
output POST_DEPLOYMENT_ACTION string = usesSystemAssignedIdentity
  ? 'Central IT must add a federated identity credential to the Entra server application using FEDERATED_CREDENTIAL_ISSUER, FEDERATED_CREDENTIAL_SUBJECT, and FEDERATED_CREDENTIAL_AUDIENCE before OBO token exchange can succeed.'
  : 'Confirm central IT configured the supplied user-assigned identity as a federated credential on the Entra server application and granted admin consent for all downstream delegated API permissions.'
