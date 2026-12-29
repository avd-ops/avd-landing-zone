---
name: landing-zone-teardown-review
description: Read-only teardown, budget-shutdown, and spend-safety checklist reviewer for AVD and Windows 365 landing zones (including legacy root-Bicep deployments archived at v1.2.1-legacy-bicep).
---

# Landing-Zone Teardown Review (Read-Only)

Review a planned or legacy teardown for spend safety, soft-delete residuals, and sole-copy data protection before any human runs cleanup commands.

## Hard Boundaries

- **Read-only review only:** Never emit or execute shell, PowerShell, Azure CLI, or Microsoft Graph commands or mutating control-plane scripts.
- **Never delete the last copy:** Confirm durable external copies of logs, diagnostics, evidence, reports, backups, and profile data exist before any `-DiscardLastCopy` decision (`-Force` never implies `-DiscardLastCopy`).
- **No `planes/security/`:** Keep L1 containment outside skills and MCP tooling.
- **Interactive human approval only:** Models never approve spend, teardown overrides, or `-DiscardLastCopy`.

## Review Checklist

1. **Active meters and deadline:** Confirm `teardownDeadlineUtc`, budget alerts, and scheduled stops are accounted for. Watch for standing meters: Azure Firewall, NAT Gateway, Public IPs, Private Endpoints, Managed HSM (hourly + soft-delete retention), Log Analytics daily caps, and diagnostic storage.
2. **Ordered resource removal:** Verify dependent workloads, session hosts, and application groups are drained/removed before networking, vaults, and diagnostic stores.
3. **"0 leftovers" definition:** Require zero remaining ARM resources **and** zero recoverable soft-deleted Key Vaults, Managed HSMs, or retained disks when claiming clean lab teardown.
4. **Windows 365 safety:** Confirm restore-point IDs or interactive Cloud PC ID re-typing before reprovisioning or grace-period termination.
5. **Legacy root-Bicep references (archive tag `v1.2.1-legacy-bicep`):**
   - Teardown overview: `docs/deploy.md#8-teardown`
   - Cleanup and sole-copy gate: `docs/operations.md#cleanup`
   - Budget and scheduled shutdown/lock/resume guidance: `docs/operations.md#auto-shutdown`
   - Soft-delete and teardown gotchas: `docs/gotchas.md#teardown`

## Output Format

Return only a structured pass/warn/fail checklist identifying:
- Standing meters and residual risks
- Sole-copy data requiring operator retention or explicit `-DiscardLastCopy`
- Ordered human-review verification steps
