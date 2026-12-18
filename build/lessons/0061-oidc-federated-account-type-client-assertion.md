# 0061. Federated OIDC `Connect-AzAccount` sets `Account.Type = 'ClientAssertion'`, bypassing `Test-AvdAppIdentity`

- **Area:** Ops scripts (rotation, Graph auth)
- **Found in / fixed by:** Live unattended blue/green rotation run (`R3`)

## What happened

After advisory Windows Update health check `31` was fixed, unattended rotation `R1` (marketplace -> `1.0.1`, generation `a`) and `R2` (`1.0.1` -> `1.0.2`, `-StopBefore Remove`, `-Rollback`) both completed cleanly, but `R3` (`1.0.1` -> `1.0.2`, generation `b`) failed during session host join with:

> `AAD Join failed with status code: -2145648509. ... DeviceEnroller::AutoEnroll failed 0x801c0083. The hostname is already used by another device in this tenant, please change the VM name to redeploy the extension.`

In both `R1` `Remove` and `R2` rollback `Remove`, `Invoke-AvdHostRotation.ps1` emitted `devices-left` (`Entra ID and Intune still hold devices named <host>`) without printing `Signing in to Microsoft Graph ...` or attempting Graph deletion.

## Why

1. In unattended CI runners signed in via `Connect-AzAccount -ServicePrincipal -FederatedToken` (`Az.Accounts`), `(Get-AzContext).Account.Type` is `'ClientAssertion'` (not `'ServicePrincipal'`), and `azure/login@v2` (`enable-AzPSSession: true`) sets `Account.Type` to `'AccessToken'`.
2. `Test-AvdAppIdentity` in `scripts/ops/AvdLandingZone.psm1` only accepted `'ServicePrincipal'` and `'ManagedService'`, so it returned `$false`, causing `Remove-AvdRotatedHostDevice` and `Connect-AvdGraph` to skip app-identity Graph auth and look in vain for an interactive `Get-MgContext`.
3. In addition, a GitHub OIDC assertion expires after ~5 minutes, while host rotation `Deploy` takes ~15 minutes before reaching `Remove`, so requesting a fresh MSGraph token lazily during `Remove` can fail with `AADSTS700024` if MSAL cannot renew from the expired assertion.

## Fix

- `scripts/ops/AvdLandingZone.psm1`: updated `Test-AvdAppIdentity` to recognize `'ClientAssertion'` and `'AccessToken'` alongside `'ServicePrincipal'` and `'ManagedService'`; added an optional pre-acquired `-AccessToken` fallback parameter to `Connect-AvdGraph` for app-identity sessions when `Get-AzAccessToken` fails after OIDC assertion expiry.
- `scripts/ops/Invoke-AvdHostRotation.ps1`: pre-warms an MSGraph access token at startup when `Test-AvdAppIdentity` is true, passes it to `Connect-AvdGraph -Purpose Cleanup`, and includes `$ctx.Account.Type` in diagnostic detail if Graph auth is still unavailable.

## Guard

- `build/tests/AvdLandingZone.Tests.ps1`: unit tests for `Test-AvdAppIdentity` (`ClientAssertion`, `AccessToken`) and `Connect-AvdGraph` app-identity MSGraph token acquisition + expired-assertion `-AccessToken` fallback.
- `build/tests/offline/AzMock.psm1`, `build/tests/offline/Rotation.Scenario.ps1`, and `build/tests/OfflineScenarios.Tests.ps1`: `remove-with-oidc-app` scenario running `Remove` with `$global:St.accountType = 'ClientAssertion'` and `$global:MgCtx = $null`, asserting zero `devices-left` warnings and Entra device deletion via `GRAPH DELETE`.

## Rule

`Test-AvdAppIdentity` must accept every non-interactive `Az.Accounts` app sign-in type (`ServicePrincipal`, `ManagedService`, `ClientAssertion`, `AccessToken`), and long-running unattended scripts should pre-warm their MSGraph token while the initial federated OIDC assertion is still fresh.
