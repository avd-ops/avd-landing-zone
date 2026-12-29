# scripts/ops/Initialize-AvdGraphApp.ps1

<!-- Generated from script comment-based help. Edit the script and keep in sync. -->

Manages the lifecycle of the hardened delegated Microsoft Graph operator apps (`avd-opsbot` for read-write and `avd-opsbot-ro` for read-only) per decision 0016 v2.

## Parameters

| Parameter | Type | Required | Default | What it does |
|---|---|---|---|---|
| `-Mode` | string | no | `'Initialize'` | Lifecycle operation to run: `Initialize`, `Test` (read-only audit), or `Remove` (reverse teardown). |
| `-Target` | string | no | `'all'` | Which operator app identity to act on: `rw`, `ro`, or `all`. |
| `-Cloud` | string | no | `'commercial'` (or `$env:AVD_CLOUD`) | Target cloud environment: `commercial` or `usgov` (GCC High). |
| `-AllowUntestedUsGov` | switch | no |  | Required acknowledgment when targeting `-Cloud usgov` (GCC High). DoD L5 is out of scope. |
| `-TenantId` | string | no |  | Explicit Entra tenant ID (canonical GUID). Defaults to the active Az context tenant when present. |
| `-OperatorsGroup` | string | no | `'AVD Admins'` | Group display name or object ID assigned to the operator app(s) during `Initialize`. |
| `-RwAppName` | string | no | `'avd-opsbot'` | Display name for the read-write operator app registration. Alias: `-AppName`. |
| `-RoAppName` | string | no | `'avd-opsbot-ro'` | Display name for the read-only operator app registration. |
| `-IncludeWin365` | switch | no |  | Opt in to the `win365` profile (`CloudPC.Read.All`, `CloudPC.ReadWrite.All`) on the RW app. |
| `-IncludeConditionalAccess` | switch | no |  | Opt in to the `conditionalAccess` profile (`Policy.ReadWrite.ConditionalAccess`) on the RW app. |
| `-IncludeKerberosSetup` | switch | no |  | Opt in to the `kerberos` profile (`Application.ReadWrite.All`, `DelegatedPermissionGrant.ReadWrite.All`) on the RW app. |
| `-IncludeLabUserAdmin` | switch | no |  | Opt in to the `labUserAdmin` profile on the RW app. |
| `-IncludeSecurityAudit` | switch | no |  | Opt in to the `securityAudit` profile (`AuditLog.Read.All`, `UserAuthenticationMethod.Read.All`) on both RW and RO apps. |
| `-SkipRoApp` | switch | no |  | Skip creating or updating `avd-opsbot-ro` during `Initialize`. |
| `-PruneScopes` | switch | no |  | Remove extra/legacy delegated scopes and colliding `Principal`-scoped grants during `Initialize`. |
| `-SaveToProfile` | switch | no |  | Write `$env:AVD_GRAPH_CLIENT_ID` (and `$env:AVD_GRAPH_RO_CLIENT_ID` when created) to `$PROFILE`. |
| `-ConfigPath` | string | no | `~/.avd-ops/graph-apps.json` (or `~/clouddrive/.avd-ops/graph-apps.json`) | Path to non-secret `graph-apps.json` state. |
| `-DiscardLastCopy` | switch | no |  | With `-Mode Remove`, permanently purge soft-deleted application and service principal objects from Entra deleted items. |
| `-Fix` | switch | no |  | Install missing or outdated `Microsoft.Graph.Authentication` (`>= 2.36.1`). Does not bypass clean-app security checks. |
