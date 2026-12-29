# 0065. Intune compliance PATCH rejects `scheduledActionsForRule`, and Win365 Graph v1.0 requires exact `azureADJoin` casing and current fields

- **Area:** `planes/intune`, Windows 365 provisioning policies, user settings, compliance policy updates
- **Found in / fixed by:** Live attended Entra + Intune control-plane run (`-DeployAssignmentFilters -IncludeWin365`)

## What happened

During a live attended Stage 2 run of `Deploy-AvdIntune.ps1 -DeployAssignmentFilters -IncludeWin365`, two Microsoft Graph validation errors blocked deployment:

1. `POST /v1.0/deviceManagement/virtualEndpoint/provisioningPolicies` returned `400 Bad Request` (`parameterValidationFailed: Failed to validate parameters.`).
2. On the idempotent re-run after patching the Win365 profile, `PATCH /beta/deviceManagement/deviceCompliancePolicies/{id}` returned `400 Bad Request`:

> `ModelValidationFailure: Cannot apply PATCH to navigation property 'scheduledActionsForRule' on entity type 'microsoft.management.services.api.deviceCompliancePolicy'.`

## Why

1. `planes/intune/profiles/win365/provisioning-policy.json` sent `"domainJoinType": "azureAdJoin"` (Graph v1.0 requires exact casing `"azureADJoin"`), a lowercase `"imageId"` (`win11-24h2-ent-cpc-m365`, whereas live supported gallery images use `win11-25h2-ent-cpc-m365` / uppercase `24H2`), and an empty `"microsoftManagedDesktop": { "profile": "" }`.
2. `planes/intune/scripts/Deploy-AvdIntune.ps1` also hardcoded `'azureAdJoin'` in the `-Win365AncId` override branch.
3. `planes/intune/profiles/win365/user-setting.json` still included deprecated `restorePointSetting.frequencyInHours` instead of only `frequencyType` and `userRestoreEnabled`.
4. `planes/intune/scripts/Deploy-AvdIntune.ps1` sent the full create body (including navigation property `scheduledActionsForRule`) on `PATCH` updates to existing `deviceCompliancePolicies`.
5. `planes/intune/scripts/validate.py` did not check `domainJoinType` casing, empty `microsoftManagedDesktop.profile`, or deprecated `restorePointSetting.frequencyInHours`.

## Fix

- `planes/intune/profiles/win365/provisioning-policy.json`: set `domainJoinType` to `"azureADJoin"`, updated `imageId` to `microsoftwindowsdesktop_windows-ent-cpc_win11-25h2-ent-cpc-m365`, removed empty `microsoftManagedDesktop`, and added `windowsSetting: { "locale": "en-US" }`.
- `planes/intune/profiles/win365/user-setting.json`: removed deprecated `restorePointSetting.frequencyInHours`, keeping `frequencyType: "fourHours"` and `userRestoreEnabled: true`.
- `planes/intune/scripts/Deploy-AvdIntune.ps1`: stripped `scheduledActionsForRule` from the `PATCH` body for existing `deviceCompliancePolicies` (keeping it on `POST`), and fixed the `-Win365AncId` override `domainJoinType` to `'azureADJoin'`.
- `planes/intune/scripts/validate.py`: hardened `validate_win365_profile` to require exact `azureADJoin` / `hybridAzureADJoin` casing, reject empty `microsoftManagedDesktop.profile`, and reject deprecated `restorePointSetting.frequencyInHours`.

## Guard

- `planes/intune/tests/Deploy-AvdIntune.Tests.ps1`: `'strips scheduledActionsForRule on compliance policy PATCH and emits Graph v1.0 Win365 payloads'` asserts `PATCH` omits `scheduledActionsForRule`, MHN and ANC `POST` payloads use `'azureADJoin'`, `imageId` matches `win11-25h2-ent-cpc-m365`, `microsoftManagedDesktop` is omitted, and `frequencyInHours` is absent.
- `planes/intune/tests/test_intune.py`: `test_win365_profile_rejects_invalid_graph_v1_fields` verifies `validate_win365_profile` rejects invalid casing, empty `profile`, and deprecated `frequencyInHours`, and that both shipped Win365 templates pass.

## Rule

Strip navigation properties like `scheduledActionsForRule` before `PATCH`ing Intune compliance policies, and validate Windows 365 Graph v1.0 enum casing (`azureADJoin`) and non-deprecated fields offline before live runs.
