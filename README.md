# Azure Private DNS Policies

Nine custom Azure Policy definitions and the **Private DNS Zones Auto registration for Private Endpoints** initiative, with PowerShell scripts for onboarding and remediation.

The policies use `DeployIfNotExists` to deploy DNS zone groups on matching private endpoints. DNS zone groups manage the private endpoint's DNS records in existing private DNS zones. This is not the virtual network link's DNS auto-registration setting.

## Included policies

All DNS zone inputs are **full Azure resource IDs**, not zone names. The private endpoint group IDs are fixed in the policies.

| Policy | Connected resource type | Group ID | Private DNS zone |
| --- | --- | --- | --- |
| [Foundry / Azure OpenAI](./FoundryPDNS.json) | `Microsoft.CognitiveServices/accounts` | `account` | `privatelink.cognitiveservices.azure.com`, `privatelink.openai.azure.com`, and optional `privatelink.services.ai.azure.com` |
| [Cosmos DB for NoSQL](./CosmosDBPDNS.json) | `Microsoft.DocumentDB/databaseAccounts` | `sql` | `privatelink.documents.azure.com` |
| [Cosmos DB for MongoDB](./CosmosDBMongoPDNS.json) | `Microsoft.DocumentDB/databaseAccounts` | `MongoDB` | `privatelink.mongo.cosmos.azure.com` |
| [Web Apps, Function Apps, Logic Apps Standard](./AppServicePDNS.json) | `Microsoft.Web/sites` | `sites` | `privatelink.azurewebsites.net` |
| [Blob Storage](./BlobStoragePDNS.json) | `Microsoft.Storage/storageAccounts` | `blob` | `privatelink.blob.core.windows.net` |
| [Key Vault](./KeyVaultPDNS.json) | `Microsoft.KeyVault/vaults` | `vault` | `privatelink.vaultcore.azure.net` |
| [Azure AI Search](./AISearchPDNS.json) | `Microsoft.Search/searchServices` | `searchService` | `privatelink.search.windows.net` |
| [Service Bus](./ServiceBusPDNS.json) | `Microsoft.ServiceBus/namespaces` | `namespace` | `privatelink.servicebus.windows.net` |
| [Event Hubs](./EventHubPDNS.json) | `Microsoft.EventHub/namespaces` | `namespace` | `privatelink.servicebus.windows.net` |

Cosmos DB policies distinguish APIs by the connection's group ID, even though the account resource type is shared. Event Hubs and Service Bus share a group ID and DNS zone name but have different connected resource types.

## Prerequisites

- PowerShell **7 or later**.
- The `Az.Accounts` PowerShell module and access to the target Azure tenant.
- Permission to create/update policy and initiative definitions at the chosen scope, such as **Resource Policy Contributor**.
- Existing private DNS zones and the required virtual network links/DNS forwarding configuration.
- Private endpoints on service tiers that support them.

Install the module if needed, then sign in:

```powershell
Install-Module Az.Accounts -Scope CurrentUser
Connect-AzAccount -Tenant '<tenant-id>'
```

Keep all JSON files and scripts together. Run the following examples from this repository's directory. Replace values in angle brackets before using them.

## 1. Onboard the definitions

[Onboard-PrivateDNSPolicies.ps1](./Onboard-PrivateDNSPolicies.ps1) creates or updates the nine policy definitions first, substitutes their returned resource IDs into the initiative in memory, and then creates or updates the initiative.

Validate the local files without contacting Azure:

```powershell
.\Onboard-PrivateDNSPolicies.ps1 -ValidateOnly
```

### Management-group scope

Recommended when definitions should be available across multiple subscriptions:

```powershell
# Preview: no Azure writes
.\Onboard-PrivateDNSPolicies.ps1 `
    -ManagementGroupId '<management-group-id>' `
    -WhatIf

# Create or update definitions
$definitions = .\Onboard-PrivateDNSPolicies.ps1 `
    -ManagementGroupId '<management-group-id>'
```

### Subscription scope

Use this alternative when definitions should be stored in one subscription:

```powershell
$definitions = .\Onboard-PrivateDNSPolicies.ps1 `
    -SubscriptionId '<subscription-id>'
```

The scope specifies **where definitions are stored**, not where policies are assigned. Definitions stored at a management group are available for assignments within that management group and its descendants.

Retrieve the initiative ID from the script's output:

```powershell
$initiativeId = ($definitions | Where-Object Kind -eq 'Initiative').ResourceId
$definitions | Format-Table Kind, Name, ResourceId -AutoSize
```

