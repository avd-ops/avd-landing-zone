# Azure US Government (`usgov`) Parity

`planes/security/` supports `cloudProfile: 'commercial' | 'usgov'` aligned with `avd-assess` `C26` (`cloud-environments.json`):

| Setting / Capability | `commercial` | `usgov` |
|---|---|---|
| `azCloudName` | `AzureCloud` | `AzureUSGovernment` |
| `logAnalyticsWorkspaceSuffix` | `opinsights.azure.com` | `opinsights.azure.us` |
| Built-in Azure Policy GUIDs (`tenantResourceId`) | Same global built-in GUIDs | Same global built-in GUIDs |
| Defender for Cloud plans (`VirtualMachines`, `KeyVaults`, `StorageAccounts`) | Supported | Supported |
| Near-zero SIEM foundation (`workspaces`, `Standard_LRS` Blob, `activityLogAlerts`) | Supported | Supported |
| Sentinel, `OfficeActivity`, Auxiliary Logs, Prompt Shields | Supported | Gated on verified cloud capability (`unsupported-in-cloud` in `C33`/`C34` when unavailable) |

Use [parameters/usgov-lab.bicepparam](../parameters/usgov-lab.bicepparam) for `usgov` lab deployments (leaves existing Defender plans untouched and assigns Policy in `Audit` mode).
