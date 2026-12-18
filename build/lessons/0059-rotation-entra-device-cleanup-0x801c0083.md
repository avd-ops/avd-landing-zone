# 0059 — Host rotation `Remove` must delete removed VMs' Entra ID device objects to avoid `0x801c0083`

**Caught in:** Live unattended blue/green rotation run (`#6`, `b20261217-2153`) during `R3` (`1.0.1` -> `1.0.2`, generation `b`) after `R2` rolled back from generation `b` to `a`.

## What happened

1. `R1` (marketplace -> `1.0.1`, generation `a`) and `R2` (`1.0.1` -> `1.0.2`, generation `b`, `-StopBefore Remove`, then `-Rollback`) both passed.
2. In `R3`, deploying generation `b` again reused the VM hostname (`<pfx>dshb-001`) because its session host and VM had been deleted during `R2` rollback.
3. `AADLoginForWindows` failed on the new VM with exit code `-2145648509` (`0x801c0083`): `The hostname is already used by another device in this tenant, please change the VM name to redeploy the extension.`

## Why

`Invoke-AvdHostRotation.ps1`'s `Remove` phase deleted the AVD session host and Azure VM/disk/NIC, then emitted warning `devices-left` without deleting the Entra ID device object (deferring cleanup to image pipeline step 4). Whenever a subsequent rotation reuses that generation letter (either rollback-then-retry or any `a` -> `b` -> `a` cycle), `AADLoginForWindows` rejects joining the same hostname if its prior Entra ID device object still exists.

## What changed

- `scripts/ops/Invoke-AvdHostRotation.ps1`: added `Remove-AvdRotatedHostDevice` and wired it into `Remove` (`$done` on partial waits and `$gone` on completion). Under an app identity or an existing Microsoft Graph sign-in, it deletes each removed host's Entra ID device object (by `avdlz-entra-device-id` VM tag when present, else by exact `displayName` match) and deletes matching Intune `managedDevices` records on a best-effort basis without failing if Intune permissions are absent; when no Graph auth is available, it still emits `devices-left` with the `0x801c0083` warning.

## Guard

- `build/tests/offline/AzMock.psm1`, `build/tests/offline/Rotation.Scenario.ps1`, and `build/tests/OfflineScenarios.Tests.ps1`: added `remove-with-graph` covering tag-ID deletion, displayName fallback deletion, zero `devices-left` warnings, and Intune `403` isolation.