The default initiative resource name is `PrivateDNSZonesAutoRegistration`; `-InitiativeName` can change it. Policy resource names are fixed in the script. Rerunning updates resources with those names: review existing definitions before running in a shared environment.

The script does **not** create assignments, grant roles, create DNS zones/private endpoints, or start remediations. Deployment is not transactional; earlier successful writes remain if a later write fails.

The [initiative JSON](./PrivateDNSZonesInitiative.json) contains policy-definition ID placeholders. No manual replacement is needed when using the onboarding script. If creating the initiative manually, replace every placeholder with the appropriate deployed policy-definition ID first.

## 2. Assign the initiative

In the Azure portal:

1. Open **Azure Policy > Definitions** and select the initiative.
2. Select **Assign** and choose the target scope.
3. Supply the DNS zone resource IDs listed below and leave `effect` as `DeployIfNotExists`.
4. Configure a managed identity for the assignment.
5. Grant that identity the deployment permissions required by the policies.
6. Save the assignment and retain its **assignment resource ID**.

Assign the initiative once; separate assignments of its individual policies are not needed.

| Initiative parameter | Zone resource ID to supply |
| --- | --- |
| `privateDnsZoneIdCognitiveServices` | `privatelink.cognitiveservices.azure.com` |
| `privateDnsZoneIdOpenAI` | `privatelink.openai.azure.com` |
| `privateDnsZoneIdAIServices` | `privatelink.services.ai.azure.com`; optional, blank by default |
| `privateDnsZoneIdCosmosDB` | `privatelink.documents.azure.com` |
| `privateDnsZoneIdCosmosDBMongo` | `privatelink.mongo.cosmos.azure.com` |
| `privateDnsZoneIdAppService` | `privatelink.azurewebsites.net` |
| `privateDnsZoneIdBlobStorage` | `privatelink.blob.core.windows.net` |
| `privateDnsZoneIdKeyVault` | `privatelink.vaultcore.azure.net` |
| `privateDnsZoneIdAISearch` | `privatelink.search.windows.net` |
| `privateDnsZoneIdServiceBus` | `privatelink.servicebus.windows.net` |
| `privateDnsZoneIdEventHub` | `privatelink.servicebus.windows.net` |
| `effect` | `DeployIfNotExists` or `Disabled`; shared by all policies |

For example, a DNS zone ID has this form:

```text
/subscriptions/<subscription-id>/resourceGroups/<dns-resource-group>/providers/Microsoft.Network/privateDnsZones/privatelink.servicebus.windows.net
```

Service Bus and Event Hubs can use the same DNS zone resource ID. Their separate initiative parameters also allow different zone resources in different environments.

All policies declare **Network Contributor** as their deployment role. Ensure the assignment identity can write private endpoint DNS zone groups and access/join the specified zones, including zones outside the assignment scope. The scripts do not provision or verify those role assignments. Follow your organization's approval and least-privilege processes.

### Upgrade existing Foundry assignments for AI Services DNS

Version 1.1.0 adds `privateDnsZoneIdAIServices` to the Foundry policy and initiative. Its blank default allows existing definitions and assignments to be updated without requiring a new value immediately. **Blank does not register AI Services DNS**; it preserves the previous two-zone behavior.

1. Create or identify the `privatelink.services.ai.azure.com` zone and configure its virtual network links/DNS forwarding.
2. Rerun onboarding at the same definition scope and with the same initiative name.
3. Edit each relevant initiative assignment and set `privateDnsZoneIdAIServices` to that zone's full resource ID.
4. Grant the assignment identity the required access to the new zone.
5. Refresh compliance and run remediation for existing private endpoints.

The policy adds the zone to the DNS zone group; Azure then manages the A records for the service's private endpoint FQDNs. It does not create a separate, manually maintained A-record resource.

When the new zone ID is supplied, the Foundry policy checks whether an existing group includes it. Remediation updates the `deployedByPolicy` group used by this repository's deployment template, retaining its Cognitive Services and OpenAI configurations. If an endpoint instead has a differently named zone group, add the zone to that existing group manually: the policy does not rename or merge arbitrary groups, and Azure permits only one DNS zone group per private endpoint.

## 3. Remediate existing private endpoints

Definitions alone do not remediate resources. [Start-InitiativeRemediations.ps1](./Start-InitiativeRemediations.ps1) requires an existing assignment of the initiative.

The two IDs have different purposes:

