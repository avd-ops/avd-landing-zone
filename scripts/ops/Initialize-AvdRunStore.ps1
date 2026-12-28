#requires -Version 7.2
# Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.
# SUPERSEDED (ADR 0066): Superseded for benchmark and FederalAVD lab runs by avd-benchmark (scripts/runner/ and infra/guard/).

<#
.SYNOPSIS
  Sets up the run store once per subscription: durable storage for recorded runs
  (build/specs/run-recorder-spec.md sections 6.3, 9.2 and 9.3).

.DESCRIPTION
  Run from Azure Cloud Shell (PowerShell). Deploys bicep/recorder/main.bicep: the resource group
  avdlz-runs-rg, one StorageV2 LRS account with shared keys off and Entra sign-in only, the 'runs'
  container, a lifecycle rule that moves old runs to cooler tiers and never deletes, and the
  Activity Log export to the store. You get Storage Blob Data Contributor on that account only.

  It also sets up the deadline teardown for sandbox batches (decision 0021): an Automation account
  (aa-avdlz-runs) with the runbook scripts/automation/Invoke-AvdSandboxDeadline.ps1 pinned to this
  checkout's commit, whose identity may read and delete resource groups and deallocate VMs (a
  custom role on the subscription) and use the records container. A batch group arms it before it
  starts, so a group whose Cloud Shell died is still torn down. It costs nothing while idle; jobs
  use the 500 free Automation minutes a month. -NoDeadlineTeardown leaves it out.

  The run store is outside every landing zone, so cleanup never removes it. Running this again
  updates it in place.

  Before deploying it checks:
    - Defender for Storage: if the plan is on, it bills each storage account per month, so this
      refuses without -AcceptDefenderCharge.
    - The private companion repo (-PrivateRepo, or AVD_PRIVATE_REPO): owner/repo, and private.
      Checked with the GitHub CLI when it is signed in (gh auth login, device code).

  Supports -WhatIf: the checks run, nothing is deployed.

.PARAMETER Location
  Azure region for the run store (defaults to `$env:AVD_LOCATION`).

.PARAMETER TeardownLogs
  Log retention action for teardown (`Keep`, `Ask`, or `Delete`).

.PARAMETER PrivateRepo
  Private companion repository (`owner/repo`; defaults to `$env:AVD_PRIVATE_REPO`).

.PARAMETER AcceptDefenderCharge
  Acknowledge monthly Defender for Storage billing if the plan is enabled on the subscription.

.PARAMETER NoActivityLogExport
  Skip configuring Activity Log export to the run store.

.PARAMETER NoDeadlineTeardown
  Omit the Automation account deadline teardown (`aa-avdlz-runs`).

.PARAMETER DeadlineRunbookUri
  Raw URI of `Invoke-AvdSandboxDeadline.ps1` at a commit or tag (defaults to `$env:AVD_DEADLINE_RUNBOOK_URI`).

.PARAMETER RunnerPrincipalId
  Object ID of `id-avdlz-runner` when wiring the central run store or target subscriptions.

.PARAMETER Guard
  Deploy the guard resource group (`rg-avdlz-guard`, approvals store, `id-avdlz-runner`, `aa-avdlz-guard`).

.PARAMETER GuardRunbookUri
  Raw URI of `Invoke-AvdDetachedGuardStop.ps1` at a commit or tag (defaults to `$env:AVD_GUARD_RUNBOOK_URI`).

.PARAMETER GuardPrincipalId
  Object ID of `aa-avdlz-guard` managed identity when binding target subscriptions without `-Guard`.

.PARAMETER DeadlinePrincipalId
  Object ID of `aa-avdlz-runs` managed identity when binding cross-subscription deadline access.

.PARAMETER TargetSubscriptionId
  One or more target sandbox subscription IDs to bind with `bicep/recorder/runner-target.bicep`.

.PARAMETER SubscriptionId
  Subscription ID hosting the run store (or guard resources when `-Guard` is set).

