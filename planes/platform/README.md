# avd-platform

Part of [avd-ops](https://avd-ops.dev/), the open toolkit for Azure Virtual Desktop.

Platform-management control plane (`planes/platform/`) for cross-subscription AVD and ALZ serverless alert paging, budget circuit breakers, and Bicep parity with [avd-hcl](https://github.com/avd-ops/avd-hcl).

> [!WARNING]
> **Community research project. Use at your own risk. No warranty.**
>
> - This is my own personal project, built on my own time **for research and learning**. It is **not affiliated with, endorsed by or supported by my employer**, Liquidware, ServiceNow or Microsoft, and it does not represent their views, products or guidance.
> - Test it first in a dedicated lab subscription and tenant before using it in production; you are responsible for reviewing the code and validating it for your environment.
> - It is provided **"as is", without warranty of any kind**, under the [MIT License](LICENSE). You use it at your risk.
> - **Contributions and forks are welcome and encouraged.** See [Contributing](#contributing).

## How it connects

| Direction | Repo | Relationship |
|---|---|---|
| Front door | [avd-ops](https://github.com/avd-ops/avd-ops#readme) | [Serverless alert paging specification](https://avd-ops.dev/docs/concepts/serverless-alert-paging-spec.html) and [Decision 0040](https://avd-ops.dev/docs/decisions/0040-serverless-avd-alz-alert-paging.html) |
| Terraform + Python | [avd-hcl](https://github.com/avd-ops/avd-hcl#readme) | Canonical v1 `uv`-managed Python Flex Consumption app bundle (`modules/alert-paging/python/`) and Terraform parity |
| Workload stamp | [avd-landing-zone](../../README.md) | Routes AVD host-pool and budget alerts outward without hosting paging inside the workload resource group |

## What it does

1. **Failure-Isolated Bicep Infrastructure (`bicep/main.bicep`, `bicep/modules/alert-paging.bicep`):**
   - Deploys three `512 MB` Linux Flex Consumption (`FC1`, `always-ready = 0`) apps (`func-paging-intake`, `func-paging-ack`, `func-paging-guard`) in a secondary `platform-management` region across three isolated `Standard_LRS` Storage accounts (`allowSharedKeyAccess: false`) and a RBAC-only Key Vault.
   - Configures six native Action Groups (`ag-paging-webhook`, `ag-paging-fallback-free`, optional US `ag-paging-fallback-pstn`, `ag-paging-canary`, `ag-paging-budget-warn`, `ag-paging-budget-stop`), health and canary alerts, Alert Processing Rules (`apr-budget-halt`, `apr-budget-halt-fallback`), and `$1.50` / `$2.00` monthly Budgets.
   - Separates optional staging observability (`bicep/modules/staging-telemetry.bicep`, `$10/mo` budget + daily LA cap) and workload subscription hooks (`bicep/modules/workload-paging-bridge.bicep`).
2. **Shared Python Function Runtime Pin (`contracts/paging-python-pin.json`):**
   - Keeps Bicep in `avd-landing-zone` consuming one canonical Python Flex Consumption bundle from `avd-hcl` rather than duplicating `paging_core` security and state-machine code across repositories.
3. **Cloud Shell Ops Scripts (`scripts/`, PowerShell 7+):**
   - [Deploy-AvdPlatformPaging.ps1](scripts/Deploy-AvdPlatformPaging.ps1): Bootstraps/verifies Entra app registrations via Graph REST, deploys `bicep/main.bicep`, and verifies/publishes the pinned Python bundle.
   - [Export-AvdPlatformPagingOutputs.ps1](scripts/Export-AvdPlatformPagingOutputs.ps1): Emits schema-validated `avd-platform-paging-outputs/v1` JSON with GUIDs redacted.
   - [Remove-AvdPlatformPaging.ps1](scripts/Remove-AvdPlatformPaging.ps1): Enforces Step (0) sole-copy/backup SHA-256 verification (or explicit `-DiscardLastCopy`), executes ordered Steps (1)-(6) teardown, and polls leftovers.
   - [Invoke-AvdPlatformLockRecovery.ps1](scripts/Invoke-AvdPlatformLockRecovery.ps1) and [Reset-AvdPlatformCircuitBreaker.ps1](scripts/Reset-AvdPlatformCircuitBreaker.ps1): Break-glass `IncidentLocks` archival and post-breach `CircuitBreakerState` reset.

## Quickstart

Requires PowerShell 7+ (`pwsh`) and Azure CLI + Bicep CLI.

```powershell
# Lint and compile Bicep templates
az bicep lint --file bicep/main.bicep
az bicep build --file bicep/main.bicep

# Run offline Pester verification suite
Invoke-Pester -Path tests/AvdPlatform.Tests.ps1 -Output Detailed
```

## Contributing

Fork it, open an issue or a pull request. Follow the guardrails in [AGENTS.md](../../AGENTS.md): no tenant IDs, secrets, domains or customer names, and propose changes via pull request only. Contributions are accepted under the [MIT License](LICENSE).

## License and disclaimer

[MIT](LICENSE). Community research project, provided as is, use at your own risk, not affiliated with the author's employer, Liquidware, ServiceNow or Microsoft.
