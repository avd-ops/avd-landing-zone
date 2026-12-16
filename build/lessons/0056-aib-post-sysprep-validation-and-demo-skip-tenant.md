# 0056 — AIB post-Sysprep validation quirks (`0x80240007`, `NoAutoUpdate=0`, M365 SCA) and `Deploy-AvdDemo -SkipTenant`

**Caught in:** Live runs of the golden image build pipeline (`26100.10251`) and unattended demo deployment without Graph credentials.

## What happened

1. After `Sysprep` generalized the build VM, AIB's `Validating` stage ran `Test-GoldenImage.ps1` on a newly booted temporary validation VM (`inVMValidations`) and failed three checks:
   - `m365-shared-activation`: `SharedComputerLicensing=` was empty under `HKLM:\SOFTWARE\Microsoft\Office\ClickToRun\Configuration`.
   - `automatic-updates-off`: `NoAutoUpdate=0` (`enableautomaticupdates=0`), even though `Disable-AutomaticUpdates.ps1` set `NoAutoUpdate=1` during customization.
   - `no-failed-updates`: `QueryHistory(0, 0)` threw `Exception from HRESULT: 0x80240007` (`WU_E_INVALIDINDEX`).
2. `Deploy-AvdDemo.ps1` had no `-SkipTenant` switch, so unattended runs without `AVD_GRAPH_CLIENT_ID` fell back to interactive device-code sign-in in `Tenant steps` and timed out after 120 seconds. `Remove-AvdDemo.ps1` also lacked `-SkipTenant`.

## Why

1. **AIB `validate` runs after `Sysprep` on a new Azure VM:** Unlike pre-Sysprep customizers, Azure boots the `inVMValidations` VM from the generalized snapshot with default VM `enableAutomaticUpdates` behavior, which resets `HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU\NoAutoUpdate` to `0` at boot while Office `enableautomaticupdates=0` survives. `Sysprep` (or zero installed updates) also leaves `GetTotalHistoryCount()` at `0`, and WUA's `IUpdateSearcher::QueryHistory(startIndex, count)` throws `0x80240007` when `count == 0`.
2. **Marketplace M365 SCA:** `win11-24h2-avd-m365` (`26100.10251`) did not pre-populate `ClickToRun\Configuration\SharedComputerLicensing`.
3. **Demo scripts:** `Test-AvdLandingZoneReadiness.ps1` already supported `-SkipTenant`, whereas `Deploy-AvdDemo.ps1` and `Remove-AvdDemo.ps1` always invoked Graph tenant steps unless `Test-AvdAppIdentity` succeeded.

## What changed

- `scripts/image/Enable-M365SharedActivation.ps1` & `bicep/images/build.bicep`: explicitly enables M365 Shared Computer Activation via `HKLM:\SOFTWARE\Policies\Microsoft\office\16.0\common\licensing\SharedComputerLicensing = 1` (and `ClickToRun\Configuration` when present); `Test-GoldenImage.ps1` accepts either key.
- `scripts/image/Test-GoldenImage.ps1` & `bicep/images/build.bicep`: guards `QueryHistory` on `$count -gt 0`, runs `Test-GoldenImage.ps1` pre-Sysprep at the end of `customize` (enforcing `NoAutoUpdate=1` and real WUA history before generalization), and runs `Test-GoldenImage.ps1 -PostSysprep` in `validate.inVMValidations`.
- `scripts/ops/Deploy-AvdDemo.ps1` & `scripts/ops/Remove-AvdDemo.ps1`: added `-SkipTenant` to skip Graph tenant checks, device cleanup, and deleted storage-app cleanup when running unattended without Graph permissions.

## Guard

- `build/tests/ImageScripts.Tests.ps1`: tests `0`-entry WUA `QueryHistory` `0x80240007` handling, M365 SCA policy fallback and failure when absent, `-PostSysprep` behavior vs strict pre-Sysprep `NoAutoUpdate`, and both `build.bicep` validation steps.
- `build/tests/offline/PostDeployment.Scenario.ps1` (`demo-skiptenant`) & `build/tests/OfflineScenarios.Tests.ps1`: asserts `Deploy-AvdDemo.ps1 -SkipTenant` and `Remove-AvdDemo.ps1 -SkipTenant` make zero Graph calls.
