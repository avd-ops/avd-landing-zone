# Personal project, not for production, provided as is; not affiliated with the author's employer or Microsoft.
#Requires -Version 7.0

<#
.SYNOPSIS
Orchestrates pinned Azure/missionlz Platform Landing Zone deployments, spend gates, C37 handoff exports, lab pause/resume, and ordered teardown.

.DESCRIPTION
PowerShell 7+ CLI orchestration harness backed by MissionLzDeploy.psm1 and FederalAvdDeploy.psm1.
Deploys pinned Azure/missionlz compiled subscription-scope ARM templates (src/mlz.json and optional nat-gateway and
virtual-network-gateway add-ons) using strictly Az.* PowerShell cmdlets with zero az CLI dependencies, fail-closed
WhatIf and cost ceilings, cloud-aware AVD Firewall rule presets, local-only avd-caf-binding/v1 (C37) export,
Azure Firewall deallocation/re-allocation (-Pause/-ResumePaused), and deployment-operation-verified teardown (-Teardown).

.PARAMETER ConfigFile
Path to a missionlz-config/v1 JSON configuration file validated against site/deploy/missionlz-config.schema.json.

.PARAMETER MissionLzPath
Path to a local Azure/missionlz git checkout verified fail-closed against the pinned 40-character commit SHA.

.PARAMETER Resume
Path to an existing missionlz-checkpoint.json file validated with mandatory HMAC-SHA256 verification. Alias: CheckpointFile.

.PARAMETER TenantId
Explicit Microsoft Entra tenant GUID re-affirmed on Resume, Teardown, Pause, or ResumePaused runs.

.PARAMETER ApprovedSubscriptions
Explicit array of approved Azure subscription GUIDs re-affirmed to receive queries, deployments, lifecycle mutations, or teardown actions.

.PARAMETER ApprovedKeyVaults
Explicit Key Vault name allowlist required when UseKeyVaultLookup is enabled in unattended runs.

.PARAMETER Teardown
Runs ordered MissionLZ teardown (steps M.1 through M.8) in dry-run mode by default unless Execute is also supplied.

.PARAMETER Execute
Executes MissionLZ teardown mutations after verifying HMAC, resolvedConfigDigest, isLab, multi-subscription lab markers, live deployment-operation ownership, external dependency gates, and DiscardLastCopy.

.PARAMETER DiscardLastCopy
Explicit confirmation required before Teardown with Execute deletes Flow Logs, Log Analytics workspaces, or diagnostic storage accounts.

.PARAMETER ForceRemoveExternalPeerings
Interactive-only override allowing Teardown to remove external Hub VNet peerings when paired with ConfirmedExternalPeeringIds and typed confirmation.

.PARAMETER ConfirmedExternalPeeringIds
Explicit array of external Hub VNet peering ARM resource IDs acknowledged for removal when ForceRemoveExternalPeerings is specified.

.PARAMETER Unattended
Enables non-interactive execution, prohibiting interactive prompts and interactive-only overrides (-Force, -ForceRemoveExternalPeerings).

.PARAMETER OutputPath
Hardened local directory outside git working trees for checkpoints, local-only C37 avd-caf-binding/v1 handoffs, and optional masked logs.

.PARAMETER AllowInRepo
Explicit override allowing OutputPath inside a git working tree (default refuses local-only C37 exports inside git repos).

.PARAMETER Log
Enables the opt-in structured write-through masked JSONL logger inside OutputPath (mutually exclusive with Debug).

.PARAMETER HeadlessDeviceCode
Uses device-code authentication instead of interactive browser or WAM sign-in for Az.Accounts.

.PARAMETER UseKeyVaultLookup
Retrieves active secureString deployment parameters from Azure Key Vault SecretValue after TenantId, subscription, and expiry validation.

.PARAMETER ApproveEstimate
Pre-approved finite positive USD spending ceiling compared against totalCeilingUsd in unattended runs.

.PARAMETER ApproveEstimateDigest
Lowercase 64-character SHA-256 hex digest matching canonical resolvedConfig plus written-cost-estimate/v2.

