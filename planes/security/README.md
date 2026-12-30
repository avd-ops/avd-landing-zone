# avd-security

Part of [avd-ops](https://avd-ops.dev/), the open toolkit for Azure Virtual Desktop.

AVD security control plane (Defender for Cloud, Microsoft Sentinel KQL detections, Azure Policy baselines) and C11-backed posture scoring (`avd-security`).

> [!WARNING]
> **Community research project. Use at your own risk. No warranty.**
>
> - This is my own personal project, built on my own time **for research and learning**. It is **not affiliated with, endorsed by or supported by my employer** or Microsoft, and it does not represent their views, products or guidance.
> - Test it first in a dedicated lab subscription and tenant before using it in production; you are responsible for reviewing the code and validating it for your environment.
> - It is provided **"as is", without warranty of any kind**, under the [MIT License](LICENSE). You use it at your own risk.
> - **Contributions and forks are welcome and encouraged.** See [Contributing](#contributing).

## How it connects

| Direction | Repo | Relationship |
|---|---|---|
| Front door | [avd-ops](https://github.com/avd-ops/avd-ops#readme) | Overview and [security review map](https://avd-ops.dev/security.html) |
| Standards | [avd-assess](https://github.com/avd-ops/avd-assess#readme) | Pins `C33` (`avd-security-outputs/v1`), `C34` (`avd-security-posture/v1`), `C19` cloud environments, `ref:*` claims, and `asm-*` check IDs |
| Inventory | [avd-current-state](https://github.com/avd-ops/avd-current-state#readme) | Collects live estate facts (`C11`) consumed by `Invoke-AvdSecurityAudit.ps1` |

## What it does

1. **Security Control Plane (`bicep/`, `sentinel/`):**
   - **Defender for Cloud (`bicep/modules/defender-plans.bicep`):** In `lab` (`Auto`), leaves existing subscription Defender plans untouched so it never downgrades paid protection or incurs spend. In `enterprise`, configures `Standard` (`VirtualMachines` P1, `KeyVaults`, `StorageAccounts` V2 with `OnUploadMalwareScanning` and `SensitiveDataDiscovery` disabled by default). See [docs/cost-model.md](docs/cost-model.md).
   - **Azure Policy (`bicep/modules/policy-assignments.bicep`):** Assigns 5 built-in policies (Key Vault soft-delete, Key Vault purge protection, Storage minimum TLS 1.2, NIC no public IP with `resourceSelectors` and `DoNotEnforce` in `lab`, and VM Trusted Launch `Audit` with `resourceSelectors`), using `Audit` in `lab` and `Deny` (where supported) in `enterprise`.
   - **Microsoft Sentinel (`bicep/modules/sentinel-analytics.bicep`):** Opt-in (`enableSentinel = false` by default; preflight blocks `enableSentinel` if Defender portal or Sentinel Data Lake is already active) KQL rules loaded from `sentinel/rules/` (`avd-connection-storm.kql`, `avd-bruteforce-signin.kql`, `avd-tsclient-exfiltration.kql`, `avd-local-admin-change.kql`).
   - **Near-Zero SIEM Phase A (`bicep/modules/near-zero-siem.bicep`, `bicep/modules/activity-diagnostics.bicep`, `parameters/near-zero-siem-lab.bicepparam`):** Opt-in (`enableNearZeroSiem`) capped Log Analytics workspace (`dailyQuotaGb = 0.05`, `31d` retention), separated `raw-logs` (`Standard_LRS`, `allowSharedKeyAccess: false`, `networkAcls.defaultAction: Deny`, `bypass: AzureServices`, zero self-targeting diagnostics) + optional write-once `compacted-parquet` Blob lake, and baseline `$0` Activity Log Alert.
   - **Cloud parity (`commercial` and `usgov`):** Aligned with `avd-assess` C26; see [docs/usgov-parity.md](docs/usgov-parity.md).
2. **Posture Verification (`scripts/Invoke-AvdSecurityAudit.ps1`, PowerShell 7+):**
   - Consumes `avd-current-state` `C11` fact bundles (`-C11Facts` / `-C11FactsPath`, `mode: "c11-facts"`) or schema-validated self-reported fixtures (`-InputData` / `-FixturePath`, `mode: "self-reported"`) and emits `C34` (`avd-security-posture/v1`), including optional near-zero SIEM checks (`_LogOperation` quota saturation, billing headroom, cold-lake isolation).
3. **Preflight, Path Validation, Outputs, & Cleanup (`scripts/`):**
   - [Test-AvdNearZeroSiemPreflight.ps1](scripts/Test-AvdNearZeroSiemPreflight.ps1) checks Defender portal/Data Lake blockers, `< 100` Activity Log Alert headroom, billing-account 5 GB/mo headroom, and lake self-logging loops.
   - [Test-AvdBlobLogPath.ps1](scripts/Test-AvdBlobLogPath.ps1) validates Azure Monitor `PT1H.json` Blob paths via parsed-field allowlists and builds safe `--prefix=` arguments.
   - [Export-AvdSecurityOutputs.ps1](scripts/Export-AvdSecurityOutputs.ps1) emits `C33` (`avd-security-outputs/v1`) with GUIDs redacted.
   - [Remove-AvdSecurityTier.ps1](scripts/Remove-AvdSecurityTier.ps1) resets Defender plans to `Free` while protecting pre-existing `Standard` plans (`-PreExistingTiers`), and [Remove-AvdNearZeroSiem.ps1](scripts/Remove-AvdNearZeroSiem.ps1) runs Step (0) sole-copy/immutability preflight before ordered teardown.
4. **Deterministic L1 Single-Host Containment & Read-Only `P4` Checklist (`bicep/modules/preauthorized-containment.bicep`, `scripts/Invoke-AvdHostContainment.ps1`, `scripts/Invoke-AvdGhostTrapSnapShut.ps1`):**
   - **Strict Single-Host L1 Bounds (ADR 0047):** Zero-LLM deterministic isolation only (`MaxConcurrentQuarantined = 1`, `MinAvailableHosts` floor, `MonthlyJobMinutesBudget` circuit breaker, dual correlated signals from distinct categories `Host`/`Network`/`Canary` matching the same canonical ARM VM ID within 15 minutes, HTTP 412 ETag guard, compensating rollback, zero pool-wide or tenant-wide automatic L1 actions).
   - **Separated Network-Isolation Hold vs. Drain/Auto-Revert Clearing (ADR 0047 Amendment Scope):** Wave 3 (ADR 0079) sets `retainQuarantineNsgOnAutoRevert = true` by default in `preauthorized-containment.bicep`, `main.bicep`, and `Invoke-AvdHostContainment.ps1`. Timed expiry no longer fails open by reconnecting a dual-signal compromised host to `VirtualNetwork` after 15 minutes; the quarantine NSG and `allowNewSession = false` remain in place until explicit human release (`-ForceRevert`) or verified false-positive clearing criteria (`-VerifiedFalsePositiveClear`), followed by `-ReadmitHost` (legacy timed NSG auto-revert requires explicit `-RetainQuarantineNsgOnAutoRevert $false`).
   - **IMDS (`AVD-T11`) Lab-Verify Flag & WireServer-Safe Fallback:** `Deny-IMDS-Outbound` (`169.254.169.254/32`) remains in the quarantine NSG, but `imdsBlockLabVerified = false` by default (surfaced in Bicep outputs, `Invoke-AvdHostContainment.ps1`, and `avd-security-outputs/v1`) because `AzurePlatformIMDS` vs. literal `169.254.169.254/32` NSG enforcement requires Class B lab verification before claiming enforced. When `imdsBlockLabVerified` is `false`, `Invoke-AvdHostContainment.ps1` emits a WireServer-safe (`168.63.129.16` TCP `80,32526` Allow rule ordered before IMDS Block) guest Windows Firewall Run Command fallback.
   - **Pure Read-Only `P4` L3 DART `4582026` Checklist Emission:** Both `Invoke-AvdHostContainment.ps1` and `Invoke-AvdGhostTrapSnapShut.ps1` emit deterministic, injection-escaped (`ConvertTo-PsSingleQuoted`), zero-write operator checklists covering `Revoke-MgUserSignInSession` (`revokeSignInSessions`), 90-minute App/SP deactivation hold, separate human FSLogix snapshot preservation, Storage key/SAS rotation, Billing/Tenant Root/Automation/Bastion/Arc persistence audit, CAP 6/7/8 pointers, and Tier 0 clean-room rebuild.

## Quickstart

Requires PowerShell 7+ (`pwsh`) and Bicep CLI.

```powershell
# Validate Bicep templates
az bicep build --file bicep/main.bicep

# Run offline Pester verification suite
Invoke-Pester -Path tests/AvdSecurity.Tests.ps1 -Output Detailed
```

## Docs

- Agent instructions & guardrails: [AGENTS.md](AGENTS.md)
- Cost model & teardown: [docs/cost-model.md](docs/cost-model.md)
- Lessons learned: [docs/lessons.md](docs/lessons.md)
- US Government parity: [docs/usgov-parity.md](docs/usgov-parity.md)
- Upstream sources of truth & roadmap: [docs/upstream-sources.md](docs/upstream-sources.md)
- Contracts: [avd-security-outputs.schema.json](contracts/avd-security-outputs.schema.json), [avd-security-posture.schema.json](contracts/avd-security-posture.schema.json), [avd-security-input.schema.json](contracts/avd-security-input.schema.json), [azure-posture-baseline.schema.json](contracts/azure-posture-baseline.schema.json)
- Non-competing read-only Azure posture baseline (`AZURE-01..06`, `DriftAuditOnly`): [baselines/azure-posture-baseline.json](baselines/azure-posture-baseline.json), consumed by `scripts/security/Invoke-AvdTenantHardening.ps1`.

## Contributing

Fork it, open an issue or a pull request. Follow the family guardrails in [AGENTS.md](AGENTS.md): no tenant IDs, secrets, domains or customer names, and propose changes via pull request only. Contributions are accepted under the [MIT License](LICENSE).

## License and disclaimer

[MIT](LICENSE). Community research project, provided as is, use at your own risk, not affiliated with the author's employer or Microsoft.
