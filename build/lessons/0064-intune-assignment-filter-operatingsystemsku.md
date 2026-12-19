# 0064. Intune assignment filters require `device.operatingSystemSKU` (not `device.osSku`), and compliance `$filter` queries must be URL-encoded

- **Area:** `planes/intune`, assignment filters, Graph OData queries
- **Found in / fixed by:** Live attended Entra + Intune control-plane run (`-DeployAssignmentFilters`)

## What happened

After PR #251 switched live Intune Graph requests to `Microsoft.Graph.Authentication`, `Deploy-AvdIntune.ps1` passed `subscribedSkus` and `deviceEnrollmentConfigurations` and then failed on the first `POST /beta/deviceManagement/assignmentFilters` (`avd-isolated.json`) with:

> `5003:Validation error. Invalid assignment filter rule: (device.osSku -ne "ServerRdsh") and (device.deviceName -startsWith "avd-iso-").`

Teardown skipped the missing `intune-run-manifest.json` and cleaned up Entra with zero leftovers.

## Why

1. `planes/intune/profiles/filters/avd-isolated.json` used `device.osSku`, whereas Microsoft Intune Windows assignment filters require `device.operatingSystemSKU` (the other three SKU-based filter templates already used `device.operatingSystemSKU`).
2. `planes/intune/scripts/validate.py` checked that filter `rule` strings were non-empty, not that every `device.<property>` token belonged to the supported Windows Intune property allowlist.
3. `planes/intune/scripts/Deploy-AvdIntune.ps1` did not URL-encode the `$filter` query parameter on `deviceCompliancePolicies`, unlike `configurationPolicies` and `deviceConfigurations`.

## Fix

- `planes/intune/profiles/filters/avd-isolated.json`: replaced `device.osSku` with `device.operatingSystemSKU`.
- `planes/intune/scripts/Deploy-AvdIntune.ps1`: URL-encoded the `deviceCompliancePolicies` `$filter` expression with `[System.Uri]::EscapeDataString(...)`.
- `planes/intune/scripts/validate.py`: added `FILTER_DEVICE_PROP_RE` and `INTUNE_WINDOWS_FILTER_DEVICE_PROPERTIES` in `validate_assignment_filter` so invalid `device.<property>` names fail validation offline.

## Guard

- `planes/intune/tests/test_intune.py`: verifies `validate_assignment_filter` rejects `device.osSku`, accepts `device.operatingSystemSKU`, and asserts `avd-isolated.json` uses `device.operatingSystemSKU`.
- `planes/intune/tests/Deploy-AvdIntune.Tests.ps1`: asserts `GET .../deviceCompliancePolicies?...` URIs contain no unencoded whitespace.

## Rule

Validate Intune Windows assignment filter `device.<property>` names against the documented Microsoft Learn allowlist (`device.operatingSystemSKU`, never `device.osSku`) and URL-encode every Graph OData `$filter` query string.
