# Azure MCP Server PoC

## Summary

This project deploys Azure MCP Server to Azure Container Apps and uses Microsoft Entra on-behalf-of (OBO) authentication. Every downstream Azure call is authorized as the signed-in user, so the user's Azure RBAC determines what the MCP tools can access.

The initial PoC enables only the Azure MCP `storage` namespace and keeps all tools read-only. The MCP server can therefore access only storage accounts through the enabled tools; it does not expose tools for other Azure resource types. Each user must still have the required Azure RBAC and data-plane roles on the target storage resources.

The deployment creates a public HTTPS Container App, a Container Apps environment, a system-assigned managed identity, and basic Application Insights and Log Analytics monitoring. The system-assigned identity is used only to authenticate the MCP server during token exchange. Do not grant it downstream Azure roles.

The deployment does not register resource providers, create or modify Entra applications, grant consent, create federated credentials, or assign Azure RBAC. Central IT must perform those operations. Deployment is intentionally two-phase: `azd up` creates the system-assigned identity, then central IT adds that identity as a federated credential on the MCP server application.

For protocol and customer-architecture detail, see [Authentication](../docs_Authentication.md) and [Authentication architecture](../docs_Authentication_Architecture.md).

## Optional parameters

The defaults are suitable for the public-networking PoC. Set an azd value with `azd env set <NAME> <VALUE>` before `azd up`.

| azd value | Default | Change when |
| --- | --- | --- |
| `CONTAINER_APP_NAME` | `azure-mcp-server` | A different resource name is required. |
| `CONTAINER_APPS_ENVIRONMENT_NAME` | `azure-mcp-server-env` | A different new environment name is required. |
| `CONTAINER_APPS_ENVIRONMENT_RESOURCE_ID` | Empty | Reusing an existing Container Apps environment. |
| `CONTAINER_APPS_INFRASTRUCTURE_SUBNET_RESOURCE_ID` | Empty | Creating a VNet-integrated environment. |
| `INTERNAL_CONTAINER_APPS_ENVIRONMENT` | `false` | The new environment must have internal ingress. A subnet is also required. |
| `ZONE_REDUNDANT` | `false` | The selected region and subnet support zone redundancy. |
| `EXTERNAL_INGRESS` | `true` | The Container App must not expose public ingress. |
| `APPLICATION_INSIGHTS_CONNECTION_STRING` | Empty | Reusing Application Insights, or set `DISABLED` to omit application telemetry. |
| `LOG_ANALYTICS_WORKSPACE_RESOURCE_ID` | Empty | Reusing an existing Log Analytics workspace when creating Application Insights. |
| `APPLICATION_INSIGHTS_NAME` | `azure-mcp-server-insights` | A different new component name is required. |
| `LOG_ANALYTICS_WORKSPACE_NAME` | `azure-mcp-server-logs` | A different new workspace name is required. |
| `LOG_ANALYTICS_RETENTION_IN_DAYS` | `30` | A longer retention period is required. |
| `READ_ONLY` | `true` | Approved write-capable MCP tools are required. |
| `ALL_NAMESPACES` | `false` | Every Azure MCP namespace has been explicitly approved. |
| `CONTAINER_IMAGE` | `mcr.microsoft.com/azure-sdk/azure-mcp:latest` | Using an approved version or digest. Pin this for production. |
| `CPU_CORES` / `MEMORY_SIZE` | `0.25` / `0.5Gi` | The workload needs different container resources. |
| `MIN_REPLICAS` / `MAX_REPLICAS` | `1` / `3` | The workload needs different scale limits. |
| `AZURE_MCP_COLLECT_TELEMETRY` | `false` | Azure MCP product telemetry is approved. |
| `AZURE_LOG_LEVEL` | `Information` | More or less runtime detail is needed. |
| `TOKEN_EXCHANGE_AUDIENCE_OVERRIDE` | Cloud default | Central IT requires a nonstandard token-exchange audience. |

Complex array and object parameters such as `namespaces`, `ipSecurityRestrictions`, and `tags` are available in [infra/main.bicep](infra/main.bicep) and should be supplied through a reviewed Bicep parameter file.

