# Governed Azure MCP Server on Azure Container Apps

This template deploys Azure MCP Server to Azure Container Apps without creating Microsoft Entra applications, granting tenant consent, or assigning Azure roles. It is intended for governed enterprise environments where the deployer can create application resources but central IT owns identity and authorization.

The server always requires Entra bearer tokens on incoming requests, uses HTTPS-only ingress, and enables read-only tools by default.

## Choose an authentication model

| Model | Entry point | Downstream Azure identity | Best fit |
|---|---|---|---|
| Managed identity | `infra/main.bicep` | Container App system- or user-assigned managed identity | Shared service identity with centrally controlled Azure RBAC |
| Identity pass-through (OBO) | `infra/on-behalf-of/main.bicep` | Signed-in user | Per-user authorization and audit trail |

The two models are intentionally separate deployments. Switching models changes the Entra configuration and security boundary and should be reviewed as a new deployment.

## What the template creates

- Azure Container App running Azure MCP Server
- Container Apps environment, unless an existing environment resource ID is supplied
- Log Analytics workspace and Application Insights, unless existing monitoring is supplied or telemetry is disabled
- System-assigned identity when selected

The template does **not** create:

- Entra app registrations or service principals
- Entra scopes, app roles, federated identity credentials, client secrets, or redirect URIs
- Admin consent
- Azure RBAC or Entra app-role assignments
- User-assigned managed identities
- VNets, subnets, private DNS, custom domains, or certificates

## Prerequisites

- Azure Developer CLI (`azd`) and Azure CLI
- Contributor-level permission for the target resource group, plus permission to attach any supplied user-assigned identity and use any supplied subnet
- Central-IT-provided Entra and identity configuration for the selected model
- The Azure MCP namespaces to enable and the corresponding permission design

## Common central-IT inputs

| Value | Required when | Description |
|---|---|---|
| Tenant ID | Always | Tenant that issues and validates tokens |
| Entra server application client ID | Always | Audience used by Azure MCP Server inbound authentication |
| User-assigned identity resource ID, client ID, and principal ID | `managedIdentityType=UserAssigned` | Existing identity attached to the Container App |
| Container Apps environment resource ID | Reusing platform environment | Existing environment in the same Azure region |
| Infrastructure subnet resource ID | Creating a VNet-integrated environment | Delegated subnet supplied by the network team |
| Log Analytics workspace resource ID | Reusing monitoring | Workspace used by newly created Application Insights |
| Application Insights connection string | Reusing Application Insights | Existing telemetry destination |
| Ingress policy and allowed CIDRs | Restricted public ingress | Values for `externalIngress` and `ipSecurityRestrictions` |
| Required tags and approved image reference | When mandated by policy | Supplied through `tags` and `containerImage` |

## Managed identity deployment

In this model, every Azure MCP tool call uses the Container App's managed identity. All clients share that identity's downstream permissions.

### Central-IT prerequisites

1. Create an Entra server application that represents the MCP API.
2. Configure an application role such as `Mcp.Tools.ReadWrite.All`.
3. Create its service principal.
4. Assign the application role to each authorized application identity, such as the Microsoft Foundry project managed identity.
5. If using a user-assigned managed identity, grant it the Azure roles required by every enabled MCP namespace and operation.

For the default read-only `storage` namespace, typical roles are:

- **Reader** for storage account control-plane metadata
- **Storage Blob Data Reader** for blob data

