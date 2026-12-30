# Spec: M365 + Power Platform Greenfield Handoff (`m365-greenfield-handoff/v1`)

- **Status:** Approved -- Tier 2 Spec (1+1 review gate complete; review findings incorporated; ready for Phase 2 P2.1-P2.3 implementation)
- **Date:** 2026-12-30
- **Scope:** Declarative contract and read-only verification bridge for greenfield M365, Entra ID, Intune, and Power Platform in `avd-landing-zone` (`commercial`, `usgov`).

Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft. §7 lists Microsoft Learn facts verified `2026-12-30`; §8 records locked owner-approved Phase 2 decisions (`D1`-`D5`) and the P2.1-P2.3 plan.

## 1. Summary, Goals, and Principles

Phase 1 of `avd-ops/avd-landing-zone` provides native plane scripts (`planes/entra/`, `planes/intune/`, `planes/m365/`, `planes/power-platform/`) and `scripts/security/Invoke-AvdTenantHardening.ps1` (`avd-ops-tenant-hardening-report/v1`). No single Microsoft upstream template (`Azure/FederalAVD`, `Azure/missionlz`) covers greenfield M365 and Power Platform end-to-end. Microsoft Graph **UTCM / TCM** provides `v1.0` GA monitoring/snapshots and `beta` `applyOnce`/remediation in Commercial only.

By owner decision (`D1`), **`m365-greenfield-handoff/v1` is strictly read-only UTCM (`monitorOnly | disabled`)**. `beta` `applyOnce` and `remediate` are intentionally excluded from `v1` and deferred to `v2` once Microsoft GAs workload coverage and sovereign cloud parity.

- **Scope (`m365-greenfield-handoff/v1`):** (1) Define a Draft 2020-12 JSON contract aligned with UTCM `v1.0` monitoring/snapshots (and optional read-only `beta` templates/monitors), plus explicit ADR 0078 pre-spend and teardown disclosures; (2) bind `contracts/cloud-environments.json` (`C26`), omit `"gcc"` until `C26` defines GCC endpoints (`D2`), and fail closed on `usgov`/`dod-l5`/`ussec`/`usnat`; (3) preserve `contracts/control-planes.json` manifests (`entra-manifest.json`, `intune-manifest.json`, `m365-manifest.json` [`avd-ops-m365-manifest/v1`], `power-platform-manifest.json`); (4) add a strictly optional, read-only verification bridge (`-HandoffPath`) into `Invoke-AvdTenantHardening.ps1` preserving `scorecard.json` and 3-artifact rollback files (`D3`-`D5`).
- **Non-Goals:** Replacing `Invoke-AvdControlPlanes.ps1` manifests; exposing `beta` `applyOnce`/`remediate` in `v1`; shipping a default Commercial `monitorOnly` baseline JSON in Phase 2 (`D3`); embedding `Microsoft365DSC` generators, HCL (`.tf`/`.hcl`/`.pkr.json`), `GPL-3.0` (`OpenIntuneBaseline`), `MPL-2.0`/`NOASSERTION` Terraform providers, or archived `microsoft/coe-starter-kit` (`2026-05-15`); touching ADR 0066 `superseded_paths` or `planes/security/`; mutating actions in skills/prompts (`check_skill_safety.py`, ADR 0078).

| # | Principle | Rationale |
|---|---|---|
| M1 | UTCM monitors/snapshots only; `planes/` applies VDI/M365 | `v1` strips `beta` `applyOnce`/`remediate` so mutation never bypasses the 3-artifact rollback ledger |
| M2 | Fail closed on sovereign gaps, licenses & tenant mismatch | Normative UTCM is Commercial-only and requires Entra ID P1/P2; `dod-l5`/`ussec`/`usnat` sit outside `C26` |
| M3 | Recursive `additionalProperties: false`, `{ name, value }` arrays | Strict schema hygiene enforced in P2.1 via `test_tenant_hardening_schemas.py` and `validate.py` |
| M4 | Read-only advisory UTCM evidence across all modes | `-HandoffPath` never mutates or widens switches in `audit`, `-WhatIf`, or `-Apply`; `403`/missing SPN warns |
| M5 | Zero secrets, tokens, or raw tenant GUIDs in public files | Enforced recursively across nested baseline leaves and free-text fields (`noRawGuid`, `safePropName`, `safeScalar`) |

## 2. Grounded Microsoft Graph UTCM / TCM Architecture (`2026-12-30`)

### 2.1 Endpoints, Quotas, Licensing, and Authentication

