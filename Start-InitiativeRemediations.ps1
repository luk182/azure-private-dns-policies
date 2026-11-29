#Requires -Version 7.0
<#
.SYNOPSIS
Creates one remediation task per enabled remediable policy in an initiative assignment.
.DESCRIPTION
Requires Az.Accounts and an existing Connect-AzAccount session in the target tenant.
InitiativeId is the full policySetDefinitions resource ID. PolicyAssignmentId is
the full policyAssignments resource ID of the assignment to remediate. Definitions
alone cannot be remediated; assign the initiative first with DNS zone IDs and a
managed identity that has the deployment permissions required by the policies.
The caller needs permission to read definitions/assignments and write remediations.

Reads the live initiative, assignment, and policy definitions. Checks their relationship
and creates tasks at the assignment scope (management group, subscription, or resource).
Only enabled DeployIfNotExists and Modify effects are remediable. Other effects are
reported and skipped. Supports literal effects and simple parameters('name') bindings;
assignments with overrides are rejected rather than assuming their effective effects.

ExistingNonCompliant uses existing compliance results. Wait for the assignment's
compliance evaluation first, or use ReEvaluateCompliance where supported by Azure.
Each run creates uniquely named tasks. Tasks run asynchronously; creation does not
mean the underlying deployments succeeded. A failure stops further task creation;
earlier tasks remain active. This script does not change assignments, roles, or policies.
WhatIf reads Azure resources but creates no tasks.
.EXAMPLE
.\Start-InitiativeRemediations.ps1 -InitiativeId '<initiative-resource-id>' `
    -PolicyAssignmentId '<initiative-assignment-resource-id>' -WhatIf
.EXAMPLE
.\Start-InitiativeRemediations.ps1 -InitiativeId '<initiative-resource-id>' `
    -PolicyAssignmentId '<initiative-assignment-resource-id>'
.EXAMPLE
.\Start-InitiativeRemediations.ps1 -InitiativeId '<initiative-resource-id>' `
    -PolicyAssignmentId '<initiative-assignment-resource-id>' `
    -ResourceDiscoveryMode ReEvaluateCompliance
.LINK
https://learn.microsoft.com/azure/governance/policy/how-to/remediate-resources
.LINK
https://learn.microsoft.com/azure/templates/microsoft.policyinsights/2021-10-01/remediations
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)]
    [ValidatePattern('^/.+/providers/Microsoft\.Authorization/policySetDefinitions/[^/?#]+(?:/versions/[^/?#]+)?$')]
    [string] $InitiativeId,

    [Parameter(Mandatory)]
    [ValidatePattern('^/.+/providers/Microsoft\.Authorization/policyAssignments/[^/?#]+$')]
    [string] $PolicyAssignmentId,

    [ValidateSet('ExistingNonCompliant', 'ReEvaluateCompliance')]
    [string] $ResourceDiscoveryMode = 'ExistingNonCompliant',

    [ValidatePattern('^[a-z0-9-]{1,12}$')]
    [string] $NamePrefix = 'pdns'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-JsonProperty {
    param([object] $Object, [string] $Name)

    if ($null -eq $Object) {
        return $null
    }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -ne $property) {
        return $property.Value
    }
    return $null
}

function Invoke-PolicyRequest {
    param(
        [string] $Method,
        [string] $ResourceId,
        [string] $ApiVersion,
        [object] $Properties
    )

    $arguments = @{
        Method = $Method
        Path = "${ResourceId}?api-version=$ApiVersion"
        DefaultProfile = $context
        ErrorAction = 'Stop'
    }
    if ($Method -eq 'PUT') {
        $arguments.Payload = @{ properties = $Properties } | ConvertTo-Json -Depth 100
    }
    $response = Invoke-AzRestMethod @arguments
    if ($response.StatusCode -notin 200, 201) {
        throw "$Method failed for '$ResourceId' (HTTP $($response.StatusCode)): $($response.Content)"
    }
    $resource = $response.Content | ConvertFrom-Json -Depth 100
    if ((Get-JsonProperty $resource 'id') -ine $ResourceId) {
        throw "Azure returned an unexpected resource ID for '$ResourceId'."
    }
    return $resource
}

function Resolve-Effect {
    param([object] $Policy, [object] $Reference)

    $effect = $Policy.policyRule.then.effect
    if ($effect -match "^\[parameters\('([^']+)'\)\]$") {
        $policyParameterName = $Matches[1]
        $binding = Get-JsonProperty (Get-JsonProperty $Reference 'parameters') $policyParameterName
        if ($null -eq $binding) {
            $parameter = Get-JsonProperty (Get-JsonProperty $Policy 'parameters') $policyParameterName
            $effect = Get-JsonProperty $parameter 'defaultValue'
        } else {
            $effect = Get-JsonProperty $binding 'value'
            if ($effect -match "^\[parameters\('([^']+)'\)\]$") {
                $initiativeParameterName = $Matches[1]
                $assigned = Get-JsonProperty (Get-JsonProperty $assignment.properties 'parameters') $initiativeParameterName
                if ($null -ne $assigned) {
                    $effect = Get-JsonProperty $assigned 'value'
                } else {
                    $parameter = Get-JsonProperty (Get-JsonProperty $initiative.properties 'parameters') $initiativeParameterName
                    $effect = Get-JsonProperty $parameter 'defaultValue'
                }
            }
        }
    }
    if ($effect -isnot [string] -or [string]::IsNullOrWhiteSpace($effect) -or $effect.StartsWith('[')) {
        throw "Cannot resolve the effective policy effect for '$($Reference.policyDefinitionReferenceId)'."
    }
    return $effect
}

