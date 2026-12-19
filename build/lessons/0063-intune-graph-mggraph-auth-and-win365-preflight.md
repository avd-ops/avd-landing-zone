# 0063. Intune and Windows 365 Graph calls need `Microsoft.Graph.Authentication`, and `-IncludeWin365` must preflight before writes

- **Area:** `planes/intune`, control-plane orchestrator, authentication
- **Found in / fixed by:** Live attended Windows 365 control-plane run (`-IncludeWin365`)

## What happened

After Stage 1 (`avd-entra`) succeeded with PR #250, Stage 2 (`planes/intune/scripts/Deploy-AvdIntune.ps1`) passed `GET /v1.0/subscribedSkus` and then failed with:

> `403 Forbidden: Application must have one of the following scopes: DeviceManagementServiceConfiguration.Read.All, DeviceManagementServiceConfig.Read.All, DeviceManagementServiceConfiguration.ReadWrite.All, DeviceManagementServiceConfig.ReadWrite.All`

on `GET /beta/deviceManagement/deviceEnrollmentConfigurations`.

A read-only probe using `Connect-MgGraph` and `Invoke-MgGraphRequest` confirmed:
- `GET /beta/deviceManagement/deviceEnrollmentConfigurations` succeeds (HTTP 200) via `Microsoft.Graph.Authentication`.
- `GET /v1.0/deviceManagement/virtualEndpoint/provisioningPolicies` returns `403 accessDenied` on a tenant licensed only with Microsoft 365 Business Premium (`SPB` / `INTUNE_A`) and no Windows 365 Enterprise or Frontline SKU.

## Why

1. `Deploy-AvdIntune.ps1` and `Remove-AvdIntune.ps1` called `az rest` for live Microsoft Graph requests. Azure CLI's built-in delegated token does not grant `DeviceManagement*` or `CloudPC.*` scopes, so every Intune endpoint fails with `403 Forbidden`.
2. The read-only Windows 365 `virtualEndpoint/onPremisesConnections` check lived inside Step 4b after Intune assignment filters, Settings Catalog policies, OMA-URI profiles, and compliance policies had already been created. On an unlicensed tenant, `-IncludeWin365` created Intune objects before failing.
3. `scripts/deploy/Invoke-AvdControlPlanes.ps1` did not expose `-DeployAssignmentFilters`, so operators could not run Intune-only assignment filters (including `win365-cloudpc`) without also requesting `-IncludeWin365`.

## Fix

- `planes/intune/scripts/Deploy-AvdIntune.ps1`: added `Initialize-IntuneGraphSession` to load `Microsoft.Graph.Authentication` and connect with the required Intune (plus `CloudPC.ReadWrite.All` when `-IncludeWin365` is set) scopes on live runs, routed live `Invoke-GraphRequest` calls through `Invoke-MgGraphRequest -OutputType PSObject`, added an actionable hint to the `az rest` fallback error, and moved the read-only `virtualEndpoint/onPremisesConnections` preflight ahead of all writes with a clear `403` error message.
- `planes/intune/scripts/Remove-AvdIntune.ps1`: added matching `Initialize-IntuneGraphSession` (requesting `CloudPC.ReadWrite.All` only when `cloudPc*` resources exist in the run manifest) and routed live deletes through `Invoke-MgGraphRequest -Method DELETE -OutputType PSObject`.
- `scripts/deploy/Invoke-AvdControlPlanes.ps1`: added `-DeployAssignmentFilters` and forwarded it to `Deploy-AvdIntune.ps1`.

## Guard

- `planes/intune/tests/Deploy-AvdIntune.Tests.ps1`: verifies live `Connect-MgGraph` scoping and `Invoke-MgGraphRequest -OutputType PSObject` routing without calling `az`, verifies `-IncludeWin365` fails fast on `403 accessDenied` before any write or run manifest, and verifies `Remove-AvdIntune.ps1` scopes `CloudPC.ReadWrite.All` only for `cloudPc*` resources.
- `build/tests/AvdLandingZone.Tests.ps1`: verifies `Invoke-AvdControlPlanes.ps1` forwards `-DeployAssignmentFilters` to `Deploy-AvdIntune.ps1`.

## Rule

Use `Microsoft.Graph.Authentication` (`Invoke-MgGraphRequest -OutputType PSObject`) rather than `az rest` for Intune and Windows 365 Graph endpoints, and run read-only `virtualEndpoint` preflight checks before any policy writes so unlicensed tenants fail fast with zero leftovers.
