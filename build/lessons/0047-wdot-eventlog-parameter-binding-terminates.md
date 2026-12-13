# 0047 — WDOT `New-EventLog` duplicate `-Source` binding terminates the script on Windows PowerShell 5.1

**Caught in:** A live Azure Image Builder run on Windows 11 24H2 multi-session (Windows PowerShell 5.1).

## What happened

A live image build downloaded WDOT `v1.1` (`f20d6b7748d01e6e6c55518e8a9496af2749ca41`), verified every file hash against `scripts/image/wdot/wdot.lock.json`, pre-created the `WDOT` event log and sources (`Initialize-AvdWdotEventLog`), and invoked `Windows_Optimization.ps1` with `$ErrorActionPreference = 'Continue'`.

Instead of completing optimizations, `Windows_Optimization.ps1` halted immediately in `Begin {}` with zero WDOT events logged (`0 event(s) since the start`) and zero services changed (`0 of 19` disabled):

```text
WDOT error (ParameterAlreadyBound,Microsoft.PowerShell.Commands.NewEventLogCommand):
Cannot bind parameter because parameter 'Source' was specified more than once.
```

`Get-AvdWdotRunProblem` (lesson 0031) caught the empty run and failed the build instead of publishing an unoptimized image.

## Why

1. WDOT `v1.1` at `f20d6b77` calls `New-EventLog -Source $EventSources @EVT @sHT` (`Windows_Optimization.ps1:160`), where `$EVT` already contains `Source = 'WDOT'`.
2. In PowerShell, `ParameterAlreadyBound` is a terminating parameter-binding error, not a non-terminating cmdlet error. Neither `-ErrorAction SilentlyContinue` inside `@sHT` nor `$ErrorActionPreference = 'Continue'` in `Invoke-Wdot.ps1` can keep execution inside `Begin {}` when binding fails: the call throws out of `Windows_Optimization.ps1` to `Invoke-AvdWdot`'s `catch`, which had recorded it as a "known error".
3. Upstream WDOT already fixed the bug after the `v1.1` release tag in commit `ff2574c016c6202dbb0303a3728016ad3dbf391c` by changing both `New-EventLog` calls in `Windows_Optimization.ps1` to `New-EventLog -LogName 'WDOT' -Source $EventSources`.

## What changed

- Bumped `scripts/image/wdot/wdot.lock.json` from `f20d6b7748d01e6e6c55518e8a9496af2749ca41` to `ff2574c016c6202dbb0303a3728016ad3dbf391c`, updated the SHA-256 of `Windows_Optimization.ps1` (`aff39315...`), and removed `ParameterAlreadyBound,Microsoft.PowerShell.Commands.NewEventLogCommand` from `verify.knownErrors` (`Functions/*.ps1` were unchanged).
- Updated `scripts/image/Invoke-Wdot.ps1` and `scripts/image/wdot/README.md` comments so they no longer assume `v1.1`'s duplicate `-Source` error is benign.

## Guard

Added a Pester test in `build/tests/ImageScripts.Tests.ps1` that fails if `scripts/image/wdot/wdot.lock.json` reverts to `f20d6b7748d01e6e6c55518e8a9496af2749ca41` or re-lists `ParameterAlreadyBound,Microsoft.PowerShell.Commands.NewEventLogCommand` under `verify.knownErrors`.
