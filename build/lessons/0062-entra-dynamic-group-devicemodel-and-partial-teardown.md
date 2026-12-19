# 0062. Entra dynamic device groups use `device.deviceModel`, and partial deploys need write-ahead manifests

- **Area:** `planes/entra`, control-plane orchestrator, teardown
- **Found in / fixed by:** Live attended Windows 365 control-plane run (`-IncludeWin365`)

## What happened

Running `Invoke-AvdControlPlanes.ps1 -Planes 'entra,intune' -IncludeWin365` created the first 6 `[avd-ops-<prefix>-dev]` Entra security and dynamic groups, then failed on the Windows 365 Cloud PC dynamic group with:

> `DynamicGroupQueryParseError: Unsupported property 'model'`

When the batch runner then ran `-Teardown -DiscardLastCopy`, `Invoke-AvdControlPlanes.ps1` threw:

> `Intune run manifest not found at '...\intune-run-manifest.json'.`

leaving the 6 newly created Entra groups orphaned with no `entra-run-manifest.json` on disk.

## Why

1. `planes/entra/scripts/Deploy-AvdEntra.ps1` used `(device.model -startsWith "Cloud PC")`. Intune Assignment Filters accept `device.model`, whereas Entra ID dynamic device group membership rules require `device.deviceModel`.
2. `Deploy-AvdEntra.ps1` only wrote `entra-run-manifest.json` after all Graph calls finished, so a mid-deploy failure discarded the in-memory `$runObjects` list.
3. `scripts/deploy/Invoke-AvdControlPlanes.ps1` only skipped missing run manifests under `-DryRun`; in live `-Teardown`, failing on an undeployed stage (`intune`) prevented teardown from reaching earlier deployed stages (`entra`).

## Fix

- `planes/entra/scripts/Deploy-AvdEntra.ps1`: changed the Cloud PC dynamic device group rule to `(device.deviceModel -startsWith "Cloud PC")` (leaving Intune's `win365-cloudpc.json` filter on `device.model`), extracted `Save-EntraRunManifest`, and flushed `$runObjects` in a `finally` block whenever at least one object was recorded (unless `-WhatIf`).
- `scripts/deploy/Invoke-AvdControlPlanes.ps1`: during live `-Teardown`, warn and mark the stage `Skipped` when its run manifest does not exist so teardown continues to earlier planes.

## Guard

- `planes/entra/tests/Deploy-AvdEntra.Tests.ps1`: verifies the Cloud PC dynamic group uses `device.deviceModel` (not `device.model`) and asserts that a simulated mid-deploy `DynamicGroupQueryParseError` still writes `entra-run-manifest.json` with the 6 already-created groups.
- `build/tests/AvdLandingZone.Tests.ps1`: verifies live `-Teardown -DiscardLastCopy` with a missing `intune-run-manifest.json` marks `intune` `Skipped` and still tears down `entra`.

## Rule

Use `device.deviceModel` for Entra ID dynamic device groups (never `device.model`), flush run manifests on partial failure in `finally`, and skip missing manifests in reverse-order teardown so earlier deployed planes still clean up.
