# 0068. M365 service plan names, Settings Catalog `PATCH`, and deployment ledger quirks

- **Area:** `planes/m365`, `planes/power-platform`, Graph auth, Intune Settings Catalog, BAP LRO
- **Found in / fixed by:** PRs #330, #331

## What happened

During live-tenant validation of `Deploy-AvdM365.ps1` and `Deploy-AvdPowerPlatform.ps1` across commercial (`SPB` / Enterprise) and US Government (`SPE_E3_USGOV_GCCHIGH`) tenants, several real Microsoft Graph, Intune, SharePoint, and Business Application Platform (BAP) behaviors diverged from initial offline assumptions:

1. **SKU part number vs. service plan name (`OFFICE_BUSINESS` vs. `O365_BUSINESS`):** `Test-M365SubscribedSku` checked `$enabledPlans.Contains('O365_BUSINESS')`, failing preflight on live Microsoft 365 Business Premium (`SPB`) tenants where `O365_BUSINESS` is a `skuPartNumber` while the enabled service plan is `OFFICE_BUSINESS`.
2. **Commercial-only service plan allowlist (GCC / GCC High / DoD & `SPB`):** `Test-M365SubscribedSku` only accepted `SHAREPOINTENTERPRISE`/`SHAREPOINTWAC` and `TEAMS1`/`MCOEV`, rejecting live Business Premium (`SHAREPOINTSTANDARD`) and US Government SKUs (`TEAMS_AR_GCCHIGH`, `TEAMS_AR_DOD`, `TEAMS_GOV`, `SHAREPOINTENTERPRISE_GOV`, `SHAREPOINTSTANDARD_GOV`, `SHAREPOINTWAC_GOV`, `SHAREPOINTDESKLESS_GOV`, `OFFICE_PROPLUS_DEVICE`).
3. **Missing `choiceSettingValue.@odata.type` on Settings Catalog creation:** `POST /beta/deviceManagement/configurationPolicies` failed against live Intune because `Get-ChoiceSettingInstance` set `@odata.type` on `settingInstance` (`#microsoft.graph.deviceManagementConfigurationChoiceSettingInstance`) but omitted `'@odata.type' = '#microsoft.graph.deviceManagementConfigurationChoiceSettingValue'` on `choiceSettingValue`.
4. **Settings Catalog `PATCH` rejects `settings` payloads:** On idempotent re-runs, `Deploy-AvdM365.ps1` sent the full creation body (including `platforms`, `technologies`, and `settings`) to `PATCH /beta/deviceManagement/configurationPolicies/{id}`, which only updates policy metadata (`name`, `description`).
5. **Idempotency re-runs overwrite the Deploy #1 run-manifest ledger:** When `Deploy-AvdM365.ps1` runs a second time against existing policies and overwrites the same `-RunManifestPath`, matched resources are recorded with `created = $false` (`operation = 'updated'`). Because `Remove-AvdM365.ps1` skips any resource with `created = $false` to protect pre-existing tenant policies, overwriting Deploy #1's ledger erases creation ownership and prevents automated teardown of resources created by Deploy #1.
6. **Additional live Graph, Intune, SharePoint, and BAP divergences (PR #330):**
   - Settings Catalog policy definitions required verified catalog IDs (including the literal `pdates~policy~l_microsoftofficemachine~l_updates_l_updatebranch` prefix for the non-deprecated M365 Apps update channel and dynamic tenant ID injection for OneDrive KFM), while Teams VDI SlimCore non-admin MSIX allowlisting required `v1.0/deviceManagement/deviceConfigurations` (`#microsoft.graph.windows10CustomConfiguration` OMA-URI in Commercial; WebRTC prerequisite attestation only in `usgov`).
   - SharePoint `excludedFileExtensionsForSyncApp` expects dotless extensions (`["pst", "ost"]`, not `[".pst", ".ost"]`).
   - `GET /beta/deviceManagement/assignmentFilters` rejects OData `$filter=displayName`, and Intune `/assign` rejects duplicate `groupId` targets in a single policy assignment payload.
   - `az account get-access-token` lacks delegated Intune/SharePoint scopes unless an active `Microsoft.Graph.Authentication` session is reused first, and `/beta/admin/microsoft365Apps/installationOptions` can fail in restricted/sovereign tenants.
   - BAP environment creation (`POST .../environments`) returns asynchronously (`Operation-Location` and `provisioningState`) before `linkedEnvironmentMetadata.instanceUrl` and Dataverse solution import are ready, and Power Platform VNet subnet injection prefers `Microsoft.PowerPlatform.EnterprisePolicies` (`New-SubnetInjectionEnterprisePolicy` / `Enable-SubnetInjection`) over raw Bicep with a Dataverse capacity preflight (`licensing/tenantCapacity`).

## Why

Initial mocks and payload builders assumed SKU part numbers matched `servicePlanName` values, omitted `@odata.type` on nested `choiceSettingValue` objects, assumed Settings Catalog `PATCH` accepted full create bodies, and treated async BAP provisioning and Intune assignment filters like synchronous, OData-filterable endpoints. Additionally, stateless re-writes of `m365-run-manifest.json` treat every subsequent run as updating pre-existing policies rather than preserving initial creation provenance.

## Fix

- **PR #330 (`4fde0b4`):**
  - Replaced synthetic Settings Catalog payloads in `planes/m365/scripts/Deploy-AvdM365.ps1` with verified OneDrive KFM and M365 Apps / Outlook catalog definitions, moved Teams VDI SlimCore allowlisting to `v1.0/deviceManagement/deviceConfigurations`, added `Initialize-M365GraphSession` (reusing `Microsoft.Graph.Authentication` with cloud/tenant boundary checks before `az` fallback), wrapped `installationOptions` in a non-fatal warning, added client-side `Resolve-M365AssignmentFilter` + `Get-M365AssignmentPayload` (using `exclude` on `physical-desktop` for multi-filter targeting), and switched `excludedFileExtensionsForSyncApp` to dotless `["pst", "ost"]` in `planes/m365/baselines/vdi-workplace-baseline.json` and `planes/m365/scripts/validate.py`.
  - Added `Wait-BapEnvironmentProvisioning`, `Test-DataverseCapacityPreflight`, and `Microsoft.PowerPlatform.EnterprisePolicies` cmdlet integration (with Bicep fallback and `Disable-SubnetInjection` unlink in `Remove-AvdPowerPlatform.ps1`) in `planes/power-platform/scripts/Deploy-AvdPowerPlatform.ps1`.
- **PR #331 (`469939d`):**
  - Expanded `Test-M365SubscribedSku` in `planes/m365/scripts/Deploy-AvdM365.ps1` with explicit `$sharePointPlans` (`SHAREPOINTENTERPRISE`, `SHAREPOINTENTERPRISE_GOV`, `SHAREPOINTSTANDARD`, `SHAREPOINTSTANDARD_GOV`, `SHAREPOINTWAC`, `SHAREPOINTWAC_GOV`, `SHAREPOINTDESKLESS`, `SHAREPOINTDESKLESS_GOV`, `ONEDRIVESTANDARD`, `ONEDRIVEENTERPRISE`), `$teamsPlans` (`TEAMS1`, `TEAMS_GOV`, `TEAMS_AR_GCCHIGH`, `TEAMS_AR_DOD`, `MCOEV`), and `$m365AppsPlans` (`OFFICESUBSCRIPTION`, `OFFICE_BUSINESS`, `OFFICE_PROPLUS_DEVICE`).
  - Added `'@odata.type' = '#microsoft.graph.deviceManagementConfigurationChoiceSettingValue'` in `Get-ChoiceSettingInstance`.
  - Changed Settings Catalog `PATCH /beta/deviceManagement/configurationPolicies/{id}` to send metadata only (`name` and `description`), and guarded mock `PATCH` updates with `if ($Body.ContainsKey('settings'))` so existing settings are preserved.
- **Operational ledger rule:** Preserve the Deploy #1 `m365-run-manifest.json` ledger (for example, back it up or pass a distinct `-RunManifestPath` on idempotency re-runs) before running `Deploy-AvdM365.ps1` a second time, so `Remove-AvdM365.ps1` retains the original `created: true` ownership flags for teardown.

## Guard

- `planes/m365/tests/test_m365.py`: `test_idempotent_create_and_update_workflow` asserts `choiceSettingValue.@odata.type` is `#microsoft.graph.deviceManagementConfigurationChoiceSettingValue`, verifies Settings Catalog `PATCH` requests send `name` and `description` without `settings` while preserving policy `settings`, and checks dotless `["pst", "ost"]`; `test_preflight_sku_check_accepts_business_premium_and_gcchigh_service_plans` tests `SPB` (`OFFICE_BUSINESS`, `SHAREPOINTSTANDARD`, `TEAMS1`) and `SPE_E3_USGOV_GCCHIGH` (`TEAMS_AR_GCCHIGH`); `test_assignment_filter_targeting_and_missing_filter_fail_closed` verifies single-include, multi-filter `physical-desktop` exclusion, and missing-filter fail-closed behavior.
- `planes/m365/tests/UsGovCloud.Tests.ps1`: validates `SPE_E5_USGOV_GCCHIGH` with `TEAMS_AR_GCCHIGH`, `Microsoft.Graph` delegated session reuse before `az` fallback, and fail-closed cloud/tenant boundaries.
- `planes/power-platform/tests/UsGovCloud.Tests.ps1`: validates async BAP `Operation-Location` / `provisioningState` polling, Dataverse capacity preflight, and `Microsoft.PowerPlatform.EnterprisePolicies` subnet injection cmdlets.

## Rule

Match `subscribedSkus[].servicePlans[].servicePlanName` against real commercial, Business Premium (`OFFICE_BUSINESS`, `SHAREPOINTSTANDARD`), and sovereign (`*_GOV`, `TEAMS_AR_GCCHIGH`, `TEAMS_AR_DOD`) service plan identifiers rather than SKU part numbers; include `choiceSettingValue.@odata.type` on Settings Catalog creates, send metadata-only (`name`, `description`) on Settings Catalog `PATCH`, and preserve the Deploy #1 run-manifest ledger across idempotency re-runs so `Remove-AvdM365.ps1` can still tear down created resources.
