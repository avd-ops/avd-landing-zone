# 0044. `[decimal]$double` in .NET 10+ keeps binary tail digits, breaking batch hashes across PowerShell versions

- **Area:** Sandbox runs, PowerShell
- **Found in / fixed by:** approving batch `b20261209-0358` locally on PowerShell 7.7.0

## What happened
`Approve-AvdSandboxBatch.ps1 -BatchId b20261209-0358` failed on local PowerShell 7.7.0 with `batch.json was changed after it was built` even though Actions built the batch cleanly on PowerShell 7.4 (`ubuntu-latest`). `Invoke-Pester -Path ./build/tests/SandboxRuns.Tests.ps1` also failed `hashes a v1 batch exactly as it did before the move into the landing zone` (`Expected '70c336a1...', But was '3e4ba143...'`).

## Why
`ConvertTo-AvdBatchCanonical` converted `[double]` and `[single]` values with `[decimal]$Value`. On .NET 8 (PowerShell 7.4), `(decimal)(double)` rounds IEEE 754 `double` values to 15 significant decimal digits (`1.29`, `0.36`, `5.12`). On .NET 10+ (PowerShell 7.7.0), `(decimal)(double)` preserves the exact 28-digit binary approximation (`1.2900000000000000355271367880`, `0.3599999999999999866773237045`, `5.1200000000000001065814103640`), producing a different canonical JSON string and SHA-256 hash.

## Fix
- `scripts/ops/AvdSandboxBatch.psm1` (`ConvertTo-AvdBatchCanonical`): keep `[decimal]`, `[int]`, and `[long]` directly via `[decimal]`, and format `[double]` (`G15`) and `[single]` (`G7`) with `InvariantCulture` before `[decimal]::Parse(..., Float, InvariantCulture)` so canonical JSON and `Get-AvdBatchHash` match identically across PowerShell 7.4 (.NET 8) and PowerShell 7.7+ (.NET 10+).

## Guard
- `build/tests/SandboxRuns.Tests.ps1`: existing frozen v1 batch hash test (`70c336a1...`) plus `hashes binary floats like 5.12 and 0.36 at decimal precision across .NET versions`.

## Rule
Never cast binary floating-point types (`[double]`, `[single]`) directly to `[decimal]` when computing cross-version canonical JSON hashes; format to `G15` / `G7` with `InvariantCulture` first.
