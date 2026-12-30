# 0067. Live Graph, Intune, SharePoint, DNS, and Teams API quirks in tenant hardening

- **Area:** `scripts/security`, `planes/intune`, `planes/m365`
- **Found in / fixed by:** PRs #316, #318, #321, #322, #324, #327

## What happened

During live-tenant validation of the 35-control `Invoke-AvdTenantHardening.ps1` suite, seven real API and cmdlet behaviors diverged from offline mocks:

1. **`M365-07` DNS (`StrictMode`):** `Resolve-DnsName` returned non-TXT records (such as SOA/authority entries) without a `.Strings` property, terminating the DNS check under `Set-StrictMode`.
2. **`M365-03` M365 Apps (`403` / `usgov` / scope):** Reading `/beta/admin/microsoft365Apps/installationOptions` hit license-gate, `403`, and sovereign-cloud gaps when `OrgSettings-Microsoft365Install.Read.All` was absent from the read-only Graph scope contract.
3. **`ENTRA-10` admin consent policy (`PUT` & rollback):** `PUT /v1.0/policies/adminConsentRequestPolicy` rejected payloads with mismatched structure, and rollback snapshots retained the read-only `version` property.
4. **`ENTRA-07` / `ENTRA-08` authorization policy (`allowInvitesFrom` recalculation):** Patching `guestUserRoleId` and `allowInvitesFrom` in the same `PATCH /v1.0/policies/authorizationPolicy` call allowed Entra to recalculate `allowInvitesFrom` server-side, leaving `ENTRA-08` drifted immediately after apply.
5. **`M365-01` SharePoint settings (omitted field):** `GET /v1.0/admin/sharepoint/settings` omitted `isRequireAcceptingUserToMatchInvitedUserEnabled` even when explicitly requested via `$select`, causing false `TierA` drift findings.
6. **`INTUNE-02` enrollment restrictions (deprecated plural type & normalization):** `POST /beta/deviceManagement/deviceEnrollmentConfigurations` returned HTTP `400 BadRequest` (`"Creating enrollment restrictions in a single policy is no longer supported. Please create enrollment restrictions using the per platform device type restrictions"`), and Intune normalized `personalDeviceEnrollmentBlocked` to `false` on platforms where `platformBlocked` is `true` (`ios`, `android`, `mac`).
7. **`M365-05` Teams apply (redundant writes):** Applying `M365-05` emitted `Set-CsTenantFederationConfiguration` or `Set-CsTeamsMeetingPolicy` even when only one of the two sub-policies was drifted.

## Why

Hand-written offline mocks reflected documented schemas or legacy API shapes rather than live Microsoft service responses, server-side recalculation/normalization, omitted properties, and deprecated multi-platform `beta` endpoints.

## Fix

- **PR #316 (`a941f42`):** Added `ConvertFrom-ResolveDnsNameRecord` for `StrictMode`-safe DNS filtering (`M365-07`); fixed `M365-03` license gating, `AZURE-04` duplicate warnings, and redactor over-redaction; aligned `ENTRA-10` `PUT` payload shape, stripped `version` on rollback, and surfaced apply-failure diagnostics.
- **PR #318 (`8be8ef4`):** Added a follow-up `PATCH` for `allowInvitesFrom` when `entra-authz-merged` updates both `guestUserRoleId` and `allowInvitesFrom`; fixed standalone `ENTRA-09` handling; warned instead of false-drifting when Graph omits `isRequireAcceptingUserToMatchInvitedUserEnabled` on `/v1.0/admin/sharepoint/settings`.
- **PR #321 (`1959d39`):** Switched `planes/intune/profiles/enrollment/platform-restrictions.json`, `planes/intune/scripts/validate.py`, and `AvdTenantHardening.psm1` to singular `#microsoft.graph.deviceEnrollmentPlatformRestrictionConfiguration` per-platform payloads (`windows`, `ios`, `android`, `androidForWork`, `mac`) and guarded real default singleton IDs.
- **PR #322 (`1a49474`):** Fixed `M365-03` `403`/`usgov` handling, Azure/DKIM redaction, and Markdown escaping; added `SharePointTenantSettings.Read.All` and `OrgSettings-Microsoft365Install.Read.All` (plus hyphenated `Read.All` matching) in `scripts/ops/graph-delegated-scopes.json` and updated `planes/m365/baselines/tenant-hardening-baseline.json`.
- **PR #324 (`3b56b7a`):** Normalized `INTUNE-02` audit/apply and `platform-restrictions.json` for Intune setting `personalDeviceEnrollmentBlocked: false` when `platformBlocked: true`.
- **PR #327 (`d462067`):** Gated `M365-05` apply writes on `$fedDrifted` and `$mtgDrifted` so compliant Teams federation or meeting sub-policies are skipped.

## Guard

- `build/tests/TenantHardening.Tests.ps1`: regression tests covering all six PRs (`M365-07` StrictMode DNS records, `M365-03` license/`403`/`usgov`, `ENTRA-10` PUT payload and rollback `version` strip, `ENTRA-07`/`08` `allowInvitesFrom` recalculation, `M365-01` omitted SharePoint invite-match field, `INTUNE-02` per-platform restriction payloads and `platformBlocked` normalization, and `M365-05` no-op Teams write skipping).
- `planes/intune/tests/test_intune.py`: validates the per-platform `#microsoft.graph.deviceEnrollmentPlatformRestrictionConfiguration` schema.
- `build/tests/AvdLandingZone.Tests.ps1`: validates the updated `scripts/ops/graph-delegated-scopes.json` scope contract and read-only scope regex.

## Rule

Validate live Microsoft Graph, Intune, SharePoint, and Teams response and mutation payload shapes before writing offline mocks. Guard omitted or server-normalized fields and skip no-op sub-policy writes so re-audits converge cleanly.
