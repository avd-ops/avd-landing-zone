# 0055. Data-plane blob identities without `containers/read` fail `Get-AzStorageContainer` silently

- **Area:** RBAC, Storage, Detached runner (`AvdSpend.psm1`)
- **Found in / fixed by:** PR #230, PR #231, PR #234

## What happened

After resolving the `Open-AvdRunRecordStore` early exit, detached ACI runs failed inside `Get-AvdRecordStoreBlob` with:

```text
The run store has no 'records' container. Run Initialize-AvdRunStore.ps1 again to add it (it updates the store in place).
```

Earlier attempts using unprefixed container sync also stalled inside the 1 vCPU container (75+ seconds listing 1,000+ historical blobs) and dropped comma-separated `-Prefix` values forwarded from `Invoke-AvdSandboxBatch.ps1`.

## Why

1. **`Get-AzStorageContainer` requires container-level read:** `bicep/recorder/main.bicep` grants the detached runner identity minimal data actions (`blobs/read`, `blobs/write`, and `blobs/add/action` scoped by ABAC), without `Microsoft.Storage/storageAccounts/blobServices/containers/read`. Calling `Get-AzStorageContainer -Name 'records' -ErrorAction SilentlyContinue` hit a silent `403`, returned `$null`, and triggered the fallback error claiming the container did not exist. Meanwhile `Get-AzStorageBlob` already succeeded via the same `Track2OauthToken`.
2. **Unprefixed sync & prefix forwarding:** Syncing the entire `records` container on every detached invocation lists every batch and run record ever written, and PowerShell array binding plus `Get-AvdRecordStoreBlob` needed comma-splitting of `AVD_RECORDS_PREFIX` plus a direct `BlobContainerClient` lookup (`Az.Storage` 9.x omits empty directories unless queried properly) and a fail-loud check when `queue/*` prefixes stage zero files.

## Fix

- Added `Get-AvdRecordStoreContainerClient` in `scripts/ops/AvdSpend.psm1`: calls `Get-AzStorageContainer` first, and if `$null` derives the `BlobContainerClient` directly via `SpecializedBlobExtensions::GetParentBlobContainerClient` from a `Get-AzStorageBlob` item (or `BlobServiceClient` using `BlobEndPoint` + `Track2OauthToken`). Updated `Get-AvdRecordStoreBlob` to try `Get-AzStorageBlob` before touching the container client.
- Scoped `scripts/detached/entrypoint.sh` and `Invoke-AvdSandboxBatch.ps1` with `AVD_RECORDS_PREFIX` / `-RecordsPrefix`, split comma-separated prefixes in `AvdSpend.psm1`, and failed loudly in `Open-AvdRunRecordStore` and `Get-AvdRecordStoreBlob` when a `queue/*` prefix matches or stages zero files.

## Guard

`build/tests/DetachedRuns.Tests.ps1` tests all four cases: `exports AVD_RECORDS_PREFIX in entrypoint.sh from batch metadata`, `scopes Open-AvdRunRecordStore via AVD_RECORDS_PREFIX and falls back to BlobContainerClient.GetBlobs`, `throws loudly when a requested queue prefix matches zero blobs`, `throws loudly in Open-AvdRunRecordStore when a queue prefix stages zero local files`, and `lists records blobs when Get-AzStorageContainer returns null due to blobs/read-only RBAC`.

## Rule

Never use `Get-AzStorageContainer` (which needs `containers/read`) as an existence check when a managed identity holds only `blobs/*` data actions; list blobs directly with `Get-AzStorageBlob` or construct `BlobContainerClient` from `BlobEndPoint` and `Track2OauthToken`, and always pass bounded prefixes (`AVD_RECORDS_PREFIX`) from ephemeral containers.
