# Personal project, not for production, provided as is; not affiliated with the author's employer or Microsoft.
#Requires -Version 7.0

<#
.SYNOPSIS
Orchestrates pinned Azure/FederalAVD deployments, spend gates, resume reconciliation, handoff exports, and ordered lab teardown.

.DESCRIPTION
PowerShell 7+ CLI orchestration harness backed by FederalAvdDeploy.psm1.
Implements the same Azure/FederalAVD state machine, written-cost-estimate/v2 spend gates, security guardrails,
and federalavd-handoff/v1 contract as /deploy/ with zero external TUI, JSON-Schema, or az CLI dependencies.

.PARAMETER ConfigFile
Path to a deploy-config/v1 JSON configuration file validated against site/deploy/deploy-config.schema.json.

.PARAMETER IntakeFile
Optional Step 0 local intake JSON file (for example, avd-assess C19 or avd-current-state C11 facts).

.PARAMETER FederalAvdPath
Path to a local Azure/FederalAVD git checkout verified fail-closed against the pinned 40-character commit SHA.

.PARAMETER Resume
Path to an existing deploy-checkpoint.json file validated against site/deploy/deploy-checkpoint.schema.json. Alias: CheckpointFile.

.PARAMETER TenantId
Explicit Microsoft Entra tenant GUID required alongside ApprovedSubscriptions in unattended Resume, Teardown, Pause, or ResumePaused runs.

.PARAMETER ApprovedSubscriptions
Explicit array of approved Azure subscription GUIDs allowed to receive queries, deployments, lifecycle mutations, or teardown actions.

.PARAMETER ApprovedKeyVaults
Explicit Key Vault name allowlist required when UseKeyVaultLookup is enabled in unattended runs.

.PARAMETER Teardown
Runs Step 7 ordered multi-resource-group teardown in dry-run mode by default unless Execute is also supplied.

.PARAMETER Execute
Executes Step 7 teardown mutations after verifying lab markers, live deployment-operation ownership, and DiscardLastCopy.

.PARAMETER DiscardLastCopy
Explicit confirmation required before Teardown with Execute deletes logs, evidence, or backup recovery points.

.PARAMETER RequireHmac
Requires valid checkpointHmac verification during Teardown even when probeOrphans is empty and checkpointHmac is absent.

.PARAMETER Unattended
Enables non-interactive execution, prohibiting Read-Host prompts and enforcing deterministic exit-code precedence.

.PARAMETER LivePricing
Opt-in live query to the Azure Retail Prices API for Commercial standing and active meters with atomic snapshot fallback.

.PARAMETER OutputPath
Hardened local directory outside git working trees for checkpoints, handoffs, summary reports, and optional masked logs.

.PARAMETER AllowInRepo
Explicit override allowing OutputPath inside a git working tree while restricting output to summary-public-redacted.md only.

.PARAMETER Log
Enables the opt-in structured write-through masked JSONL logger inside OutputPath (incompatible with Debug).

.PARAMETER HeadlessDeviceCode
Uses device-code authentication instead of interactive browser or WAM sign-in for Az.Accounts.

.PARAMETER UseKeyVaultLookup
Retrieves active secureString deployment parameters from Azure Key Vault SecretValue after vault and expiry validation.

.PARAMETER ApproveEstimate
Pre-approved finite positive USD spending ceiling compared against totalCeilingUsd in unattended runs.

.PARAMETER ApproveEstimateDigest
Lowercase 64-character SHA-256 hex digest matching canonical resolvedConfig plus written-cost-estimate/v2.

.PARAMETER ApprovalExpiresUtc
Optional ISO-8601 UTC Z expiration timestamp bounding unattended approval validity.

.PARAMETER ConfirmManagedHsmSoftDeleteBilling
Explicit acknowledgment required whenever resolved defaults activate CustomerManagedHSM soft-delete hourly billing.

.PARAMETER GoBatchRef
Auditable operator spend-approval reference matching 'go batch <id> $<amount>' with amount >= totalCeilingUsd.

.PARAMETER AllowSmallUnknownCeiling
Explicit opt-in allowing an unknown meter ceiling below the contract-pinned minFloorUsd threshold.

.PARAMETER SmallCeilingJustification
Mandatory rationale (max 240 characters) recorded in writtenCostEstimate when AllowSmallUnknownCeiling is supplied.

.PARAMETER AllowExtendedDeadline
Explicit opt-in allowing teardownDeadlineUtc beyond the 14-day lab maximum on Interactive or Config runs; requires ExtendedDeadlineJustification.

