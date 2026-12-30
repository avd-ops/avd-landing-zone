---
name: m365-greenfield-handoff
description: Read-only M365, Entra ID, Intune, and Power Platform greenfield handoff planner and inert m365-greenfield-handoff/v1 contract drafter covering read-only UTCM monitoring, sovereign parity, ADR 0078 billing disclosures, and external BYO stopgap boundaries.
---

# M365 Greenfield Handoff (Read-Only)

Evaluate requirements and draft an inert `m365-greenfield-handoff/v1` readiness checklist and contract skeleton aligned with `contracts/schemas/m365-greenfield-handoff.schema.json`.

## Hard Boundaries

- **Read-only planning only:** Never emit or execute shell, PowerShell, Azure CLI, or Microsoft Graph commands or mutating control-plane scripts.
- **Strictly read-only UTCM (`D1`):** `m365-greenfield-handoff/v1` restricts `utcm.mode` to `monitorOnly | disabled` and `utcm.authModel` to `service-principal-monitoring` (`ConfigurationMonitoring.Read.All`). Exclude `beta` `applyOnce` and `remediate` completely (deferred to `v2`).
- **No default baseline JSON (`D3`):** Phase 2 ships schema validation and optional read-only tenant-hardening advisory bridging only; do not assume or fabricate a repository-default Commercial `monitorOnly` baseline JSON.
- **Sovereign parity & omitted `"gcc"` (`D2`):** Exclude `"gcc"` from `sovereignProfile` in `v1` until `contracts/cloud-environments.json` (`C26`) defines GCC endpoints. Allowed values are `none` (`commercial`) and `gcch-l4`, `dod-l5`, `ussec`, `usnat` (`usgov`).
- **ADR 0078 billing & teardown disclosures:** Require explicit `billingDisclosures[]` and `teardownDisclosures[]` (never literal `$0` pricing). Whenever `nativeControlPlanes.intune.includeWin365` or `nativeControlPlanes.powerPlatform.subnetInjectionEnabled` is `true`, require `writtenCostEstimateDigest` (SHA-256 of an approved `written-cost-estimate/v2` artifact) and human `go batch` approval before any live apply.
- **Redaction & local-only sensitive data:** Treat `local-attach` files (`redactionStatus: "local-unredacted"`) as external, gitignored (`*local-attach*.json`), and never committed. Use `public-redacted` with neutral placeholders (`<tenant-id>`, `contoso.com`, `10.x`) and zero secrets, tokens, JWTs, or raw tenant GUIDs in chat or examples.
- **No embedded DSC/HCL/GPL generators:** Never embed `Microsoft365DSC` generators, `.tf`/`.hcl`/`.pkr.json` HCL files, or `GPL-3.0` policy bundles.

## Planning Checklist

1. **Cloud & sovereign boundary (`cloud`, `sovereignProfile`, `verificationBridge`):**
   - `commercial`: `sovereignProfile: "none"`, `utcm.mode: "monitorOnly"` (or `"disabled"`), `verificationBridge.executionEligible: true`.
   - `usgov` / `gcch-l4`: `utcm.mode: "disabled"`, `utcm.snapshot.enabled: false`, `verificationBridge.utcmEvidenceMode: "none"`, `teamsVdiMode: "WebRtc"`, `executionEligible: true`.
   - `usgov` / `dod-l5`: `utcm.mode: "disabled"`, `executionEligible: false`, explicit `sovereignNotice` (`dod-l5` must not inherit `gcch-l4` `C26` endpoints).
   - `usgov` / `ussec` or `usnat`: `utcm.mode: "disabled"`, `executionEligible: false`, and `sovereignNotice` containing `"not publicly documented — verify with Microsoft account team"`.
2. **UTCM quotas, licensing & `apiVersion` (`v1.0` vs `beta`):**
   - Confirm **Entra ID P1 or P2** before enabling `monitorOnly` or snapshots (UTCM is not included in Entra ID Free; `v1` advisory bridging skips cleanly on Entra Free, `403`, or missing Tenant Configuration Management service principal).
   - Respect tenant-wide caps: `30` monitors max (including any external `inactive` monitors), `800` monitored resources/day (`runFrequencyHours: 6`, `dailyResourceCount >= 4 * baselineResources.length`), and `20,000` snapshot resources/month (`12` visible jobs, `7`-day retention).
   - Require `utcm.apiVersion: "beta"` whenever `utcm.monitor.template` or any `beta-monitor` baseline resource is present; ensure every `baseline.parameters[]` entry is referenced by at least one `baselineResources[]` property.
3. **Native control planes (`entra`, `intune`, `m365`, `powerPlatform`):**
   - **Entra:** `conditionalAccessDefaultState: "enabledForReportingButNotEnforced"`, `breakGlassCountMin >= 2`.
   - **Intune:** Separate `assignmentFilterProfiles` (`avd-multisession`, `avd-personal`, `win365-cloudpc`, `physical-desktop`, `avd-isolated`); require `writtenCostEstimateDigest` when `includeWin365: true`.
   - **M365:** Dotless `excludedSyncExtensions` (e.g., `["pst", "ost"]`), `teamsVdiMode` (`SlimCore` / `SlimCoreAndWebRtc` in Commercial; `WebRtc` in US Gov).
   - **Power Platform:** `Microsoft.PowerPlatform.EnterprisePolicies`; when `subnetInjectionEnabled: true`, require paired-region delegated subnets (`eastus-westus`, `usgovtexas-usgovvirginia`, or `usdodeast-usdodcentral` — GCC and `usgovarizona` are unsupported), Managed Environments with standalone paid Power Platform licenses (`FLOW_FREE` ineligible) and M365 A5/E5/G5, `writtenCostEstimateDigest`, and pre-create Dataverse capacity verification (`minDataverseCapacityMb`).
4. **External BYO stopgaps (`externalByoHandoffs`):**
   - Treat `Microsoft365DSC` strictly as an external `external-byo-stopgap` (`embeddedCode: false`, `generatorIncluded: false`) for non-UTCM workloads or `usgov` parity, noting Windows PowerShell 5.1 WMI LCM requirements, telemetry opt-out (`Set-M365DSCTelemetryOption -Enabled $False`), E5/MDO P2 traps, and temporary runner VM teardown.
   - Treat `terraform-provider-power-platform` strictly as `external-reference-only` (`hclAllowedInRepo: false`).

## Output Format

Return only:
1. A readiness summary table covering `cloud`, `sovereignProfile`, `posture`, `utcm.mode`, license/region prerequisites, `writtenCostEstimateDigest` requirement, and workload gaps.
2. An **inert JSON** `m365-greenfield-handoff/v1` draft (`exportMode: "public-redacted"`) aligned with `contracts/schemas/m365-greenfield-handoff.schema.json`, using `<placeholder>` tokens for `verificationBridge` constants where appropriate and zero secrets, tokens, or raw tenant GUIDs.
3. Human-review reminders (Entra P1/P2 verification, `billingDisclosures[]`/`teardownDisclosures[]` and `written-cost-estimate/v2` check, Report-Only Conditional Access, Deploy #1 run-manifest ledger preservation, and external `local-attach` gitignore hygiene).
