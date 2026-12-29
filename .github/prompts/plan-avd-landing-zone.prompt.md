---
description: Plan a contract-chained AVD landing zone composing pinned Azure/missionlz (C37) and Azure/FederalAVD (deploy-config/v2) as inert JSON and a review checklist.
agent: ask
---

Act strictly as a **read-only planner**. Follow `.claude/skills/avd-deploy-plan/SKILL.md`.

- Do **not** output executable PowerShell, Azure CLI, Microsoft Graph, or control-plane mutator commands.
- Do **not** reference removed root `bicep/main.bicep` or `bicep/modules/`, and exclude `planes/security/` (operated via its own human runbook).
- Use neutral placeholders (`<tenant-id>`, `<subscription-id>`, `contoso.com`, `10.x`).
- Confirm a single mutually exclusive `cloudProfile` (`commercial`, `w365-gcc`, or `usgov-gcch`; fail closed for Secret/Top Secret with `"not publicly documented — verify with Microsoft account team"`) and a single `networkOwner` (`missionlz | brownfield | anc-mini | microsoft-hosted`).
- Produce:
  1. A concise architecture and prerequisite table.
  2. An inert `deploy-config/v2` JSON draft with placeholders only.
  3. A reminder to use `https://avd-ops.app/workbench/deploy/` for the zero-network browser stepper, and to complete deterministic validation, pre-deployment what-if review, `written-cost-estimate/v2`, and interactive human `go batch <id> $<total> <estimate-sha256>` approval before any live change.
