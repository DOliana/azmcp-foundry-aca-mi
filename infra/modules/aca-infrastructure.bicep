@description('Location for newly created resources')
param location string

@description('Azure Container App name')
param containerAppName string

@description('Container Apps environment name when a new environment is created')
param environmentName string

@description('Existing Container Apps environment resource ID. Leave empty to create one.')
param existingEnvironmentResourceId string = ''

@description('Infrastructure subnet resource ID for a newly created Container Apps environment')
param infrastructureSubnetResourceId string = ''

@description('Whether a newly created Container Apps environment is internal')
param internalEnvironment bool = false

@description('Whether a newly created Container Apps environment is zone redundant')
param zoneRedundant bool = false

@description('Whether the Container App ingress is externally reachable')
param externalIngress bool = true

@description('Ingress IP security restrictions')
param ipSecurityRestrictions array = []

@description('Azure tenant ID used to validate incoming tokens')
param azureAdTenantId string

@description('Client ID of the centrally provisioned Entra server application')
param azureAdClientId string

@description('Entra login endpoint for the target cloud')
param azureAdInstance string

@description('Token exchange scope requested by the system-assigned managed identity')
param tokenExchangeScope string = 'api://AzureADTokenExchange/.default'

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

@description('Application Insights connection string, or empty to disable application telemetry')
param appInsightsConnectionString string = ''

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

var createsEnvironment = empty(existingEnvironmentResourceId)
var validatedInfrastructureSubnetResourceId = !createsEnvironment || !internalEnvironment || !empty(infrastructureSubnetResourceId)
  ? infrastructureSubnetResourceId
  : fail('infrastructureSubnetResourceId is required when creating an internal Container Apps environment.')
var validatedNamespaces = allNamespaces || length(namespaces) > 0
  ? namespaces
  : fail('At least one namespace is required when allNamespaces is false.')
var validatedMinReplicas = minReplicas <= maxReplicas
  ? minReplicas
  : fail('minReplicas cannot be greater than maxReplicas.')

var readOnlyArgs = readOnly ? [
  '--read-only'
] : []
var namespaceArgs = [for ns in (allNamespaces ? [] : validatedNamespaces): [
  '--namespace'
  ns
]]
var serverArgs = flatten(concat([
  [
    '--transport'
    'http'
    '--outgoing-auth-strategy'
    'UseOnBehalfOf'
    '--mode'
    'all'
  ]
  readOnlyArgs
], namespaceArgs))

var oboEnvironment = [
  {
    name: 'AzureAd__ClientCredentials__0__SourceType'
    value: 'SignedAssertionFromManagedIdentity'
  }
  {
    name: 'AzureAd__ClientCredentials__0__TokenExchangeUrl'
    value: tokenExchangeScope
  }
]

resource containerAppsEnvironment 'Microsoft.App/managedEnvironments@2024-03-01' = if (createsEnvironment) {
  name: environmentName
  location: location
  tags: tags
  properties: {
    zoneRedundant: zoneRedundant
    vnetConfiguration: !empty(validatedInfrastructureSubnetResourceId) ? {
      infrastructureSubnetId: validatedInfrastructureSubnetResourceId
      internal: internalEnvironment
    } : null
  }
}

var containerAppsEnvironmentId = createsEnvironment
  ? containerAppsEnvironment.id
  : existingEnvironmentResourceId

resource containerApp 'Microsoft.App/containerApps@2024-03-01' = {
  name: containerAppName
  location: location
  tags: union(tags, {
    product: 'azmcp'
    authenticationModel: 'on-behalf-of'
  })
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    managedEnvironmentId: containerAppsEnvironmentId
    configuration: {
      activeRevisionsMode: 'Single'
      ingress: {
        external: externalIngress
        targetPort: 8080
        allowInsecure: false
        transport: 'http'
        ipSecurityRestrictions: ipSecurityRestrictions
        traffic: [
          {
            weight: 100
            latestRevision: true
          }
        ]
      }
    }
    template: {
      containers: [
        {
          image: containerImage
          name: containerAppName
          command: []
          args: serverArgs
          resources: {
            cpu: json(cpuCores)
            memory: memorySize
          }
          env: concat([
            {
              name: 'ASPNETCORE_ENVIRONMENT'
              value: 'Production'
            }
            {
              name: 'ASPNETCORE_URLS'
              value: 'http://+:8080'
            }
            {
              name: 'AZURE_MCP_COLLECT_TELEMETRY'
              value: string(azureMcpCollectTelemetry)
            }
            {
              name: 'AzureAd__Instance'
              value: azureAdInstance
            }
            {
              name: 'AzureAd__TenantId'
              value: azureAdTenantId
            }
            {
              name: 'AzureAd__ClientId'
              value: azureAdClientId
            }
            {
              name: 'AZURE_LOG_LEVEL'
              value: azureLogLevel
            }
            // ACA terminates TLS at ingress and forwards HTTP only inside the app boundary.
            {
              name: 'AZURE_MCP_DANGEROUSLY_DISABLE_HTTPS_REDIRECTION'
              value: 'true'
            }
            // Preserve the original HTTPS scheme in protected-resource metadata behind the ACA proxy.
            {
              name: 'AZURE_MCP_DANGEROUSLY_ENABLE_FORWARDED_HEADERS'
              value: 'true'
            }
          ], oboEnvironment, !empty(appInsightsConnectionString) ? [
            {
              name: 'APPLICATIONINSIGHTS_CONNECTION_STRING'
              value: appInsightsConnectionString
            }
          ] : [])
        }
      ]
      scale: {
        minReplicas: validatedMinReplicas
        maxReplicas: maxReplicas
        rules: [
          {
            name: 'http-scaler'
            http: {
              metadata: {
                concurrentRequests: '100'
              }
            }
          }
        ]
      }
    }
  }
}

output containerAppResourceId string = containerApp.id
output containerAppUrl string = 'https://${containerApp.properties.configuration.ingress.fqdn}'
output containerAppName string = containerApp.name
output containerAppEnvironmentId string = containerAppsEnvironmentId
output managedIdentityPrincipalId string = containerApp.identity.principalId
