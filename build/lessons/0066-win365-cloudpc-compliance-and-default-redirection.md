# 0066. Windows 365 Cloud PC compliance targeting and secure-by-default redirection policies

- **Area:** `planes/intune`, Windows 365 Cloud PC compliance and redirection defaults
- **Found in / fixed by:** Live attended Windows 365 Enterprise Cloud PC Day-1 validation run

## What happened

Two live behaviors surfaced immediately after provisioning an Entra-joined Windows 365 Enterprise Cloud PC with `Deploy-AvdIntune.ps1 -DeployAssignmentFilters -IncludeWin365`:

1. The Cloud PC evaluated as `nonCompliant` under **Default Device Compliance Policy** even though Defender and Intune enrollment succeeded.
2. Clipboard redirection was blocked in both the browser web client and Windows App. Inside the Cloud PC, `HKLM\SOFTWARE\Policies\Microsoft\Windows NT\Terminal Services` contained `fDisableClip = 1`, `fDisableCdm = 1`, `fDisableCpm = 1`, and `fDisablePNPRedir = 1`.

## Why

1. `Deploy-AvdIntune.ps1` enables Intune's tenant-wide `secureByDefault = true` (*mark devices with no assigned compliance policy as non-compliant*), but only assigned `profiles/compliance/avd-session-host-compliance.json` to the AVD session-host dynamic group (`sessionHostsDynamicGroupId`), leaving `cloudPcDynamicGroupId` with zero assigned compliance policies. Additionally, Microsoft Learn documents that `bitLockerEnabled` and `secureBootEnabled` can report Not Compliant on Cloud PCs while `storageRequireEncryption` and TPM report Not applicable (`https://learn.microsoft.com/troubleshoot/windows-365/known-issues-enterprise#cloud-pc-reports-as-not-compliant-with-the-compliance-policy`).
2. Newly provisioned Windows 365 Cloud PCs apply secure-by-default redirection blocks (`fDisableClip`, `fDisableCdm`, `fDisableCpm`, `fDisablePNPRedir` set to `1`). Standard non-admin users (`localAdminEnabled = false`) cannot run `shutdown -r` inside the session to pick up MDM overrides and must restart via the Windows App / portal card menu or Intune `rebootNow`.

## Fix

- Added `planes/intune/profiles/win365/compliance-policy.json` enforcing `defenderEnabled: true` and `antivirusRequired: true` while setting `bitLockerEnabled: false`, `storageRequireEncryption: false`, and `secureBootEnabled: false`.
- Updated `planes/intune/scripts/Deploy-AvdIntune.ps1` (under `-IncludeWin365`) to deploy `win365/compliance-policy.json` idempotently (stripping `scheduledActionsForRule` on `PATCH`, per lesson 0065) and assign it to `cloudPcDynamicGroupId` (falling back to `$targetDeviceGroupId` if absent), attaching the `win365-cloudpc` assignment filter when `-DeployAssignmentFilters` is active.
- Hardened `planes/intune/scripts/validate.py` (`validate_win365_profile`) to reject Windows 365 compliance templates that enable `bitLockerEnabled`, `storageRequireEncryption`, or `secureBootEnabled`.
- Documented live redirection behavior: on Entra-joined Cloud PCs, Intune Settings Catalog `TS_CLIENT_CLIPBOARD = Disabled` (`device_vendor_msft_policy_config_admx_terminalserver_ts_client_clipboard_0`) overrides `fDisableClip = 1` cleanly after Intune sync and a portal/Graph restart.

## Guard

- `planes/intune/tests/test_intune.py`: `test_win365_compliance_policy_rejects_cloudpc_incompatible_settings` verifies `validate_win365_profile` rejects `bitLockerEnabled`, `storageRequireEncryption`, or `secureBootEnabled` set to `true` and accepts the shipped template; `test_deploy_with_assignment_filters_and_win365` verifies `15` resources including `compliance-policy.json` assigned to `cloudPcDynamicGroupId`.
- `planes/intune/tests/Deploy-AvdIntune.Tests.ps1`: asserts `win365/compliance-policy.json` deploys to `cloudPcDynamicGroupId` with the `win365-cloudpc` include filter and strips `scheduledActionsForRule` on `PATCH`.

## Rule

Whenever enabling `secureByDefault = true` with `-IncludeWin365`, assign a Cloud PC-safe compliance policy (without guest BitLocker, `storageRequireEncryption`, or Secure Boot requirements) to `cloudPcDynamicGroupId`, and explicitly allow clipboard redirection via Intune Settings Catalog when operators expect copy/paste on newly provisioned Cloud PCs.
