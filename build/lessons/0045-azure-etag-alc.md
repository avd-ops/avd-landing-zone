# 0045. `[Azure.ETag]` fails by name when `Az.Accounts` isolates `Azure.Core.dll`

- **Area:** Ops scripts, Sandbox runs
- **Found in / fixed by:** running batch `b20261209-0358` group `G2` locally on `Az.Accounts 5.5.1` / `Az.Storage 9.7.1`

## What happened
`Invoke-AvdSandboxBatch.ps1 -BatchId b20261209-0358 -Group G2` stopped at `start` before opening a spend run with `The runner stopped on an error: Unable to find type [Azure.ETag].` (at `scripts/ops/AvdSpend.psm1`, inside `Write-AvdRecordStoreBlob`), and `Saving the results failed: Unable to find type [Azure.ETag].`

## Why
Newer `Az.Accounts` (`5.x`) loads `Azure.Core.dll` inside an isolated `AssemblyLoadContext` rather than the default PowerShell context, so `'Azure.ETag' -as [type]` and `[Azure.ETag]` resolve to `$null` at runtime even after `Az.Storage` loads `Azure.Storage.Blobs.Models.BlobRequestConditions`.

## Fix
- `scripts/ops/AvdSpend.psm1` (`Write-AvdRecordStoreBlob`): resolve `BlobRequestConditions`, `BlobUploadOptions`, and the loaded `Azure.ETag` `RuntimeType` directly from `$client.GetType().Assembly` (`$condType.GetProperty('IfNoneMatch').PropertyType.GenericTypeArguments[0]`) and invoke `$etagType::new($ETag)` / `$etagType::All`.

## Guard
- `build/tests/SandboxRuns.Tests.ps1`: AST guard failing if `scripts/ops/AvdSpend.psm1` references `[Azure.ETag]`, `[Azure.Storage.Blobs.Models.BlobRequestConditions]`, or `[Azure.Storage.Blobs.Models.BlobUploadOptions]` directly.

## Rule
Never hardcode `[Azure.ETag]` or `Azure.Storage.Blobs.Models.*` type literals in ops modules; derive the runtime types from `$client.GetType().Assembly`.