.PARAMETER GoBatchRef
Auditable operator spend-approval reference matching 'go batch <id> $<amount>' with amount >= totalCeilingUsd.

.PARAMETER AllowExtendedDeadline
Explicit opt-in allowing lab Azure Firewall horizons beyond the unified 24-hour cap (up to 14 days / 336 hours); requires ExtendedDeadlineJustification.

.PARAMETER ExtendedDeadlineJustification
Mandatory non-empty rationale (5-240 Unicode runes, control/ANSI/bidi stripped) persisted when AllowExtendedDeadline is supplied.

.PARAMETER NowUtc
Optional deterministic UTC reference timestamp (ISO-8601 Z or DateTimeOffset) used for deadline, horizon, and snapshot freshness checks.

.PARAMETER EstimateOnly
Validates ConfigFile against missionlz-config.schema.json and computes offline Get-MissionLzCostEstimate without Azure sign-in or mutations.

.PARAMETER PreflightOnly
Runs Test-MissionLzPreflight (context pinning, EncryptionAtHost feature, Resource Providers, RBAC, vCPU/PIP/Prefix/AZ quotas, soft-deleted Key Vault collisions, Key Vault secret refs) without deploying.

.PARAMETER WhatIfOnly
Runs fail-closed subscription-scope ARM WhatIf checks on enabled MissionLZ stages without deploying resources.

.PARAMETER Pause
Executes checkpoint-scoped Hub lab hibernation (deallocates Azure Firewall preserving all ipConfigurations, stops owned VMs, and reports standing burn).

.PARAMETER Force
Interactive-only override allowing -Pause on non-lab hubs; requires -ForceRationale and is forbidden in -Unattended mode.

.PARAMETER ForceRationale
Mandatory non-empty rationale (10-500 Unicode runes, control/ANSI/bidi stripped) recorded in pausedState when -Force is supplied.

.PARAMETER ResumePaused
Executes checkpoint-scoped wake-up from a paused checkpoint (re-allocates Azure Firewall with all saved ipConfigurations, checks for private IP drift, and starts paused VMs).

.PARAMETER HmacKeyDirectory
Optional hardened local directory containing checkpoint-hmac.key used for signing and verifying missionlz-checkpoint.json.

.PARAMETER LabSubscriptionsPath
Optional local path to an out-of-band lab subscription allowlist file checked by Test-IsLabSubscription before Teardown -Execute.

.PARAMETER LivePricing
Queries live Azure Retail Prices API (Commercial only, with automatic snapshot fallback) instead of the pinned snapshot.

.PARAMETER ContractRoot
Optional root directory containing vendored deploy contracts, JSON schemas, snapshots, and SHA-256 lockfiles (supports repo-shaped or flat layout).

.EXAMPLE
pwsh -NoProfile -File scripts/deploy/Invoke-MissionLzDeploy.ps1 -ConfigFile C:\avd-runs\mlz-lab\missionlz-config.json -EstimateOnly

.EXAMPLE
pwsh -NoProfile -File scripts/deploy/Invoke-MissionLzDeploy.ps1 -ConfigFile C:\avd-runs\mlz-lab\missionlz-config.json -MissionLzPath C:\src\missionlz -OutputPath C:\avd-runs\mlz-lab -PreflightOnly

