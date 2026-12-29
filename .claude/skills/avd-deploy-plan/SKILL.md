---
name: avd-deploy-plan
description: Read-only planner for contract-chained AVD landing-zone deployments composing pinned Azure/missionlz (Hub/C37) and Azure/FederalAVD (Spoke/deploy-config/v2). Produces inert JSON drafts and operator checklists only.
---

# AVD Deploy Plan (Read-Only)

Draft a sanitized, schema-aligned deployment plan and inert JSON contract snippets for Azure Virtual Desktop (AVD) over pinned upstream deployers.

## Hard Boundaries

- **Read-only planning only:** Never emit or execute shell, PowerShell, Azure CLI, or Microsoft Graph deployment or mutation commands.
- **No `planes/security/`:** Deterministic L1 containment (ADR 0047) stays outside skills and MCP tooling; point operators to `planes/security/README.md` for its separate human runbook.
- **No competing root Bicep:** Do not reference removed root `bicep/main.bicep` or `bicep/modules/`. Compose pinned `Azure/missionlz` (Hub, emits `C37`) and `Azure/FederalAVD` (Spoke, consumes `deploy-config/v2` + `C37`, emits `federalavd-handoff/v1`).
- **No secrets, IDs, or tenant data:** Use neutral placeholders (`<tenant-id>`, `<subscription-id>`, `contoso.com`, `10.x`). Never request secrets or tokens in chat.
- **No autonomous spend:** Every live run requires deterministic validation, pre-deployment what-if review, `written-cost-estimate/v2` (separating 744 hrs/mo spend ceiling from 730 hrs/mo annualized comparison), and interactive human `go batch <id> $<total> <estimate-sha256>` approval.

## Required Decisions to Collect

1. **Cloud profile (mutually exclusive, fail closed):**
   - `commercial` — ARM `AzureCloud`, Entra `login.microsoftonline.com`, Graph `graph.microsoft.com`.
   - `w365-gcc` — explicit dual pin: Commercial Entra/Graph paired with `AzureUSGovernment` ARM only for ANC/gov-cloud data boundary (or `AzureCloud` for FedRAMP IL2 Enterprise/Flex).
   - `usgov-gcch` — strict `AzureUSGovernment`, Entra `login.microsoftonline.us`, Graph `graph.microsoft.us`.
   - Secret / Top Secret — fail closed with `"not publicly documented — verify with Microsoft account team"`.
2. **Network ownership mutex (`networkOwner`):** Choose exactly one value:
   - `missionlz` — hub VNet, Azure Firewall, DNS Proxy, and central Private DNS zones via `C37`.
   - `brownfield` — existing operator-owned hub VNet supplying `C37` binding values.
   - `anc-mini` — minimal Windows 365 ANC spoke template (`planes/networking/` allowed only here, with explicit outbound NAT Gateway or Firewall).
   - `microsoft-hosted` — Windows 365 Microsoft-hosted network only (forbids ANC bindings and `planes/networking/`).
3. **Workload profile:** Pool type (`pooled` or `personal`), session-host sizing, region, and explicit `deployDefender` choice for non-lab profiles (never default non-lab profiles to `deployDefender: false`).
4. **Pricing freshness:** Confirm pricing snapshot age is within 30 days (`snapshotWarnDays`); mark stale estimates ineligible for go-batch approval.

## Output Format

Return only:
1. A short summary table of the chosen `cloudProfile`, `networkOwner`, upstream layers (`Azure/missionlz`, `Azure/FederalAVD`, shared `planes/`), and open prerequisites.
2. An **inert JSON** contract skeleton (`deploy-config/v2` placeholders; no ARM `reference.keyVault`, no `$schema` expressions, no `secureString` values).
3. A pointer to the sole hosted zero-network browser stepper: `https://avd-ops.app/workbench/deploy/`.
4. Explicit reminders for human-executed preflight, what-if review, cost estimate digest confirmation, and ordered teardown.
