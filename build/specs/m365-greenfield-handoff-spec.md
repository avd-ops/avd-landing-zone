# Spec: M365 + Power Platform Greenfield Handoff (`m365-greenfield-handoff/v1`)

- **Status:** Proposed — Tier 2 Spec (pending 1+1 review gate and owner approval; zero Phase 2 code implemented)
- **Date:** 2026-12-30
- **Scope:** Declarative contract and verification bridge for greenfield M365, Entra ID, Intune, and Power Platform in `avd-landing-zone` (`commercial`, `usgov`).

Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft. §7 lists Microsoft Learn facts verified `2026-12-30`; §8 lists open questions for owner approval.

## 1. Summary, Goals, and Principles

Phase 1 of `avd-ops/avd-landing-zone` provides native plane scripts (`planes/entra/`, `planes/intune/`, `planes/m365/`, `planes/power-platform/`) and `scripts/security/Invoke-AvdTenantHardening.ps1` (`avd-ops-tenant-hardening-report/v1`). No single Microsoft upstream template (`Azure/FederalAVD`, `Azure/missionlz`) covers greenfield M365 and Power Platform end-to-end. Microsoft Graph **UTCM / TCM** provides `v1.0` GA monitoring/snapshots and `beta` `applyOnce`/remediation in Commercial only.

- **Scope (`m365-greenfield-handoff/v1`):** (1) Define a Draft 2020-12 JSON contract aligned with UTCM baselines/monitors/snapshots and `v1.0` vs `beta` `applyOnce` vs zero-UTCM gaps; (2) bind `contracts/cloud-environments.json` (`C26`) and fail closed on `usgov`/`dod-l5`/`ussec`/`usnat`; (3) preserve `contracts/control-planes.json` manifests (`entra-manifest.json`, `intune-manifest.json`, `m365-manifest.json` [`avd-ops-m365-manifest/v1`], `power-platform-manifest.json`); (4) add an additive verification bridge (`-HandoffPath`) into `Invoke-AvdTenantHardening.ps1` preserving `scorecard.json` and 3-artifact rollback files.
- **Non-Goals:** Replacing `Invoke-AvdControlPlanes.ps1` manifests; embedding `Microsoft365DSC` generators, HCL (`.tf`/`.hcl`/`.pkr.json`), `GPL-3.0` (`OpenIntuneBaseline`), `MPL-2.0`/`NOASSERTION` Terraform providers, or archived `microsoft/coe-starter-kit` (`2026-05-15`); touching ADR 0066 `superseded_paths` or `planes/security/`; mutating actions in skills/prompts (`check_skill_safety.py`, ADR 0078).

| # | Principle | Rationale |
|---|---|---|
| M1 | UTCM monitors/snapshots; `planes/` applies VDI/M365 | `applyOnce` (`beta`) excludes Intune, Teams, SPO/OneDrive, Power Platform |
| M2 | Fail closed on sovereign gaps & tenant mismatch | Normative UTCM is Commercial-only; `dod-l5`/`ussec`/`usnat` sit outside `C26` |
| M3 | Recursive `additionalProperties: false`, `{ name, value }` arrays | Enforced by `validate.py` and `test_tenant_hardening_schemas.py` |
| M4 | Read-only audit default; advisory UTCM evidence | Never runs `applyOnce`/`remediate` in `audit`/`-WhatIf`; `403`/missing SPN warns |
| M5 | Zero secrets or raw tenant GUIDs in public files | Matches `federalavd-handoff/v1` and `byo-deployer-handoff/v1` |

## 2. Grounded Microsoft Graph UTCM / TCM Architecture (`2026-12-30`)

### 2.1 Endpoints, Quotas, and Authentication

