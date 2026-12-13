# 0048 — AIB `validation.log` capture, Packer build account under `runAsSystem`, and PS 5.1 `ConvertFrom-Json` array unrolling

**Caught in:** A live Windows 11 24H2 multi-session Azure Image Builder run (`26100.10251`) using WDOT `ff2574c0`.

## What happened

1. WDOT `ff2574c0` completed cleanly (`86 event(s) since the start, 0 item error(s)`), and `Sysprep` generalized the VM (`IMAGE_STATE_GENERALIZE_RESEAL_TO_OOBE`), but the build failed during AIB's `Validating` phase (`Packer validation logs are at .../validation.log`).
2. `Start-AvdImageBuild.ps1` only downloaded `*customization.log`, leaving `summary.validation = []`, and then deleted the template (and staging `packerlogs` container) before `validation.log` was saved.
3. In `customization.log`, `Invoke-Wdot.ps1` printed `0 of 0 applied service(s) present`, skipping verification of all 19 disabled services in `scripts/image/wdot/profile/Services.json`.

## Why

1. **Separate `validation.log`:** Azure Image Builder runs `customize` and `validate` (`inVMValidations`) in separate Packer containers that write distinct blobs (`<id>/customization.log` and `<id2>/validation.log`). Filtering only `-like '*customization.log'` misses `Test-GoldenImage.ps1`'s `RESULT` lines and discards `validation.log` when the template is deleted.
2. **Packer WinRM user vs `runAsSystem`:** `bicep/images/build.bicep` runs `psStep('golden-image', ...)` with `runAsSystem: true`, so `$env:USERNAME` inside `Test-AvdGoldenImage` is `<computer>$` (`SYSTEM`), while Packer creates and connects over WinRM as its temporary local user (`UserName=packer`). Without `-BuildAccount @('packer')`, `no-extra-local-accounts` flags `packer` on every `inVMValidations` run.
3. **Windows PowerShell 5.1 `ConvertFrom-Json`:** In PowerShell 5.1, `Get-Content ... -Raw | ConvertFrom-Json | Where-Object ...` passes the parsed JSON array downstream as a single `[object[]]` rather than unrolling its 19 elements, evaluating `$applied.Count` as `0`.

## What changed

- `scripts/image/Invoke-Wdot.ps1`: parenthesized `(Get-Content ... 'Services.json' -Raw | ConvertFrom-Json)` so Windows PowerShell 5.1 unrolls all 19 applied services.
- `scripts/image/Test-GoldenImage.ps1` and `bicep/images/build.bicep`: added `-BuildAccount` (default empty; `'packer'` passed by `build.bicep`) so `no-extra-local-accounts` allows AIB's temporary WinRM account under `runAsSystem: true`.
- `scripts/ops/Start-AvdImageBuild.ps1`: updated `Save-AvdImageBuildLog` to save both `*customization.log` and `*validation.log` (recording `validationLogPath` in the summary) and scan both for `RESULT` lines.

## Guard

- `build/tests/ImageScripts.Tests.ps1`: checks `Services.json` `ConvertFrom-Json` parenthesization, `Test-AvdGoldenImage -BuildAccount` wiring in `build.bicep`, and mocked `Get-LocalUser` fail/pass behavior for `packer`.
- `build/tests/offline/ImageBuild.Scenario.ps1` (`separate-validation-log`) and `build/tests/OfflineScenarios.Tests.ps1`: verifies `Start-AvdImageBuild.ps1` reads `RESULT` checks from `validation.log` when `customization.log` contains none.
