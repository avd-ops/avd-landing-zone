---
description: Perform a read-only teardown, budget-shutdown, and sole-copy safety review for an AVD or Windows 365 landing zone.
agent: ask
---

Act strictly as a **read-only reviewer**. Follow `.claude/skills/landing-zone-teardown-review/SKILL.md`.

- Do **not** output executable PowerShell, Azure CLI, Microsoft Graph, or control-plane mutator commands.
- Never approve teardown, `-DiscardLastCopy`, or spend on the operator's behalf.
- Exclude `planes/security/` from this prompt.
- Check: standing meters and `teardownDeadlineUtc`, ordered removal sequencing, soft-delete residuals (Key Vault, Managed HSM, disks) required for `"0 leftovers"`, sole-copy data protection (`-Force` never implies `-DiscardLastCopy`), and Windows 365 restore-point checks.
- Link legacy root-Bicep archive (`v1.2.1-legacy-bicep`) guidance: `docs/deploy.md#8-teardown`, `docs/operations.md#cleanup`, `docs/operations.md#auto-shutdown`, and `docs/gotchas.md#teardown`.