## Deployment steps

1. **Central IT: register the required resource providers.**

   For the default PoC:

   ```azurecli
   az provider register --namespace Microsoft.App --wait
   az provider register --namespace Microsoft.OperationalInsights --wait
   az provider register --namespace Microsoft.Insights --wait
   ```

   Register `Microsoft.Network` only when VNet integration is selected.

   **Why:** provider registration is a subscription-level operation. The deployer does not have `Microsoft.Resources/subscriptions/providers/register/action`, so `azd up` currently stops with `MissingSubscriptionRegistration` until the subscription owner completes this step.

2. **Central IT: prepare the OBO application registrations.**

   In **Microsoft Entra admin center > Identity > Applications > App registrations**, configure two application registrations. These are separate from the Container App's managed identity.

   **MCP server application registration**

   1. Under **Authentication**, set **Supported account types** to **Accounts in this organizational directory only**. In the app manifest, confirm `api.requestedAccessTokenVersion` is `2`.
   2. Under **Expose an API**, set the **Application ID URI** to `api://<server-client-id>`, where `<server-client-id>` is this registration's **Application (client) ID**.
   3. On the same page, add a delegated scope with:
      - Scope name: `Mcp.Tools.ReadWrite`
      - Who can consent: `Admins only`
      - Admin consent display name: `Azure MCP Tools ReadWrite`
      - Admin consent description: `Permission to invoke Azure MCP tools on behalf of the signed-in user`
      - State: `Enabled`
      - Full scope: `api://<server-client-id>/Mcp.Tools.ReadWrite`
   4. Under **API permissions > Add a permission > APIs my organization uses**, add the delegated downstream permissions used by the enabled MCP tools. For the default storage PoC, these commonly include (**needs to be adapted for desired uses**):
      - **Azure Service Management** > **Delegated permissions** > `user_impersonation`
      - **Azure Storage** > **Delegated permissions** > `user_impersonation`
   5. Under **API permissions**, select **Grant admin consent for your organization** after the permission list has been reviewed.

   Do not create a client secret for this application. Step 6 adds the Container App system-assigned identity as its federated credential after deployment.

   **Gateway or interactive client application registration**

   > **First PoC:** The caller is a Foundry agent connected directly to the MCP server; there is no separate gateway in this path. Here, the "client application registration" means a dedicated Entra OAuth client app supplied when configuring **Custom OAuth Identity Passthrough** for the MCP tool in Foundry. It is not the Foundry project or agent managed identity, because managed-identity authentication does not preserve the signed-in user's identity for OBO.

   1. Open the existing registration used by the approved gateway/client. Under **API permissions > Add a permission > My APIs**, select the MCP server application.
   2. Select **Delegated permissions**, choose `Mcp.Tools.ReadWrite`, and add the permission. Do not select an application permission.
   3. Under **API permissions**, grant tenant admin consent.
   4. Back on the MCP server registration, optionally use **Expose an API > Authorized client applications** to preauthorize this gateway/client **Application (client) ID** for `Mcp.Tools.ReadWrite`. This suppresses user consent prompts but does not replace tenant admin consent or token validation.
   5. Configure the gateway/client's redirect URI, sign-in flow, and credential on its own registration according to the gateway design. Those credentials belong to the gateway and are not supplied to this deployment.

   **Handoff to the deployer**

   Provide only the MCP server application's **Application (client) ID** as `ENTRA_SERVER_CLIENT_ID`. Do not provide its **Object ID**, the gateway client ID, or any secret.

   **Why:** the deployment protects the MCP endpoint with an existing Entra application but cannot create app registrations or grant tenant consent. The server client ID is required before ARM can validate the deployment.

3. **Deployer: verify provider registration.**

   ```powershell
   'Microsoft.App', 'Microsoft.OperationalInsights', 'Microsoft.Insights' |
     ForEach-Object { az provider show --namespace $_ --query "{provider:namespace,state:registrationState}" --output table }
   ```

   Continue only when every provider used by the selected options reports `Registered`.

   **Why:** this distinguishes a subscription prerequisite failure from a Bicep or application failure before another deployment attempt.

