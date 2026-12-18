# 0060 — Host rotation must ignore advisory Windows Update health check (`31`)

**Caught in:** Live unattended blue/green rotation run (`#6`, `b20261218-0328`) during `R1` (marketplace -> `1.0.1`, generation `a`).

## What happened

1. `deploy.sh`, test gallery creation, and `R1` host deployment (`<pfx>dsha-001`) all succeeded, and the new session host reported `Available` with `AllowNewSessions = True` within a minute of deployment completion.
2. All core AVD agent health checks passed (`HealthCheckResult = 1`), except health check `31` (`AnyActiveWindowsUpdatePresent: true`, 4 pending updates) with `HealthCheckResult = 16` and `ErrorCode = 0`.
3. `Invoke-AvdHostRotation.ps1` kept reporting `0 of 1 new host(s) Available, taking new sessions, with every health check passing` until the 90-minute rotation wait loop timed out.

## Why

`Read-SessionHost` in `scripts/ops/Invoke-AvdHostRotation.ps1` treated any entry in `sessionHostHealthCheckResults` with `healthCheckResult -ne 'HealthCheckSucceeded'` as unhealthy. When the AVD agent emits advisory Windows Update status (`healthCheckName` `31` / `AnyActiveWindowsUpdatePresent` with `healthCheckResult` `16` and `errorCode` `0`), the host is `Available` and ready for sessions, yet rotation remained stuck in `Deploy`.

## What changed

- `scripts/ops/AvdRotation.psm1`: added and exported `Get-AvdFailedHealthCheck`, which passes `HealthCheckSucceeded`/`1`, flags explicit failures/unready states (`HealthCheckFailed`, `SessionHostShutdown`, `Unknown`, `2`, `3`, `0`, empty) and non-zero `errorCode` results, and skips advisory Windows Update checks (`31` / `WindowsUpdate` / `AnyActiveWindowsUpdatePresent`) and other non-failure advisory codes when `errorCode` is `0` or absent.
- `scripts/ops/Invoke-AvdHostRotation.ps1`: updated `Read-SessionHost` to evaluate `Healthy` via `Get-AvdFailedHealthCheck` and capture `Status` and `FailedChecks`; updated `wait-hosts` to log per-host `Not ready:` diagnostics (`Write-Host`).

## Guard

- `build/tests/Rotation.Tests.ps1`: added unit tests for `Get-AvdFailedHealthCheck` (passing checks, explicit failures, advisory check `31` / `WindowsUpdateCheck` / `16` with `errorCode = 0`, and non-zero `errorCode`).
- `build/tests/offline/AzMock.psm1` and `build/tests/offline/Rotation.Scenario.ps1`: added `$h.extraChecks` mock support and attached check `31` / result `16` to `avdlzdsha-001` before the `drain` step.
