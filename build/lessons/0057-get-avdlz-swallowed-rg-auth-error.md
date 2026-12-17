# 0057 — `Get-AvdLandingZone` and `Find-AvdLandingZone` swallowed `Get-AzResourceGroup` auth errors

**Caught in:** Live unattended deployment run after `deploy.sh` finished when a child `pwsh` process ran `Deploy-AvdDemo.ps1` with an expired OIDC assertion.

## What happened

1. `deploy.sh` finished deploying all landing zone resource groups cleanly (`network`, `management`, `storage`, `avd`, `hosts`).
2. `Deploy-AvdDemo.ps1` immediately failed in `Get-AvdLandingZone` check validation (`Deploy-AvdDemo.ps1:94`):
   `Landing zone '<base>' is incomplete; could not find: session host subnet, private endpoint subnet, Log Analytics workspace, AVD Insights DCR, profile share, AVD Users group, AVD Admins group, AVD service principal.`
3. Subsequent teardown 45 seconds later (after OIDC refresh) found and removed all deployed resource groups.

## Why

`Find-AvdLandingZone` and `Get-AvdLandingZone` in `scripts/ops/AvdLandingZone.psm1` called `Get-AzResourceGroup -ErrorAction SilentlyContinue` to list all resource groups in the subscription. Listing subscription resource groups never throws `ResourceGroupNotFound`; Azure returns `@()` when empty. The only failures on a list call are Azure auth (such as expired OIDC `ClientAssertionCredential`), RBAC, or transport errors. `-ErrorAction SilentlyContinue` swallowed the error, leaving `$existingRgs = @()` and misreporting the landing zone as absent or incomplete.

## What changed

- `scripts/ops/AvdLandingZone.psm1`: changed `Get-AzResourceGroup -ErrorAction SilentlyContinue` to `Get-AzResourceGroup -ErrorAction Stop` in both `Find-AvdLandingZone` and `Get-AvdLandingZone` so Azure auth and ARM list errors fail loudly with the real exception.

## Guard

- `build/tests/AvdLandingZone.Tests.ps1`: added `Find-AvdLandingZone and Get-AvdLandingZone error propagation` verifying `Write-Error` from `Get-AzResourceGroup` throws in both `Find-AvdLandingZone` and `Get-AvdLandingZone`, while empty `@()` still returns absent cleanly.