4. **Deployer: configure the azd environment and deploy.**

   From this directory:

   ```powershell
   azd auth login
   azd env set ENTRA_SERVER_CLIENT_ID <server-application-client-id>
   azd up
   ```

   Apply any values from the optional-parameters table before `azd up`.

   **Why:** `azd` supplies the target subscription, location, and centrally created server application ID to Bicep. It creates the Azure resources and the Container App's system-assigned identity, but it does not modify Entra.

5. **Deployer: return the federation values to central IT.**

   ```powershell
   azd env get-values
   ```

   Send these non-secret outputs through the approved handoff channel:

   - `FEDERATED_CREDENTIAL_ISSUER`
   - `FEDERATED_CREDENTIAL_SUBJECT`
   - `FEDERATED_CREDENTIAL_AUDIENCE`
   - `ENTRA_APP_SERVER_CLIENT_ID`

   **Why:** a system-assigned identity does not exist until the Container App is deployed. Its principal ID is therefore available only after `azd up`.

6. **Central IT: add the system-assigned federated credential.**

   Create a federated identity credential on the MCP server application using the exact issuer, subject, and audience emitted by the deployment. The subject is the Container App system-assigned identity's principal ID.

   Example credential document for Azure CLI or Microsoft Graph:

   ```json
   {
     "name": "azure-mcp-container-app",
     "issuer": "<FEDERATED_CREDENTIAL_ISSUER>",
     "subject": "<FEDERATED_CREDENTIAL_SUBJECT>",
     "audiences": ["<FEDERATED_CREDENTIAL_AUDIENCE>"]
   }
   ```

   ```azurecli
   az ad app federated-credential create \
     --id <server-application-object-id> \
     --parameters credential.json
   ```

   **Why:** Microsoft.Identity.Web omits `ManagedIdentityClientId` and selects the system-assigned identity for the confidential client assertion. The Entra portal's managed-identity picker exposes only user-assigned identities, so use Azure CLI or Microsoft Graph for this system-assigned credential.

7. **Gateway team: configure the delegated MCP connection.**

   The gateway must send an Entra access token with:

   - Audience `api://<server-client-id>`.
   - Scope `Mcp.Tools.ReadWrite`.
   - The signed-in user's delegated identity.

   Do not forward a PingFederate token, Cognito token, ID token, session token, or application-only token to Azure MCP.

   **Why:** Entra OBO accepts an access token intended for the MCP middle tier. The enterprise gateway-to-Entra identity bridge remains an end-to-end PoC dependency even after infrastructure deployment succeeds.

8. **Test team: verify identity pass-through.**

   Invoke a read-only storage tool as an authorized user, then repeat as a user with different Azure RBAC. Confirm that results and downstream `403` responses follow each user's permissions. Confirm that the Container App system-assigned identity has no downstream resource roles.

   **Why:** this proves that OBO preserves the user identity and that the server does not silently fall back to its hosting identity.

## Configure the MCP tool in a Foundry agent

This PoC uses **OAuth Identity Passthrough** so the Foundry agent calls the MCP server as the signed-in user. Do not select managed-identity authentication for this connection.

1. Collect the deployment values:

   ```powershell
   azd env get-values
   ```

   You need `CONTAINER_APP_URL`, `AZURE_TENANT_ID`, and `ENTRA_APP_SERVER_CLIENT_ID`. Also obtain the dedicated Foundry OAuth client application's **Application (client) ID** and client secret from Central IT.

