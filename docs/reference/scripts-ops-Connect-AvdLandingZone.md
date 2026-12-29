# scripts/ops/Connect-AvdLandingZone.ps1

<!-- Generated from script comment-based help. Edit the script and keep in sync. -->

Signs in to Microsoft Graph once for the session using `avd-opsbot` (RW) or `avd-opsbot-ro` (RO), verifying the sign-in with a real Graph request (decision 0016 v2).

## Parameters

| Parameter | Type | Required | Default | What it does |
|---|---|---|---|---|
| `-ClientId` | string | no |  | Explicit operator app client ID (canonical GUID). Overrides env vars and `graph-apps.json`. |
| `-SubscriptionId` | string | no |  | Optional Azure subscription ID to select before reading the active tenant context. |
| `-Cloud` | string | no | `'commercial'` (or `$env:AVD_CLOUD`) | Target cloud environment: `commercial` or `usgov` (GCC High). |
| `-AllowUntestedUsGov` | switch | no |  | Required acknowledgment when targeting `-Cloud usgov` (GCC High). DoD L5 is out of scope. |
| `-ReadOnly` | switch | no |  | Connect through `avd-opsbot-ro`. Defaults `-ContextScope` to `Process` and fails closed if unconfigured. |
| `-UseDefaultApp` | switch | no |  | Explicitly connect through Microsoft's shared default app without falling through to `graph-apps.json`. Refused with `-ReadOnly`. |
| `-TenantId` | string | no |  | Optional explicit Entra tenant ID override (otherwise derived from `Get-AzContext`). |
| `-ContextScope` | string | no | `CurrentUser` (RW) / `Process` (RO) | Microsoft Graph SDK token/context scope: `CurrentUser` or `Process`. |
| `-Profiles` | string[] | no |  | Optional opt-in scope profiles from `graph-delegated-scopes.json`. Defaults to profiles recorded in `graph-apps.json`. |
| `-ConfigPath` | string | no | `~/.avd-ops/graph-apps.json` (or `~/clouddrive/.avd-ops/graph-apps.json`) | Path to non-secret `graph-apps.json` state. |
