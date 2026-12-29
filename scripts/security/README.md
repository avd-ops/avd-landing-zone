# Host security baseline profile

`host-baseline.json` is the reviewed list of security controls the landing zone checks inside its
session hosts ([decision 0018](../../build/decisions/0018-host-security-baseline.md)). It fills
avd-assess's gap `host-baseline-profile`: Microsoft publishes no security baseline for Windows
multi-session hosts, so the reference is Microsoft's baseline for the host's Windows release, and
this profile records the controls checked here and the landing zone's departures from it.

`scripts/ops/host/Get-SessionHostSecurity.ps1` reads the values (read-only, Run Command),
`Get-AvdHostBaselineResult` in `scripts/ops/AvdLandingZone.psm1` compares them, and
`Deploy-AvdDemo.ps1` reports each control as a pass or a warning.

| Control | Expected | Set by | Departure |
|---|---|---|---|
| `vbs-running` | VBS running (2) | Windows on Trusted Launch | |
| `credential-guard` | Credential Guard running | Windows | |
| `hvci` | Memory integrity running | Windows | |
| `app-control` | App Control policy enforced | Organization | No app policy ships with the landing zone |
| `defender-realtime` | Real-time protection on | Windows | |
| `defender-tamper` | Tamper protection on | Organization | Managed from Defender for Endpoint, onboarded by Defender for Servers |
| `lsa-protection` | `RunAsPPL` 1 or 2 | Windows | |
| `smb1-off` | SMB 1.0 server off | Windows | |
| `idle-limit` | An idle session limit | Organization | Depends on how people work; the landing zone limits disconnected sessions |
| `screen-lock` | Lock after 15 minutes or less | Organization | Usually the organization's device policy |
| `screen-capture-protection` | On | Organization | Blocks screen sharing in some meeting apps |
| `local-admins` | No extra local administrators | Image | |