.PARAMETER ExtendedDeadlineJustification
Mandatory non-empty rationale (max 240 characters, control/ANSI stripped) persisted in deploy-checkpoint.json when AllowExtendedDeadline is supplied.

.PARAMETER NowUtc
Optional deterministic UTC reference timestamp (ISO-8601 Z or DateTimeOffset) used for deadline, horizon, pricing, and resume checks.

.PARAMETER EstimateOnly
Validates ConfigFile against deploy-config.schema.json and runs offline Get-DeployCostEstimate (or Tier 2 probe worst-case estimate when combined with -PreflightOnly -LiveEgressProbe) without Azure mutations or Az sign-in.

.PARAMETER PreflightOnly
Runs Step 2 preflight including A6 Tier 1 brownfield subnet inspection (and opt-in Tier 2 live egress probe when -LiveEgressProbe is supplied) without deploying FederalAVD stages.

.PARAMETER LiveEgressProbe
Opt-in A6 Tier 2 ephemeral Ubuntu 24.04 LTS egress probe inside the brownfield subnet; requires -PreflightOnly.

.PARAMETER ProbeResourceGroupName
Optional pre-existing Resource Group name in the brownfield subnet subscription for placing A6 Tier 2 probe resources (requires -LiveEgressProbe).

.PARAMETER ProbeImageVersion
Optional explicit numeric Ubuntu 24.04 LTS Marketplace image version (for example, 24.04.202612220) overriding probe-contract.json (requires -LiveEgressProbe).

.PARAMETER Pause
Executes A7 checkpoint-scoped lab hibernation (drain hosts, suspend scaling plans, deallocate owned VMs and eligible run-owned Azure Firewalls, and report residual burn).

.PARAMETER Force
Interactive-only override allowing -Pause when active user sessions exist or when Firewall safety guards trigger; requires -ForceRationale.

.PARAMETER ForceRationale
Mandatory non-empty rationale (10-500 Unicode runes, control/ANSI/bidi stripped) recorded in pausedState when -Force is supplied.

.PARAMETER KeepFirewall
Retains any run-owned Azure Firewall running during -Pause (mutually exclusive with -IncludeFirewall).

.PARAMETER IncludeFirewall
Opts in to deallocating run-owned Azure Firewall on non-lab deployments during -Pause (mutually exclusive with -KeepFirewall).

.PARAMETER ResumePaused
Executes A7 checkpoint-scoped wake-up from a paused or partially paused checkpoint (re-allocates Firewall, starts VMs, restores AllowNewSession and ScalingPlanEnabled).

.PARAMETER HmacKeyDirectory
Optional hardened local directory containing checkpoint-hmac.key used for signing and verifying deploy-checkpoint.json.