```text
Initiative ID:
<definition-scope>/providers/Microsoft.Authorization/policySetDefinitions/<initiative-name>

Assignment ID:
<assignment-scope>/providers/Microsoft.Authorization/policyAssignments/<assignment-name>
```

The script reads the live definitions from Azure, checks that the assignment references the supplied initiative, and creates one task for every enabled `DeployIfNotExists` or `Modify` policy reference. Task scope comes from the assignment ID; no separate subscription argument is required.

```powershell
$assignmentId = '<initiative-assignment-resource-id>'

# Preview: Azure reads, but no remediation tasks
.\Start-InitiativeRemediations.ps1 `
    -InitiativeId $initiativeId `
    -PolicyAssignmentId $assignmentId `
    -WhatIf

# Create remediation tasks
$remediations = .\Start-InitiativeRemediations.ps1 `
    -InitiativeId $initiativeId `
    -PolicyAssignmentId $assignmentId

$remediations | Format-Table PolicyReferenceId, Name, ProvisioningState -AutoSize
```

The default discovery mode, `ExistingNonCompliant`, uses existing compliance results. Allow the assignment's compliance evaluation to complete first. Where supported by Azure, request a fresh evaluation:

```powershell
.\Start-InitiativeRemediations.ps1 `
    -InitiativeId $initiativeId `
    -PolicyAssignmentId $assignmentId `
    -ResourceDiscoveryMode ReEvaluateCompliance
```

The caller needs permission to read policies/assignments and create remediation tasks. The assignment's managed identity performs the resource deployments.

Tasks run asynchronously. Check **Azure Policy > Remediation** for deployment results and failures; successful task creation does not mean every deployment succeeded. Each script run uses new task names, so rerunning can create overlapping tasks. A failure stops further submissions but does not cancel tasks already created.

Disabled and non-remediable effects are reported and skipped. If none are remediable, the script stops with an error. Assignments with overrides and effect expressions beyond simple parameter bindings are not supported and are rejected rather than guessed.

## Current scope and limitations

- **Existing DNS zone groups:** policies other than Foundry do not specify an `existenceCondition`; any existing group can satisfy them even if the requested zone is absent. Foundry checks for the AI Services zone when its optional ID is supplied, but does not separately verify the other two zones or individual A records. The template targets `deployedByPolicy`; differently named groups require manual updates.
- **Network setup:** the policies do not create private endpoints, DNS zones, virtual network links, forwarding rules, or disable public access. DNS resolution still depends on your network configuration.
- **Connections:** matching uses `privateLinkServiceConnections`, not `manualPrivateLinkServiceConnections`.
- **App Service:** the fixed `sites` group covers supported Web Apps, Function Apps, and Logic Apps Standard production endpoints. Deployment slots and Logic Apps Consumption are outside this pattern. SCM records use the same `privatelink.azurewebsites.net` zone, not a separate SCM zone.
- **Storage:** the Blob policy targets `blob` only, not `blob_secondary`, `dfs`, file, queue, table, or web endpoints.
- **Foundry:** AI Services DNS registration requires a non-empty `privateDnsZoneIdAIServices`. The zone group registers service-advertised private endpoint names; it does not invent arbitrary hostnames or verify network connectivity.
- **Messaging:** Event Hubs and Service Bus policies configure only `privatelink.servicebus.windows.net`, not additional partitioned DNS zones. Confirm the required zones for your namespace configuration.
- **Validation:** onboarding preflight checks JSON and initiative parameter bindings. Remediation preflight checks live definitions, assignment relationship, identity presence, and effects. These checks do not prove network connectivity or deployment permissions. Test representative resources and inspect Azure deployment results before broad rollout.

## Manual JSON entry

The onboarding script accepts both exported JSON with a `properties` wrapper and unwrapped policy properties. For an Azure Policy editor that already supplies the outer wrapper, paste the properties themselves; otherwise `properties.properties` causes a deserialization error.

[FoundryPDNS.json](./FoundryPDNS.json) retains a `properties` wrapper. Other policy files and the initiative use unwrapped properties. Environment-specific export IDs and audit identities are not included.

## References

- [Private endpoint DNS zone values](https://learn.microsoft.com/azure/private-link/private-endpoint-dns)
- [Azure Policy definition structure](https://learn.microsoft.com/azure/governance/policy/concepts/definition-structure-basics)
- [Azure Policy initiatives](https://learn.microsoft.com/azure/governance/policy/concepts/initiative-definition-structure)
- [Remediate resources with Azure Policy](https://learn.microsoft.com/azure/governance/policy/how-to/remediate-resources)