- **`v1.0` GA:** `GET|POST /v1.0/admin/configurationManagement/configurationMonitors`, `GET|PATCH|DELETE .../configurationMonitors/{id}`, `GET .../baseline`, `GET .../configurationMonitoringResults`, `GET .../configurationDrifts`, `POST .../configurationSnapshots/createSnapshot` (`200 OK` async `configurationSnapshotJob`), `GET|DELETE .../configurationSnapshotJobs` (`/{id}`).
- **`beta` Preview:** `POST /beta/admin/configurationManagement/configurationMonitors` with `mode: "applyOnce"` (async apply on admin's behalf, flips `status: "inactive"`; re-run via `PATCH` `status: "active"`) or `template: { templateId, version }` (`"latest"` pins at creation); `POST .../configurationDrifts/{configurationDrift-id}/remediate` (sync single-instance, `200 OK` or `409 Conflict`); `GET|POST|PATCH|DELETE .../configurationTemplates` and `/versions` (max `3` versions/template).
- **Quotas & Lifecycle:** Max **`30`** `configurationMonitor` objects/tenant **across all modes** (`inactive` `applyOnce` monitors count until deleted). `monitorOnly` runs every **`6` hours** (`monitorRunFrequencyInHours: 6`, ~06:00/12:00/18:00/00:00 GMT) with **`800`** monitored resources/day/tenant (`<= 200` `baselineResources` across `monitorOnly`). `PATCH`ing a `monitorOnly` baseline **deletes prior** `configurationMonitoringResults` and `configurationDrifts`. `applyOnce` runs asynchronously after `201 Created` (poll `status`, `inactivationReason`, `configurationMonitoringResults`). Active drifts persist indefinitely; fixed drifts expire at **`30` days**. Snapshots cap at **`20,000`** resources/month, **`12`** visible jobs, **`7`-day** retention.
- **Auth & Token Storage:** Provision **Tenant Configuration Management** (`03b07b79-c5bc-4b5e-9bfa-13acf4a99998`) and **M365 Admin Services** (`6b91db1b-f05b-405a-a0b2-e3f60b28d645`). `v1.0` monitoring uses `ConfigurationMonitoring.Read.All`/`.ReadWrite.All` (delegated/app) plus TCM SPN **application** permissions (`Policy.Read.All`, `DeviceManagementConfiguration.Read.All`, `Organization.Read.All`, `Exchange.ManageAsApp`). `beta` `applyOnce`/`remediate` requires a **three-principal delegated-only model**: (1) calling app `ConfigurationMonitoring.ReadWrite.All` delegated only; (2) TCM SPN tenant-wide `AllPrincipals` `oauth2PermissionGrants` (omit `principalId`) for delegated read+write scopes (`Exchange.Manage` does **not** replace `Exchange.ManageAsApp` for monitoring); (3) signed-in admin workload Entra RBAC role. TCM encrypts delegated tokens with Microsoft-managed keys until completion; only a **multi-workload** Purview Customer Key DEP applies (Exchange/SPO DEPs do not), and TCM **fails closed** if Customer Key status is unconfirmed.

### 2.2 Workload Coverage and Sovereign Cloud Status

| Workload | `v1.0` | `beta` `applyOnce` | Explicit Exclusions & Gaps |
|---|---|---|---|
| **Entra ID** | 36 | 15 | Excludes `adminConsentRequestPolicy` (`ENTRA-10`), Authenticator/TAP details, `directoryRoles` (`ENTRA-16`), portal toggles (`ENTRA-06/14/15`). |
| **Exchange Online** | 67 | 11 | `applyOnce` excludes `transportconfig`, `hostedoutboundspamfilterpolicy`, `dkimsigningconfig` (`M365-06/07`). Zero coverage for `UnifiedAuditLogIngestionEnabled` (`M365-04`). |
| **Intune** | 68 | **0** | Covers Settings Catalog, compliance, assignment filters, enrollment restrictions; excludes `secureByDefault` (`INTUNE-01`), W365 (`INTUNE-06`). |
| **Teams** | 54 | **0** | `teams.vdiPolicy` models only `DisableAudioVideoInCallsAndMeetings`/`DisableCallsAndMeetings`, **not** VDI 2.0 `VDI2Optimization`/`SlimCore`. |
| **Defender / Purview** | 24 | **0** | Monitoring only. |
| **Copilot / Agent** | 20 / 3 (`beta`) | 20 / 3 (`beta`) | OCPS tenant singletons only (fails if group-level OCPS policies configure the setting). |
| **SPO, M365 Apps OCPS, Power Platform, W365** | **0** | **0** | Zero coverage for `/v1.0/admin/sharepoint/settings` (`M365-01/02`), `/beta/admin/microsoft365Apps/installationOptions` (`M365-03`, Commercial-only), BAP/DLP/`EnterprisePolicies`, `virtualEndpoint/*`. |

- **US Gov (`gcch-l4`, `dod-l5`) & China:** Normative UTCM overview and `applyOnce` docs state **"TCM as a service is available only in the global service, not in national clouds"**; `v1.0` pages mark US Gov L4/L5 and 21Vianet ❌. Although `POST /beta/.../configurationMonitors` renders ✅ for US Gov L4/L5 in its doc table (discrepancy), UTCM stays **disabled** in `usgov` until sovereign GA. **`ussec`/`usnat`** fail closed with `"not publicly documented — verify with Microsoft account team"`.

## 3. `m365-greenfield-handoff/v1` Contract & Draft 2020-12 Schema

### 3.1 Upstream Bindings & Sovereign Boundary

Target Phase 2 schema `$id`: `https://avd-ops.dev/schemas/m365-greenfield-handoff/v1.json` (`contracts/schemas/m365-greenfield-handoff.schema.json`). Binds `avd-cloud-environments/v1` (`C26`), `avd-ops-entra-manifest/v1`, optional `avd-ops-azure-outputs/v1`/`federalavd-handoff/v1`, and optional `win365-handoff/v1` (in `.claude/skills/win365-readiness/SKILL.md` and `.github/prompts/plan-win365-handoff.prompt.md`, not yet a standalone schema file). Because `C26` covers only `commercial` and `usgov` (`O365USGovGCCHigh`/`TeamsGCCH`), `dod-l5` MUST NOT inherit `gcch-l4` `C26` values and sets `executionEligible: false` with `sovereignNotice`; `ussec`/`usnat` force `utcm.mode: "disabled"`, `executionEligible: false`, and `sovereignNotice` containing `"not publicly documented — verify with Microsoft account team"`.

### 3.2 Draft 2020-12 JSON Schema Definition

Recursive `additionalProperties: false`, bounded `maxProperties`/`maxItems`, `{ name, value }` arrays (zero open dictionaries), and `noRawGuid` exempting only Microsoft first-party `appId` constants (`03b07b79-c5bc-4b5e-9bfa-13acf4a99998`, `6b91db1b-f05b-405a-a0b2-e3f60b28d645`):

```json
{
 "$schema":"https://json-schema.org/draft/2020-12/schema",
 "$id":"https://avd-ops.dev/schemas/m365-greenfield-handoff/v1.json",
 "title":"M365 Greenfield Handoff v1","type":"object","additionalProperties":false,"maxProperties":15,
 "required":["schema","contractVersion","exportMode","cloud","sovereignProfile","posture","environment","upstreamContracts","utcm","nativeControlPlanes","externalByoHandoffs","verificationBridge","redactionStatus"],
 "properties":{
  "schema":{"type":"string","const":"m365-greenfield-handoff/v1"},
  "contractVersion":{"type":"integer","const":1},
  "exportMode":{"type":"string","enum":["local-attach","public-redacted"]},
  "cloud":{"type":"string","enum":["commercial","usgov"]},
  "sovereignProfile":{"type":"string","enum":["none","gcc","gcch-l4","dod-l5","ussec","usnat"]},
  "posture":{"type":"string","enum":["standard","itar-cui"]},
  "environment":{"type":"string","enum":["dev","test","prod"]},
  "redactionStatus":{"type":"string","enum":["local-unredacted","public-redacted"]},
  "sovereignNotice":{"type":"string","minLength":10,"maxLength":500},
  "upstreamContracts":{"type":"object","additionalProperties":false,"maxProperties":6,"required":["cloudEnvironmentsSchema","entraManifestSchema"],"properties":{"cloudEnvironmentsSchema":{"type":"string","const":"avd-cloud-environments/v1"},"entraManifestSchema":{"type":"string","const":"avd-ops-entra-manifest/v1"},"azureOutputsSchema":{"type":"string","enum":["avd-ops-azure-outputs/v1","federalavd-handoff/v1"]},"win365HandoffSchema":{"type":"string","const":"win365-handoff/v1"},"tenantId":{"$ref":"#/$defs/idStr"},"subscriptionId":{"$ref":"#/$defs/idStr"}}},
  "utcm":{"type":"object","additionalProperties":false,"maxProperties":8,"required":["mode","apiVersion","authModel","remediationEnabled","customerKeyMultiWorkloadDepRequired","servicePrincipals","monitor","snapshot"],"properties":{
   "mode":{"type":"string","enum":["monitorOnly","applyOnce","disabled"]},
   "apiVersion":{"type":"string","enum":["v1.0","beta"]},
   "authModel":{"type":"string","enum":["delegated-only","service-principal-monitoring"]},
   "remediationEnabled":{"type":"boolean"},"customerKeyMultiWorkloadDepRequired":{"type":"boolean"},
   "servicePrincipals":{"type":"object","additionalProperties":false,"maxProperties":2,"required":["tcmAppId","m365AdminServicesAppId"],"properties":{"tcmAppId":{"type":"string","const":"03b07b79-c5bc-4b5e-9bfa-13acf4a99998"},"m365AdminServicesAppId":{"type":"string","const":"6b91db1b-f05b-405a-a0b2-e3f60b28d645"}}},
   "monitor":{"type":"object","additionalProperties":false,"maxProperties":6,"required":["displayName","runFrequencyHours","quotas","dailyResourceCount"],"properties":{"displayName":{"$ref":"#/$defs/idStr"},"runFrequencyHours":{"type":"integer","const":6},"dailyResourceCount":{"type":"integer","minimum":0,"maximum":800},"quotas":{"type":"object","additionalProperties":false,"maxProperties":2,"required":["maxMonitorsPerTenant","maxDailyResourcesPerTenant"],"properties":{"maxMonitorsPerTenant":{"type":"integer","const":30},"maxDailyResourcesPerTenant":{"type":"integer","const":800}}},"baseline":{"$ref":"#/$defs/bLine"},"template":{"$ref":"#/$defs/tRef"}},"oneOf":[{"required":["baseline"]},{"required":["template"]}]},
   "snapshot":{"type":"object","additionalProperties":false,"maxProperties":3,"required":["enabled","monthlyQuotaLimit","resources"],"properties":{"enabled":{"type":"boolean"},"monthlyQuotaLimit":{"type":"integer","const":20000},"resources":{"type":"array","maxItems":200,"items":{"type":"string","pattern":"^microsoft\\.[a-z0-9]+\\.[a-z0-9]+$"}}}}
  }},
  "nativeControlPlanes":{"type":"object","additionalProperties":false,"maxProperties":4,"required":["entra","intune","m365","powerPlatform"],"properties":{
   "entra":{"type":"object","additionalProperties":false,"maxProperties":5,"required":["baselinePath","conditionalAccessDefaultState","breakGlassCountMin"],"properties":{"baselinePath":{"$ref":"#/$defs/idStr"},"conditionalAccessDefaultState":{"type":"string","const":"enabledForReportingButNotEnforced"},"breakGlassCountMin":{"type":"integer","minimum":2,"maximum":10},"breakGlassGroupId":{"$ref":"#/$defs/idStr"}}},
   "intune":{"type":"object","additionalProperties":false,"maxProperties":4,"required":["baselinePath","assignmentFilterProfiles"],"properties":{"baselinePath":{"$ref":"#/$defs/idStr"},"includeWin365":{"type":"boolean"},"assignmentFilterProfiles":{"type":"array","minItems":1,"maxItems":10,"items":{"type":"string","enum":["avd-multisession","avd-personal","win365-cloudpc","physical-desktop","avd-isolated"]}}}},
   "m365":{"type":"object","additionalProperties":false,"maxProperties":6,"required":["workplaceBaselinePath","hardeningBaselinePath","excludedSyncExtensions","teamsVdiMode"],"properties":{"workplaceBaselinePath":{"$ref":"#/$defs/idStr"},"hardeningBaselinePath":{"$ref":"#/$defs/idStr"},"excludedSyncExtensions":{"type":"array","minItems":2,"maxItems":20,"items":{"type":"string","pattern":"^[a-z0-9]+$"}},"teamsVdiMode":{"type":"string","enum":["SlimCore","SlimCoreAndWebRtc","WebRtc"]},"allowedDomainRef":{"$ref":"#/$defs/idStr"}}},
   "powerPlatform":{"type":"object","additionalProperties":false,"maxProperties":4,"required":["dlpBaselinePath","enterprisePoliciesModule"],"properties":{"dlpBaselinePath":{"$ref":"#/$defs/idStr"},"enterprisePoliciesModule":{"type":"string","const":"Microsoft.PowerPlatform.EnterprisePolicies"},"subnetInjectionEnabled":{"type":"boolean"},"subnetResourceId":{"$ref":"#/$defs/idStr"}}}
  }},
  "externalByoHandoffs":{"type":"object","additionalProperties":false,"maxProperties":2,"required":["microsoft365Dsc"],"properties":{
   "microsoft365Dsc":{"type":"object","additionalProperties":false,"maxProperties":6,"required":["mode","embeddedCode","generatorIncluded","applicableCases","telemetryOptOutCmdlet","caveats"],"properties":{"mode":{"type":"string","const":"external-byo-stopgap"},"embeddedCode":{"type":"boolean","const":false},"generatorIncluded":{"type":"boolean","const":false},"applicableCases":{"type":"array","minItems":1,"maxItems":4,"items":{"type":"string","enum":["non-utcm-workloads-apply","usgov-parity"]}},"telemetryOptOutCmdlet":{"type":"string","const":"Set-M365DSCTelemetryOption -Enabled $False"},"caveats":{"type":"array","minItems":3,"maxItems":10,"items":{"$ref":"#/$defs/idStr"}}}},
   "terraformPowerPlatform":{"type":"object","additionalProperties":false,"maxProperties":3,"required":["mode","hclAllowedInRepo","upstreamRepo"],"properties":{"mode":{"type":"string","const":"external-reference-only"},"hclAllowedInRepo":{"type":"boolean","const":false},"upstreamRepo":{"type":"string","const":"https://github.com/microsoft/terraform-provider-power-platform"}}}
  }},
  "verificationBridge":{"type":"object","additionalProperties":false,"maxProperties":8,"required":["script","defaultMode","posture","cloud","executionEligible","utcmEvidenceMode","controlMapping"],"properties":{"script":{"type":"string","const":"scripts/security/Invoke-AvdTenantHardening.ps1"},"defaultMode":{"type":"string","const":"audit"},"posture":{"type":"string","enum":["standard","itar-cui"]},"cloud":{"type":"string","enum":["commercial","usgov"]},"executionEligible":{"type":"boolean"},"utcmEvidenceMode":{"type":"string","enum":["none","read-only-monitor-drift","snapshot-compare"]},"tenantId":{"$ref":"#/$defs/idStr"},"controlMapping":{"type":"array","minItems":1,"maxItems":40,"items":{"$ref":"#/$defs/cBridge"}}}}
 },
 "allOf":[
  {"not":{"anyOf":[{"required":["clientSecret"]},{"required":["accessToken"]},{"required":["refreshToken"]},{"required":["password"]},{"required":["domainJoinPassword"]},{"required":["sasToken"]}]}},
  {"if":{"properties":{"cloud":{"const":"commercial"}},"required":["cloud"]},"then":{"properties":{"sovereignProfile":{"enum":["none","gcc"]}}}},
  {"if":{"properties":{"cloud":{"const":"usgov"}},"required":["cloud"]},"then":{"properties":{"sovereignProfile":{"enum":["gcch-l4","dod-l5","ussec","usnat"]},"utcm":{"properties":{"mode":{"const":"disabled"},"remediationEnabled":{"const":false},"snapshot":{"properties":{"enabled":{"const":false}}}}}}}},
  {"if":{"properties":{"sovereignProfile":{"enum":["dod-l5","ussec","usnat"]}},"required":["sovereignProfile"]},"then":{"required":["sovereignNotice"],"properties":{"verificationBridge":{"properties":{"executionEligible":{"const":false}}}}}},
  {"if":{"properties":{"sovereignProfile":{"enum":["ussec","usnat"]}},"required":["sovereignProfile"]},"then":{"properties":{"sovereignNotice":{"pattern":"not publicly documented — verify with Microsoft account team"}}}},
  {"if":{"properties":{"exportMode":{"const":"public-redacted"}},"required":["exportMode"]},"then":{"properties":{"redactionStatus":{"const":"public-redacted"},"upstreamContracts":{"properties":{"tenantId":{"$ref":"#/$defs/nonGuid"},"subscriptionId":{"$ref":"#/$defs/nonGuid"}}},"nativeControlPlanes":{"properties":{"entra":{"properties":{"breakGlassGroupId":{"$ref":"#/$defs/nonGuid"}}},"m365":{"properties":{"allowedDomainRef":{"$ref":"#/$defs/nonGuid"}}},"powerPlatform":{"properties":{"subnetResourceId":{"$ref":"#/$defs/nonGuid"}}}}},"verificationBridge":{"properties":{"tenantId":{"$ref":"#/$defs/nonGuid"}}},"utcm":{"properties":{"monitor":{"properties":{"template":{"properties":{"templateId":{"$ref":"#/$defs/nonGuid"}}}}}}}}}},
  {"if":{"properties":{"exportMode":{"const":"local-attach"}},"required":["exportMode"]},"then":{"properties":{"redactionStatus":{"const":"local-unredacted"},"verificationBridge":{"required":["tenantId"],"properties":{"tenantId":{"$ref":"#/$defs/guid"}}}}}},
  {"if":{"properties":{"utcm":{"anyOf":[{"properties":{"mode":{"const":"applyOnce"}},"required":["mode"]},{"properties":{"remediationEnabled":{"const":true}},"required":["remediationEnabled"]}]}}},"then":{"properties":{"utcm":{"properties":{"apiVersion":{"const":"beta"},"authModel":{"const":"delegated-only"}}}}}},
  {"if":{"properties":{"utcm":{"properties":{"monitor":{"required":["template"]}}}},"required":["utcm"]},"then":{"properties":{"utcm":{"properties":{"apiVersion":{"const":"beta"}}}}}}
 ],
 "$defs":{
  "guid":{"type":"string","pattern":"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"},
  "nonGuid":{"type":"string","minLength":1,"maxLength":256,"not":{"pattern":"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"}},
  "idStr":{"type":"string","minLength":1,"maxLength":256},
  "scalar":{"oneOf":[{"type":"string","maxLength":512},{"type":"number"},{"type":"boolean"},{"type":"null"},{"type":"array","maxItems":50,"items":{"oneOf":[{"type":"string","maxLength":256},{"type":"number"},{"type":"boolean"}]}}]},
  "nProp":{"type":"object","additionalProperties":false,"maxProperties":2,"required":["name","value"],"properties":{"name":{"$ref":"#/$defs/idStr"},"value":{"$ref":"#/$defs/scalar"}}},
  "prop":{"type":"object","additionalProperties":false,"maxProperties":2,"required":["name","value"],"properties":{"name":{"$ref":"#/$defs/idStr"},"value":{"oneOf":[{"$ref":"#/$defs/scalar"},{"type":"array","maxItems":50,"items":{"$ref":"#/$defs/nProp"}}]}}},
  "bParam":{"type":"object","additionalProperties":false,"maxProperties":3,"required":["name","parameterType"],"properties":{"name":{"$ref":"#/$defs/idStr"},"parameterType":{"type":"string","enum":["String","Int","Bool","StringArray"]},"defaultValue":{"$ref":"#/$defs/scalar"}}},
  "bRes":{"type":"object","additionalProperties":false,"maxProperties":6,"required":["displayName","resourceType","resourceVersion","capabilityTier","controlId","properties"],"properties":{"displayName":{"$ref":"#/$defs/idStr"},"resourceType":{"type":"string","pattern":"^microsoft\\.[a-z0-9]+\\.[a-z0-9]+$"},"resourceVersion":{"type":"string","minLength":1,"maxLength":32},"capabilityTier":{"type":"string","enum":["v1.0-monitor","beta-monitor","beta-applyOnce"]},"controlId":{"type":"string","pattern":"^(ENTRA|INTUNE|M365)-[0-9]{2}$"},"properties":{"type":"array","minItems":1,"maxItems":100,"items":{"$ref":"#/$defs/prop"}}}},
  "bLine":{"type":"object","additionalProperties":false,"maxProperties":4,"required":["displayName","description","parameters","baselineResources"],"properties":{"displayName":{"$ref":"#/$defs/idStr"},"description":{"type":"string","minLength":1,"maxLength":500},"parameters":{"type":"array","maxItems":50,"items":{"$ref":"#/$defs/bParam"}},"baselineResources":{"type":"array","maxItems":200,"items":{"$ref":"#/$defs/bRes"}}}},
  "tRef":{"type":"object","additionalProperties":false,"maxProperties":2,"required":["templateId","version"],"properties":{"templateId":{"$ref":"#/$defs/idStr"},"version":{"$ref":"#/$defs/idStr"}}},
  "cBridge":{"type":"object","additionalProperties":false,"maxProperties":5,"required":["controlId","nativeTier","utcmMonitorSupport","utcmApplyOnceSupport","fallbackPath"],"properties":{"controlId":{"type":"string","pattern":"^(ENTRA|INTUNE|M365)-[0-9]{2}$"},"nativeTier":{"type":"string","enum":["TierA","TierB","DriftAuditOnly","ManualPortalOnly","Mixed"]},"utcmMonitorSupport":{"type":"string","enum":["v1.0","beta","partial-v1.0","none"]},"utcmApplyOnceSupport":{"type":"string","enum":["beta","partial-beta","none"]},"fallbackPath":{"type":"string","enum":["native-plane","invoke-avd-tenant-hardening","manual-portal","external-byo-stopgap"]}}}
 }
}
```

Phase 2 `validate.py` also asserts: (a) any `capabilityTier` `"beta-monitor"`/`"beta-applyOnce"` item requires `utcm.apiVersion == "beta"`, and (b) `utcm.mode == "monitorOnly"` requires `dailyResourceCount == 4 * baselineResources.length` (`<= 800`).

### 3.3 Inert Example Payloads (`public-redacted`)

**Example 1 — Commercial (`sovereignProfile: "none"`, `utcm.mode: "monitorOnly"`):**

```json
{
 "schema":"m365-greenfield-handoff/v1","contractVersion":1,"exportMode":"public-redacted","cloud":"commercial","sovereignProfile":"none","posture":"standard","environment":"prod","redactionStatus":"public-redacted",
 "upstreamContracts":{"cloudEnvironmentsSchema":"avd-cloud-environments/v1","entraManifestSchema":"avd-ops-entra-manifest/v1","azureOutputsSchema":"avd-ops-azure-outputs/v1","win365HandoffSchema":"win365-handoff/v1","tenantId":"<tenant-id>"},
 "utcm":{"mode":"monitorOnly","apiVersion":"v1.0","authModel":"service-principal-monitoring","remediationEnabled":false,"customerKeyMultiWorkloadDepRequired":false,"servicePrincipals":{"tcmAppId":"03b07b79-c5bc-4b5e-9bfa-13acf4a99998","m365AdminServicesAppId":"6b91db1b-f05b-405a-a0b2-e3f60b28d645"},"monitor":{"displayName":"avdlz-prod","runFrequencyHours":6,"dailyResourceCount":4,"quotas":{"maxMonitorsPerTenant":30,"maxDailyResourcesPerTenant":800},"baseline":{"displayName":"avdlz-v1","description":"v1.0 baseline","parameters":[{"name":"orgDomain","parameterType":"String","defaultValue":"contoso.com"}],"baselineResources":[{"displayName":"Entra Auth","resourceType":"microsoft.entra.authorizationpolicy","resourceVersion":"v1.0","capabilityTier":"v1.0-monitor","controlId":"ENTRA-01","properties":[{"name":"defaultUserRolePermissions","value":[{"name":"allowedToCreateApps","value":false}]}]}]}},"snapshot":{"enabled":true,"monthlyQuotaLimit":20000,"resources":["microsoft.entra.authorizationpolicy"]}},
 "nativeControlPlanes":{"entra":{"baselinePath":"planes/entra/baselines/tenant-hardening-baseline.json","conditionalAccessDefaultState":"enabledForReportingButNotEnforced","breakGlassCountMin":2,"breakGlassGroupId":"<id-1>"},"intune":{"baselinePath":"planes/intune/baselines/tenant-hardening-baseline.json","includeWin365":true,"assignmentFilterProfiles":["avd-multisession","win365-cloudpc"]},"m365":{"workplaceBaselinePath":"planes/m365/baselines/vdi-workplace-baseline.json","hardeningBaselinePath":"planes/m365/baselines/tenant-hardening-baseline.json","excludedSyncExtensions":["pst","ost"],"teamsVdiMode":"SlimCoreAndWebRtc","allowedDomainRef":"contoso.com"},"powerPlatform":{"dlpBaselinePath":"planes/power-platform/dlp/avd-dlp-baseline.json","enterprisePoliciesModule":"Microsoft.PowerPlatform.EnterprisePolicies","subnetInjectionEnabled":false}},
 "externalByoHandoffs":{"microsoft365Dsc":{"mode":"external-byo-stopgap","embeddedCode":false,"generatorIncluded":false,"applicableCases":["non-utcm-workloads-apply"],"telemetryOptOutCmdlet":"Set-M365DSCTelemetryOption -Enabled $False","caveats":["WinPS 5.1 WMI LCM.","Opt out telemetry.","Check E5/MDO P2."]},"terraformPowerPlatform":{"mode":"external-reference-only","hclAllowedInRepo":false,"upstreamRepo":"https://github.com/microsoft/terraform-provider-power-platform"}},
 "verificationBridge":{"script":"scripts/security/Invoke-AvdTenantHardening.ps1","defaultMode":"audit","posture":"standard","cloud":"commercial","executionEligible":true,"utcmEvidenceMode":"read-only-monitor-drift","tenantId":"<tenant-id>","controlMapping":[{"controlId":"ENTRA-01","nativeTier":"TierB","utcmMonitorSupport":"v1.0","utcmApplyOnceSupport":"beta","fallbackPath":"invoke-avd-tenant-hardening"}]}
}
```

**Example 2 — US Gov GCC High (`sovereignProfile: "gcch-l4"`, `utcm.mode: "disabled"`):**

```json
{
 "schema":"m365-greenfield-handoff/v1","contractVersion":1,"exportMode":"public-redacted","cloud":"usgov","sovereignProfile":"gcch-l4","posture":"itar-cui","environment":"prod","redactionStatus":"public-redacted",
 "sovereignNotice":"UTCM disabled in usgov (gcch-l4); uses C26 graph.microsoft.us, O365USGovGCCHigh, TeamsGCCH.",
 "upstreamContracts":{"cloudEnvironmentsSchema":"avd-cloud-environments/v1","entraManifestSchema":"avd-ops-entra-manifest/v1","tenantId":"<tenant-id>"},
 "utcm":{"mode":"disabled","apiVersion":"v1.0","authModel":"service-principal-monitoring","remediationEnabled":false,"customerKeyMultiWorkloadDepRequired":false,"servicePrincipals":{"tcmAppId":"03b07b79-c5bc-4b5e-9bfa-13acf4a99998","m365AdminServicesAppId":"6b91db1b-f05b-405a-a0b2-e3f60b28d645"},"monitor":{"displayName":"avdlz-gcch","runFrequencyHours":6,"dailyResourceCount":0,"quotas":{"maxMonitorsPerTenant":30,"maxDailyResourcesPerTenant":800},"baseline":{"displayName":"disabled","description":"No TCM in national clouds","parameters":[],"baselineResources":[]}},"snapshot":{"enabled":false,"monthlyQuotaLimit":20000,"resources":[]}},
 "nativeControlPlanes":{"entra":{"baselinePath":"planes/entra/baselines/tenant-hardening-baseline.json","conditionalAccessDefaultState":"enabledForReportingButNotEnforced","breakGlassCountMin":2},"intune":{"baselinePath":"planes/intune/baselines/tenant-hardening-baseline.json","assignmentFilterProfiles":["avd-multisession","avd-isolated"]},"m365":{"workplaceBaselinePath":"planes/m365/baselines/vdi-workplace-baseline.json","hardeningBaselinePath":"planes/m365/baselines/tenant-hardening-baseline.json","excludedSyncExtensions":["pst","ost"],"teamsVdiMode":"WebRtc"},"powerPlatform":{"dlpBaselinePath":"planes/power-platform/dlp/avd-dlp-baseline.json","enterprisePoliciesModule":"Microsoft.PowerPlatform.EnterprisePolicies"}},
 "externalByoHandoffs":{"microsoft365Dsc":{"mode":"external-byo-stopgap","embeddedCode":false,"generatorIncluded":false,"applicableCases":["non-utcm-workloads-apply","usgov-parity"],"telemetryOptOutCmdlet":"Set-M365DSCTelemetryOption -Enabled $False","caveats":["WinPS 5.1 WMI LCM.","Opt out telemetry.","Set US Gov env."]}},
 "verificationBridge":{"script":"scripts/security/Invoke-AvdTenantHardening.ps1","defaultMode":"audit","posture":"itar-cui","cloud":"usgov","executionEligible":true,"utcmEvidenceMode":"none","tenantId":"<tenant-id>","controlMapping":[{"controlId":"M365-05","nativeTier":"TierB","utcmMonitorSupport":"none","utcmApplyOnceSupport":"none","fallbackPath":"invoke-avd-tenant-hardening"}]}
}
```

> **`local-attach` Note:** External gitignored `local-attach` files (`exportMode: "local-attach"`, `redactionStatus: "local-unredacted"`) supply a GUID in `verificationBridge.tenantId` (using `00000000-0000-0000-0000-000000000000` only in external fixtures) for Phase 2 `-ExpectedTenantId` cross-checking.

## 4. Native Control Planes and External BYO Stopgaps

- **Preserved Phase 1 Planes:** `planes/entra/` (`ENTRA-01..16`, `enabledForReportingButNotEnforced`, `>= 2` cloud-only GAs), `planes/intune/` (`INTUNE-01..06`, 5 assignment filters), `planes/m365/` (`Deploy-AvdM365.ps1`: `OFFICE_BUSINESS`/`_GOV`/`TEAMS_AR_*`, metadata-only Settings Catalog `PATCH`, preserved Deploy #1 run-manifest ledger, dotless `["pst","ost"]`, Teams VDI `SlimCoreAndWebRtc` vs `WebRtc`), `planes/power-platform/` (`avd-dlp-baseline.json`, `Deploy-AvdPowerPlatform.ps1`, optional `Microsoft.PowerPlatform.EnterprisePolicies` `MIT` subnet injection failing closed on unsupported US Gov regions and noting `ussec`/`usnat` endpoints).
- **`Microsoft365DSC/Microsoft365DSC` (`MIT`):** External BYO stopgap doc handoff only (`embeddedCode: false`, `generatorIncluded: false`) for non-UTCM apply or `usgov`, noting WinPS 5.1 WMI LCM (not Cloud Shell portable), heavy footprint, `Set-M365DSCTelemetryOption -Enabled $False`, E5/MDO P2 traps, and `https://github.com/microsoft/M365DSC-to-TCM` (`MIT`).
- **`microsoft/terraform-provider-power-platform` (`MIT`):** External reference only (`hclAllowedInRepo: false`).

## 5. Verification Bridge into `Invoke-AvdTenantHardening.ps1`

### 5.1 Control-by-Control Matrix (`commercial`; `usgov` UTCM = `none`)

| Control | Scope | Native | UTCM `v1.0` Monitor | UTCM `beta` `applyOnce` | Fallback / BYO |
|---|---|---|---|---|---|
| `ENTRA-01..04, 07..09` | AuthPolicy (apps/groups/tenants/BitLocker/guest/consent) | `TierB`/`Mixed` | `v1.0` (`authorizationPolicy`) | `beta` (`authorizationpolicy`) | Native |
| `ENTRA-05` | Read-other-users invariant | `DriftAuditOnly` | `v1.0` (`authorizationPolicy` RO) | `none` | Native |
| `ENTRA-06, 14, 15` | Agent blueprints, KMSI, LinkedIn (`commercial`) | `ManualPortalOnly` | `none` | `none` | Manual (`ENTRA-15` N/A `usgov`) |
| `ENTRA-10` | Admin consent request workflow | `TierA` | **`none`** (`adminConsentRequestPolicy` absent) | **`none`** | Native |
| `ENTRA-11` | Auth methods migration & strength | `Mixed` | `partial-v1.0` (`Sms`/`Voice`/`Email`/`Fido2`) | `partial-beta` (`Sms`/`Voice`/`Email`/`Fido2`) | Native (Authenticator/TAP) |
| `ENTRA-12` | Security Defaults posture | `DriftAuditOnly` | `v1.0` (`securityDefaults`) | `beta` (`securitydefaults`) | Native |
| `ENTRA-13` | Report-only CA baseline (5 policies) | `TierA` (P1/P2) | `v1.0` (`conditionalAccessPolicy`) | `beta` (`conditionalaccesspolicy`) | Native / `planes/entra` |
| `ENTRA-16` | Privileged roles & PIM hygiene | `DriftAuditOnly` | `none` | `none` | Native |
| `INTUNE-01` | Intune `secureByDefault` posture | `TierB` (`v1.0`) | **`none`** | `none` | Native |
| `INTUNE-02` | Enrollment limit & platform blocks | `TierB` (mixed) | `v1.0` (`deviceEnrollment*Restriction`) | `none` | Native / BYO DSC |
| `INTUNE-03` | Unassigned VDI/CPC filters | `TierA` (`beta`) | `v1.0` (`deviceAndAppManagementAssignmentFilter`) | `none` | `planes/intune` / Native |
| `INTUNE-04` | Settings Catalog & intents | `DriftAuditOnly` (`beta`) | `v1.0` (`settingCatalogCustomPolicyWindows10`) | `none` | `planes/intune` / BYO DSC |
| `INTUNE-05` | Win10/11 compliance baseline | `TierA` (`v1.0`) | `v1.0` (`deviceCompliancePolicyWindows10`) | `none` | Native |
| `INTUNE-06` | Windows 365 Cloud PC settings | `TierB` (`v1.0`) | **`none`** | `none` | Native (`-IncludeWin365`) |
| `M365-01, 02` | SPO sharing/sync, legacy auth/idle | `Mixed`/`TierB` | **`none`** | **`none`** | Native / `Deploy-AvdM365` |
| `M365-03` | M365 Apps SCA, channel, KFM, macros | `DriftAuditOnly` | **`none`** | **`none`** | `Deploy-AvdM365` / Native |
| `M365-04` | EXO Audit Log & Modern Auth | `Mixed` | `partial-v1.0` (`organizationconfig`; **not** `UnifiedAuditLogIngestionEnabled`) | `partial-beta` (`organizationconfig`) | Native (`-IncludeExoChecks`) |
| `M365-05` | Teams federation, anon join, control | `TierB` | `v1.0` (`federationConfiguration`, `meetingPolicy`; **not** `VDI2Optimization`) | `none` | Native (`-IncludeTeamsChecks`) / `Deploy-AvdM365` |
| `M365-06` | EXO SMTP AUTH, RemoteDomain, spam | `TierB` | `v1.0` (`remoteDomain`, `transportconfig`, `hostedoutboundspamfilterpolicy`) | `partial-beta` (`remotedomain` only) | Native (`-IncludeExoChecks -IncludeDisruptiveChanges`) |
| `M365-07` | Email auth DNS & Anti-Phish | `Mixed` | `partial-v1.0` (`antiphishpolicy`, `dkimsigningconfig`; **not** DNS) | `partial-beta` (`antiphishpolicy` only) | Native (`-IncludeDnsChecks -IncludeExoChecks`) |

### 5.2 Phase 1 Compatibility and Additive `-HandoffPath`

1. **`avd-ops-tenant-hardening-report/v1`:** `contracts/schemas/tenant-hardening-report.schema.json` enforces `additionalProperties: false`, `controlId` `^(ENTRA|INTUNE|M365|AZURE)-[0-9]{2}$`, and `domain` `entra|intune|m365|azure`. Phase 2 UTCM advisory notes emit into `capabilities.warnings[]` and `controls[].details`/`warnings[]` (`test_tenant_hardening_schemas.py` stays green).
2. **Rollback & Safety Intact:** Default `audit`, `-WhatIf`, mandatory `-ExpectedTenantId` on `-Apply`/`-RollbackFromSnapshot`, `Stronger` preservation, and `pre-change-snapshot.json`/`apply-journal.jsonl`/`apply-receipt.json` (`avd-ops-tenant-hardening-snapshot/v1`) remain unchanged.
3. **Optional `-HandoffPath` (Phase 2):** Validates contract, enforces cloud/posture match (`executionEligible: false` fails closed), cross-checks `local-attach` `tenantId` vs `-ExpectedTenantId` and Graph context (fails closed on mismatch), reads `configurationMonitors`/`configurationDrifts` in `commercial` `audit` as advisory evidence (fails open to `Unknown`/`Skipped` on `403`/missing SPN), skips UTCM in `usgov`, and **never** runs `applyOnce`/`remediate` in `audit` or `-WhatIf`.
4. **Phase 2 Scope & Redaction Updates:** Add `"ConfigurationMonitoring.Read.All"` to `baseRo` in `scripts/ops/graph-delegated-scopes.json`, and add `03b07b79-c5bc-4b5e-9bfa-13acf4a99998` and `6b91db1b-f05b-405a-a0b2-e3f60b28d645` to `PUBLIC_IDS` (`scripts/ops/redact-core.cjs`) and `$script:PublicIds` (`scripts/security/AvdTenantHardening.psm1`).

## 6. Security, Privacy, and Failure Modes

- **Redaction & Secrets:** `public-redacted` enforces `noRawGuid`; secret keys forbidden via `not/anyOf`; `local-attach` stays gitignored.
- **Delegated Tokens & Customer Key:** `applyOnce` stores encrypted delegated tokens until completion; multi-workload Purview Customer Key DEP fails closed if unconfirmed.
- **Async `applyOnce`, `PATCH` Loss, Quotas:** Poll `status`/`inactivationReason`/`configurationMonitoringResults` after `201 Created`; `PATCH` on `monitorOnly` erases prior results/drifts; `30`-monitor cap counts `inactive` `applyOnce` monitors.

## 7. Grounded Fact Register (`2026-12-30`)

| # | Fact | Source |
|---|---|---|
| G1 | UTCM `v1.0` GA monitoring/snapshots; global-service only | [UTCM concept overview](https://learn.microsoft.com/graph/unified-tenant-configuration-management-concept-overview) |
| G2 | `v1.0` endpoints, `30` monitors, `6`-hr cadence, `800`/day, `PATCH` history deletion, `30`-day drift, `20k`/mo snapshots, `12` jobs, `7`-day retention | [API overview](https://learn.microsoft.com/graph/api/resources/unified-tenant-configuration-management-api-overview?view=graph-rest-1.0), [`configurationMonitor` (v1.0)](https://learn.microsoft.com/graph/api/resources/configurationmonitor?view=graph-rest-1.0), [`configurationBaseline`](https://learn.microsoft.com/graph/api/resources/configurationbaseline?view=graph-rest-1.0), [`configurationSnapshotJob`](https://learn.microsoft.com/graph/api/resources/configurationsnapshotjob?view=graph-rest-1.0), [`createSnapshot`](https://learn.microsoft.com/graph/api/configurationbaseline-createsnapshot?view=graph-rest-1.0) |
| G3 | TCM (`03b07b79-c5bc-4b5e-9bfa-13acf4a99998`), M365 Admin Services (`6b91db1b-f05b-405a-a0b2-e3f60b28d645`), 3-principal `applyOnce`, `AllPrincipals`, `Exchange.Manage` vs `Exchange.ManageAsApp`, multi-workload DEP | [UTCM auth setup](https://learn.microsoft.com/graph/utcm-authentication-setup) |
| G4 | `applyOnce` (`beta`), `remediate` (`beta`, `200`/`409`), `configurationTemplate` (`beta`, max 3 versions), Entra 15 / EXO 11 / Copilot 20 / Agent 3 | [Remediation & applyOnce](https://learn.microsoft.com/graph/utcm-remediation-applyonce-resources), [`configurationMonitor` (beta)](https://learn.microsoft.com/graph/api/resources/configurationmonitor?view=graph-rest-beta), [`remediate`](https://learn.microsoft.com/graph/api/configurationdrift-remediate?view=graph-rest-beta), [`configurationTemplate`](https://learn.microsoft.com/graph/api/resources/configurationtemplate?view=graph-rest-beta) |
| G5 | Per-workload schemas & gaps (SPO, M365 Apps OCPS, Teams VDI 2.0, `UnifiedAuditLogIngestionEnabled`, `adminConsentRequestPolicy`, Power Platform, W365) | [Entra](https://learn.microsoft.com/graph/utcm-entra-resources), [Exchange](https://learn.microsoft.com/graph/utcm-exchange-resources), [Intune](https://learn.microsoft.com/graph/utcm-intune-resources), [Teams](https://learn.microsoft.com/graph/utcm-teams-resources), [Security & Compliance](https://learn.microsoft.com/graph/utcm-securityandcompliance-resources), [Copilot](https://learn.microsoft.com/graph/utcm-copilot-resources), [Agent](https://learn.microsoft.com/graph/utcm-agent-resources) |
| G6 | Companion MIT repos | [M365DSC-to-TCM](https://github.com/microsoft/M365DSC-to-TCM), [PowerPlatform-EnterprisePolicies](https://github.com/microsoft/PowerPlatform-EnterprisePolicies) |
| G7 | `POST /beta/.../configurationMonitors` doc US Gov ✅ vs normative national-cloud ❌ | [`configurationMonitor` (beta)](https://learn.microsoft.com/graph/api/resources/configurationmonitor?view=graph-rest-beta) vs [UTCM concept overview](https://learn.microsoft.com/graph/unified-tenant-configuration-management-concept-overview) |

## 8. Open Questions and Phase 2 Plan (Gated on Owner Approval)

- **Q1:** Ship a default Commercial `monitorOnly` baseline JSON (`<= 200` resources) in Phase 2, or start with schema validation + `-HandoffPath` advisory bridging?
- **Q2:** Confirm keeping `avd-ops-tenant-hardening-report/v1` unchanged (`capabilities.warnings[]`, `controls[].details`/`warnings[]`).
- **Q3:** Confirm `-HandoffPath` stays strictly optional in `Invoke-AvdTenantHardening.ps1`.

| Phase | Deliverable | Proving Checks |
|---|---|---|
| **P2.1** | `contracts/schemas/m365-greenfield-handoff.schema.json` + inert fixtures + unit tests | `test_tenant_hardening_schemas.py`, `check_deploy_contracts.py` |
| **P2.2** | `graph-delegated-scopes.json`, `PUBLIC_IDS` (`redact-core.cjs` & `AvdTenantHardening.psm1`), optional `-HandoffPath` UTCM reader | Pester 6 offline scenarios (`commercial` drift, `403` TCM absent, `usgov` skipped), `report.test.mjs` |
| **P2.3** | Read-only skill/prompt docs (`check_skill_safety.py`) + lesson/KB capture | `check_skill_safety.py`, `spelling.test.mjs`, `disclaimer.test.mjs`, `gitleaks` |
