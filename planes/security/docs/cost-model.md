# Cost Model (`planes/security/`)

`planes/security/` follows the **no-spend-without-approval**, **never-leave-the-meter-running**, and **never-delete-the-last-copy** guardrails:

| Component | `lab` (`Auto`) | `enterprise` | Retail API Meter Name(s) |
|---|---|---|---|
| Defender for Cloud (`VirtualMachines`, `KeyVaults`, `StorageAccounts`) | **Not written** (leaves existing subscription tier unchanged; never downgrades) | `Standard` (`OnUploadMalwareScanning: False`, `SensitiveDataDiscovery: False`) | Microsoft Defender for Cloud plans |
| Azure Policy assignments (built-ins) | `Audit` (\$0) | `Deny` (\$0) | — |
| Microsoft Sentinel (`enableSentinel`) | **`false`** (day 0 disabled; zero Defender portal linkage; preflight blocks if Data Lake or Defender portal is active) | Opt-in (`enableSentinel`) | Sentinel Analysis / Data Lake |
| Log Analytics (`nearZeroSiem` preset) | `PerGB2018`, `dailyQuotaGb = 0.05` (`~1.55 GB/mo`), `31d` retention, `WVD*` routed to LA; free daily `_LogOperation` check | Configurable (`>= 5` or uncapped) | `Log Analytics: Analytics Logs Data Ingestion` |
| Cold Blob Lake (`raw-logs`, `Standard_LRS`) | Hot append blobs (`allowSharedKeyAccess: false`, `networkAcls.defaultAction = Deny`, `bypass: AzureServices`); **lake account `StorageRead`/`Write`/`Delete` excluded** | Optional `compacted-parquet` container (`blobs/add/action` write-once role, `coolAfterDays >= 30` on `blockBlob` only) | `Azure Monitor: Platform Logs Data Processed` (for `Costs to export: Yes` categories), LRS Blob Hot storage & transactions |
| Azure Activity Log Alerts | \$0 baseline rule (`< 100` all-types preflight) | Full alert & action groups | — |
| Auxiliary Logs (`auxTablesEnabled`) | Off in `lab` (not capped by `dailyQuotaGb`) | Opt-in (`go batch` gated, no cross-table joins) | `Azure Monitor: Auxiliary Logs Data Ingestion`, `Search Jobs Scanned`, `Logs Processed GB` |

Unit prices are never hardcoded in scripts; cost estimators query live regional rates from the Azure Retail Prices API by the exact meter names above.

## Cost & Teardown Controls

- `defenderTierOverride = 'Standard'` is ignored when `costProfile = 'lab'` (`deployDefenderPlans` remains `false`).
- `Remove-AvdSecurityTier.ps1` skips plans listed as `Standard` in `-PreExistingTiers` unless `-ForceDowngradeAll` is passed.
- `Remove-AvdNearZeroSiem.ps1` runs Step (0) non-destructive preflight (sole-copy `-DiscardLastCopy` / `-VerifiedBackupHash`, locked immutability, RBAC) *before* modifying Diagnostic Settings, then removes exporters -> pipelines/alerts -> sinks/identities in order.