These roles are only examples. Enabling additional namespaces or disabling read-only mode changes the required roles. Use the [Azure MCP command reference](https://github.com/microsoft/mcp/blob/main/servers/Azure.Mcp.Server/docs/azmcp-commands.md) to build a least-privilege role matrix.

### Deploy with a system-assigned identity

```powershell
azd env set ENTRA_SERVER_CLIENT_ID <server-app-client-id>
azd env set MANAGED_IDENTITY_TYPE SystemAssigned
azd up
azd env get-values
```

The deployment succeeds before downstream roles are assigned. `POST_DEPLOYMENT_ACTION_REQUIRED` is `true`, and `CONTAINER_APP_PRINCIPAL_ID` identifies the principal central IT must authorize. MCP requests can authenticate to the server, but downstream tools fail until the required Azure RBAC assignments exist.

### Deploy with a user-assigned identity

```powershell
azd env set ENTRA_SERVER_CLIENT_ID <server-app-client-id>
azd env set MANAGED_IDENTITY_TYPE UserAssigned
azd env set USER_ASSIGNED_MANAGED_IDENTITY_RESOURCE_ID <identity-resource-id>
azd env set USER_ASSIGNED_MANAGED_IDENTITY_CLIENT_ID <identity-client-id>
azd env set USER_ASSIGNED_MANAGED_IDENTITY_PRINCIPAL_ID <identity-principal-id>
azd up
```

Central IT should grant the identity's roles before deployment. The deployer also needs permission to assign the identity to the Container App.

### Connect Microsoft Foundry

Use the values from `azd env get-values`:

1. Add a custom **Model Context Protocol** tool.
2. Set the endpoint to `CONTAINER_APP_URL`.
3. Select **Microsoft Entra** and **Project Managed Identity**.
4. Set the audience to `ENTRA_APP_CLIENT_ID`.

The Foundry project identity must already have the Entra application role assigned.

## Identity pass-through deployment

The OBO deployment uses `UseOnBehalfOf`. The server exchanges the inbound user token for downstream Azure tokens, so each user's Azure RBAC determines which resources and operations are available.

The hosting managed identity is only the confidential credential for token exchange. Do not grant it downstream resource roles unless it has a separate operational need.

### Central-IT prerequisites

1. Create a server app registration that exposes the delegated `Mcp.Tools.ReadWrite` scope.
2. Add delegated downstream API permissions required by enabled namespaces. The default storage scenario commonly needs:
   - Azure Service Management `user_impersonation`
   - Azure Storage `user_impersonation`
3. Grant tenant admin consent for those delegated permissions.
4. Create a client app registration for Foundry, Copilot Studio, or another OAuth client.
5. Add the server's `Mcp.Tools.ReadWrite` delegated permission to the client, pre-authorize it where policy permits, and grant admin consent.
6. Create the client credential and register the client redirect URI required by the consuming platform.
7. Configure a federated identity credential on the server app for the Container App managed identity.

### Deploy with a user-assigned identity

This is the recommended OBO sequence because central IT can configure the federated identity credential before deployment.

The credential values are:

| Federated credential field | Value |
|---|---|
| Issuer | `<cloud-login-endpoint>/<tenant-id>/v2.0` |
| Subject | User-assigned identity principal/object ID |
| Audience | `api://AzureADTokenExchange`, `api://AzureADTokenExchangeUSGov`, or `api://AzureADTokenExchangeChina` |

```powershell
azd -C .\on-behalf-of env set ENTRA_SERVER_CLIENT_ID <server-app-client-id>
azd -C .\on-behalf-of env set MANAGED_IDENTITY_TYPE UserAssigned
azd -C .\on-behalf-of env set USER_ASSIGNED_MANAGED_IDENTITY_RESOURCE_ID <identity-resource-id>
azd -C .\on-behalf-of env set USER_ASSIGNED_MANAGED_IDENTITY_CLIENT_ID <identity-client-id>
azd -C .\on-behalf-of env set USER_ASSIGNED_MANAGED_IDENTITY_PRINCIPAL_ID <identity-principal-id>
azd -C .\on-behalf-of up
```

### Deploy with a system-assigned identity

```powershell
azd -C .\on-behalf-of env set ENTRA_SERVER_CLIENT_ID <server-app-client-id>
azd -C .\on-behalf-of env set MANAGED_IDENTITY_TYPE SystemAssigned
azd -C .\on-behalf-of up
azd -C .\on-behalf-of env get-values
```

A system-assigned identity does not exist until the Container App is created. The deployment therefore outputs:

- `FEDERATED_CREDENTIAL_ISSUER`
- `FEDERATED_CREDENTIAL_SUBJECT`
- `FEDERATED_CREDENTIAL_AUDIENCE`
- `POST_DEPLOYMENT_ACTION_REQUIRED=true`

Central IT must add that federated identity credential to the server app before OBO token exchange works.

### Connect Foundry with OAuth identity pass-through

Configure the Foundry MCP connection with:

| Field | Value |
|---|---|
| Endpoint | `CONTAINER_APP_URL` |
| Authentication | OAuth Identity Passthrough |
| Client ID | Central-IT-provided client app ID |
| Client secret | Client credential created by central IT |
| Token URL | `https://login.microsoftonline.com/<tenant-id>/oauth2/v2.0/token` |
| Authorization URL | `https://login.microsoftonline.com/<tenant-id>/oauth2/v2.0/authorize` |
| Scope | `api://<server-app-client-id>/Mcp.Tools.ReadWrite` |

After Foundry creates the connection, central IT must add the generated redirect URL to the client app registration.

## Enterprise platform configuration

Both entry points expose the same platform controls.

### Reuse a Container Apps environment

Set `existingContainerAppsEnvironmentResourceId`. The Container App location must match the existing environment. New-environment networking parameters are ignored.

### Create a VNet-integrated environment

Set:

- `infrastructureSubnetResourceId`
- `internalContainerAppsEnvironment=true` for an internal environment
- `zoneRedundant=true` when the subnet and region support it

The subnet must already exist and meet Azure Container Apps delegation and sizing requirements.

### Restrict ingress

- `externalIngress=false` creates internal Container App ingress.
- `ipSecurityRestrictions` accepts Container Apps ingress restriction objects containing `name`, `ipAddressRange`, `action`, and optional `description`.
- Plain HTTP is always disabled.

Example Bicep parameter value:

```bicep
ipSecurityRestrictions: [
  {
    name: 'corporate-egress'
    ipAddressRange: '203.0.113.0/24'
    action: 'Allow'
    description: 'Corporate outbound range'
  }
]
```

### Monitoring

| Configuration | Result |
|---|---|
| Empty `appInsightsConnectionString` | Create Application Insights and either create or reuse Log Analytics |
| Existing connection string | Send application telemetry to the existing component |
| `DISABLED` | Do not configure Application Insights |

`azureMcpCollectTelemetry` is a separate Azure MCP product telemetry opt-in and defaults to `false`.

### Names, tags, image, and sizing

Use the Bicep parameters to set:

- `containerAppName`, `containerAppsEnvironmentName`, `applicationInsightsName`, and `logAnalyticsWorkspaceName`
- `tags`
- `containerImage`
- `cpuCores`, `memorySize`, `minReplicas`, and `maxReplicas`
- `namespaces`, `allNamespaces`, and `readOnly`

For complex arrays and objects, deploy the Bicep entry point directly with a reviewed parameter file:

```powershell
az deployment group create `
  --resource-group <resource-group> `
  --template-file .\infra\main.bicep `
  --parameters .\path\to\managed-identity.parameters.json
```

Use `.\infra\on-behalf-of\main.bicep` for OBO.

## Readiness checks

After deployment:

1. Run `azd env get-values`, or the OBO equivalent with `-C .\on-behalf-of`.
2. Confirm `POST_DEPLOYMENT_ACTION_REQUIRED`.
3. Complete any reported RBAC or federated credential action.
4. Confirm the authorized client can obtain a token for the server application's audience/scope.
5. Connect the client and list MCP tools.
6. Invoke one read-only tool against an approved test resource.
7. Verify unauthorized users, applications, resources, and operations are rejected.

## Troubleshooting

- **401/403 from the MCP endpoint:** Check token issuer, audience, app role, or delegated scope.
- **Managed identity tool calls fail:** Check `CONTAINER_APP_PRINCIPAL_ID` and downstream Azure RBAC.
- **OBO token exchange fails:** Check the federated credential issuer, subject, audience, downstream delegated permissions, and admin consent.
- **User can connect but cannot access a resource in OBO mode:** Grant the user the required Azure RBAC role; do not grant the hosting identity.
- **Container App cannot attach a user-assigned identity or subnet:** The deployer lacks the required `assign/action` or network join permission.
- **Existing Container Apps environment deployment fails:** Verify region compatibility and the supplied resource ID.

## Clean up

```powershell
azd down
```

For OBO:

```powershell
azd -C .\on-behalf-of down
```

Cleanup removes resources created by the selected deployment. It does not remove centrally provisioned identities, Entra applications, permissions, role assignments, networks, or reused monitoring resources.