.PARAMETER ContractRoot
Optional override root directory containing pinned contract, schema, and pricing snapshot artifacts (supports either a repo-shaped root or a flat vendored directory).
#>
[CmdletBinding(DefaultParameterSetName = 'Interactive')]
param(
    [Parameter(Mandatory, ParameterSetName = 'Config')]
    [string]$ConfigFile,

    [Parameter(ParameterSetName = 'Interactive')]
    [Parameter(ParameterSetName = 'Config')]
    [string]$IntakeFile,

    [Parameter(ParameterSetName = 'Interactive')]
    [Parameter(ParameterSetName = 'Config')]
    [Parameter(ParameterSetName = 'Resume')]
    [string]$FederalAvdPath,

    [Alias('CheckpointFile')]
    [Parameter(Mandatory, ParameterSetName = 'Resume')]
    [Parameter(ParameterSetName = 'Teardown')]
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
    [switch]$RequireHmac,

    [Parameter(ParameterSetName = 'Config')]
    [Parameter(ParameterSetName = 'Resume')]
    [Parameter(ParameterSetName = 'Teardown')]
    [Parameter(ParameterSetName = 'Pause')]
    [Parameter(ParameterSetName = 'ResumePaused')]
    [switch]$Unattended,

    [Parameter(ParameterSetName = 'Interactive')]
    [Parameter(ParameterSetName = 'Config')]
    [Parameter(ParameterSetName = 'Resume')]
    [Parameter(ParameterSetName = 'Pause')]
    [switch]$LivePricing,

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
    [string]$ApprovalExpiresUtc,

    [Parameter(ParameterSetName = 'Config')]
    [Parameter(ParameterSetName = 'Resume')]
    [switch]$ConfirmManagedHsmSoftDeleteBilling,

    [Parameter(ParameterSetName = 'Config')]
    [Parameter(ParameterSetName = 'Resume')]
    [string]$GoBatchRef,

    [Parameter(ParameterSetName = 'Config')]
    [Parameter(ParameterSetName = 'Resume')]
    [switch]$AllowSmallUnknownCeiling,

    [Parameter(ParameterSetName = 'Config')]
    [Parameter(ParameterSetName = 'Resume')]
    [string]$SmallCeilingJustification,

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
    [switch]$LiveEgressProbe,

    [Parameter(ParameterSetName = 'Config')]
    [string]$ProbeResourceGroupName,

    [Parameter(ParameterSetName = 'Config')]
    [string]$ProbeImageVersion,

    [Parameter(Mandatory, ParameterSetName = 'Pause')]
    [switch]$Pause,

    [Parameter(ParameterSetName = 'Pause')]
    [switch]$Force,

    [Parameter(ParameterSetName = 'Pause')]
    [string]$ForceRationale,

    [Parameter(ParameterSetName = 'Pause')]
    [switch]$KeepFirewall,

    [Parameter(ParameterSetName = 'Pause')]
    [switch]$IncludeFirewall,

    [Parameter(Mandatory, ParameterSetName = 'ResumePaused')]
    [switch]$ResumePaused,

    [Parameter(ParameterSetName = 'Config')]
    [Parameter(ParameterSetName = 'Resume')]
    [Parameter(ParameterSetName = 'Teardown')]
    [Parameter(ParameterSetName = 'Pause')]
    [Parameter(ParameterSetName = 'ResumePaused')]
    [string]$HmacKeyDirectory,

    [Parameter()]
    [string]$ContractRoot
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$modulePath = Join-Path $PSScriptRoot 'FederalAvdDeploy.psm1'
Import-Module -Name $modulePath -Force

$exitCode = 0
$debugRequested = $PSBoundParameters.ContainsKey('Debug')

try {
    if ($Log -and $debugRequested) {
        throw 'Cannot combine -Log with -Debug.'
    }

    Register-DeployCancellationHandlers

    $cliParams = @{
        ParameterSetName                   = $PSCmdlet.ParameterSetName
        ConfigFile                         = $ConfigFile
        IntakeFile                         = $IntakeFile
        FederalAvdPath                     = $FederalAvdPath
        Resume                             = $Resume
        TenantId                           = $TenantId
        ApprovedSubscriptions              = $ApprovedSubscriptions
        ApprovedKeyVaults                  = $ApprovedKeyVaults
        Teardown                           = $Teardown
        Execute                            = $Execute
        DiscardLastCopy                    = $DiscardLastCopy
        Unattended                         = $Unattended
        LivePricing                        = $LivePricing
        OutputPath                         = $OutputPath
        AllowInRepo                        = $AllowInRepo
        Log                                = $Log
        HeadlessDeviceCode                 = $HeadlessDeviceCode
        UseKeyVaultLookup                  = $UseKeyVaultLookup
        ApproveEstimate                    = $ApproveEstimate
        ApproveEstimateDigest              = $ApproveEstimateDigest
        ApprovalExpiresUtc                 = $ApprovalExpiresUtc
        ConfirmManagedHsmSoftDeleteBilling = $ConfirmManagedHsmSoftDeleteBilling
        GoBatchRef                         = $GoBatchRef
        AllowSmallUnknownCeiling           = $AllowSmallUnknownCeiling
        SmallCeilingJustification          = $SmallCeilingJustification
        AllowExtendedDeadline              = $AllowExtendedDeadline
        ExtendedDeadlineJustification      = $ExtendedDeadlineJustification
        NowUtc                             = $NowUtc
        EstimateOnly                       = $EstimateOnly
        PreflightOnly                      = $PreflightOnly
        LiveEgressProbe                    = $LiveEgressProbe
        ProbeResourceGroupName             = $ProbeResourceGroupName
        ProbeImageVersion                  = $ProbeImageVersion
        Pause                              = $Pause
        Force                              = $Force
        ForceRationale                     = $ForceRationale
        KeepFirewall                       = $KeepFirewall
        IncludeFirewall                    = $IncludeFirewall
        ResumePaused                       = $ResumePaused
        RequireHmac                        = $RequireHmac
        HmacKeyDirectory                   = $HmacKeyDirectory
        ContractRoot                       = $ContractRoot
        DebugRequested                     = $debugRequested
    }

    $resultCode = Invoke-FederalAvdCli @cliParams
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
