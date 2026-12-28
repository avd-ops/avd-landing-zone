#requires -Version 7.2
# Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.
# SUPERSEDED (ADR 0066): Superseded for benchmark and FederalAVD lab runs by avd-benchmark (scripts/runner/ and infra/guard/).

<#
.SYNOPSIS
  Records a person's go on a sandbox batch: checks "go batch <id> $<total>" against batch.json and
  writes approval.json next to it (docs/sandbox-runs.md).

.DESCRIPTION
  Run from Azure Cloud Shell (PowerShell). Without -Phrase it asks you to type the phrase: the
  person typing is the approval. The phrase must name this batch and its exact total, and the
  approval is bound to the batch file's hash, so any later change to the batch voids it.

  -Via environment is for a CI job whose protected environment a reviewer approved; the job passes
  the phrase. A model or an agent never approves: it can build and price a batch, never type the go.

.PARAMETER BatchId
  Batch ID (`bYYYYMMDD-HHMM` or `bYYYYMMDD-<alnum>`) to approve from records.

.PARAMETER BatchPath
  Path to an explicit `batch.json` file to approve instead of resolving by `-BatchId`.

.PARAMETER Phrase
  Optional approval phrase (`go batch <id> $<total>`); prompted interactively when omitted.

.PARAMETER ApprovedBy
  Operator label recorded in `approval.json` (defaults to `operator`).

.PARAMETER Via
  Approval channel (`cloudshell` or `environment`).

.PARAMETER SubscriptionId
  Target sandbox subscription ID for resolving the run store when `-RunStoreSubscriptionId` is omitted.

.PARAMETER RunStoreSubscriptionId
  Central run store subscription ID (defaults to `$env:AVD_RUNSTORE_SUBSCRIPTION_ID`).

.PARAMETER GuardSubscriptionId
  Guard subscription ID for detached batch approvals (defaults to `$env:AVD_GUARD_SUBSCRIPTION_ID`).

.PARAMETER RecordsPath
  Local records cache directory.

.PARAMETER RecordsPrefix
  Optional run-store blob prefixes to pull instead of listing every historical record.

.PARAMETER Local
  Read and write records on local disk only without syncing the Azure run store.

.PARAMETER Now
  Override timestamp used when recording approval metadata.

.PARAMETER Fix
  Install missing PowerShell modules (`CurrentUser` scope) if needed.

.EXAMPLE
  ./scripts/ops/Approve-AvdSandboxBatch.ps1 -BatchId b20261021-1700
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory, ParameterSetName = 'Id')][ValidatePattern('^b\d{8}-(?:\d{4}|[a-z0-9]{2,8})$')][string] $BatchId,
  [Parameter(Mandatory, ParameterSetName = 'Path')][string] $BatchPath,
  [string] $Phrase,
  [string] $ApprovedBy = 'operator',
  [ValidateSet('cloudshell', 'environment')][string] $Via = 'cloudshell',
  [string] $SubscriptionId,
  [string] $RunStoreSubscriptionId = $env:AVD_RUNSTORE_SUBSCRIPTION_ID,
  [string] $GuardSubscriptionId = $env:AVD_GUARD_SUBSCRIPTION_ID,
  [string] $RecordsPath,
  # Optional run-store blob prefixes (comma-separated or array) to pull instead of listing every historical record.
  [string[]] $RecordsPrefix = @(),
  [switch] $Local,
  [datetime] $Now = (Get-Date),
  [switch] $Fix
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'AvdLandingZone.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'AvdRunRecorder.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'AvdSpend.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'AvdSandboxBatch.psm1') -Force
if (-not $RecordsPath) { $RecordsPath = Get-AvdRecordsDefaultPath }

