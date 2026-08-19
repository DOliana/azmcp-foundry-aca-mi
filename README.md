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

### 1. Register the required Azure resource providers

Resource provider registration is a subscription-level operation and must be completed **before** the deployer runs `azd up`. In a governed subscription, the application deployer might not have `Microsoft.Resources/subscriptions/providers/register/action`. Ask the subscription owner or central IT team to register:

| Resource provider | Used for |
|---|---|
| `Microsoft.App` | Container Apps environment and Container App |
| `Microsoft.OperationalInsights` | Log Analytics workspace created by the template |
| `Microsoft.Insights` | Application Insights created by the template |
| `Microsoft.ManagedIdentity` | Managed identity integration |
| `Microsoft.Network` | VNet-integrated Container Apps environments |

Central IT can register them with Azure CLI:

```azurecli
az account set --subscription <subscription-id>

az provider register --namespace Microsoft.App --wait
az provider register --namespace Microsoft.OperationalInsights --wait
az provider register --namespace Microsoft.Insights --wait
az provider register --namespace Microsoft.ManagedIdentity --wait
az provider register --namespace Microsoft.Network --wait
```

Verify that every provider reports `Registered`:

```azurecli
az provider show --namespace Microsoft.App --query registrationState --output tsv
az provider show --namespace Microsoft.OperationalInsights --query registrationState --output tsv
az provider show --namespace Microsoft.Insights --query registrationState --output tsv
az provider show --namespace Microsoft.ManagedIdentity --query registrationState --output tsv
az provider show --namespace Microsoft.Network --query registrationState --output tsv
```

Do not assume that `azd` can register missing providers during deployment. If registration is blocked by policy or permissions, central IT must resolve it at the target subscription.

### 2. Prepare the deployment prerequisites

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

This connection uses the Foundry project's managed identity to authenticate to the MCP server. The MCP server then uses its own Container App managed identity for downstream Azure access.

#### Before you connect

1. Retrieve the deployment outputs:

   ```powershell
   azd env get-values
   ```

2. Record these values:

   | Output | Foundry setting |
   |---|---|
   | `CONTAINER_APP_URL` | Remote MCP server endpoint |
   | `ENTRA_APP_CLIENT_ID` | Audience |

3. Confirm that central IT assigned the server application's `Mcp.Tools.ReadWrite.All` application role to the **Foundry project managed identity**. This is an Entra app-role assignment, not Azure RBAC.
4. Confirm that the Container App identity has the Azure RBAC roles required by the enabled MCP namespaces. This is the separate downstream authorization layer.

#### Add the MCP tool

1. Open [Microsoft Foundry](https://ai.azure.com/nextgen) and select the project whose managed identity was authorized by central IT.
2. Go to **Build**, and then create or open an agent.
3. In the agent's **Tools** section, select **+ Add**.
4. Select the **Custom** tab.
5. Select **Model Context Protocol (MCP)**, and then select **Create**.
6. Enter a recognizable connection name, if prompted.
7. Configure the connection:

   | Field | Value |
   |---|---|
   | **Remote MCP Server endpoint** | The complete `CONTAINER_APP_URL`, including `https://` |
   | **Authentication** | **Microsoft Entra** |
   | **Identity** | **Project Managed Identity** |
   | **Audience** | `ENTRA_APP_CLIENT_ID` |

8. Select **Connect**.
9. Return to the agent and confirm that the MCP tool appears in its tool list.

#### Verify the connection

1. Ask the agent to list or load the available MCP tools.
2. Invoke one read-only tool against an approved test resource.
3. Verify the result in this order if the call fails:
   - A `401` or `403` from the MCP endpoint usually means the Foundry project identity is missing the Entra application role, or the token audience does not match `ENTRA_APP_CLIENT_ID`.
   - A successful connection followed by an Azure authorization error usually means the Container App identity is missing downstream Azure RBAC.
   - A connection timeout usually means Foundry cannot reach the Container App ingress because of internal networking or IP restrictions.

Do not use the Container App managed identity client ID as the audience. The audience is always the client ID of the Entra server application that protects the MCP endpoint.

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

This connection signs the user into the client application and passes that identity to the MCP server. Azure MCP Server then performs an OBO token exchange, and the user's Azure RBAC controls downstream access.

#### Before you connect

1. Retrieve the deployment outputs:

   ```powershell
   azd -C .\on-behalf-of env get-values
   ```

2. Confirm that `POST_DEPLOYMENT_ACTION_REQUIRED` is `false`, or that central IT has completed the reported federated identity credential action.
3. Obtain the following values from central IT:
   - Client application ID used by the Foundry OAuth connection
   - Client secret value for that client application
   - Full delegated scope URI exposed by the server application
   - Tenant ID
4. Confirm that:
   - The client application has permission to the server application's delegated `Mcp.Tools.ReadWrite` scope.
   - The server application has the downstream delegated API permissions required by the enabled namespaces.
   - Tenant admin consent has been granted where required.
   - The users who will run the agent have the required Azure RBAC on downstream resources.

#### Create the MCP connection

1. Open [Microsoft Foundry](https://ai.azure.com/nextgen) and select the target project.
2. Go to **Build**, and then create or open an agent.
3. In the agent's **Tools** section, select **+ Add**.
4. Select the **Custom** tab.
5. Select **Model Context Protocol (MCP)**, and then select **Create**.
6. Select **OAuth Identity Passthrough** as the authentication method.
7. Configure the connection:

| Field | Value |
|---|---|
| **Remote MCP Server endpoint** | `CONTAINER_APP_URL` |
| **Authentication** | **OAuth Identity Passthrough** |
| **Client ID** | Central-IT-provided client application ID |
| **Client secret** | Client secret value created for the client application |
| **Token URL** | `https://login.microsoftonline.com/<tenant-id>/oauth2/v2.0/token` |
| **Authorization URL** | `https://login.microsoftonline.com/<tenant-id>/oauth2/v2.0/authorize` |
| **Scope** | The exact server scope URI, commonly `api://<server-app-client-id>/Mcp.Tools.ReadWrite` |

8. Select **Connect** or **Create**. Foundry displays a generated redirect URL.
9. Copy the redirect URL exactly; do not replace it with the Container App URL.

#### Register the Foundry redirect URL

This action generally requires the central Entra application owner:

1. Open the client application registration in the Azure portal.
2. Go to **Authentication**.
3. Under the **Web** platform, add the redirect URL generated by Foundry.
4. Save the application registration.
5. Return to Foundry and retry or complete the connection.
6. Sign in when prompted using a user who is allowed to use the client application and has the required downstream Azure RBAC.

The exact redirect URL is not known until Foundry creates the connection. Treat initial connection creation and redirect registration as a two-phase process.

#### Verify identity pass-through

1. Ask the agent to list or load the available MCP tools.
2. Invoke one read-only tool against a resource the signed-in user can access.
3. Test with a second user who has different Azure RBAC and confirm that the results follow that user's permissions.
4. Verify failures in this order:
   - A sign-in or consent error indicates a client application, redirect URI, delegated permission, or admin-consent problem.
   - An MCP `401` or `403` indicates the inbound scope, issuer, or audience does not match the server application.
   - An OBO exchange error indicates a missing or incorrect federated identity credential or missing downstream delegated API consent.
   - A downstream Azure authorization error indicates the signed-in user lacks Azure RBAC on the requested resource.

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
