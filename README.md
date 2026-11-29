# Azure Private DNS Policies

This repository contains nine custom Azure policies grouped into the **Private DNS Zones Auto registration for Private Endpoints** initiative.

The policies configure private endpoint DNS zone groups using existing Azure Private DNS zones. Azure uses those groups to manage the corresponding private endpoint DNS records.

## Services covered

| Service | Policy file | Private DNS zone |
| --- | --- | --- |
| Microsoft Foundry / Cognitive Services / Azure OpenAI | [FoundryPDNS.json](./FoundryPDNS.json) | `privatelink.cognitiveservices.azure.com`, `privatelink.openai.azure.com`, and `privatelink.services.ai.azure.com` |
| Azure Cosmos DB for NoSQL | [CosmosDBPDNS.json](./CosmosDBPDNS.json) | `privatelink.documents.azure.com` |
| Azure Cosmos DB for MongoDB | [CosmosDBMongoPDNS.json](./CosmosDBMongoPDNS.json) | `privatelink.mongo.cosmos.azure.com` |
| Web Apps, Function Apps, and Logic Apps Standard | [AppServicePDNS.json](./AppServicePDNS.json) | `privatelink.azurewebsites.net` |
| Azure Blob Storage | [BlobStoragePDNS.json](./BlobStoragePDNS.json) | `privatelink.blob.core.windows.net` |
| Azure Key Vault | [KeyVaultPDNS.json](./KeyVaultPDNS.json) | `privatelink.vaultcore.azure.net` |
| Azure AI Search | [AISearchPDNS.json](./AISearchPDNS.json) | `privatelink.search.windows.net` |
| Azure Service Bus | [ServiceBusPDNS.json](./ServiceBusPDNS.json) | `privatelink.servicebus.windows.net` |
| Azure Event Hubs | [EventHubPDNS.json](./EventHubPDNS.json) | `privatelink.servicebus.windows.net` |

[PrivateDNSZonesInitiative.json](./PrivateDNSZonesInitiative.json) brings all nine policies together so they can be assigned as one initiative.

## What the scripts do

| Script | Purpose |
| --- | --- |
| [Onboard-PrivateDNSPolicies.ps1](./Onboard-PrivateDNSPolicies.ps1) | Creates or updates the policy definitions and initiative definition in Azure, and connects the initiative to the deployed policies. |
| [Start-InitiativeRemediations.ps1](./Start-InitiativeRemediations.ps1) | Creates remediation tasks for the enabled remediable policies in an existing initiative assignment. |

**Neither script assigns the initiative. Assignment is a separate, manual step in the Azure portal.**

The workflow is:

1. **Onboard** the policy and initiative definitions.
2. **Assign** the initiative in the Azure portal.
3. **Remediate** existing private endpoints.

## Before you start

- Use **PowerShell 7 or later**.
- Have access to the target Azure tenant and permission to manage policy definitions, assignments, and remediation tasks as appropriate.
- Have the private DNS zones and networking configuration ready.
- Keep the scripts and JSON files together.

Install `Az.Accounts` if needed, then sign in:

```powershell
Install-Module Az.Accounts -Scope CurrentUser
Connect-AzAccount -Tenant '<tenant-id>'
```

Run the following commands from this repository's directory, replacing the values in angle brackets.

## Step 1: Onboard the policies and initiative

The onboarding script deploys all nine policy definitions, obtains their Azure resource IDs, and uses those IDs to deploy the initiative. You do not need to replace the initiative JSON's policy ID placeholders manually.

First, validate the local files:

```powershell
.\Onboard-PrivateDNSPolicies.ps1 -ValidateOnly
```

Then onboard at a management group:

```powershell
$definitions = .\Onboard-PrivateDNSPolicies.ps1 `
    -ManagementGroupId '<management-group-id>'
```

Or use a subscription instead:

```powershell
$definitions = .\Onboard-PrivateDNSPolicies.ps1 `
    -SubscriptionId '<subscription-id>'
```

The management group or subscription determines **where the definitions are stored**. It is not an assignment. Rerunning the script updates definitions with the same names.

Save the initiative resource ID from the output:

```powershell
$initiativeId = ($definitions | Where-Object Kind -eq 'Initiative').ResourceId
$definitions | Format-Table Kind, Name, ResourceId -AutoSize
```

Add `-WhatIf` to an onboarding command to preview without creating or updating Azure resources.

## Step 2: Assign the initiative manually

In the Azure portal:

1. Open **Azure Policy > Definitions**.
2. Select **Private DNS Zones Auto registration for Private Endpoints** and choose **Assign**.
3. Select the target assignment scope.
4. Supply the **full resource IDs** of the private DNS zones shown in the services table.
5. Set `effect` to **DeployIfNotExists**.
6. Configure a managed identity and grant it the permissions required to manage the private endpoint DNS zone groups and access the selected DNS zones.
7. Save the assignment and copy its **assignment resource ID**.

For Foundry AI Services, set `privateDnsZoneIdAIServices` to the full resource ID of `privatelink.services.ai.azure.com` to enable registration in that zone. This input can remain blank for assignments that do not use that zone.

A DNS zone resource ID looks like this:

```text
/subscriptions/<subscription-id>/resourceGroups/<dns-resource-group>/providers/Microsoft.Network/privateDnsZones/privatelink.services.ai.azure.com
```

Service Bus and Event Hubs can use the same `privatelink.servicebus.windows.net` zone resource ID.

Assign the initiative once; separate assignments of the individual policies are not needed. Allow Azure Policy to evaluate compliance before starting remediation.

## Step 3: Create remediation tasks

The remediation script requires two different IDs:

- **Initiative ID:** identifies the initiative definition created during onboarding.
- **Policy assignment ID:** identifies the assignment created in Step 2.

It verifies that the assignment uses the specified initiative, reads the policies from Azure, and creates a remediation task for each enabled `DeployIfNotExists` or `Modify` policy reference.

```powershell
$assignmentId = '<initiative-assignment-resource-id>'

$remediations = .\Start-InitiativeRemediations.ps1 `
    -InitiativeId $initiativeId `
    -PolicyAssignmentId $assignmentId

$remediations | Format-Table PolicyReferenceId, Name, ProvisioningState -AutoSize
```

Add `-WhatIf` to preview without creating remediation tasks. Remediation uses the existing initiative assignment and its managed identity; it does not create a new assignment.

Tasks run asynchronously. Monitor their progress and deployment results under **Azure Policy > Remediation**.