$store = $null
if ($PSCmdlet.ParameterSetName -eq 'Id') {
  $subId = if ($Local) { $SubscriptionId } else { (Initialize-AvdAzContext -SubscriptionId $SubscriptionId -Fix:$Fix).Subscription.Id }
  $effectivePrefix = @($RecordsPrefix | ForEach-Object { $_ -split ',' } | ForEach-Object { if ($null -ne $_) { $_.Trim() } } | Where-Object { $_ })
  if ($effectivePrefix.Count -eq 0 -and -not $env:AVD_RECORDS_PREFIX -and $BatchId -match '^b(\d{4})(\d{2})') {
    $effectivePrefix = @("queue/$($Matches[1])-$($Matches[2])/$BatchId/")
  }
  $store = Open-AvdRunRecordStore -RecordsPath $RecordsPath -SubscriptionId $subId -RunStoreSubscriptionId $RunStoreSubscriptionId -Prefix $effectivePrefix -Local:$Local
  $BatchPath = Get-ChildItem -Path (Join-Path $RecordsPath 'queue') -Recurse -Filter 'batch.json' -ErrorAction SilentlyContinue |
    Where-Object { $_.Directory.Name -eq $BatchId } | Select-Object -First 1 -ExpandProperty FullName
  if (-not $BatchPath) { throw "No batch $BatchId in $RecordsPath. Build it with New-AvdSandboxBatch.ps1." }
}
$batch = Get-Content -LiteralPath $BatchPath -Raw | ConvertFrom-Json -Depth 30 -AsHashtable
if ($batch.hash -ne (Get-AvdBatchHash -Batch $batch)) { throw 'batch.json was changed after it was built. Rebuild the batch (New-AvdSandboxBatch.ps1).' }
$path = Join-Path (Split-Path $BatchPath) 'approval.json'
if (Test-Path -LiteralPath $path) { throw "Batch $($batch.batchId) already has an approval ($path). An approval is given once; to change the batch, build a new one." }

Get-Content -LiteralPath (Join-Path (Split-Path $BatchPath) 'batch.md') -ErrorAction SilentlyContinue | Select-Object -First 30 | Write-Host
if (-not $Phrase) {
  if ($Via -ne 'cloudshell') { throw '-Phrase is required with -Via environment.' }
  Write-Host ''
  $Phrase = Read-Host ('Type the go phrase to approve this batch (go batch {0} ${1:N2}), or press Enter to stop' -f $batch.batchId, $batch.total)
  if (-not $Phrase.Trim()) { Write-Host 'Not approved. Nothing was written.'; exit 1 }
}
$approval = Get-AvdBatchApproval -Batch $batch -Phrase $Phrase -ApprovedBy $ApprovedBy -Via $Via -Now $Now
$approval | ConvertTo-Json -Depth 5 | Set-Content -Path $path -Encoding utf8NoBOM
if ($store) {
  $approvalRel = [IO.Path]::GetRelativePath($RecordsPath, $path) -replace '\\', '/'
  Save-AvdRunRecordStore -Store $store -Only @($approvalRel)
}
$effectiveGuardSub = $GuardSubscriptionId
if (-not $Local -and $effectiveGuardSub) {
  if ($Via -eq 'cloudshell') {
    $guardStore = Get-AvdGuardStoreName -SubscriptionId $effectiveGuardSub
    $gCtx = New-AzStorageContext -StorageAccountName $guardStore -UseConnectedAccount
    $null = Set-AzStorageBlobContent -File $path -Container 'approvals' -Blob "$($batch.batchId)/approval.json" -Context $gCtx -Force -ErrorAction Stop
    Write-Host "Uploaded approval to guard approvals store ($guardStore/approvals/$($batch.batchId)/approval.json)." -ForegroundColor DarkGray
  } else {
    Write-Host "Skipping guard approvals upload (-Via $Via): guard approvals container is operator-writable only (-Via cloudshell)." -ForegroundColor DarkGray
  }
}
Write-Host ('Approved: batch {0} at ${1:N2}, by {2} via {3}. Recorded in {4}' -f $batch.batchId, $batch.total, $ApprovedBy, $Via, $path) -ForegroundColor Green