.EXAMPLE
  ./scripts/ops/Initialize-AvdRunStore.ps1 -Location northcentralus -PrivateRepo <owner>/<repo>

.EXAMPLE
  ./scripts/ops/Initialize-AvdRunStore.ps1 -Location northcentralus -TeardownLogs Ask -WhatIf
#>
[CmdletBinding(SupportsShouldProcess)]
param(
  [string] $Location = $env:AVD_LOCATION,
  [ValidateSet('Keep', 'Ask', 'Delete')][string] $TeardownLogs = 'Keep',
  [string] $PrivateRepo = $env:AVD_PRIVATE_REPO,
  [switch] $AcceptDefenderCharge,
  [switch] $NoActivityLogExport,
  # Leave out the deadline teardown for sandbox batches (decision 0021). Batches then need -NoDeadlineTeardown too.
  [switch] $NoDeadlineTeardown,
  # The deadline runbook's raw URL at a commit or v* tag. Default: this checkout's commit, when GitHub has it.
  [string] $DeadlineRunbookUri = $env:AVD_DEADLINE_RUNBOOK_URI,
  # Object (principal) ID of id-avdlz-runner when wiring the central run store or target subscriptions.
  [string] $RunnerPrincipalId = $env:AVD_RUNNER_PRINCIPAL_ID,
  # Deploy the guard resource group (rg-avdlz-guard, approvals store, id-avdlz-runner, aa-avdlz-guard).
  [switch] $Guard,
  # The guard Layer 4 stop runbook raw URL at a commit or v* tag. Default: this checkout's commit.
  [string] $GuardRunbookUri = $env:AVD_GUARD_RUNBOOK_URI,
  # Object ID of aa-avdlz-guard SystemAssigned identity when binding target subscriptions without -Guard.
  [string] $GuardPrincipalId = $env:AVD_GUARD_PRINCIPAL_ID,
  # Object ID of central aa-avdlz-runs SystemAssigned identity when binding cross-sub target deadline access.
  [string] $DeadlinePrincipalId = $env:AVD_DEADLINE_PRINCIPAL_ID,
  # One or more target sandbox subscriptions to bind with bicep/recorder/runner-target.bicep.
  [string[]] $TargetSubscriptionId = @(),
  [string] $SubscriptionId
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'AvdLandingZone.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'AvdRunRecorder.psm1') -Force

$ctx = Initialize-AvdAzContext -SubscriptionId $SubscriptionId
Clear-AvdCheckResult
$subId = $ctx.Subscription.Id
$deployStore = (-not $Guard) -and ($Location -or ($TargetSubscriptionId.Count -eq 0))
$name = if ($Guard) { Get-AvdGuardStoreName -SubscriptionId $subId } else { Get-AvdRunStoreName -SubscriptionId $subId }
Write-Host "$(if ($Guard) { 'Guard scope' } else { 'Run store' }) - '$($ctx.Subscription.Name)'" -ForegroundColor White
Write-AvdSection 'Checks'

$root = Join-Path $PSScriptRoot '../..'
function Resolve-PinnedRunbook([string] $ScriptRel, [string] $GivenUri) {
  if ($GivenUri) { return $GivenUri }
  $sha = "$(git -C $root rev-parse HEAD 2>$null)".Trim()
  $origin = "$(git -C $root remote get-url origin 2>$null)".Trim()
  $onRemote = [bool]$sha -and [bool]"$(git -C $root branch -r --contains $sha 2>$null)".Trim()
  Get-AvdPinnedRunbookUri -Origin $origin -Sha $sha -OnRemote $onRemote -Script $ScriptRel
}

if (($deployStore -or $Guard) -and -not $Location) {
  Add-AvdCheckResult 'Run store' 'Region' 'Fail' -Id 'runstore-location' -Remediation 'Pass -Location (the region your standing resources use), or set AVD_LOCATION.'
}

if ($deployStore -or $Guard) {
  # Defender for Storage bills per storage account per month, which could cost more than the store itself.
  Write-Host '  Reading the Defender for Storage plan...' -ForegroundColor DarkGray
  $pricing = Invoke-AvdArm -Path "/subscriptions/$subId/providers/Microsoft.Security/pricings/StorageAccounts?api-version=2024-01-01" -AllowNotFound
  $defenderOn = $pricing -and $pricing.properties.pricingTier -eq 'Standard'
  if (-not $defenderOn) {
    Add-AvdCheckResult 'Run store' 'Defender for Storage plan is off (no per-account charge)' 'Pass' -Id 'runstore-defender'
  }
  elseif ($AcceptDefenderCharge) {
    Add-AvdCheckResult 'Run store' 'Defender for Storage plan is on: this adds one storage account to it' 'Warn' -Id 'runstore-defender' `
      -Detail 'Accepted with -AcceptDefenderCharge. The cost estimate lists it as its own line.' -Data @{ defender = 'on'; accepted = $true }
  }
  else {
    Add-AvdCheckResult 'Run store' 'Defender for Storage plan is on' 'Fail' -Id 'runstore-defender' `
      -Detail 'The plan bills each storage account per month, which adds a monthly charge.' `
      -Remediation 'Check the per-account price for your region, then run this again with -AcceptDefenderCharge, or disable Defender for Storage in the plumbing subscription.' -Data @{ defender = 'on'; accepted = $false }
  }
}

$deadlineUri = ''
$guardUri = ''

if ($Guard) {
  $guardScript = 'scripts/automation/Invoke-AvdDetachedGuardStop.ps1'
  $GuardRunbookUri = Resolve-PinnedRunbook $guardScript $GuardRunbookUri
  if ($GuardRunbookUri -and -not (Test-AvdPinnedRunbookUri -Uri $GuardRunbookUri -Script $guardScript)) {
    Add-AvdCheckResult 'Guard' 'Guard stop runbook' 'Fail' -Id 'guard-runbook' -Detail "Not a raw GitHub URL at a commit or v* tag: $GuardRunbookUri" `
      -Remediation "Set AVD_GUARD_RUNBOOK_URI to https://raw.githubusercontent.com/<owner>/<repo>/<commit>/$guardScript, or leave it empty to pin this checkout."
  }
  elseif (-not $GuardRunbookUri) {
    Add-AvdCheckResult 'Guard' 'Guard stop runbook' 'Fail' -Id 'guard-runbook' -Detail "This checkout's commit is not on a GitHub remote, so Automation can't download the runbook at it." `
      -Remediation 'Run from a pushed commit or a release tag (git pull), or set AVD_GUARD_RUNBOOK_URI to the runbook''s raw URL at a commit.'
  }
  else {
    $guardUri = $GuardRunbookUri
    Add-AvdCheckResult 'Guard' 'Layer 4 guard stop runbook' 'Pass' -Id 'guard-runbook' -Detail "Runbook: $guardUri" -Data @{ runbookUri = $guardUri }
    $accounts = @(Invoke-AvdArm -Path "/subscriptions/$subId/providers/Microsoft.Automation/automationAccounts?api-version=2023-11-01" -AllowNotFound | ForEach-Object { $_.value } | Where-Object { $_ })
    $others = @($accounts | Where-Object { $_.name -ne 'aa-avdlz-guard' -and $Location -and ($_.location -replace ' ', '') -eq ($Location -replace ' ', '').ToLower() })
    if ($others.Count -ge 2) {
      Add-AvdCheckResult 'Guard' "Automation accounts in $Location" 'Warn' -Id 'guard-automation-quota' -Detail "$($others.Count) already exist there; pay-as-you-go subscriptions allow two per region." -Data @{ others = $others.Count }
    }
  }
}

if ($deployStore) {
  # The private companion repo (spec section 9.3): owner/repo, and private, checked before anything is copied there.
  if (-not $PrivateRepo) {
    Add-AvdCheckResult 'Run store' 'Private companion repo' 'Skip' -Id 'runstore-repo' -Detail 'None set: copies to GitHub are off until you set AVD_PRIVATE_REPO.'
  }
  elseif (-not (Test-AvdPrivateRepoName $PrivateRepo)) {
    Add-AvdCheckResult 'Run store' 'Private companion repo' 'Fail' -Id 'runstore-repo' -Detail "'$PrivateRepo' is not owner/repo." -Remediation 'Set AVD_PRIVATE_REPO to owner/repo.'
  }
  elseif (-not (Get-Command gh -ErrorAction SilentlyContinue)) {
    Add-AvdCheckResult 'Run store' 'Private companion repo' 'Warn' -Id 'runstore-repo' -Detail 'The GitHub CLI is not installed, so the repo was not checked.' `
      -Remediation 'Copies check the repo again before every write.'
  }
  else {
    Write-Host "  Checking $PrivateRepo with the GitHub CLI..." -ForegroundColor DarkGray
    $out = gh api "repos/$PrivateRepo" --jq '.private' 2>&1
    if ($LASTEXITCODE) {
      Add-AvdCheckResult 'Run store' 'Private companion repo' 'Fail' -Id 'runstore-repo' -Detail "gh api repos/$PrivateRepo failed: $out" `
        -Remediation 'Sign in with gh auth login (device code), and check the repo exists and you can see it.'
    }
    elseif ("$out".Trim() -ne 'true') {
      Add-AvdCheckResult 'Run store' 'Private companion repo is private' 'Fail' -Id 'runstore-repo-public' -Detail "$PrivateRepo is public." `
        -Remediation 'Run records hold tenant names and IDs: use a private repository.'
    }
    else {
      Add-AvdCheckResult 'Run store' "Private companion repo $PrivateRepo is private" 'Pass' -Id 'runstore-repo'
    }
  }

  # The deadline teardown's runbook, pinned to a commit Automation can download (never master).
  $deadlineScript = 'scripts/automation/Invoke-AvdSandboxDeadline.ps1'
  if ($NoDeadlineTeardown) {
    Add-AvdCheckResult 'Run store' 'Deadline teardown for sandbox batches' 'Skip' -Id 'runstore-deadline' -Detail 'Left out (-NoDeadlineTeardown): a batch group whose Cloud Shell dies keeps billing until someone tears it down.'
  }
  else {
    $DeadlineRunbookUri = Resolve-PinnedRunbook $deadlineScript $DeadlineRunbookUri
    if ($DeadlineRunbookUri -and -not (Test-AvdPinnedRunbookUri -Uri $DeadlineRunbookUri -Script $deadlineScript)) {
      Add-AvdCheckResult 'Run store' 'Deadline teardown runbook' 'Fail' -Id 'runstore-deadline' -Detail "Not a raw GitHub URL at a commit or v* tag: $DeadlineRunbookUri" `
        -Remediation "Set AVD_DEADLINE_RUNBOOK_URI to https://raw.githubusercontent.com/<owner>/<repo>/<commit>/$deadlineScript, or leave it empty to pin this checkout."
    }
    elseif (-not $DeadlineRunbookUri) {
      Add-AvdCheckResult 'Run store' 'Deadline teardown runbook' 'Fail' -Id 'runstore-deadline' -Detail "This checkout's commit is not on a GitHub remote, so Automation can't download the runbook at it." `
        -Remediation 'Run from a pushed commit or a release tag (git pull), or set AVD_DEADLINE_RUNBOOK_URI to the runbook''s raw URL at a commit.'
    }
    else {
      $deadlineUri = $DeadlineRunbookUri
      Add-AvdCheckResult 'Run store' 'Deadline teardown for sandbox batches' 'Pass' -Id 'runstore-deadline' -Detail "Runbook: $deadlineUri" -Data @{ runbookUri = $deadlineUri }
      Write-Host '  Counting Automation accounts in the region...' -ForegroundColor DarkGray
      $accounts = @(Invoke-AvdArm -Path "/subscriptions/$subId/providers/Microsoft.Automation/automationAccounts?api-version=2023-11-01" -AllowNotFound | ForEach-Object { $_.value } | Where-Object { $_ })
      $others = @($accounts | Where-Object { $_.name -ne 'aa-avdlz-runs' -and $Location -and ($_.location -replace ' ', '') -eq ($Location -replace ' ', '').ToLower() })
      if ($others.Count -ge 2) {
        Add-AvdCheckResult 'Run store' "Automation accounts in $Location" 'Warn' -Id 'runstore-automation-quota' -Detail "$($others.Count) already exist there; pay-as-you-go subscriptions allow two per region, so this one or a landing zone's auto shutdown may be refused." `
          -Remediation 'Put the run store in another region (-Location), or ask for a quota increase.' -Data @{ others = $others.Count }
      }
    }
  }
}

if ($TargetSubscriptionId.Count -gt 0 -and (-not $Guard) -and (-not $RunnerPrincipalId -or -not $GuardPrincipalId)) {
  Add-AvdCheckResult 'Target RBAC' 'Runner and guard principal IDs' 'Fail' -Id 'target-principals' `
    -Detail 'Pass -RunnerPrincipalId and -GuardPrincipalId (or run with -Guard in the plumbing subscription).'
}

# Assign before piping: Get-AvdCheckResult emits one array (lesson 0009).
$all = Get-AvdCheckResult
$failed = @($all | Where-Object Status -eq 'Fail').Count
if (-not $failed) {
  $me = Get-AzADUser -SignedIn -ErrorAction Stop
  if ($Guard) {
    Write-AvdSection 'Guard scope'
    $guardParams = @{
      location            = $Location
      storageAccountName  = $name
      operatorPrincipalId = $me.Id
      guardRunbookUri     = $guardUri
    }
    if ($PSCmdlet.ShouldProcess("rg-avdlz-guard / $name in $Location", 'Deploy the guard scope')) {
      Write-Host '  Deploying the guard scope (about a minute)...' -ForegroundColor DarkGray
      $dep = New-AzSubscriptionDeployment -Name "avdlzguard-$((Get-Date).ToUniversalTime().ToString('yyyyMMddHHmmss'))" -Location $Location `
        -TemplateFile (Join-Path $PSScriptRoot '../../bicep/recorder/guard.bicep') -TemplateParameterObject $guardParams -ErrorAction Stop
      if ($dep.ProvisioningState -ne 'Succeeded') {
        Add-AvdCheckResult 'Guard' 'Guard scope deployed' 'Fail' -Id 'guard-deploy' -Detail "Deployment state: $($dep.ProvisioningState)."
      }
      else {
        if ($dep.Outputs -and $dep.Outputs['runnerPrincipalId']) { $RunnerPrincipalId = $dep.Outputs['runnerPrincipalId'].Value }
        if ($dep.Outputs -and $dep.Outputs['guardPrincipalId']) { $GuardPrincipalId = $dep.Outputs['guardPrincipalId'].Value }
        Add-AvdCheckResult 'Guard' "Guard rg-avdlz-guard / $name" 'Fixed' -Id 'guard-deploy' `
          -Detail "Runner MI: id-avdlz-runner ($RunnerPrincipalId). Layer 4: aa-avdlz-guard ($GuardPrincipalId)." `
          -Data @{ storageAccountName = $name; runnerPrincipalId = $RunnerPrincipalId; guardPrincipalId = $GuardPrincipalId }
      }
    }
    else {
      Add-AvdCheckResult 'Guard' "Would deploy rg-avdlz-guard / $name" 'Skip' -Id 'guard-deploy'
    }
  }
  elseif ($deployStore) {
    Write-AvdSection 'Run store'
    $params = @{
      location            = $Location
      storageAccountName  = $name
      operatorPrincipalId = $me.Id
      teardownLogs        = $TeardownLogs
      privateRepo         = $(if ($PrivateRepo) { $PrivateRepo } else { '' })
      exportActivityLog   = -not $NoActivityLogExport
      deadlineRunbookUri  = $deadlineUri
      runnerPrincipalId   = $(if ($RunnerPrincipalId) { $RunnerPrincipalId } else { '' })
    }
    if ($PSCmdlet.ShouldProcess("avdlz-runs-rg / $name in $Location", 'Deploy the run store')) {
      Write-Host '  Deploying the run store (about a minute)...' -ForegroundColor DarkGray
      # Not avdlz-<...>-<date>-<time>: that shape is a landing zone deployment to Get-AvdRunStatus.ps1.
      $dep = New-AzSubscriptionDeployment -Name "avdlzruns-store-$((Get-Date).ToUniversalTime().ToString('yyyyMMddHHmmss'))" -Location $Location `
        -TemplateFile (Join-Path $PSScriptRoot '../../bicep/recorder/main.bicep') -TemplateParameterObject $params -ErrorAction Stop
      if ($dep.ProvisioningState -ne 'Succeeded') {
        Add-AvdCheckResult 'Run store' 'Run store deployed' 'Fail' -Id 'runstore-deploy' -Detail "Deployment state: $($dep.ProvisioningState)."
      }
      else {
        if (-not $DeadlinePrincipalId -and $dep.Outputs -and $dep.Outputs['deadlinePrincipalId']) { $DeadlinePrincipalId = $dep.Outputs['deadlinePrincipalId'].Value }
        Add-AvdCheckResult 'Run store' "Run store avdlz-runs-rg / $name" 'Fixed' -Id 'runstore-deploy' `
          -Detail "Teardown keeps run logs: $TeardownLogs. Activity Log export: $(if ($NoActivityLogExport) { 'off' } else { 'on' }). Deadline teardown: $(if ($deadlineUri) { 'aa-avdlz-runs' } else { 'off' })." `
          -Data @{ storageAccountName = $name; teardownLogs = $TeardownLogs; deadlinePrincipalId = $DeadlinePrincipalId }
      }
    }
    else {
      Add-AvdCheckResult 'Run store' "Would deploy avdlz-runs-rg / $name" 'Skip' -Id 'runstore-deploy'
    }
  }

  if ($TargetSubscriptionId.Count -gt 0 -and $RunnerPrincipalId -and $GuardPrincipalId) {
    Write-AvdSection 'Target subscription RBAC'
    $targetLoc = if ($Location) { $Location } else { 'centralus' }
    $targetParams = @{
      runnerPrincipalId   = $RunnerPrincipalId
      guardPrincipalId    = $GuardPrincipalId
      deadlinePrincipalId = $(if ($DeadlinePrincipalId) { $DeadlinePrincipalId } else { '' })
    }
    foreach ($tSub in $TargetSubscriptionId) {
      if ($PSCmdlet.ShouldProcess("subscription $tSub", 'Deploy detached runner target RBAC')) {
        $null = Set-AzContext -SubscriptionId $tSub -ErrorAction Stop
        $dep = New-AzSubscriptionDeployment -Name "avdlzrunner-rbac-$((Get-Date).ToUniversalTime().ToString('yyyyMMddHHmmss'))" -Location $targetLoc `
          -TemplateFile (Join-Path $PSScriptRoot '../../bicep/recorder/runner-target.bicep') -TemplateParameterObject $targetParams -ErrorAction Stop
        if ($dep.ProvisioningState -ne 'Succeeded') {
          Add-AvdCheckResult 'Target RBAC' "Target RBAC in $tSub" 'Fail' -Id 'target-deploy' -Detail "Deployment state: $($dep.ProvisioningState)."
        }
        else {
          Add-AvdCheckResult 'Target RBAC' "Target RBAC bound in $tSub" 'Fixed' -Id 'target-deploy'
        }
      }
      else {
        Add-AvdCheckResult 'Target RBAC' "Would bind target RBAC in $tSub" 'Skip' -Id 'target-deploy'
      }
    }
    if ($TargetSubscriptionId.Count -gt 0 -and -not $WhatIfPreference) {
      $null = Set-AzContext -SubscriptionId $subId -ErrorAction SilentlyContinue
    }
  }
}

$summary = Write-AvdSummary
exit $(if ($summary.Failed) { 1 } else { 0 })