.EXAMPLE
pwsh -NoProfile -File scripts/deploy/Invoke-MissionLzDeploy.ps1 -Teardown -Resume C:\avd-runs\mlz-lab\missionlz-checkpoint.json -TenantId <tenant-guid> -ApprovedSubscriptions <sub-guid>
#>
[CmdletBinding(DefaultParameterSetName = 'Interactive')]
param(
    [Parameter(Mandatory, ParameterSetName = 'Config')]
    [string]$ConfigFile,

    [Parameter(ParameterSetName = 'Interactive')]
    [Parameter(ParameterSetName = 'Config')]
    [Parameter(ParameterSetName = 'Resume')]
    [string]$MissionLzPath,

    [Alias('CheckpointFile')]
    [Parameter(Mandatory, ParameterSetName = 'Resume')]
    [Parameter(Mandatory, ParameterSetName = 'Teardown')]
    [Parameter(Mandatory, ParameterSetName = 'Pause')]
    [Parameter(Mandatory, ParameterSetName = 'ResumePaused')]
    [string]$Resume,

    [Parameter(ParameterSetName = 'Resume')]
    [Parameter(ParameterSetName = 'Teardown')]
    [Parameter(ParameterSetName = 'Pause')]
    [Parameter(ParameterSetName = 'ResumePaused')]
    [string]$TenantId,

    [Parameter(ParameterSetName = 'Resume')]
    [Parameter(ParameterSetName = 'Teardown')]
    [Parameter(ParameterSetName = 'Pause')]
    [Parameter(ParameterSetName = 'ResumePaused')]
    [string[]]$ApprovedSubscriptions = @(),

    [Parameter(ParameterSetName = 'Interactive')]
    [Parameter(ParameterSetName = 'Config')]
    [Parameter(ParameterSetName = 'Resume')]
    [string[]]$ApprovedKeyVaults = @(),

    [Parameter(Mandatory, ParameterSetName = 'Teardown')]
    [switch]$Teardown,

    [Parameter(ParameterSetName = 'Teardown')]
    [switch]$Execute,

    [Parameter(ParameterSetName = 'Teardown')]
    [switch]$DiscardLastCopy,

    [Parameter(ParameterSetName = 'Teardown')]
    [switch]$ForceRemoveExternalPeerings,

    [Parameter(ParameterSetName = 'Teardown')]
    [string[]]$ConfirmedExternalPeeringIds = @(),

    [Parameter(ParameterSetName = 'Config')]
    [Parameter(ParameterSetName = 'Resume')]
    [Parameter(ParameterSetName = 'Teardown')]
    [Parameter(ParameterSetName = 'Pause')]
    [Parameter(ParameterSetName = 'ResumePaused')]
    [switch]$Unattended,

    [Parameter()]
    [string]$OutputPath,

    [Parameter()]
    [switch]$AllowInRepo,

    [Parameter()]
    [switch]$Log,

    [Parameter()]
    [switch]$HeadlessDeviceCode,

    [Parameter(ParameterSetName = 'Interactive')]
    [Parameter(ParameterSetName = 'Config')]
    [Parameter(ParameterSetName = 'Resume')]
    [switch]$UseKeyVaultLookup,

    [Parameter(ParameterSetName = 'Config')]
    [Parameter(ParameterSetName = 'Resume')]
    [decimal]$ApproveEstimate = 0,

    [Parameter(ParameterSetName = 'Config')]
    [Parameter(ParameterSetName = 'Resume')]
    [string]$ApproveEstimateDigest,

    [Parameter(ParameterSetName = 'Config')]
    [Parameter(ParameterSetName = 'Resume')]
    [string]$GoBatchRef,

    [Parameter(ParameterSetName = 'Interactive')]
    [Parameter(ParameterSetName = 'Config')]
    [switch]$AllowExtendedDeadline,

    [Parameter(ParameterSetName = 'Interactive')]
    [Parameter(ParameterSetName = 'Config')]
    [string]$ExtendedDeadlineJustification,

    [Parameter()]
    [DateTimeOffset]$NowUtc = [DateTimeOffset]::UtcNow,

    [Parameter(ParameterSetName = 'Config')]
    [switch]$EstimateOnly,

    [Parameter(ParameterSetName = 'Config')]
    [switch]$PreflightOnly,

    [Parameter(ParameterSetName = 'Config')]
    [Parameter(ParameterSetName = 'Resume')]
    [switch]$WhatIfOnly,

    [Parameter(Mandatory, ParameterSetName = 'Pause')]
    [switch]$Pause,

    [Parameter(ParameterSetName = 'Pause')]
    [switch]$Force,

    [Parameter(ParameterSetName = 'Pause')]
    [string]$ForceRationale,

    [Parameter(Mandatory, ParameterSetName = 'ResumePaused')]
    [switch]$ResumePaused,

    [Parameter(ParameterSetName = 'Config')]
    [Parameter(ParameterSetName = 'Resume')]
    [Parameter(ParameterSetName = 'Teardown')]
    [Parameter(ParameterSetName = 'Pause')]
    [Parameter(ParameterSetName = 'ResumePaused')]
    [string]$HmacKeyDirectory,

    [Parameter(ParameterSetName = 'Teardown')]
    [string]$LabSubscriptionsPath,

    [Parameter(ParameterSetName = 'Interactive')]
    [Parameter(ParameterSetName = 'Config')]
    [Parameter(ParameterSetName = 'Resume')]
    [Parameter(ParameterSetName = 'Pause')]
    [switch]$LivePricing,

    [Parameter()]
    [string]$ContractRoot
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$fedModulePath = Join-Path $PSScriptRoot 'FederalAvdDeploy.psm1'
$modulePath = Join-Path $PSScriptRoot 'MissionLzDeploy.psm1'
Import-Module -Name $fedModulePath -Force
Import-Module -Name $modulePath -Force

$exitCode = 0
$debugRequested = $PSBoundParameters.ContainsKey('Debug')

try {
    if ($Log -and $debugRequested) {
        throw 'Cannot combine -Log with -Debug.'
    }

    Register-DeployCancellationHandlers

    $cliParams = @{
        ParameterSetName              = $PSCmdlet.ParameterSetName
        ConfigFile                    = $ConfigFile
        MissionLzPath                 = $MissionLzPath
        Resume                        = $Resume
        TenantId                      = $TenantId
        ApprovedSubscriptions         = $ApprovedSubscriptions
        ApprovedKeyVaults             = $ApprovedKeyVaults
        Teardown                      = $Teardown
        Execute                       = $Execute
        DiscardLastCopy               = $DiscardLastCopy
        ForceRemoveExternalPeerings   = $ForceRemoveExternalPeerings
        ConfirmedExternalPeeringIds   = $ConfirmedExternalPeeringIds
        Unattended                    = $Unattended
        OutputPath                    = $OutputPath
        AllowInRepo                   = $AllowInRepo
        Log                           = $Log
        HeadlessDeviceCode            = $HeadlessDeviceCode
        UseKeyVaultLookup             = $UseKeyVaultLookup
        ApproveEstimate               = $ApproveEstimate
        ApproveEstimateDigest         = $ApproveEstimateDigest
        GoBatchRef                    = $GoBatchRef
        AllowExtendedDeadline         = $AllowExtendedDeadline
        ExtendedDeadlineJustification = $ExtendedDeadlineJustification
        NowUtc                        = $NowUtc
        EstimateOnly                  = $EstimateOnly
        PreflightOnly                 = $PreflightOnly
        WhatIfOnly                    = $WhatIfOnly
        Pause                         = $Pause
        Force                         = $Force
        ForceRationale                = $ForceRationale
        ResumePaused                  = $ResumePaused
        HmacKeyDirectory              = $HmacKeyDirectory
        LabSubscriptionsPath          = $LabSubscriptionsPath
        LivePricing                   = $LivePricing
        ContractRoot                  = $ContractRoot
        DebugRequested                = $debugRequested
    }

    $resultCode = Invoke-MissionLzCli @cliParams
    $exitCode = Resolve-DeployExitCodePrecedence -CurrentCode $exitCode -CandidateCode ([int]$resultCode)
}
catch {
    $safeErr = Protect-DeploySecrets -InputText $_.Exception.Message
    Write-Error $safeErr -ErrorAction Continue
    $exitCode = Resolve-DeployExitCodePrecedence -CurrentCode $exitCode -CandidateCode 1
}
finally {
    try {
        Close-DeployLogger
        Unregister-DeployCancellationHandlers
        Clear-RunScopedMaskValues
    }
    catch {
        $exitCode = Resolve-DeployExitCodePrecedence -CurrentCode $exitCode -CandidateCode 1
    }
}

exit $exitCode
