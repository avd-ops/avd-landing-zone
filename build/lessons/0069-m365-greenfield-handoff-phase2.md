# 0069. M365 greenfield handoff Phase 2 schema, redaction, C26, and skill-safety guards

- **Area:** `contracts/schemas`, `scripts/security`, `scripts/ops`, `planes/power-platform`, `.claude/skills`, CI
- **Found in / fixed by:** Phase 2 (`m365-greenfield-handoff/v1`)

## What happened

Implementing the `m365-greenfield-handoff/v1` contract (`build/specs/m365-greenfield-handoff-spec.md`), optional read-only UTCM advisory bridge, Power Platform pre-create capacity gate, and read-only skills surfaced five subtle failure modes across schema checks, redaction allowlists, StrictMode PowerShell, contract pins, and skill safety:

1. **Recursive schema traversal tripped on literal `"properties"` fields and `allOf` branches:** `assert_additional_properties_false_recursive` in `build/tests/ci/test_tenant_hardening_schemas.py` flagged dictionaries without checking `type == "object"` and descended into `if`/`then`/`else`/`not` conditional constraint blocks. On `m365-greenfield-handoff.schema.json`, `$defs.bRes.properties` defines a baseline resource property literally named `"properties"`, and `allOf` branches constrain single fields without repeating `additionalProperties: false`.
2. **Portal redaction tests scan `scripts/` for non-allowlisted GUIDs:** `build/tests/portal/report.test.mjs` asserts that every literal GUID in `bicep/`, `parameters/`, and `scripts/` exists in `PUBLIC_IDS` (`scripts/ops/redact-core.cjs`). Placing a synthetic test GUID such as `11111111-1111-1111-1111-111111111111` inside `scripts/` breaks the portal test, while unallowlisted Microsoft first-party UTCM `appId`s (`03b07b79-c5bc-4b5e-9bfa-13acf4a99998`, `6b91db1b-f05b-405a-a0b2-e3f60b28d645`) would be redacted unless registered in both `PUBLIC_IDS` and `$script:PublicIds`.
3. **StrictMode array/property traps and Markdown-escaping order on UTCM drift strings:** In `AvdTenantHardening.psm1`, `$Capabilities.warnings` is a fixed-size `[object[]]` array (so `.Add(...)` fails), optional handoff properties throw under `Set-StrictMode -Version Latest` when accessed directly with dot notation, and running `ConvertTo-SafeMarkdownText` before `Format-TenantHardeningRedaction` escapes `_` to `\_`, bypassing `client_secret=` and `api_key=` redaction regexes.
4. **`C26` is upstream-pinned and must not be forked locally:** `contracts/cloud-environments.json` (`C26`) is pinned byte-identically to upstream `avd-ops/avd-assess` (`contracts/PINS.json` and `planes/intune/tests/test_intune.py::test_c26_cloud_environments_contract_matches_avd_assess`), so editing `C26` locally in `avd-landing-zone` breaks the `intune` CI job; meanwhile, running `Test-DataverseCapacityPreflight` after `POST .../environments` leaves behind an orphaned Power Platform environment when Dataverse Database capacity is insufficient.
5. **`check_skill_safety.py` matches `Invoke-*` case-insensitively anywhere in skills/prompts:** Even lowercase strings such as `invoke-avd-tenant-hardening` or `"script": "scripts/security/..."` containing `Invoke-` inside an inert JSON example trigger `banned-invoke`.

## Why

Generic recursive walkers and cross-file invariants assume uniform object shapes and literal allowlists, while runtime handoff readers and Power Platform provisioning order must enforce strict boundaries before side effects or output formatting occur.

## Fix