2. In the [Microsoft Foundry portal](https://ai.azure.com/nextgen), open the project, select **Build**, and create or open an agent.
3. In the agent's **Tools** section, select **+ Add > Custom > Model Context Protocol (MCP) > Create**.
4. Configure the connection:

   | Field | Value |
   | --- | --- |
   | **Name** | A unique name such as `enterprise-azure-mcp` |
   | **Remote MCP Server endpoint** | `CONTAINER_APP_URL` |
   | **Authentication** | `OAuth Identity Passthrough` |
   | **Client ID** | Foundry OAuth client application's **Application (client) ID** |
   | **Client secret** | Secret value from the Foundry OAuth client application |
   | **Auth URL** | `https://login.microsoftonline.com/<AZURE_TENANT_ID>/oauth2/v2.0/authorize` |
   | **Token URL** | `https://login.microsoftonline.com/<AZURE_TENANT_ID>/oauth2/v2.0/token` |
   | **Refresh URL** | `https://login.microsoftonline.com/<AZURE_TENANT_ID>/oauth2/v2.0/token` |
   | **Scopes** | `<ENTRA_APP_SERVER_CLIENT_ID>/Mcp.Tools.ReadWrite offline_access` |

   Enter multiple scopes separated by one space, not a comma. Use the exact scope advertised by `CONTAINER_APP_URL/.well-known/oauth-protected-resource`; for this deployment it does not include the `api://` prefix.

5. Select **Connect**, then copy the redirect URL generated by Foundry.
6. In **Microsoft Entra admin center > App registrations**, open the Foundry OAuth client application. Under **Authentication > Add a platform > Web**, add the exact Foundry redirect URL and save it.
7. Return to the agent and invoke an MCP tool. On first use, open the consent link, sign in as the test user, complete consent, and retry the prompt.
8. Confirm that the tool result follows that user's Azure RBAC. A user without the required Azure role should receive the corresponding authorization failure.

For current portal guidance, see [Set up authentication for MCP tools](https://learn.microsoft.com/azure/foundry/agents/how-to/mcp-authentication#oauth-identity-passthrough) and [Deploy Azure MCP Server with OBO authentication](https://learn.microsoft.com/azure/developer/azure-mcp-server/how-to/deploy-remote-mcp-server-on-behalf-of#connect-to-the-server).

## Add another Azure resource type

Azure MCP groups tools by **namespace**. Enabling another resource type requires both the namespace in the Container App configuration and the corresponding delegated permissions on the MCP server application registration.

1. Identify the Azure MCP namespace for the required resource type and review its tools. Keep only explicitly approved namespaces; do not set `ALL_NAMESPACES=true` for this PoC.
2. Check the namespace in the [Azure MCP OBO API permission matrix](https://github.com/microsoft/mcp/blob/main/servers/Azure.Mcp.Server/azd-templates/api-permissions.md):
   - Record the Azure Resource Manager delegated permission and every additional data-plane delegated permission required by the tools being enabled.
   - Do not enable a namespace listed under **APIs without exposed API permissions**. Those APIs cannot participate in this self-hosted delegated OBO flow.
3. Central IT adds the required **Delegated permissions** to the MCP server application registration under **API permissions > Add a permission**, reviews them, and grants tenant admin consent. Do not add application permissions.
4. Ensure each test user has the least-privilege Azure management-plane and data-plane RBAC roles required on the target resources. Do not assign these roles to the Container App system-assigned identity.
5. Register any additional Azure resource provider required by the namespace in the target subscription. This remains a subscription-owner task.
6. Add the namespace to the `namespaces` allowlist in [infra/main.bicep](infra/main.bicep). Preserve `storage` if both resource types must remain available. For example:

   ```bicep
   param namespaces array = [
     'storage'
     '<approved-namespace>'
   ]
   ```

   Leave `allNamespaces` as `false`. Leave `readOnly` as `true` unless write operations have been separately approved.

7. Review the Bicep change and redeploy:

   ```powershell
   azd up
   ```

8. In Foundry, refresh or reconnect the MCP tool so the agent discovers the updated tool list.
9. Test an enabled tool as an authorized user and as a user without the required role. Confirm the first call succeeds, the second is denied, and no unapproved namespace appears in the discovered tools.

Adding a namespace does not require a new MCP scope, client application, or federated credential. The existing `Mcp.Tools.ReadWrite` scope and OBO trust remain in place; only the server's downstream delegated permissions, namespace allowlist, provider registration, and user RBAC change.