**Outcomes:** pass; departure (the profile records why); gap (drift nobody recorded); unknown (the
host didn't report the value). Only a pass is green, and none of them fails the demo.

## Changing the profile

1. Edit the control, and the table above. A control set by the organization needs a `departure`;
   `build/tests/AvdLandingZone.Tests.ps1` checks it, and that every control's value is one the host
   script reports.
2. Cite the avd-assess claim it rests on in `refs` (`<reference>#<claim>`).
3. When a real run shows a control expecting the wrong value, fix it and write a lesson.

---

# Cross-Plane Tenant & Control-Plane Hardening (`Invoke-AvdTenantHardening.ps1`)

`Invoke-AvdTenantHardening.ps1` and `AvdTenantHardening.psm1` evaluate and optionally harden
Microsoft Entra ID (`ENTRA-01..16`), Microsoft Intune & Windows 365 (`INTUNE-01..06`),
Microsoft 365 (`M365-01..07`), and read-only Azure subscription posture (`AZURE-01..06`) against
the declarative baselines under `planes/{entra,intune,m365,security}/baselines/`.

## 1. Read-Only Audit Mode (Default)

By default, `Invoke-AvdTenantHardening.ps1` runs in strict read-only audit mode:

- **Zero write scopes requested** and **delegated-only user authentication** (`/v1.0/me` OID
  verified; app-only / service-principal contexts are refused).
- **Mutation choke point** across Graph, ARM, Exchange Online (`Get-*`/`Test-*` only), and
  Teams (`Get-*`/`Test-*` only), allowing `POST` only for read-only
  `PolicyInsights/policyStates/latest/summarize` and `directoryObjects/getByIds` queries.
- **License-aware scoring** via `/v1.0/subscribedSkus` (`NotApplicable` when confirmed unlicensed;
  `BlockedPermission` or `Unknown` on `403`, never silently downgraded to `NotApplicable` or
  `0` devices). Use `-EntraTier`, `-M365Tier`, `-SkipIntuneLicenseCheck`, or `-IncludeWin365`
  to override when SKU probes are unavailable.
- **Redacted-by-default output** (`scorecard.json`, `scorecard.md`, `manual-portal-checklist.md`)
  stored outside unignored git working trees (`$env:LOCALAPPDATA\avdlz-hardening` on Windows,
  `$HOME/.local/state/avdlz-hardening` on Linux/macOS, or `$HOME/.avdlz-hardening` in Cloud
  Shell). Pass `-IncludeRawIdentifiers` only when keeping unredacted local artifacts (secrets
  are always masked).

```powershell
# Default read-only audit (Graph + ARM only; zero EXO/Teams modules required)
./scripts/security/Invoke-AvdTenantHardening.ps1

# Full cross-plane ITAR/CUI audit including Exchange Online, Teams, and DNS checks
./scripts/security/Invoke-AvdTenantHardening.ps1 `
  -Posture itar-cui `
  -IncludeExoChecks `
  -IncludeTeamsChecks `
  -IncludeDnsChecks
```

## 2. Two-Tier Apply (`-Apply` vs `-IncludeDisruptiveChanges`)

Remediation is split into two explicit tiers and never weakens existing `Stronger` settings:

- **Tier A (`-Apply`):** Safe and additive controls (such as `ENTRA-08` viral signup flags,
  `ENTRA-10` admin consent workflow with `-AdminConsentReviewerGroupIds`, `ENTRA-11` additive
  strong methods on existing non-`all_users` scopes, `ENTRA-13` report-only Conditional Access
  policies in `enabledForReportingButNotEnforced`, `INTUNE-03` unassigned filters, `INTUNE-05`
  unassigned compliance policy, `M365-01` SharePoint invite matching and `pst`/`ost` sync
  exclusions, and `M365-04` enabling Unified Audit Log when hydrated).
- **Tier B (`-Apply -IncludeDisruptiveChanges`):** Potentially disruptive controls (`ENTRA-01..04`,
  `ENTRA-07`, `ENTRA-08` guest invites / MSOL block, `ENTRA-09` user consent, `INTUNE-01`
  `secureByDefault`, `INTUNE-02` enrollment limits and platform restrictions, `INTUNE-06`
  Windows 365 provisioning/user settings, `M365-01/02/05/06/07` tightening). Passing
  `-ControlIds` narrows scope only and never bypasses `-IncludeDisruptiveChanges`.
- **Audit-only / manual portal controls (`ENTRA-05`, `ENTRA-06`, `ENTRA-12`, `ENTRA-14..16`,
  `INTUNE-04`, `M365-03`, `AZURE-01..06`):** Never mutated by `-Apply`; emitted into the
  scorecard and `manual-portal-checklist.md`.

Both `-Apply` and `-RollbackFromSnapshot` require `-ExpectedTenantId <tenant-id>`. Targeting
`ENTRA-13` in `-Apply` mode also enforces `>= 2` enabled cloud-only `Member` break-glass Global
Administrators distinct from the operator OID (`-BreakGlassUserIds` or `-BreakGlassGroupId`) and
validated Azure Files Entra Kerberos client IDs (`-ExcludedAvdKerberosAppIds` or
`-NoEntraKerberosShares`).

```powershell
# Preview Tier A plan without mutating
./scripts/security/Invoke-AvdTenantHardening.ps1 `
  -Apply `
  -WhatIf `
  -ExpectedTenantId '<tenant-id>' `
  -AdminConsentReviewerGroupIds @('<group-id>') `
  -BreakGlassUserIds @('<user-id-1>', '<user-id-2>') `
  -NoEntraKerberosShares

# Apply Tier A + Tier B
./scripts/security/Invoke-AvdTenantHardening.ps1 `
  -Apply `
  -IncludeDisruptiveChanges `
  -ExpectedTenantId '<tenant-id>' `
  -AdminConsentReviewerGroupIds @('<group-id>') `
  -BreakGlassUserIds @('<user-id-1>', '<user-id-2>') `
  -ExcludedAvdKerberosAppIds @('<app-id>') `
  -AllowedDomainGuidsForSyncApp @('<tenant-id>')
```

## 3. Snapshot Durability & Safe Rollback

Every `-Apply` run writes three restricted-permission artifacts (`0700`/`0600` on POSIX, user-only
ACL on Windows) before and during execution:

1. `pre-change-snapshot.json` — immutable pre-change resource state, EXO/Teams parameter bags,
   and `INTUNE-02` priority/assignment snapshots (SHA-256 printed at start of run).
2. `apply-journal.jsonl` — append-only per-operation log (`planned`, `succeeded`, `failed`,
   `skipped`) recording `beforeHash`, `observedAfterHash`, and `createdResourceId`.
3. `apply-receipt.json` — binds `snapshotSha256`, `journalSha256`, and `createdResources`.

Rollback verifies `-ExpectedSnapshotSha256`, tenant/cloud parity, and live post-apply drift
against `observedAfterHash` before restoring owned properties and deleting only exact
`[avd-ops-hardening]`-stamped created resources (never `default*` Intune singletons). It also
supports interrupted-run recovery from `pre-change-snapshot.json` + `apply-journal.jsonl` when
`apply-receipt.json` is absent, and refuses unsafe reverts (disabling Unified Audit Log or
re-enabling Security Defaults alongside active Conditional Access policies).

```powershell
./scripts/security/Invoke-AvdTenantHardening.ps1 `
  -RollbackFromSnapshot '<state-dir>/<execution-id>/pre-change-snapshot.json' `
  -ExpectedSnapshotSha256 '<sha256>' `
  -ExpectedTenantId '<tenant-id>'
```

## 4. Cloud Shell Parity & Sovereign Clouds

All endpoints resolve from `contracts/cloud-environments.json`:

- **Commercial (`-Cloud commercial`):** Graph `https://graph.microsoft.com`, ARM
  `https://management.azure.com`, Exchange Online `O365Default`, Teams default environment,
  SPF `spf.protection.outlook.com`.
- **US Government (`-Cloud usgov`):** Graph `https://graph.microsoft.us`, ARM
  `https://management.usgovcloudapi.net`, Exchange Online `O365USGovGCCHigh`, Teams
  `-TeamsEnvironmentName 'TeamsGCCH'`, SPF `spf.protection.office365.us` (`ENTRA-15` LinkedIn
  scores `NotApplicable`).
- **Azure Cloud Shell:** Default state/output paths resolve to local `$HOME/.avdlz-hardening`
  rather than `~/clouddrive` (explicit warning emitted if `~/clouddrive` is passed). DNS checks
  automatically use `dig` on Linux/Cloud Shell and `Resolve-DnsName` on Windows.

## 5. Companion Tool Interoperability (Reference-Only)

- **CISA ScubaGear & Maester:** `scorecard.json` (`avd-ops-tenant-hardening-report/v1`) provides
  machine-readable control verdicts that complement ScubaGear M365 assessments and Maester Pester
  tests without duplicating or replacing their test suites.
- **OpenIntuneBaseline (`SkipToTheEndpoint/OpenIntuneBaseline`):** Referenced strictly as an
  external operator baseline (`GPL-3.0`); no files from `OpenIntuneBaseline` are vendored or
  copied into this MIT repository. Operators comparing Intune Settings Catalog coverage against
  `OpenIntuneBaseline` can audit drift via `INTUNE-04` and `scorecard.json`.
