# 0054. `$null = <cmdlet> | Select-Object -First 1` inside a `catch` block silently unwinds the caller with `$null`

- **Area:** PowerShell, Detached runner (`AvdSpend.psm1`)
- **Found in / fixed by:** PR #232

## What happened

During detached ACI probe runs, the runner container launched cleanly, emitted its initial smoke heartbeat, and exited silently with zero `Write-Host` output from `Open-AvdRunRecordStore` and zero `results-G1.json` uploaded. `Start-AvdDetachedRun.ps1` saw the `t=0` heartbeat and reported healthy launch, while `Complete-AvdDetachedRun.ps1` later hit `Invalid or missing results: Missing results object`. Offline Pester tests passed before every attempt.

## Why

Inside `Open-AvdRunRecordStore`'s `catch` fallback for ARM `403` (`AuthorizationFailed`), the probe read the `records` container with:

```powershell
$null = Get-AzStorageBlob @probeParams | Select-Object -First 1
```

In PowerShell, `Select-Object -First 1` stops upstream commands once the first object arrives by throwing the internal flow-control exception `System.Management.Automation.StopUpstreamCommandsException` (`ActionPreference.Stop` / pipeline processor). Because the `Select-Object` call sat at the root of a `catch` block, that internal exception unwound `Open-AvdRunRecordStore` itself instead of ending only the statement, returning `$null` silently before `Sync-AvdRunRecordStore` ever executed. The Pester mock for `Get-AzStorageBlob` returned `@()` (zero items), so `Select-Object -First 1` never fired `StopUpstreamCommandsException` in offline tests.

## Fix

Removed `Select-Object -First 1` from `Get-AzStorageBlob` probes in `scripts/ops/AvdSpend.psm1` (`Open-AvdRunRecordStore` and `Get-AvdRecordStoreContainerClient`) and passed `-MaxCount 1` when `Get-AzStorageBlob` exposes the parameter. Added `$MaxCount` to `build/tests/offline/AzMock.psm1` for parity.

## Guard

Updated `allows Open-AvdRunRecordStore to fall back to records blob read on ARM 403` in `build/tests/DetachedRuns.Tests.ps1` to return two mock blobs (`batch.json` and `approval.json`) and assert `Should -Invoke Sync-AvdRunRecordStore -Times 1`.

## Rule

Never pipe a cmdlet into `Select-Object -First N` directly inside a `catch` block (use `-MaxCount` on the cmdlet, or index/slice after capturing `@(...)`). Always return 2+ items in Pester mocks that guard code paths with `-First 1` or multi-item pipelines.