- **`test_tenant_hardening_schemas.py`:** Scoped `assert_additional_properties_false_recursive` to dict nodes where `object` is in `type` and `"properties"` is present, recursing only into schema-bearing sub-nodes (`properties`, `$defs`, `definitions`, `items`, `additionalProperties`, `allOf`, `anyOf`, `oneOf`, `prefixItems`) while skipping `if`/`then`/`else`/`not` partial constraint blocks.
- **`redact-core.cjs` & `AvdTenantHardening.psm1`:** Registered the two Microsoft first-party UTCM `appId` GUIDs in both `PUBLIC_IDS` and `$script:PublicIds`, added `ConfigurationMonitoring.Read.All` to `baseRo` and `baseRw` in `scripts/ops/graph-delegated-scopes.json`, and kept synthetic test GUID `11111111-1111-1111-1111-111111111111` strictly under `build/tests/`.
- **Optional read-only `-HandoffPath` bridge:** Implemented `Import-AvdGreenfieldHandoff` and `Invoke-TenantHardeningUtcmProbe` using `Get-PropValue`, fixed-array reassignment (`@(@($Capabilities.warnings) + $msg)`), `Remove-HiddenBidiChars` + `Format-TenantHardeningRedaction -IncludeRawIdentifiers` before `ConvertTo-SafeMarkdownText`, reparse-point and unignored-tree checks, and Entra P1/P2 / `usgov` / `403` / missing-SPN fail-open gating.
- **Power Platform `C26` upstream pin & pre-create capacity gate:** Kept `contracts/cloud-environments.json`, all four `planes/*/contracts/cloud-environments.json` copies, and `contracts/PINS.json` pinned to upstream `avd-ops/avd-assess` `v5.12.0` (`49cef352...`); updated `Resolve-AvdCloudEnvironment` in `planes/power-platform/scripts/Deploy-AvdPowerPlatform.ps1` to read `capabilities.powerPlatformVnetInjectionRegions` from `C26` when present and fall back to `usgovtexas`/`usgovvirginia` (`usgov`) or `allowedRegions` (`commercial`) until `avd-assess` publishes the field upstream and `avd-landing-zone` re-pins `C26`; moved `Test-DataverseCapacityPreflight` ahead of `POST .../environments`.
- **Read-only skill & prompt:** Added `.claude/skills/m365-greenfield-handoff/SKILL.md` and `.github/prompts/plan-m365-greenfield-handoff.prompt.md` using placeholder tokens without any `Invoke-*`, `Deploy-Avd*`, `Connect-MgGraph`, `az deployment`, `planes/.../scripts/`, or `planes/security/` references.

## Guard

- `build/tests/ci/test_tenant_hardening_schemas.py` and `planes/m365/scripts/validate.py` (`planes/m365/tests/test_m365.py`): validate `m365-greenfield-handoff.schema.json`, recursive `additionalProperties: false`, example fixtures, and rules (a)-(d).
- `build/tests/TenantHardening.Tests.ps1`, `build/tests/AvdLandingZone.Tests.ps1`, and `build/tests/portal/report.test.mjs`: cover UTCM `commercial` drift, `403`/missing SPN, Entra Free/`usgov` skips, `-Apply` `public-redacted` block, tenant ID mismatch, reparse-point/unignored-tree guards, `local-attach` redaction, and `PUBLIC_IDS` parity.
- `planes/intune/tests/test_intune.py::test_c26_cloud_environments_contract_matches_avd_assess`, `planes/power-platform/tests/UsGovCloud.Tests.ps1`, `planes/power-platform/tests/test_power_platform.py`, and `build/tests/TargetState.Tests.ps1`: verify `C26` stays pinned to `avd-assess` `v5.12.0`, `PINS.json` hash parity, `usgovarizona` skip vs `usgovvirginia` paired-subnet injection via fallback, and `$global:envCreateCalled -eq $false` on insufficient Dataverse capacity.
- `scripts/ci/check_skill_safety.py` and `build/tests/ci/test_skill_safety.py`: verify `.claude/skills/` and `.github/prompts/` stay strictly read-only.

## Rule

Keep synthetic redaction GUIDs out of `scripts/` (allowlist only verified Microsoft first-party IDs in both `redact-core.cjs` and `AvdTenantHardening.psm1`), sanitize and redact untrusted strings before Markdown escaping, never fork upstream-pinned `C26` (`contracts/cloud-environments.json`) locally (add forward-compatible fallbacks until `avd-assess` publishes new fields and re-pin), run capacity checks before environment creation, and keep `Invoke-*` and mutator strings completely out of `.claude/skills/` and `.github/prompts/`.
