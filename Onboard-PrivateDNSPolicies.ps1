#Requires -Version 7.0
<#
.SYNOPSIS
Creates or updates nine custom private DNS policies and their initiative.
.DESCRIPTION
Run in PowerShell 7 with Az.Accounts installed and sign in using Connect-AzAccount.
Requires permission to write policy definitions and policy set definitions at the
selected subscription or management group (for example, Resource Policy Contributor).
Reads JSON files beside this script, including exported policies with a properties
wrapper. Exported resource identities and audit metadata are not deployed.

The script uses stable definition names; rerunning updates those definitions.
It does not create DNS zones, private endpoints, assignments, role assignments, or
remediation tasks. DNS zone resource IDs are supplied when assigning the initiative.
Deployment is not transactional: a failure leaves earlier successful writes in place.
Fix the reported error and rerun. Source JSON files are never overwritten.
The initiative JSON contains policyDefinitionId placeholders. This script replaces
them in memory with Azure's returned IDs; no manual placeholder edits are required.
.EXAMPLE
.\Onboard-PrivateDNSPolicies.ps1 -ValidateOnly
.EXAMPLE
.\Onboard-PrivateDNSPolicies.ps1 -SubscriptionId '00000000-0000-0000-0000-000000000001' -WhatIf
.EXAMPLE
.\Onboard-PrivateDNSPolicies.ps1 -SubscriptionId '00000000-0000-0000-0000-000000000001'
.EXAMPLE
.\Onboard-PrivateDNSPolicies.ps1 -ManagementGroupId 'my-management-group'
#>
[CmdletBinding(SupportsShouldProcess, DefaultParameterSetName = 'Subscription')]
param(
    [Parameter(Mandatory, ParameterSetName = 'Subscription')]
    [ValidateScript({ $_ -ne [guid]::Empty })]
    [guid] $SubscriptionId,

    [Parameter(Mandatory, ParameterSetName = 'ManagementGroup')]
    [ValidatePattern('^[A-Za-z0-9_.()-]+$')]
    [string] $ManagementGroupId,

    [Parameter(Mandatory, ParameterSetName = 'Validation')]
    [switch] $ValidateOnly,

    [ValidateNotNullOrEmpty()]
    [string] $DefinitionPath = $PSScriptRoot,

    [ValidatePattern('^[A-Za-z0-9_.()-]{1,64}$')]
    [string] $InitiativeName = 'PrivateDNSZonesAutoRegistration'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Read-PolicyJson {
    param([string] $FileName)

    $path = Join-Path $DefinitionPath $FileName
    $json = Get-Content -LiteralPath $path -Raw -Encoding utf8
    try {
        $valid = Test-Json -Json $json -ErrorAction Stop
    } catch {
        throw "Invalid JSON in '$path': $($_.Exception.Message)"
    }
    if (-not $valid) {
        throw "Invalid JSON in '$path'."
    }
    $definition = $json | ConvertFrom-Json -Depth 100
    if ($definition.PSObject.Properties.Name -contains 'properties') {
        return $definition.properties
    }
    return $definition
}

function Write-AzureDefinition {
    param(
        [string] $ResourceId,
        [object] $Properties,
        [object] $Context
    )

    $payload = @{ properties = $Properties } | ConvertTo-Json -Depth 100
    $response = Invoke-AzRestMethod -Method PUT `
        -Path "${ResourceId}?api-version=2023-04-01" `
        -Payload $payload -DefaultProfile $Context -ErrorAction Stop
    if ($response.StatusCode -notin 200, 201) {
        throw "Deployment failed for '$ResourceId' (HTTP $($response.StatusCode)): $($response.Content)"
    }
    $resource = $response.Content | ConvertFrom-Json -Depth 100
    if ($null -eq $resource.PSObject.Properties['id'] -or
        -not $resource.id -or $resource.id -ine $ResourceId) {
        throw "Azure returned an unexpected resource ID for '$ResourceId'."
    }
    return $resource
}

$policyFiles = [ordered]@{
    FoundryPrivateDnsZones = 'FoundryPDNS.json'
    CosmosDBPrivateDnsZones = 'CosmosDBPDNS.json'
    CosmosDBMongoPrivateDnsZones = 'CosmosDBMongoPDNS.json'
    AppServicePrivateDnsZones = 'AppServicePDNS.json'
    BlobStoragePrivateDnsZones = 'BlobStoragePDNS.json'
    KeyVaultPrivateDnsZones = 'KeyVaultPDNS.json'
    AISearchPrivateDnsZones = 'AISearchPDNS.json'
    ServiceBusPrivateDnsZones = 'ServiceBusPDNS.json'
    EventHubPrivateDnsZones = 'EventHubPDNS.json'
}
$initiative = Read-PolicyJson 'PrivateDNSZonesInitiative.json'
$policies = @{}
$referenceIds = @($initiative.policyDefinitions.policyDefinitionReferenceId)
if ($referenceIds.Count -ne $policyFiles.Count -or
    @($referenceIds | Select-Object -Unique).Count -ne $referenceIds.Count) {
    throw 'The initiative must reference each of the nine policies exactly once.'
}

foreach ($entry in $policyFiles.GetEnumerator()) {
    $policy = Read-PolicyJson $entry.Value
    if ($policy.policyType -ne 'Custom') {
        throw "'$($entry.Value)' must be a custom policy."
    }
    $reference = @($initiative.policyDefinitions | Where-Object {
        $_.policyDefinitionReferenceId -eq $entry.Key
    })
    if ($reference.Count -ne 1) {
        throw "Missing or duplicate initiative reference '$($entry.Key)'."
    }
    $policyParameters = @($policy.parameters.PSObject.Properties.Name)
    $bindings = @($reference[0].parameters.PSObject.Properties)
    if ($bindings.Count -ne $policyParameters.Count) {
        throw "Parameter count mismatch for '$($entry.Key)'."
    }
    foreach ($binding in $bindings) {
        if ($binding.Name -notin $policyParameters -or
            $binding.Value.value -notmatch "^\[parameters\('([^']+)'\)\]$") {
            throw "Invalid parameter binding '$($binding.Name)' for '$($entry.Key)'."
        }
        $initiativeParameterName = $Matches[1]
        if ($initiativeParameterName -notin $initiative.parameters.PSObject.Properties.Name) {
            throw "Unknown initiative parameter '$initiativeParameterName'."
        }
        $initiativeParameter = $initiative.parameters.$initiativeParameterName
        $policyParameter = $policy.parameters.($binding.Name)
        if ($initiativeParameter.type -ne $policyParameter.type) {
            throw "Parameter type mismatch for '$($entry.Key).$($binding.Name)'."
        }
        if ($policyParameter.PSObject.Properties.Name -contains 'allowedValues') {
            if ($initiativeParameter.PSObject.Properties.Name -notcontains 'allowedValues' -or
                @($initiativeParameter.allowedValues | Where-Object {
                    $_ -notin $policyParameter.allowedValues
                }).Count -gt 0) {
                throw "Incompatible allowed values for '$($entry.Key).$($binding.Name)'."
            }
        }
    }
    # Send writable definition properties, not exported IDs or system audit data.
    $metadata = @{}
    foreach ($property in $policy.metadata.PSObject.Properties) {
        if ($property.Name -notin 'createdBy', 'createdOn', 'updatedBy', 'updatedOn') {
            $metadata[$property.Name] = $property.Value
        }
    }
    $policies[$entry.Key] = @{
        displayName = $policy.displayName
        description = $policy.description
        mode = $policy.mode
        metadata = $metadata
        parameters = $policy.parameters
        policyRule = $policy.policyRule
    }
}

Write-Host "Validated $($policies.Count) policies and all initiative parameter mappings."
if ($ValidateOnly) {
    return
}

$scope = if ($PSCmdlet.ParameterSetName -eq 'Subscription') {
    "/subscriptions/$SubscriptionId"
} else {
    "/providers/Microsoft.Management/managementGroups/$ManagementGroupId"
}
if (-not $PSCmdlet.ShouldProcess($scope, "Create or update nine policies and initiative '$InitiativeName'")) {
    return
}

Import-Module Az.Accounts -ErrorAction Stop
$context = Get-AzContext -ErrorAction Stop
if (-not $context -or -not $context.Account) {
    throw 'Sign in to the target tenant with Connect-AzAccount before running this script.'
}
if ($PSCmdlet.ParameterSetName -eq 'Subscription') {
    $context = Set-AzContext -SubscriptionId $SubscriptionId.ToString() -ErrorAction Stop
}

$results = [System.Collections.Generic.List[object]]::new()
foreach ($entry in $policyFiles.GetEnumerator()) {
    $resourceId = "$scope/providers/Microsoft.Authorization/policyDefinitions/$($entry.Key)"
    Write-Host "Creating or updating policy '$($entry.Key)'..."
    $resource = Write-AzureDefinition $resourceId $policies[$entry.Key] $context
    $reference = $initiative.policyDefinitions | Where-Object {
        $_.policyDefinitionReferenceId -eq $entry.Key
    }
    $reference.policyDefinitionId = $resource.id
    $results.Add([pscustomobject]@{ Kind = 'Policy'; Name = $entry.Key; ResourceId = $resource.id })
}

$initiativeProperties = @{
    displayName = $initiative.displayName
    description = $initiative.description
    metadata = $initiative.metadata
    parameters = $initiative.parameters
    policyDefinitions = $initiative.policyDefinitions
}
$initiativeResourceId = "$scope/providers/Microsoft.Authorization/policySetDefinitions/$InitiativeName"
Write-Host "Creating or updating initiative '$InitiativeName'..."
$resource = Write-AzureDefinition $initiativeResourceId $initiativeProperties $context
$results.Add([pscustomobject]@{ Kind = 'Initiative'; Name = $InitiativeName; ResourceId = $resource.id })
Write-Host 'Onboarding completed. Assign the initiative separately with DNS zone IDs and a managed identity.'
$results