- **`v1.0` GA (in scope for `v1`):** `GET|POST /v1.0/admin/configurationManagement/configurationMonitors`, `GET|PATCH|DELETE .../configurationMonitors/{id}`, `GET .../baseline`, `GET .../configurationMonitoringResults`, `GET .../configurationDrifts`, `POST .../configurationSnapshots/createSnapshot` (`200 OK` async `configurationSnapshotJob`), `GET|DELETE .../configurationSnapshotJobs` (`/{id}`).
- **`beta` Preview:** Read-only `template: { templateId, version }` (`"latest"` pins at creation) on `POST /beta/admin/configurationManagement/configurationMonitors` and `GET .../configurationTemplates` / `/versions` (max `3` versions/template) are supported as optional `beta` monitor references. **`applyOnce` and `POST .../configurationDrifts/{configurationDrift-id}/remediate` are excluded from `v1` (deferred to `v2`).**
- **Quotas & Lifecycle:** Max **`30`** `configurationMonitor` objects/tenant across all modes (any pre-existing `inactive` `applyOnce` monitors created outside `avd-landing-zone` count until deleted). `monitorOnly` runs every **`6` hours** (`monitorRunFrequencyInHours: 6`, ~06:00/12:00/18:00/00:00 GMT) with **`800`** monitored resources/day/tenant (`<= 200` `baselineResources` per monitor across `monitorOnly`). `PATCH`ing a `monitorOnly` baseline **deletes prior** `configurationMonitoringResults` and `configurationDrifts`. Active drifts persist indefinitely; fixed drifts expire at **`30` days**. Snapshots cap at **`20,000`** resources/month, **`12`** visible jobs, **`7`-day** retention.
- **UTCM Licensing Prerequisite (Entra ID P1/P2):** Per Microsoft Learn ([Entra ID Governance / tenant governance licensing](https://learn.microsoft.com/entra/id-governance/tenant-governance/licensing)), UTCM monitoring and snapshots are **not included in Entra ID Free**; they require **Entra ID P1 or P2** (Entra ID Governance adds `+10`/day and `+35`/month capacity). Phase 2 `-HandoffPath` gates UTCM queries on `capabilities.entraP1` or `capabilities.entraP2` and skips with an advisory warning on Entra Free.
- **Auth (`v1` monitoring only):** Provision **Tenant Configuration Management** (`03b07b79-c5bc-4b5e-9bfa-13acf4a99998`) and **M365 Admin Services** (`6b91db1b-f05b-405a-a0b2-e3f60b28d645`). `v1.0` monitoring uses `ConfigurationMonitoring.Read.All` (read-only bridge in `avd-landing-zone`) or `.ReadWrite.All` (operator-managed monitor provisioning) plus TCM SPN **application** permissions (`Policy.Read.All`, `DeviceManagementConfiguration.Read.All`, `Organization.Read.All`, `Exchange.ManageAsApp`).
- **Deferred `v2` / `applyOnce` Context (Customer Key Cost Cliff):** In `beta` `applyOnce`/`remediate`, Microsoft uses a three-principal delegated-only model (calling app delegated `ConfigurationMonitoring.ReadWrite.All`, TCM SPN tenant-wide `AllPrincipals` `oauth2PermissionGrants`, and signed-in admin RBAC). TCM encrypts delegated tokens with Microsoft-managed keys until completion; only a **multi-workload** Purview Customer Key DEP applies (Exchange/SPO DEPs do not), and TCM fails closed if Customer Key status is unconfirmed. Multi-workload Customer Key DEP introduces a material cost cliff: **M365 E5/A5/G5 + 2 Azure subscriptions + 2 Premium Azure Key Vaults or Managed HSMs with 90-day retention**. This cost and delegated-token surface is a primary reason `applyOnce` is deferred out of `v1`.

### 2.2 Workload Coverage and Sovereign Cloud Status

| Workload | `v1.0` Monitor | `beta` `applyOnce` (`v2` ref only) | Explicit Exclusions & Gaps |
|---|---|---|---|
| **Entra ID** | 36 | 15 | `v1.0` monitoring **includes** `authenticationMethodPolicyAuthenticator`, `authenticationMethodPolicyTemporary`, and `authenticationStrengthPolicy` (excluded only from `beta` `applyOnce`). Excludes `adminConsentRequestPolicy` (`ENTRA-10`), `directoryRoles` (`ENTRA-16`), and portal toggles (`ENTRA-06/14/15`). |
| **Exchange Online** | 67 | 11 | `applyOnce` excludes `transportconfig`, `hostedoutboundspamfilterpolicy`, `dkimsigningconfig` (`M365-06/07`). Zero coverage for `UnifiedAuditLogIngestionEnabled` (`M365-04`). |
| **Intune** | 68 | **0** | Covers Settings Catalog, device configuration, endpoint security, compliance, assignment filters, enrollment restrictions; excludes `secureByDefault` (`INTUNE-01`), W365 (`INTUNE-06`). |
| **Teams** | 54 | **0** | `teams.vdiPolicy` models only `DisableAudioVideoInCallsAndMeetings`/`DisableCallsAndMeetings`, **not** VDI 2.0 `VDI2Optimization`/`SlimCore`. |
| **Defender / Purview** | 24 | **0** | Monitoring only. |
| **Copilot / Agent** | 20 / 3 (`beta`) | 20 / 3 (`beta`) | OCPS tenant singletons only (fails if group-level OCPS policies configure the setting). |
| **SPO, M365 Apps OCPS, Power Platform, W365** | **0** | **0** | Zero coverage for `/v1.0/admin/sharepoint/settings` (`M365-01/02`), `/beta/admin/microsoft365Apps/installationOptions` (`M365-03`, Commercial-only), BAP/DLP/`EnterprisePolicies`, `virtualEndpoint/*`. |

- **US Gov (`gcch-l4`, `dod-l5`) & China:** Normative UTCM overview and `applyOnce` docs state **"TCM as a service is available only in the global service, not in national clouds"**; `v1.0` pages mark US Gov L4/L5 and 21Vianet ❌. Although `POST /beta/.../configurationMonitors` renders ✅ for US Gov L4/L5 in its doc table (discrepancy), UTCM stays **disabled** in `usgov` until sovereign GA. **`ussec`/`usnat`** fail closed with `"not publicly documented — verify with Microsoft account team"`.
- **GCC (`D2`):** `sovereignProfile: "gcc"` is intentionally **omitted from `v1`** until `contracts/cloud-environments.json` (`C26`) defines GCC endpoints.

## 3. `m365-greenfield-handoff/v1` Contract & Draft 2020-12 Schema

### 3.1 Upstream Bindings, Pre-Spend Gate & Sovereign Boundary

Target Phase 2 schema `$id`: `https://avd-ops.dev/schemas/m365-greenfield-handoff/v1.json` (`contracts/schemas/m365-greenfield-handoff.schema.json`). Binds `avd-cloud-environments/v1` (`C26`), `avd-ops-entra-manifest/v1`, optional `avd-ops-azure-outputs/v1`/`federalavd-handoff/v1`, and optional `win365-handoff/v1` (in `.claude/skills/win365-readiness/SKILL.md` and `.github/prompts/plan-win365-handoff.prompt.md`, not yet a standalone schema file).

- **Sovereign Boundary:** Because `C26` covers only `commercial` and `usgov` (`O365USGovGCCHigh`/`TeamsGCCH`), `"gcc"` is omitted in `v1`; `dod-l5` MUST NOT inherit `gcch-l4` `C26` values and sets `executionEligible: false` with `sovereignNotice`; `ussec`/`usnat` force `utcm.mode: "disabled"`, `executionEligible: false`, and `sovereignNotice` containing `"not publicly documented — verify with Microsoft account team"`.
- **ADR 0078 Pre-Spend & Teardown Gate:** Matching sibling `contracts/deploy/byo-deployer-handoff.schema.json`, every handoff carries required `billingDisclosures[]` and `teardownDisclosures[]` (never literal `$0` pricing). Whenever metered plane toggles are enabled (`nativeControlPlanes.powerPlatform.subnetInjectionEnabled == true` or `nativeControlPlanes.intune.includeWin365 == true`), `writtenCostEstimateDigest` (SHA-256 of the approved `written-cost-estimate/v2` artifact) is **required**, and mutating `-Apply` flows over metered planes must fail closed without `written-cost-estimate/v2` and explicit owner `go batch`.

### 3.2 Draft 2020-12 JSON Schema Definition

Recursive `additionalProperties: false`, bounded `maxProperties`/`maxItems`, `{ name, value }` arrays (zero open dictionaries), ECMA-262-safe regexes (no `(?i)` flags), `safePropName`/`safeScalar` secret-and-token guards, and `noRawGuid` wired across all user-populated leaves (exempting only Microsoft first-party `appId` constants `03b07b79-c5bc-4b5e-9bfa-13acf4a99998` and `6b91db1b-f05b-405a-a0b2-e3f60b28d645`):

```json
{
 "$schema":"https://json-schema.org/draft/2020-12/schema",
 "$id":"https://avd-ops.dev/schemas/m365-greenfield-handoff/v1.json",
 "title":"M365 Greenfield Handoff v1",
 "type":"object",
 "additionalProperties":false,
 "maxProperties":17,
 "required":["schema","contractVersion","exportMode","cloud","sovereignProfile","posture","environment","upstreamContracts","utcm","nativeControlPlanes","externalByoHandoffs","verificationBridge","billingDisclosures","teardownDisclosures","redactionStatus"],
 "properties":{
  "schema":{"type":"string","const":"m365-greenfield-handoff/v1"},
  "contractVersion":{"type":"integer","const":1},
  "exportMode":{"type":"string","enum":["local-attach","public-redacted"]},
  "cloud":{"type":"string","enum":["commercial","usgov"]},
  "sovereignProfile":{"type":"string","enum":["none","gcch-l4","dod-l5","ussec","usnat"]},
  "posture":{"type":"string","enum":["standard","itar-cui"]},
  "environment":{"type":"string","enum":["dev","test","prod"]},
  "redactionStatus":{"type":"string","enum":["local-unredacted","public-redacted"]},
  "sovereignNotice":{"type":"string","minLength":10,"maxLength":500},
  "writtenCostEstimateDigest":{"type":"string","pattern":"^[a-f0-9]{64}$"},
  "billingDisclosures":{"type":"array","minItems":1,"maxItems":10,"items":{"$ref":"#/$defs/billingDisclosure"}},
  "teardownDisclosures":{"type":"array","minItems":1,"maxItems":10,"items":{"$ref":"#/$defs/teardownDisclosure"}},
  "upstreamContracts":{
   "type":"object","additionalProperties":false,"maxProperties":6,
   "required":["cloudEnvironmentsSchema","entraManifestSchema"],
   "properties":{
    "cloudEnvironmentsSchema":{"type":"string","const":"avd-cloud-environments/v1"},
    "entraManifestSchema":{"type":"string","const":"avd-ops-entra-manifest/v1"},
    "azureOutputsSchema":{"type":"string","enum":["avd-ops-azure-outputs/v1","federalavd-handoff/v1"]},
    "win365HandoffSchema":{"type":"string","const":"win365-handoff/v1"},
    "tenantId":{"$ref":"#/$defs/idStr"},
    "subscriptionId":{"$ref":"#/$defs/idStr"}
   }
  },
  "utcm":{
   "type":"object","additionalProperties":false,"maxProperties":6,
   "required":["mode","apiVersion","authModel","servicePrincipals","monitor","snapshot"],
   "properties":{
    "mode":{"type":"string","enum":["monitorOnly","disabled"]},
    "apiVersion":{"type":"string","enum":["v1.0","beta"]},
    "authModel":{"type":"string","const":"service-principal-monitoring"},
    "servicePrincipals":{
     "type":"object","additionalProperties":false,"maxProperties":2,
     "required":["tcmAppId","m365AdminServicesAppId"],
     "properties":{
      "tcmAppId":{"type":"string","const":"03b07b79-c5bc-4b5e-9bfa-13acf4a99998"},
      "m365AdminServicesAppId":{"type":"string","const":"6b91db1b-f05b-405a-a0b2-e3f60b28d645"}
     }
    },
    "monitor":{
     "type":"object","additionalProperties":false,"maxProperties":6,
     "required":["displayName","quotas","dailyResourceCount"],
     "properties":{
      "displayName":{"$ref":"#/$defs/idStr"},
      "runFrequencyHours":{"type":"integer","const":6},
      "dailyResourceCount":{"type":"integer","minimum":0,"maximum":800},
      "quotas":{
       "type":"object","additionalProperties":false,"maxProperties":2,
       "required":["maxMonitorsPerTenant","maxDailyResourcesPerTenant"],
       "properties":{
        "maxMonitorsPerTenant":{"type":"integer","const":30},
        "maxDailyResourcesPerTenant":{"type":"integer","const":800}
       }
      },
      "baseline":{"$ref":"#/$defs/bLine"},
      "template":{"$ref":"#/$defs/tRef"}
     },
     "oneOf":[{"required":["baseline"]},{"required":["template"]}]
    },
    "snapshot":{
     "type":"object","additionalProperties":false,"maxProperties":3,
     "required":["enabled","monthlyQuotaLimit","resources"],
     "properties":{
      "enabled":{"type":"boolean"},
      "monthlyQuotaLimit":{"type":"integer","const":20000},
      "resources":{"type":"array","maxItems":200,"items":{"type":"string","pattern":"^microsoft(\\.[a-z0-9]+){2,3}$"}}
     }
    }
   }
  },
  "nativeControlPlanes":{
   "type":"object","additionalProperties":false,"maxProperties":4,
   "required":["entra","intune","m365","powerPlatform"],
   "properties":{
    "entra":{
     "type":"object","additionalProperties":false,"maxProperties":5,
     "required":["baselinePath","conditionalAccessDefaultState","breakGlassCountMin"],
     "properties":{
      "baselinePath":{"$ref":"#/$defs/idStr"},
      "conditionalAccessDefaultState":{"type":"string","const":"enabledForReportingButNotEnforced"},
      "breakGlassCountMin":{"type":"integer","minimum":2,"maximum":10},
      "breakGlassGroupId":{"$ref":"#/$defs/idStr"}
     }
    },
    "intune":{
     "type":"object","additionalProperties":false,"maxProperties":4,
     "required":["baselinePath","assignmentFilterProfiles"],
     "properties":{
      "baselinePath":{"$ref":"#/$defs/idStr"},
      "includeWin365":{"type":"boolean"},
      "assignmentFilterProfiles":{"type":"array","minItems":1,"maxItems":10,"items":{"type":"string","enum":["avd-multisession","avd-personal","win365-cloudpc","physical-desktop","avd-isolated"]}}
     }
    },
    "m365":{
     "type":"object","additionalProperties":false,"maxProperties":6,
     "required":["workplaceBaselinePath","hardeningBaselinePath","excludedSyncExtensions","teamsVdiMode"],
     "properties":{
      "workplaceBaselinePath":{"$ref":"#/$defs/idStr"},
      "hardeningBaselinePath":{"$ref":"#/$defs/idStr"},
      "excludedSyncExtensions":{"type":"array","minItems":2,"maxItems":20,"items":{"type":"string","pattern":"^[a-z0-9]+$"}},
      "teamsVdiMode":{"type":"string","enum":["SlimCore","SlimCoreAndWebRtc","WebRtc"]},
      "allowedDomainRef":{"$ref":"#/$defs/idStr"}
     }
    },
    "powerPlatform":{
     "type":"object","additionalProperties":false,"maxProperties":8,
     "required":["dlpBaselinePath","enterprisePoliciesModule"],
     "properties":{
      "dlpBaselinePath":{"$ref":"#/$defs/idStr"},
      "enterprisePoliciesModule":{"type":"string","const":"Microsoft.PowerPlatform.EnterprisePolicies"},
      "subnetInjectionEnabled":{"type":"boolean"},
      "subnetResourceId":{"$ref":"#/$defs/idStr"},
      "secondarySubnetResourceId":{"$ref":"#/$defs/idStr"},
      "vnetRegionPair":{"type":"string","enum":["eastus-westus","usgovtexas-usgovvirginia","usdodeast-usdodcentral"]},
      "minDataverseCapacityMb":{"type":"integer","minimum":1024,"maximum":1048576},
      "environmentSku":{"type":"string","enum":["Sandbox","Production"]}
     }
    }
   }
  },
  "externalByoHandoffs":{
   "type":"object","additionalProperties":false,"maxProperties":2,
   "required":["microsoft365Dsc"],
   "properties":{
    "microsoft365Dsc":{
     "type":"object","additionalProperties":false,"maxProperties":6,
     "required":["mode","embeddedCode","generatorIncluded","applicableCases","telemetryOptOutCmdlet","caveats"],
     "properties":{
      "mode":{"type":"string","const":"external-byo-stopgap"},
      "embeddedCode":{"type":"boolean","const":false},
      "generatorIncluded":{"type":"boolean","const":false},
      "applicableCases":{"type":"array","minItems":1,"maxItems":4,"items":{"type":"string","enum":["non-utcm-workloads-apply","usgov-parity"]}},
      "telemetryOptOutCmdlet":{"type":"string","const":"Set-M365DSCTelemetryOption -Enabled $False"},
      "caveats":{"type":"array","minItems":3,"maxItems":10,"items":{"$ref":"#/$defs/idStr"}}
     }
    },
    "terraformPowerPlatform":{
     "type":"object","additionalProperties":false,"maxProperties":3,
     "required":["mode","hclAllowedInRepo","upstreamRepo"],
     "properties":{
      "mode":{"type":"string","const":"external-reference-only"},
      "hclAllowedInRepo":{"type":"boolean","const":false},
      "upstreamRepo":{"type":"string","const":"https://github.com/microsoft/terraform-provider-power-platform"}
     }
    }
   }
  },
  "verificationBridge":{
   "type":"object","additionalProperties":false,"maxProperties":8,
   "required":["script","defaultMode","posture","cloud","executionEligible","utcmEvidenceMode","controlMapping"],
   "properties":{
    "script":{"type":"string","const":"scripts/security/Invoke-AvdTenantHardening.ps1"},
    "defaultMode":{"type":"string","const":"audit"},
    "posture":{"type":"string","enum":["standard","itar-cui"]},
    "cloud":{"type":"string","enum":["commercial","usgov"]},
    "executionEligible":{"type":"boolean"},
    "utcmEvidenceMode":{"type":"string","enum":["none","read-only-monitor-drift","snapshot-compare"]},
    "tenantId":{"$ref":"#/$defs/idStr"},
    "controlMapping":{"type":"array","minItems":1,"maxItems":40,"items":{"$ref":"#/$defs/cBridge"}}
   }
  }
 },
 "allOf":[
  {"if":{"properties":{"cloud":{"const":"commercial"}},"required":["cloud"]},"then":{"properties":{"sovereignProfile":{"const":"none"},"verificationBridge":{"properties":{"cloud":{"const":"commercial"}}}}}},
  {"if":{"properties":{"cloud":{"const":"usgov"}},"required":["cloud"]},"then":{"properties":{"sovereignProfile":{"enum":["gcch-l4","dod-l5","ussec","usnat"]},"utcm":{"properties":{"mode":{"const":"disabled"},"snapshot":{"properties":{"enabled":{"const":false}}}}},"verificationBridge":{"properties":{"cloud":{"const":"usgov"},"utcmEvidenceMode":{"const":"none"}}}}}},
  {"if":{"properties":{"sovereignProfile":{"enum":["dod-l5","ussec","usnat"]}},"required":["sovereignProfile"]},"then":{"required":["sovereignNotice"],"properties":{"verificationBridge":{"properties":{"executionEligible":{"const":false}}}}}},
  {"if":{"properties":{"sovereignProfile":{"enum":["ussec","usnat"]}},"required":["sovereignProfile"]},"then":{"properties":{"sovereignNotice":{"pattern":"not publicly documented — verify with Microsoft account team"}}}},
  {"if":{"properties":{"posture":{"const":"standard"}},"required":["posture"]},"then":{"properties":{"verificationBridge":{"properties":{"posture":{"const":"standard"}}}}}},
  {"if":{"properties":{"posture":{"const":"itar-cui"}},"required":["posture"]},"then":{"properties":{"verificationBridge":{"properties":{"posture":{"const":"itar-cui"}}}}}},
  {"if":{"properties":{"utcm":{"properties":{"mode":{"const":"monitorOnly"}},"required":["mode"]}},"required":["utcm"]},"then":{"properties":{"utcm":{"properties":{"monitor":{"required":["runFrequencyHours"],"properties":{"runFrequencyHours":{"const":6},"baseline":{"properties":{"baselineResources":{"minItems":1}}}}}}}}}},
  {"if":{"properties":{"utcm":{"properties":{"mode":{"const":"disabled"}},"required":["mode"]}},"required":["utcm"]},"then":{"properties":{"utcm":{"properties":{"monitor":{"properties":{"dailyResourceCount":{"const":0}},"not":{"required":["runFrequencyHours"]}},"snapshot":{"properties":{"enabled":{"const":false}}}}},"verificationBridge":{"properties":{"utcmEvidenceMode":{"const":"none"}}}}}},
  {"if":{"properties":{"utcm":{"properties":{"snapshot":{"properties":{"enabled":{"const":false}},"required":["enabled"]}},"required":["snapshot"]}},"required":["utcm"]},"then":{"properties":{"verificationBridge":{"properties":{"utcmEvidenceMode":{"enum":["none","read-only-monitor-drift"]}}}}}},
  {"if":{"properties":{"utcm":{"properties":{"monitor":{"required":["template"]}}}},"required":["utcm"]},"then":{"properties":{"utcm":{"properties":{"apiVersion":{"const":"beta"}}}}}},
  {"if":{"anyOf":[{"properties":{"nativeControlPlanes":{"properties":{"powerPlatform":{"properties":{"subnetInjectionEnabled":{"const":true}},"required":["subnetInjectionEnabled"]}},"required":["powerPlatform"]}},"required":["nativeControlPlanes"]},{"properties":{"nativeControlPlanes":{"properties":{"intune":{"properties":{"includeWin365":{"const":true}},"required":["includeWin365"]}},"required":["intune"]}},"required":["nativeControlPlanes"]}]},"then":{"required":["writtenCostEstimateDigest"]}},
  {"if":{"properties":{"nativeControlPlanes":{"properties":{"powerPlatform":{"properties":{"subnetInjectionEnabled":{"const":true}},"required":["subnetInjectionEnabled"]}},"required":["powerPlatform"]}},"required":["nativeControlPlanes"]},"then":{"properties":{"nativeControlPlanes":{"properties":{"powerPlatform":{"required":["subnetResourceId","secondarySubnetResourceId","vnetRegionPair"]}}}}}},
  {"if":{"properties":{"exportMode":{"const":"public-redacted"}},"required":["exportMode"]},"then":{"properties":{
   "redactionStatus":{"const":"public-redacted"},
   "sovereignNotice":{"$ref":"#/$defs/noRawGuid"},
   "upstreamContracts":{"properties":{"tenantId":{"$ref":"#/$defs/noRawGuid"},"subscriptionId":{"$ref":"#/$defs/noRawGuid"}}},
   "nativeControlPlanes":{"properties":{
    "entra":{"properties":{"breakGlassGroupId":{"$ref":"#/$defs/noRawGuid"}}},
    "m365":{"properties":{"allowedDomainRef":{"$ref":"#/$defs/noRawGuid"}}},
    "powerPlatform":{"properties":{"subnetResourceId":{"$ref":"#/$defs/noRawGuid"},"secondarySubnetResourceId":{"$ref":"#/$defs/noRawGuid"}}}
   }},
   "verificationBridge":{"properties":{"tenantId":{"$ref":"#/$defs/noRawGuid"}}},
   "utcm":{"properties":{"monitor":{"properties":{
    "displayName":{"$ref":"#/$defs/noRawGuid"},
    "template":{"properties":{"templateId":{"$ref":"#/$defs/noRawGuid"}}},
    "baseline":{"properties":{
     "displayName":{"$ref":"#/$defs/noRawGuid"},
     "description":{"$ref":"#/$defs/noRawGuid"},
     "parameters":{"items":{"properties":{"displayName":{"$ref":"#/$defs/noRawGuid"},"description":{"$ref":"#/$defs/noRawGuid"},"defaultValue":{"$ref":"#/$defs/redactedScalar"}}}},
     "baselineResources":{"items":{"properties":{"displayName":{"$ref":"#/$defs/noRawGuid"},"properties":{"items":{"properties":{"value":{"$ref":"#/$defs/redactedPropValue"}}}}}}}
    }}
   }}}},
   "externalByoHandoffs":{"properties":{"microsoft365Dsc":{"properties":{"caveats":{"items":{"$ref":"#/$defs/noRawGuid"}}}}}},
   "billingDisclosures":{"items":{"properties":{"note":{"$ref":"#/$defs/noRawGuid"}}}},
   "teardownDisclosures":{"items":{"properties":{"detail":{"$ref":"#/$defs/noRawGuid"}}}}
  }}},
  {"if":{"properties":{"exportMode":{"const":"local-attach"}},"required":["exportMode"]},"then":{"properties":{
   "redactionStatus":{"const":"local-unredacted"},
   "upstreamContracts":{"required":["tenantId"],"properties":{"tenantId":{"$ref":"#/$defs/guid"}}},
   "verificationBridge":{"required":["tenantId"],"properties":{"tenantId":{"$ref":"#/$defs/guid"}}}
  }}}
 ],
 "$defs":{
  "guid":{"type":"string","pattern":"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"},
  "noRawGuid":{"type":"string","minLength":1,"maxLength":512,"not":{"pattern":"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"}},
  "idStr":{"type":"string","minLength":1,"maxLength":256},
  "safePropName":{"type":"string","minLength":1,"maxLength":256,"not":{"pattern":"[sS][eE][cC][rR][eE][tT]|[pP][aA][sS][sS][wW][oO][rR][dD]|[tT][oO][kK][eE][nN]|[aA][pP][iI][_-]?[kK][eE][yY]|[pP][rR][iI][vV][aA][tT][eE][_-]?[kK][eE][yY]|[cC][rR][eE][dD][eE][nN][tT][iI][aA][lL]"}},
  "safeStr":{"type":"string","maxLength":512,"not":{"pattern":"eyJ[A-Za-z0-9_-]{10,}\\.[A-Za-z0-9_-]{10,}|[bB][eE][aA][rR][eE][rR] "}},
  "redactedStr":{"type":"string","maxLength":512,"not":{"anyOf":[{"pattern":"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"},{"pattern":"eyJ[A-Za-z0-9_-]{10,}\\.[A-Za-z0-9_-]{10,}|[bB][eE][aA][rR][eE][rR] "}]}},
  "safeScalar":{"oneOf":[{"$ref":"#/$defs/safeStr"},{"type":"number"},{"type":"boolean"},{"type":"null"},{"type":"array","maxItems":50,"items":{"oneOf":[{"$ref":"#/$defs/safeStr"},{"type":"number"},{"type":"boolean"}]}}]},
  "redactedScalar":{"oneOf":[{"$ref":"#/$defs/redactedStr"},{"type":"number"},{"type":"boolean"},{"type":"null"},{"type":"array","maxItems":50,"items":{"oneOf":[{"$ref":"#/$defs/redactedStr"},{"type":"number"},{"type":"boolean"}]}}]},
  "nProp":{"type":"object","additionalProperties":false,"maxProperties":2,"required":["name","value"],"properties":{"name":{"$ref":"#/$defs/safePropName"},"value":{"$ref":"#/$defs/safeScalar"}}},
  "redactedNProp":{"type":"object","additionalProperties":false,"maxProperties":2,"required":["name","value"],"properties":{"name":{"$ref":"#/$defs/safePropName"},"value":{"$ref":"#/$defs/redactedScalar"}}},
  "prop":{"type":"object","additionalProperties":false,"maxProperties":2,"required":["name","value"],"properties":{"name":{"$ref":"#/$defs/safePropName"},"value":{"oneOf":[{"$ref":"#/$defs/safeScalar"},{"type":"array","maxItems":50,"items":{"$ref":"#/$defs/nProp"}}]}}},
  "redactedPropValue":{"oneOf":[{"$ref":"#/$defs/redactedScalar"},{"type":"array","maxItems":50,"items":{"$ref":"#/$defs/redactedNProp"}}]},
  "bParam":{"type":"object","additionalProperties":false,"maxProperties":4,"required":["displayName","description","parameterType"],"properties":{"displayName":{"$ref":"#/$defs/safePropName"},"description":{"type":"string","minLength":1,"maxLength":500},"parameterType":{"type":"string","enum":["string","integer","boolean"]},"defaultValue":{"$ref":"#/$defs/safeScalar"}}},
  "bRes":{"type":"object","additionalProperties":false,"maxProperties":6,"required":["displayName","resourceType","capabilityTier","controlId","properties"],"properties":{"displayName":{"$ref":"#/$defs/idStr"},"resourceType":{"type":"string","pattern":"^microsoft(\\.[a-z0-9]+){2,3}$"},"resourceVersion":{"type":"integer","enum":[0,1]},"capabilityTier":{"type":"string","enum":["v1.0-monitor","beta-monitor"]},"controlId":{"type":"string","pattern":"^(ENTRA|INTUNE|M365)-[0-9]{2}$"},"properties":{"type":"array","minItems":1,"maxItems":100,"items":{"$ref":"#/$defs/prop"}}}},
  "bLine":{"type":"object","additionalProperties":false,"maxProperties":4,"required":["displayName","description","parameters","baselineResources"],"properties":{"displayName":{"$ref":"#/$defs/idStr"},"description":{"type":"string","minLength":1,"maxLength":500},"parameters":{"type":"array","maxItems":50,"items":{"$ref":"#/$defs/bParam"}},"baselineResources":{"type":"array","maxItems":200,"items":{"$ref":"#/$defs/bRes"}}}},
  "tRef":{"type":"object","additionalProperties":false,"maxProperties":2,"required":["templateId","version"],"properties":{"templateId":{"$ref":"#/$defs/idStr"},"version":{"$ref":"#/$defs/idStr"}}},
  "cBridge":{"type":"object","additionalProperties":false,"maxProperties":4,"required":["controlId","nativeTier","utcmMonitorSupport","fallbackPath"],"properties":{"controlId":{"type":"string","pattern":"^(ENTRA|INTUNE|M365)-[0-9]{2}$"},"nativeTier":{"type":"string","enum":["TierA","TierB","DriftAuditOnly","ManualPortalOnly","Mixed"]},"utcmMonitorSupport":{"type":"string","enum":["v1.0","beta","partial-v1.0","none"]},"fallbackPath":{"type":"string","enum":["native-plane","invoke-avd-tenant-hardening","manual-portal","external-byo-stopgap"]}}},
  "billingDisclosure":{
   "type":"object","additionalProperties":false,"maxProperties":5,
   "required":["id","area","pricingStatus","note"],
   "properties":{
    "id":{"type":"string","enum":["entra-p1-p2-utcm-licensing","win365-cloudpc-licensing","power-platform-managed-env-vnet-egress","byo-dsc-runner-vm-meter","purview-customer-key-hsm-v2"]},
    "area":{"type":"string","minLength":2,"maxLength":80},
    "pricingStatus":{"type":"string","enum":["unknown","manual-ceiling"]},
    "manualCeilingUsd":{"type":"number","exclusiveMinimum":0,"maximum":1000000},
    "note":{"type":"string","minLength":10,"maxLength":280}
   },
   "allOf":[{"if":{"properties":{"pricingStatus":{"const":"manual-ceiling"}}},"then":{"required":["manualCeilingUsd"]},"else":{"not":{"required":["manualCeilingUsd"]}}}]
  },
  "teardownDisclosure":{
   "type":"object","additionalProperties":false,"maxProperties":3,
   "required":["id","item","detail"],
   "properties":{
    "id":{"type":"string","enum":["utcm-monitor-quota-slot","win365-cloudpc-deprovision","power-platform-vnet-delegation","power-platform-env-capacity","byo-dsc-runner-vm-cleanup","m365-run-manifest-ledger"]},
    "item":{"type":"string","minLength":2,"maxLength":80},
    "detail":{"type":"string","minLength":10,"maxLength":280}
   }
  }
 }
}
```

Phase 2 `validate.py` and runtime preflight rules also enforce:
- **(a)** Any `capabilityTier: "beta-monitor"` item requires `utcm.apiVersion == "beta"`.
- **(b)** When `utcm.mode == "monitorOnly"` with an inline `baseline`, require `dailyResourceCount >= 4 * baselineResources.length` (accounting for multi-instance resources) and `<= 800`. When `utcm.monitor.template` is used, live preflight resolves the template against tenant-wide quotas (`< 30` total monitors including any `inactive` ones, `existing + planned <= 800` monitored resources/day, and `< 12` active snapshot jobs).
- **(c)** When `exportMode == "local-attach"`, require `upstreamContracts.tenantId == verificationBridge.tenantId`, reject `00000000-0000-0000-0000-000000000000` against live tenants, and enforce `Test-PathHasReparsePoint` plus an unignored-tree check (`*local-attach*.json` added to `.gitignore` in P2.1).
- **(d)** Every `baseline.parameters[]` entry must be referenced by at least one `baselineResources[]` property (Microsoft Learn rejects unused baseline parameters).

### 3.3 Inert Example Payloads (`public-redacted`)

**Example 1 — Commercial (`sovereignProfile: "none"`, `utcm.mode: "monitorOnly"`):**

```json
{
 "schema":"m365-greenfield-handoff/v1",
 "contractVersion":1,
 "exportMode":"public-redacted",
 "cloud":"commercial",
 "sovereignProfile":"none",
 "posture":"standard",
 "environment":"prod",
 "redactionStatus":"public-redacted",
 "writtenCostEstimateDigest":"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
 "billingDisclosures":[
  {"id":"entra-p1-p2-utcm-licensing","area":"Entra ID P1/P2 (UTCM)","pricingStatus":"unknown","note":"UTCM monitoring and snapshots require Entra ID P1 or P2 (not Entra Free). Verify tenant SKU prices via azure-mcp or Microsoft agreement."},
  {"id":"win365-cloudpc-licensing","area":"Windows 365 Cloud PC","pricingStatus":"unknown","note":"Enabling includeWin365 requires paid Windows 365 Cloud PC user licenses. Confirm approved written-cost-estimate/v2 before apply."}
 ],
 "teardownDisclosures":[
  {"id":"utcm-monitor-quota-slot","item":"UTCM monitor quota slot","detail":"Delete unused configurationMonitors so they do not consume the 30-monitor tenant cap or 800-resource daily budget."},
  {"id":"m365-run-manifest-ledger","item":"M365 run manifest ledger","detail":"Preserve Deploy #1 run manifest with created=true entries across idempotency checks so Remove-AvdM365 can delete created policies."}
 ],
 "upstreamContracts":{"cloudEnvironmentsSchema":"avd-cloud-environments/v1","entraManifestSchema":"avd-ops-entra-manifest/v1","azureOutputsSchema":"avd-ops-azure-outputs/v1","win365HandoffSchema":"win365-handoff/v1","tenantId":"<tenant-id>"},
 "utcm":{
  "mode":"monitorOnly",
  "apiVersion":"v1.0",
  "authModel":"service-principal-monitoring",
  "servicePrincipals":{"tcmAppId":"03b07b79-c5bc-4b5e-9bfa-13acf4a99998","m365AdminServicesAppId":"6b91db1b-f05b-405a-a0b2-e3f60b28d645"},
  "monitor":{
   "displayName":"avdlz-prod",
   "runFrequencyHours":6,
   "dailyResourceCount":4,
   "quotas":{"maxMonitorsPerTenant":30,"maxDailyResourcesPerTenant":800},
   "baseline":{
    "displayName":"avdlz-v1",
    "description":"Read-only v1.0 baseline",
    "parameters":[],
    "baselineResources":[{"displayName":"Entra Auth","resourceType":"microsoft.entra.authorizationpolicy","capabilityTier":"v1.0-monitor","controlId":"ENTRA-01","properties":[{"name":"defaultUserRolePermissions","value":[{"name":"allowedToCreateApps","value":false}]}]}]
   }
  },
  "snapshot":{"enabled":true,"monthlyQuotaLimit":20000,"resources":["microsoft.entra.authorizationpolicy"]}
 },
 "nativeControlPlanes":{
  "entra":{"baselinePath":"planes/entra/baselines/tenant-hardening-baseline.json","conditionalAccessDefaultState":"enabledForReportingButNotEnforced","breakGlassCountMin":2,"breakGlassGroupId":"<id-1>"},
  "intune":{"baselinePath":"planes/intune/baselines/tenant-hardening-baseline.json","includeWin365":true,"assignmentFilterProfiles":["avd-multisession","win365-cloudpc"]},
  "m365":{"workplaceBaselinePath":"planes/m365/baselines/vdi-workplace-baseline.json","hardeningBaselinePath":"planes/m365/baselines/tenant-hardening-baseline.json","excludedSyncExtensions":["pst","ost"],"teamsVdiMode":"SlimCoreAndWebRtc","allowedDomainRef":"contoso.com"},
  "powerPlatform":{"dlpBaselinePath":"planes/power-platform/dlp/avd-dlp-baseline.json","enterprisePoliciesModule":"Microsoft.PowerPlatform.EnterprisePolicies","subnetInjectionEnabled":false}
 },
 "externalByoHandoffs":{
  "microsoft365Dsc":{"mode":"external-byo-stopgap","embeddedCode":false,"generatorIncluded":false,"applicableCases":["non-utcm-workloads-apply"],"telemetryOptOutCmdlet":"Set-M365DSCTelemetryOption -Enabled $False","caveats":["WinPS 5.1 WMI LCM.","Opt out telemetry.","Check E5/MDO P2."]},
  "terraformPowerPlatform":{"mode":"external-reference-only","hclAllowedInRepo":false,"upstreamRepo":"https://github.com/microsoft/terraform-provider-power-platform"}
 },
 "verificationBridge":{"script":"scripts/security/Invoke-AvdTenantHardening.ps1","defaultMode":"audit","posture":"standard","cloud":"commercial","executionEligible":true,"utcmEvidenceMode":"read-only-monitor-drift","tenantId":"<tenant-id>","controlMapping":[{"controlId":"ENTRA-01","nativeTier":"TierB","utcmMonitorSupport":"v1.0","fallbackPath":"invoke-avd-tenant-hardening"}]}
}
```

**Example 2 — US Gov GCC High (`sovereignProfile: "gcch-l4"`, `utcm.mode: "disabled"`):**

```json
{
 "schema":"m365-greenfield-handoff/v1",
 "contractVersion":1,
 "exportMode":"public-redacted",
 "cloud":"usgov",
 "sovereignProfile":"gcch-l4",
 "posture":"itar-cui",
 "environment":"prod",
 "redactionStatus":"public-redacted",
 "sovereignNotice":"UTCM disabled in usgov (gcch-l4); uses C26 graph.microsoft.us, O365USGovGCCHigh, TeamsGCCH.",
 "billingDisclosures":[
  {"id":"byo-dsc-runner-vm-meter","area":"BYO Microsoft365DSC runner","pricingStatus":"unknown","note":"External BYO Microsoft365DSC execution requires a Windows PowerShell 5.1 host; stop or remove temporary runner VMs after use."}
 ],
 "teardownDisclosures":[
  {"id":"byo-dsc-runner-vm-cleanup","item":"BYO runner VM cleanup","detail":"Deallocate or delete any temporary Windows host used to run external Microsoft365DSC stopgap tooling."},
  {"id":"m365-run-manifest-ledger","item":"M365 run manifest ledger","detail":"Preserve Deploy #1 run manifest with created=true entries across idempotency checks so Remove-AvdM365 can delete created policies."}
 ],
 "upstreamContracts":{"cloudEnvironmentsSchema":"avd-cloud-environments/v1","entraManifestSchema":"avd-ops-entra-manifest/v1","tenantId":"<tenant-id>"},
 "utcm":{
  "mode":"disabled",
  "apiVersion":"v1.0",
  "authModel":"service-principal-monitoring",
  "servicePrincipals":{"tcmAppId":"03b07b79-c5bc-4b5e-9bfa-13acf4a99998","m365AdminServicesAppId":"6b91db1b-f05b-405a-a0b2-e3f60b28d645"},
  "monitor":{
   "displayName":"avdlz-gcch",
   "dailyResourceCount":0,
   "quotas":{"maxMonitorsPerTenant":30,"maxDailyResourcesPerTenant":800},
   "baseline":{"displayName":"disabled","description":"No TCM in national clouds","parameters":[],"baselineResources":[]}
  },
  "snapshot":{"enabled":false,"monthlyQuotaLimit":20000,"resources":[]}
 },
 "nativeControlPlanes":{
  "entra":{"baselinePath":"planes/entra/baselines/tenant-hardening-baseline.json","conditionalAccessDefaultState":"enabledForReportingButNotEnforced","breakGlassCountMin":2},
  "intune":{"baselinePath":"planes/intune/baselines/tenant-hardening-baseline.json","assignmentFilterProfiles":["avd-multisession","avd-isolated"]},
  "m365":{"workplaceBaselinePath":"planes/m365/baselines/vdi-workplace-baseline.json","hardeningBaselinePath":"planes/m365/baselines/tenant-hardening-baseline.json","excludedSyncExtensions":["pst","ost"],"teamsVdiMode":"WebRtc"},
  "powerPlatform":{"dlpBaselinePath":"planes/power-platform/dlp/avd-dlp-baseline.json","enterprisePoliciesModule":"Microsoft.PowerPlatform.EnterprisePolicies"}
 },
 "externalByoHandoffs":{
  "microsoft365Dsc":{"mode":"external-byo-stopgap","embeddedCode":false,"generatorIncluded":false,"applicableCases":["non-utcm-workloads-apply","usgov-parity"],"telemetryOptOutCmdlet":"Set-M365DSCTelemetryOption -Enabled $False","caveats":["WinPS 5.1 WMI LCM.","Opt out telemetry.","Set US Gov env."]}
 },
 "verificationBridge":{"script":"scripts/security/Invoke-AvdTenantHardening.ps1","defaultMode":"audit","posture":"itar-cui","cloud":"usgov","executionEligible":true,"utcmEvidenceMode":"none","tenantId":"<tenant-id>","controlMapping":[{"controlId":"M365-05","nativeTier":"TierB","utcmMonitorSupport":"none","fallbackPath":"invoke-avd-tenant-hardening"}]}
}
```

> **`local-attach` Note:** External gitignored `local-attach` files (`exportMode: "local-attach"`, `redactionStatus: "local-unredacted"`) supply matching GUIDs in `upstreamContracts.tenantId` and `verificationBridge.tenantId`. Because `00000000-0000-0000-0000-000000000000` is listed in `PUBLIC_IDS` (`redact-core.cjs`), external redaction tests should use `11111111-1111-1111-1111-111111111111` instead.

## 4. Native Control Planes and External BYO Stopgaps

- **Preserved Phase 1 Planes:** `planes/entra/` (`ENTRA-01..16`, `enabledForReportingButNotEnforced`, `>= 2` cloud-only GAs), `planes/intune/` (`INTUNE-01..06`, 5 assignment filters), `planes/m365/` (`Deploy-AvdM365.ps1`: `OFFICE_BUSINESS`/`_GOV`/`TEAMS_AR_*`, metadata-only Settings Catalog `PATCH`, preserved Deploy #1 run-manifest ledger, dotless `["pst","ost"]`, Teams VDI `SlimCoreAndWebRtc` vs `WebRtc`).
- **Power Platform VNet Injection & Capacity (`planes/power-platform/`):** Preserves `avd-dlp-baseline.json`, `Deploy-AvdPowerPlatform.ps1`, and optional `Microsoft.PowerPlatform.EnterprisePolicies` (`MIT`). Per Microsoft Learn ([VNet support overview](https://learn.microsoft.com/power-platform/admin/vnet-support-overview), [licensing FAQ](https://learn.microsoft.com/power-platform/admin/powerapps-flow-licensing-faq)):
  - Requires **paired-region delegated subnets** (`eastus`+`westus`, `usgovtexas`+`usgovvirginia`, `usdodeast`+`usdodcentral`; **GCC is unsupported**).
  - Requires **Managed Environments** + **standalone paid Power Platform licenses** (`FLOW_FREE` is ineligible) + **M365 A5/E5/G5** (or Compliance/IPG/IRM) plus metered NAT Gateway / Azure Firewall outbound egress.
  - Phase 2 (P2.2) adds `capabilities.powerPlatformVnetInjectionRegions` to `C26` (`contracts/cloud-environments.json`) and moves `Test-DataverseCapacityPreflight` to **fail closed before environment creation** (preventing orphaned environments).
- **`Microsoft365DSC/Microsoft365DSC` (`MIT`):** External BYO stopgap doc handoff only (`embeddedCode: false`, `generatorIncluded: false`) for non-UTCM apply or `usgov`, noting WinPS 5.1 WMI LCM (not Cloud Shell portable), heavy footprint, `Set-M365DSCTelemetryOption -Enabled $False`, E5/MDO P2 traps, `https://github.com/microsoft/M365DSC-to-TCM` (`MIT`) quota splitting across the 30-monitor / 800-per-day cap, and stopping/removing any temporary BYO runner VM.
- **`microsoft/terraform-provider-power-platform` (`MIT`):** External reference only (`hclAllowedInRepo: false`).

## 5. Verification Bridge into `Invoke-AvdTenantHardening.ps1`

### 5.1 Control-by-Control Matrix (`commercial`; `usgov` UTCM = `none`)

| Control | Scope | License Gate | Native | UTCM `v1.0` Monitor | Fallback / BYO |
|---|---|---|---|---|---|
| `ENTRA-01..04, 07..09` | AuthPolicy (apps/groups/tenants/BitLocker/guest/consent) | Entra P1/P2 (for UTCM) | `TierB`/`Mixed` | `v1.0` (`authorizationPolicy`) | Native |
| `ENTRA-05` | Read-other-users invariant | Entra P1/P2 (for UTCM) | `DriftAuditOnly` | `v1.0` (`authorizationPolicy` RO) | Native |
| `ENTRA-06, 14, 15` | Agent blueprints, KMSI, LinkedIn (`commercial`) | Standard | `ManualPortalOnly` | `none` | Manual (`ENTRA-15` N/A `usgov`) |
| `ENTRA-10` | Admin consent request workflow | Entra P1/P2 | `TierA` | **`none`** (`adminConsentRequestPolicy` absent) | Native |
| `ENTRA-11` | Auth methods migration & strength | Entra P1/P2 (for UTCM) | `Mixed` | `v1.0` (`Sms`/`Voice`/`Email`/`Fido2`/`Authenticator`/`Temporary`/`authenticationStrengthPolicy`) | Native |
| `ENTRA-12` | Security Defaults posture | Entra P1/P2 (for UTCM) | `DriftAuditOnly` | `v1.0` (`securityDefaults`) | Native |
| `ENTRA-13` | Report-only CA baseline (5 policies) | Entra P1/P2 | `TierA` | `v1.0` (`conditionalAccessPolicy`) | Native / `planes/entra` |
| `ENTRA-16` | Privileged roles & PIM hygiene | Entra P2 (for PIM) | `DriftAuditOnly` | `none` | Native |
| `INTUNE-01` | Intune `secureByDefault` posture | Intune | `TierB` (`v1.0`) | **`none`** | Native |
| `INTUNE-02` | Enrollment limit & platform blocks | Intune + Entra P1/P2 | `TierB` (mixed) | `v1.0` (`deviceEnrollment*Restriction`) | Native / BYO DSC |
| `INTUNE-03` | Unassigned VDI/CPC filters | Intune + Entra P1/P2 | `TierA` (`beta`) | `v1.0` (`deviceAndAppManagementAssignmentFilter`) | `planes/intune` / Native |
| `INTUNE-04` | Settings Catalog, device config & endpoint security | Intune + Entra P1/P2 | `DriftAuditOnly` (`beta`) | `v1.0` (`settingCatalogCustomPolicyWindows10`, `deviceConfiguration*`, `endpointSecurity*`) | `planes/intune` / BYO DSC |
| `INTUNE-05` | Win10/11 compliance baseline | Intune + Entra P1/P2 | `TierA` (`v1.0`) | `v1.0` (`deviceCompliancePolicyWindows10`) | Native |
| `INTUNE-06` | Windows 365 Cloud PC settings | Win365 (`CPC_*`) | `TierB` (`v1.0`) | **`none`** | Native (`-IncludeWin365`) |
| `M365-01, 02` | SPO sharing/sync, legacy auth/idle | SharePoint | `Mixed`/`TierB` | **`none`** | Native / `Deploy-AvdM365` |
| `M365-03` | M365 Apps SCA, channel, KFM, macros | M365 Apps | `DriftAuditOnly` | **`none`** | `Deploy-AvdM365` / Native |
| `M365-04` | EXO Audit Log & Modern Auth | Audit Premium / EXO | `Mixed` | `partial-v1.0` (`organizationconfig`; **not** `UnifiedAuditLogIngestionEnabled`) | Native (`-IncludeExoChecks`) |
| `M365-05` | Teams federation, anon join, control | Teams + Entra P1/P2 | `TierB` | `v1.0` (`federationConfiguration`, `meetingPolicy`; **not** `VDI2Optimization`) | Native (`-IncludeTeamsChecks`) / `Deploy-AvdM365` |
| `M365-06` | EXO SMTP AUTH, RemoteDomain, spam | EXO + MDO P1/P2 | `TierB` | `v1.0` (`remoteDomain`, `transportconfig`, `hostedoutboundspamfilterpolicy`) | Native (`-IncludeExoChecks -IncludeDisruptiveChanges`) |
| `M365-07` | Email auth DNS & Anti-Phish | EXO + MDO P1/P2 | `Mixed` | `partial-v1.0` (`antiphishpolicy`, `dkimsigningconfig`; **not** DNS) | Native (`-IncludeDnsChecks -IncludeExoChecks`) |

> **Power Platform Scope Note:** `contracts/schemas/tenant-hardening-report.schema.json` limits `controlId` to `^(ENTRA|INTUNE|M365|AZURE)-[0-9]{2}$` and `domain` to `entra|intune|m365|azure`. Power Platform has **no** control IDs in `tenant-hardening-report/v1`; it is verified separately via `planes/power-platform/scripts/Deploy-AvdPowerPlatform.ps1` and `planes/power-platform/tests/test_power_platform.py`.

### 5.2 Phase 1 Compatibility and Additive `-HandoffPath`

1. **`avd-ops-tenant-hardening-report/v1` (unchanged, `D4`):** `contracts/schemas/tenant-hardening-report.schema.json` stays unchanged. Phase 2 UTCM advisory notes emit into `capabilities.warnings[]` and `controls[].details`/`warnings[]` so native Phase 1 deterministic checks are never degraded to `Unknown` when optional TCM is absent.
2. **Rollback & Safety Intact:** Default `audit`, `-WhatIf`, mandatory `-ExpectedTenantId` on `-Apply`/`-RollbackFromSnapshot`, `Stronger` preservation, and `pre-change-snapshot.json`/`apply-journal.jsonl`/`apply-receipt.json` (`avd-ops-tenant-hardening-snapshot/v1`) remain unchanged.
3. **Optional Read-Only `-HandoffPath` (`D5`):**
   - **Strictly read-only across `audit`, `-WhatIf`, and `-Apply`:** `-HandoffPath` NEVER executes `applyOnce`/`remediate`, NEVER widens disruptive or DNS switches, and keeps all `-Apply` mutations inside the 3-artifact rollback ledger.
   - **Input & Tenant Guards:** Validates against `m365-greenfield-handoff.schema.json`; enforces `Test-PathHasReparsePoint` and unignored-tree checks on `local-attach` files; rejects `public-redacted` on `-Apply`; enforces cloud/posture parity and `executionEligible: true`; rejects all-zeros `00000000-0000-0000-0000-000000000000` against live tenants; cross-checks `upstreamContracts.tenantId == verificationBridge.tenantId == -ExpectedTenantId == Graph context`.
   - **License, Cloud & Error Gating:** In `commercial`, gates UTCM queries on `capabilities.entraP1` or `capabilities.entraP2` (skips with advisory warning on Entra Free), reads `configurationMonitors`/`configurationDrifts` as advisory evidence, and fails open with an advisory warning on `403`/missing TCM SPN. In `usgov`, skips UTCM entirely.
   - **Drift String Sanitization:** Passes all UTCM drift strings through `Remove-HiddenBidiChars`, `ConvertTo-SafeMarkdownText`, and `Format-TenantHardeningRedaction` before writing reports.
4. **Phase 2 Scope & Redaction Updates:** Add `"ConfigurationMonitoring.Read.All"` to **both** `baseRo` and `baseRw` in `scripts/ops/graph-delegated-scopes.json` (keeping `.ReadWrite.All` out of Phase 2), and add `03b07b79-c5bc-4b5e-9bfa-13acf4a99998` and `6b91db1b-f05b-405a-a0b2-e3f60b28d645` to `PUBLIC_IDS` (`scripts/ops/redact-core.cjs`) and `$script:PublicIds` (`scripts/security/AvdTenantHardening.psm1`).

## 6. Security, Privacy, and Failure Modes

- **Recursive Redaction & Token Defense:** `public-redacted` enforces `noRawGuid` across all user-populated fields including baseline parameters, baseline property values, descriptions, caveats, and billing/teardown notes. `safePropName` rejects secret-like keys and `safeScalar`/`redactedScalar` reject inline JWTs and `Bearer ` strings. `*local-attach*.json` stays gitignored (P2.1).
- **No Delegated Token Storage in `v1`:** Stripping `applyOnce`/`remediate` eliminates TCM's delegated-token storage and multi-workload Customer Key DEP failure mode from `v1`.
- **Quotas & `PATCH` Data Loss:** External operator `PATCH`es on `monitorOnly` erase prior `configurationMonitoringResults`/`configurationDrifts`. The `30`-monitor cap includes any `inactive` `applyOnce` monitors created outside `avd-landing-zone`.
- **Metered Surfaces & Fail-Closed Preflight:** `writtenCostEstimateDigest` gates `includeWin365` and `subnetInjectionEnabled`; pre-create Dataverse capacity validation prevents orphaned environments.

## 7. Grounded Fact Register (`2026-12-30`)

| # | Fact | Source |
|---|---|---|
| G1 | UTCM `v1.0` GA monitoring/snapshots; global-service only | [UTCM concept overview](https://learn.microsoft.com/graph/unified-tenant-configuration-management-concept-overview) |
| G2 | `v1.0` endpoints, `30` monitors, `6`-hr cadence, `800`/day, `PATCH` history deletion, `30`-day drift, `20k`/mo snapshots, `12` jobs, `7`-day retention, `baselineResource`/`baselineParameter` shapes | [API overview](https://learn.microsoft.com/graph/api/resources/unified-tenant-configuration-management-api-overview?view=graph-rest-1.0), [`configurationMonitor` (v1.0)](https://learn.microsoft.com/graph/api/resources/configurationmonitor?view=graph-rest-1.0), [`configurationBaseline`](https://learn.microsoft.com/graph/api/resources/configurationbaseline?view=graph-rest-1.0), [`baselineResource`](https://learn.microsoft.com/graph/api/resources/baselineresource?view=graph-rest-1.0), [`baselineParameter`](https://learn.microsoft.com/graph/api/resources/baselineparameter?view=graph-rest-1.0), [`configurationSnapshotJob`](https://learn.microsoft.com/graph/api/resources/configurationsnapshotjob?view=graph-rest-1.0), [`createSnapshot`](https://learn.microsoft.com/graph/api/configurationbaseline-createsnapshot?view=graph-rest-1.0) |
| G3 | TCM (`03b07b79-c5bc-4b5e-9bfa-13acf4a99998`), M365 Admin Services (`6b91db1b-f05b-405a-a0b2-e3f60b28d645`), 3-principal `applyOnce`, `AllPrincipals`, `Exchange.Manage` vs `Exchange.ManageAsApp`, multi-workload DEP | [UTCM auth setup](https://learn.microsoft.com/graph/utcm-authentication-setup) |
| G4 | `applyOnce` (`beta`), `remediate` (`beta`, `200`/`409`), `configurationTemplate` (`beta`, max 3 versions), Entra 15 / EXO 11 / Copilot 20 / Agent 3 | [Remediation & applyOnce](https://learn.microsoft.com/graph/utcm-remediation-applyonce-resources), [`configurationMonitor` (beta)](https://learn.microsoft.com/graph/api/resources/configurationmonitor?view=graph-rest-beta), [`remediate`](https://learn.microsoft.com/graph/api/configurationdrift-remediate?view=graph-rest-beta), [`configurationTemplate`](https://learn.microsoft.com/graph/api/resources/configurationtemplate?view=graph-rest-beta) |
| G5 | Per-workload schemas & gaps (Entra `ENTRA-11` `v1.0` Authenticator/TAP/AuthStrength, SPO, M365 Apps OCPS, Teams VDI 2.0, `UnifiedAuditLogIngestionEnabled`, `adminConsentRequestPolicy`, Power Platform, W365) | [Entra](https://learn.microsoft.com/graph/utcm-entra-resources), [Exchange](https://learn.microsoft.com/graph/utcm-exchange-resources), [Intune](https://learn.microsoft.com/graph/utcm-intune-resources), [Teams](https://learn.microsoft.com/graph/utcm-teams-resources), [Security & Compliance](https://learn.microsoft.com/graph/utcm-securityandcompliance-resources), [Copilot](https://learn.microsoft.com/graph/utcm-copilot-resources), [Agent](https://learn.microsoft.com/graph/utcm-agent-resources) |
| G6 | Companion MIT repos | [M365DSC-to-TCM](https://github.com/microsoft/M365DSC-to-TCM), [PowerPlatform-EnterprisePolicies](https://github.com/microsoft/PowerPlatform-EnterprisePolicies) |
| G7 | `POST /beta/.../configurationMonitors` doc US Gov ✅ vs normative national-cloud ❌ | [`configurationMonitor` (beta)](https://learn.microsoft.com/graph/api/resources/configurationmonitor?view=graph-rest-beta) vs [UTCM concept overview](https://learn.microsoft.com/graph/unified-tenant-configuration-management-concept-overview) |
| G8 | UTCM licensing: requires Entra ID P1 or P2 (not Entra Free); ID Governance adds `+10`/day and `+35`/mo | [Entra tenant governance licensing](https://learn.microsoft.com/entra/id-governance/tenant-governance/licensing) |
| G9 | Power Platform VNet injection: paired-region subnets (GCC unsupported), Managed Environments, standalone paid licenses (`FLOW_FREE` ineligible), M365 A5/E5/G5 | [VNet support overview](https://learn.microsoft.com/power-platform/admin/vnet-support-overview), [Power Platform licensing FAQ](https://learn.microsoft.com/power-platform/admin/powerapps-flow-licensing-faq) |

## 8. Locked Phase 2 Decisions and Execution Plan

### 8.1 Locked Decisions (Owner-Approved `2026-12-30`)

- **`D1` — Read-only `v1` UTCM scope:** Strip `applyOnce` and `remediate` from `v1` (`utcm.mode` strictly `monitorOnly | disabled`). Revisit `applyOnce` in `v2` after GA and sovereign parity.
- **`D2` — Omit `"gcc"` from `v1`:** Remove `"gcc"` from `sovereignProfile` until `C26` (`contracts/cloud-environments.json`) defines GCC endpoints.
- **`D3` (Q1) — Schema + `-HandoffPath` first:** Ship schema validation and optional `-HandoffPath` advisory bridging in Phase 2; defer a default Commercial `monitorOnly` baseline JSON until `-HandoffPath` is live-proven.
- **`D4` (Q2) — Keep `avd-ops-tenant-hardening-report/v1` unchanged:** Emit UTCM advisory notes into `capabilities.warnings[]` and `controls[].details`/`warnings[]`.
- **`D5` (Q3) — Optional `-HandoffPath`:** Keep `-HandoffPath` strictly optional in `Invoke-AvdTenantHardening.ps1`.

### 8.2 Phase 2 Implementation Plan

| Phase | Deliverable | Proving Checks |
|---|---|---|
| **P2.1** | `contracts/schemas/m365-greenfield-handoff.schema.json` + inert fixtures + `*local-attach*.json` in `.gitignore` + update `build/tests/ci/test_tenant_hardening_schemas.py` (`assert_additional_properties_false_recursive` checks schema nodes with `type == "object"` outside `if`/`then`/`else`/`not` partial constraint blocks) | `py -3 -m unittest discover -s build/tests/ci -v`, `planes/m365/scripts/validate.py` |
| **P2.2** | `graph-delegated-scopes.json` (`baseRo` + `baseRw`: `ConfigurationMonitoring.Read.All`), `PUBLIC_IDS` (`redact-core.cjs` & `AvdTenantHardening.psm1`), optional read-only `-HandoffPath` reader (Entra P1/P2 gated, reparse-point checked, drift sanitized), `C26` `powerPlatformVnetInjectionRegions`, pre-create fail-closed `Test-DataverseCapacityPreflight` | Pester 6 offline scenarios (`commercial` drift, `403`/TCM absent, Entra Free skip, `usgov` skip, `-Apply` guard), `report.test.mjs` |
| **P2.3** | Read-only skill/prompt docs (explicitly avoiding literal `Invoke-*`, `Deploy-Avd*`, or `planes/.../scripts/` strings per `check_skill_safety.py`) + lesson/KB capture | `check_skill_safety.py`, `spelling.test.mjs`, `disclaimer.test.mjs`, `gitleaks` |
