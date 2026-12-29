# 0016 — Delegated Microsoft Graph operator apps (`avd-opsbot` + `avd-opsbot-ro`)

- **Status:** Accepted (v2 amendment, 2026-12-29)
- **Date:** 2026-10-18 (amended 2026-12-29)
- **Related:** `avd-ops` ADR 0078 (`avd-landing-zone` active front door), `scripts/ops/graph-delegated-scopes.json`

## Context
Every script in `scripts/ops/` that reads or changes Microsoft Graph used to ask for only the scopes it needed, which forced repeated device-code sign-ins and incremental consent prompts on Microsoft's shared first-party app (`Microsoft Graph Command Line Tools`, `14d82eec-204b-4c2f-b7e8-296a70dab67e`).

The original Decision 0016 introduced a single `avd-opsbot` public-client app with 8 delegated scopes. Real-world operations revealed remaining gaps:
- Read-only diagnostics and `avd-current-state` collection shared the same read-write app and `CurrentUser` token context.
- Modern Intune, M365, diagnostic, and Windows 365 scopes (`DeviceManagementConfiguration.*`, `DeviceManagementServiceConfig.*`, `Organization.Read.All`, `CloudPC.*`) were missing.
- Windows Web Account Manager (WAM) broker redirect URIs and `-LoginHint` were not configured, increasing reboot re-auth friction.
- No Entra `appManagementPolicy` blocked client secrets or symmetric keys on both the application and service principal objects.
- High-privilege scopes (`Policy.ReadWrite.ConditionalAccess`, `Application.ReadWrite.All`, `DelegatedPermissionGrant.ReadWrite.All`) were always bundled into the default app.
- GCC High (`-Cloud usgov`) parity and safe `-Mode Test` / `-Mode Remove` lifecycle commands were missing.

## Decision (v2)
- **Runtime floor:** `#requires -Version 7.2` and `Microsoft.Graph.Authentication >= 2.36.1` across `Initialize-AvdGraphApp.ps1`, `Connect-AvdLandingZone.ps1`, and `AvdLandingZone.psm1`.
- **Single declarative scope contract:** `scripts/ops/graph-delegated-scopes.json` (`avd-ops-graph-delegated-scopes/v1`) is the sole source of truth for `baseRo`, `baseRw`, opt-in profiles (`win365`, `conditionalAccess`, `kerberos`, `labUserAdmin`, `securityAudit`), `roAllowlistPatterns`/`roDenyPatterns`, and lifecycle scopes (`bootstrapScopes`, `removeScopes`, `testScopes`). `Get-AvdGraphScope` stays strictly pure (zero disk reads per call, preserves `-Purpose`).
- **Dual-app split (strictly delegated, single-tenant, public client):**
  - `avd-opsbot` (`$env:AVD_GRAPH_CLIENT_ID`, default `ContextScope = CurrentUser`) for interactive read-write deployments and opted-in profiles.
  - `avd-opsbot-ro` (`$env:AVD_GRAPH_RO_CLIENT_ID`, default `ContextScope = Process`) for strictly read-only audits; `-ReadOnly` fails closed if unconfigured and never falls back to Microsoft's shared app.
- **Least-privilege opt-in gating:** `Policy.ReadWrite.ConditionalAccess`, `Application.ReadWrite.All` + `DelegatedPermissionGrant.ReadWrite.All` (`kerberos`), Windows 365 (`win365`), `labUserAdmin`, and `securityAudit` are opt-in profiles instead of default `baseRw`. Callers managing Entra Kerberos storage apps (`Get-AvdStorageKerberosApp`, `Remove-AvdStorageAppLeftover`) emit clear diagnostics when `Application.ReadWrite.All` is absent.
- **Secret and key prohibition (GA `v1.0`):** `Initialize-AvdGraphApp.ps1` creates or reuses a `v1.0` `appManagementPolicy` blocking `passwordAddition`, `customPasswordAddition`, and `symmetricKeyAddition` (`state: "enabled"`, `maxLifetime: null`, retroactive past cutoff `2020-01-01T00:00:00Z`) and attaches it to **both** the application and service principal before granting or modifying `AllPrincipals` consent. Custom policies override only explicitly defined restriction types (`passwordCredentials` here) and fall back to `defaultAppManagementPolicy` for unconfigured restrictions such as `keyCredentials`.
- **Adopted-app clean-state gate & ID-verified lifecycle:** `Assert-AvdGraphAppClean` fails closed on credentials, federated identity credentials, unexpected owners, `web`/`spa` URIs, disallowed `publicClient` URIs (only `http://localhost` and `ms-appx-web://Microsoft.AAD.BrokerPlugin/<appId>` are permitted), implicit grant flags, `identifierUris`, or disabled service principals. Non-secret tenant metadata is checkpointed atomically to `~/.avd-ops/graph-apps.json` (or `~/clouddrive/.avd-ops/graph-apps.json` in Cloud Shell) with POSIX `0700`/`0600` permissions and symlink/git-repo guards. `-Mode Remove` verifies live `id` and `appId` and tears down in safe reverse order (grants -> role assignments -> SP -> app -> policy only if `appliesTo` is empty; permanent purge requires `-DiscardLastCopy`).
- **Bootstrap consent disclosure:** `Initialize-AvdGraphApp.ps1` runs under `-ContextScope Process` via `14d82eec-204b-4c2f-b7e8-296a70dab67e`. Closing the shell does not revoke tenant-wide delegated grants on that shared app; operators receive a post-bootstrap notice to review/revoke them in Entra ID if desired.
- **Delegated, not app-only; CI untouched:** Every operator call remains bounded by the intersection of granted delegated scopes and the signed-in user's RBAC roles under Conditional Access. Unattended CI/OIDC automation remains on `planes/entra/scripts/Initialize-AvdOperatorApp.ps1` (`Test-AvdAppIdentity` and `-AccessToken` pass-through are preserved untouched).
- **Cloud scope:** Supports `commercial` and GCC High (`-Cloud usgov -AllowUntestedUsGov`). DoD L5 (`USGovDoD`) is out of scope in v1.

## Consequences
- Clean separation between read-only audits (`avd-opsbot-ro`, `Process`) and daily read-write operations (`avd-opsbot`, `CurrentUser`), with WAM broker URI + `-LoginHint` reducing reboot re-auth friction.
- Safe rollback via `Connect-AvdLandingZone.ps1 -UseDefaultApp` (RW only) or `Initialize-AvdGraphApp.ps1 -Mode Remove -Target all`.
- Group assignment still requires Entra ID P1 (Lesson 0012); unlisted Graph SP scopes remain grant-only (Lesson 0030); `Connect-MgGraph` output is never piped to `Out-Null` (Lesson 0007).
- `planes/entra/`, `planes/intune/`, and `scripts/deploy/Invoke-AvdControlPlanes.ps1` remain loosely coupled and do not auto-connect.
