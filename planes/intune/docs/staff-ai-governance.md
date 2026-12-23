# Staff AI Governance Policy Pack (Opt-In, Plane B)

> Community research project. Use at your own risk. No warranty. Personal project, not for production, provided "as is", and not affiliated with, endorsed by, or supported by the author's employer, Liquidware, ServiceNow, or Microsoft.

This guide covers the two optional, off-by-default Microsoft Intune Settings Catalog profiles implementing Plane B of `avd-ops` Decision 0057 (staff AI governance on Windows 11 Enterprise multi-session AVD hosts):

1. `profiles/settings-catalog/avd-staff-ai-edge-lockdown.json`
2. `profiles/settings-catalog/avd-staff-ai-tenant-restrictions-v2.json`

Both profiles target `avd-multisession` assignment filters only (never `physical-desktop`) and are excluded from default `Deploy-AvdIntune.ps1` runs unless `-IncludeStaffAiGovernance` is passed.

## Opt-in deployment

```powershell
./scripts/Deploy-AvdIntune.ps1 `
    -EntraManifestPath ./entra-manifest.json `
    -DeployAssignmentFilters `
    -IncludeStaffAiGovernance `
    -DryRun
```

Review the generated `intune-manifest.json` and `intune-run-manifest.json` before removing `-DryRun`.

## Required placeholder replacements before live rollout

Replace these neutral placeholders in a private copy (or tenant override) before assigning to a pilot host pool:

| File | Setting | Placeholder | Replace with |
|---|---|---|---|
| `avd-staff-ai-edge-lockdown.json` | `RestrictSigninToPattern` | `.*@contoso\.com$` | Regex matching your verified Entra domain(s), with literal dots escaped and end anchored |
| `avd-staff-ai-tenant-restrictions-v2.json` | `payloadtenantid` | `<tenant-id>` | Your home Entra directory (tenant) ID |
| `avd-staff-ai-tenant-restrictions-v2.json` | `payloadpolicyid` | `<policy-id>` | Your Entra cross-tenant access policy ID configured to block the consumer MSA tenant |

Do **not** commit real tenant IDs, policy IDs, or private domains to a public repository.

## Critical prerequisite warnings

### 1. Tenant Restrictions v2 (TRv2) firewall protection

Per Microsoft Learn (`Policy CSP - TenantRestrictions`, checked 2026-12-22): **do not enable TRv2 firewall protection unless an App Control for Business policy that tags applications is already deployed to target devices.** Enabling firewall protection without app tagging prevents all applications from reaching Microsoft endpoints. These templates explicitly set `device_vendor_msft_policy_config_tenantrestrictions_configuretenantrestrictions_enforcefirewall` to `_0` (off) and configure the structured `payloadtenantid` and `payloadpolicyid` Settings Catalog child settings verified live against Microsoft Graph (`2026-12-23`).

### 1a. Live Graph Settings Catalog schema notes (verified `2026-12-23`)

- **`DnsOverHttpsMode` (`avd-staff-ai-edge-lockdown.json`):** Lives under `microsoft_edgev83diff~policy~microsoft_edge_dnsoverhttpsmode` (not `microsoft_edge~policy~...`) and uses a `ChoiceSettingInstance` child (`..._dnsoverhttpsmode_off`).
- **Tenant Restrictions v2 (`avd-staff-ai-tenant-restrictions-v2.json`):** Selecting `configuretenantrestrictions_1` requires all 7 dependent child setting instances in Microsoft Graph (`payloadcloudid`, `payloadtenantid`, `payloadpolicyid`, `enforcefirewall`, `payloadhostnamesid`, `payloadsubdomainsupportedhostnamesid`, `payloadiprangesid`; all carry `minDeviceOccurrence: 1`). Leave the optional cloud/hostname/IP fields empty (`""` / `[]`) per Microsoft Learn guidance unless your environment needs custom endpoints.
- **Clipboard & Screen Capture Protection:** Built-in Intune Settings Catalog enforces `device_vendor_msft_policy_config_admx_terminalserver_ts_client_clipboard` (`_1`, full clipboard disable). AVD-specific `fEnableScreenCaptureProtection = 1` and directional clipboard (`SCClipLevel = 0`, server-to-client disabled) are not exposed under those names in the built-in Settings Catalog DB; deploy them by importing `terminalserver-avd.admx` into Intune Administrative Templates, GPO, Custom OMA-URI, or golden image registry policy (`HKLM\SOFTWARE\Policies\Microsoft\Windows NT\Terminal Services`).

### 2. Audit-first App Control for Business (WDAC) allowlist for AVD SxS

Windows TRv2 protects Windows and Microsoft Edge; it does not cover Chrome, Firefox, or `.NET` tools such as PowerShell. When restricting unmanaged browsers and unauthorized CLI runtimes on AVD session hosts:

1. Deploy App Control for Business (WDAC) or AppLocker in **`Audit` mode first** (minimum 1-2 weeks on a pilot host pool).
2. Allowlist Intune, FSLogix, and AVD management scripts.
3. Explicitly allowlist the AVD SxS Network Stack binaries under `C:\Program Files\Microsoft RDInfra`:
   - `rdpinit.exe`
   - `rdpshell.exe`
   - `rdpstartup.exe`
   - `rdpstartuplauncher.exe`
   - `rdpvchost.exe`
   - `rdpclipcdv.exe`
   - `rdpinputcdv.exe`

Blocking these binaries breaks clipboard redirection and window resizing after SxS updates.

### 3. Screen Capture Protection and Teams VDI 2.0

Verify Microsoft Teams VDI 2.0 (SlimCore / WebRTC) screen-sharing behavior in a pilot pool after enabling `fEnableScreenCaptureProtection = 1` so authorized screen shares do not render black.

## Edge policy conflict warning

Per Microsoft Learn (`Step 5: Settings Catalog for Microsoft Edge for Business`), never deploy both Edge Settings Catalog policies and Edge App Configuration Policies (or the Endpoint Security Microsoft Edge Security Baseline) to the same target devices.

## Sovereign cloud guidance

- **Commercial:** Primary target (`Microsoft 365 Copilot / Copilot Chat` with EDP).
- **GCC / GCC High:** Verify per-cloud Intune Settings Catalog, TRv2, and Edge DLP feature parity before live rollout. Usage-based PAYG Copilot billing is unsupported in GCC and GCC High.
- **DoD / USSEC / USNat:** Do not assume commercial cloud endpoints or policy availability; follow local baseline and `Azure/FederalAVD` Template Spec guidance.

## Upstream references (Microsoft Learn)

- `https://learn.microsoft.com/windows/client-management/mdm/policy-csp-tenantrestrictions`
- `https://learn.microsoft.com/entra/external-id/tenant-restrictions-v2`
- `https://learn.microsoft.com/deployedge/microsoft-edge-policies/browsersignin`
- `https://learn.microsoft.com/deployedge/microsoft-edge-policies/restrictsignintopattern`
- `https://learn.microsoft.com/deployedge/microsoft-edge-policies/dnsoverhttpsmode`
- `https://learn.microsoft.com/deployedge/microsoft-edge-policies/urlblocklist`
- `https://learn.microsoft.com/troubleshoot/azure/virtual-desktop/troubleshoot-device-redirections#clipboard-and-window-resizing-issues-after-sxs-network-stack-update`
- `https://learn.microsoft.com/azure/virtual-desktop/screen-capture-protection`
- `https://learn.microsoft.com/azure/virtual-desktop/clipboard-transfer-direction-data-types`