Import-Module Az.Accounts -ErrorAction Stop
$context = Get-AzContext -ErrorAction Stop
if (-not $context -or -not $context.Account) {
    throw 'Sign in to the target tenant with Connect-AzAccount before running this script.'
}

$initiative = Invoke-PolicyRequest GET $InitiativeId '2023-04-01'
$assignment = Invoke-PolicyRequest GET $PolicyAssignmentId '2022-06-01'
if ($assignment.properties.policyDefinitionId -ine $InitiativeId) {
    throw "'$PolicyAssignmentId' does not assign initiative '$InitiativeId'."
}
$identity = Get-JsonProperty $assignment 'identity'
if ((Get-JsonProperty $identity 'type') -notmatch '^(SystemAssigned|UserAssigned|SystemAssigned, UserAssigned)$') {
    throw 'The initiative assignment requires a managed identity with the policies'' deployment permissions.'
}
$overrides = Get-JsonProperty $assignment.properties 'overrides'
if ($null -ne $overrides -and @($overrides).Count -gt 0) {
    throw 'This assignment has overrides. Resolve those effective effects before using this script.'
}
if ($PolicyAssignmentId -notmatch '^(.+)/providers/Microsoft\.Authorization/policyAssignments/[^/]+$') {
    throw "Cannot determine the assignment scope from '$PolicyAssignmentId'."
}
$scope = $Matches[1]
$references = @(Get-JsonProperty $initiative.properties 'policyDefinitions')
if ($references.Count -eq 0 -or $null -eq $references[0]) {
    throw 'The initiative contains no policy references.'
}
$seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
$tasks = [System.Collections.Generic.List[object]]::new()
$suffix = "$(Get-Date -Format 'yyyyMMddHHmmss')-$([guid]::NewGuid().ToString('N').Substring(0, 6))"
$index = 0

# Complete preflight for every reference before submitting any remediation.
foreach ($reference in $references) {
    $referenceId = Get-JsonProperty $reference 'policyDefinitionReferenceId'
    if ([string]::IsNullOrWhiteSpace($referenceId) -or -not $seen.Add($referenceId)) {
        throw 'The initiative has missing or duplicate policy definition reference IDs.'
    }
    $policy = Invoke-PolicyRequest GET $reference.policyDefinitionId '2023-04-01'
    $effect = Resolve-Effect $policy.properties $reference
    if ($effect -notin 'DeployIfNotExists', 'Modify') {
        Write-Warning "Skipping '$referenceId': effective effect is '$effect', not DeployIfNotExists or Modify."
        continue
    }
    $index++
    $slug = ($referenceId -replace '[^a-zA-Z0-9-]', '-').ToLowerInvariant()
    if ($slug.Length -gt 24) {
        $slug = $slug.Substring(0, 24)
    }
    $name = "$NamePrefix-$slug-$index-$suffix"
    if ($name.Length -gt 64) {
        throw "Generated remediation name exceeds 64 characters for '$referenceId'."
    }
    $tasks.Add([pscustomobject]@{
        Name = $name
        ReferenceId = $referenceId
        ResourceId = "$scope/providers/Microsoft.PolicyInsights/remediations/$name"
    })
}
if ($tasks.Count -eq 0) {
    throw 'No enabled DeployIfNotExists or Modify policies were found; no remediation tasks were created.'
}

Write-Host "Validated $($tasks.Count) remediation tasks at '$scope'."
foreach ($task in $tasks) {
    if ($PSCmdlet.ShouldProcess($task.ResourceId, "Create remediation for '$($task.ReferenceId)'")) {
        $properties = @{
            policyAssignmentId = $PolicyAssignmentId
            policyDefinitionReferenceId = $task.ReferenceId
            resourceDiscoveryMode = $ResourceDiscoveryMode
        }
        $remediation = Invoke-PolicyRequest PUT $task.ResourceId '2021-10-01' $properties
        $state = Get-JsonProperty (Get-JsonProperty $remediation 'properties') 'provisioningState'
        if (-not $state) {
            Write-Warning "Azure did not return a provisioning state for '$($task.Name)'. Check its status in Azure Policy."
        }
        [pscustomobject]@{
            PolicyReferenceId = $task.ReferenceId
            Name = $task.Name
            RemediationId = $remediation.id
            ProvisioningState = $state
        }
    }
}
