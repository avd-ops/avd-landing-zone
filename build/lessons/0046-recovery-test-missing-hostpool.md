# 0046. `Start-AvdRecoveryTest.ps1` must stop when `$lz.HostPool` is missing for `T-config` and `T-image`

- **Area:** Ops scripts, Recovery
- **Found in / fixed by:** live multi-subscription recovery drill run (T-config / T-image)

## What happened
Running `Start-AvdRecoveryTest.ps1 -Test T-config -Go` and `-Test T-image -Go` without `-SubscriptionId` in a multi-subscription Az context targeted a subscription that did not hold the deployed landing zone. `T-image` failed with `Test session host status is '' (expected Available).` while `T-config` wrote a passed `run.json` (`Control-plane redeploy matches reference snapshot with 0 unexpected drift items`) even though no host pool was read.

## Why
Unlike `T-profile` and `T-signin` (which stop with `notready` when `$lz.RecoveryVault` or `$lz.StorageAccount` is missing), `T-config` and `T-image` had no host-pool readiness check, and `T-config` fell back to a placeholder `@{ name = $lz.BaseName }` for `$srcHp` when `$lz.HostPool` was `$null`, comparing that placeholder against itself.

## Fix
- `scripts/ops/Start-AvdRecoveryTest.ps1`: stop with `notready` (`rtest-nohostpool`) naming `$($lz.BaseName)` and the active subscription before creating `run.json` whenever `$Test -in 'T-config', 'T-image'` and `-not $lz.HostPool`; remove the placeholder fallback in `T-config`.

## Guard
- `build/tests/offline/Recovery.Scenario.ps1` and `build/tests/OfflineScenarios.Tests.ps1`: `test-config-nohostpool` verifies `T-config -Go` against an empty subscription exits `1` with `status=notready`, `ids=rtest-nohostpool`, and `addedRuns=0`.

## Rule
Never fall back to a synthetic object when an Azure resource lookup returns `$null`; stop `notready` with the resource base name and active subscription before recording a drill.
