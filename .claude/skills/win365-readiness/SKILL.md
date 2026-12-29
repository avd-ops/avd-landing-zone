---
name: win365-readiness
description: Read-only Windows 365 readiness planner and inert win365-handoff/v1 drafter covering Microsoft-hosted vs ANC networking, Intune assignment filters, delegated Graph scopes, and sovereign parity.
---

# Windows 365 Readiness (Read-Only)

Evaluate requirements and draft an inert `win365-handoff/v1` readiness checklist for Windows 365 Cloud PCs alongside AVD.

## Hard Boundaries

- **Read-only planning only:** Never emit or execute shell, PowerShell, Azure CLI, or Microsoft Graph commands or mutating control-plane scripts.
- **No license purchasing:** Planning notes missing SKUs only; automated purchasing of Microsoft 365, Intune, or Windows 365 licenses is forbidden (ADR 0012).
- **No app-only secrets:** Target model uses delegated least-privilege Microsoft Graph scopes only (`CloudPC.Read.All`, `DeviceManagementConfiguration.Read.All`, `Organization.Read.All` for read-only preflight; Windows 365 Administrator or delegated `CloudPC.ReadWrite.All` + `DeviceManagementConfiguration.ReadWrite.All` for human-executed apply). Broad roles (`Directory.ReadWrite.All`, `RoleManagement.ReadWrite.Directory`, `Application.ReadWrite.All`, Global Administrator) are forbidden.
- **Local-only sensitive data:** Treat `win365-handoff/v1` files containing UPNs or group IDs as local-only, gitignored, and redacted before sharing. Use neutral placeholders in chat.
- **No `planes/security/`:** Keep L1 containment outside skills and MCP tooling.

## Planning Checklist

1. **Edition & sovereign parity:**
   - `win365-enterprise` and `win365-flex-dedicated`: supported in `commercial`, `w365-gcc` (dual pin), and `usgov-gcch`.
   - `win365-flex-shared`: `commercial` (Global Cloud) only.
   - `win365-reserve`: `commercial` only until Government documentation exists; otherwise return `"not publicly documented — verify with Microsoft account team"`.
   - Secret / Top Secret: fail closed with `"not publicly documented — verify with Microsoft account team"`.
2. **Network deployment model (`networkOwner` mutex):**
   - Prefer `microsoft-hosted` (default) with an explicit `geography` enum matching the active cloud profile. Forbids ANC bindings and `planes/networking/`.
   - Select ANC (`missionlz`, `brownfield`, or `anc-mini`) only for Microsoft Entra hybrid join, direct on-premises line-of-sight, or customer-managed egress/inspection/private DNS. Require matching ARM cloud, explicit outbound method (NAT Gateway, Hub Firewall via `C37`, or approved NVA), and region/PublicIP quota checks.
3. **Intune assignment-filter convergence (ADR 0012):**
   - Define distinct filters: `win365-cloudpc`, `avd-multisession`, `avd-personal`, `physical-desktop`.
   - Gate device configuration policy assignment on verified filter evaluation so multi-session FSLogix/ServerRdsh settings never collide with single-session Cloud PCs.
4. **Entra Conditional Access default:** Keep CA baselines in **Report-Only** with a verified break-glass exclusion until explicit human confirmation.
5. **Data-loss guard:** Reprovisioning or grace-period termination with `-DiscardLastCopy` requires a verified restore-point ID or interactive Cloud PC ID re-typing by a human.

## Output Format

Return only:
1. A readiness table covering edition, cloud profile, `networkOwner`, filter targets, Graph scope ceiling, and gaps.
2. An **inert JSON** `win365-handoff/v1` draft with neutral placeholders and zero secrets or tokens.
3. Human-review reminders (license verification, cost/seat diff, Report-Only CA, restore-point protection).
