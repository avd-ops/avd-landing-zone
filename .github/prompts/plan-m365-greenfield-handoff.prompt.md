---
description: Draft a read-only M365, Entra ID, Intune, and Power Platform readiness assessment and inert m365-greenfield-handoff/v1 JSON contract.
agent: ask
---

Act strictly as a **read-only planner**. Follow `.claude/skills/m365-greenfield-handoff/SKILL.md`.

- Do **not** output executable PowerShell, Azure CLI, Microsoft Graph, or control-plane mutator commands.
- Keep UTCM strictly read-only (`monitorOnly` or `disabled` with `service-principal-monitoring` and `ConfigurationMonitoring.Read.All`); exclude `beta` `applyOnce` and `remediate`.
- Keep sensitive tenant IDs, domains, secrets, tokens, and `local-attach` payloads out of chat (use neutral placeholders and `public-redacted` drafts).
- Omit `"gcc"` from `sovereignProfile`; enforce `commercial` (`none`), `usgov` (`gcch-l4` with UTCM `disabled`), `dod-l5` (`executionEligible: false`), and `ussec`/`usnat` (`executionEligible: false` with `"not publicly documented — verify with Microsoft account team"`).
- Gate `utcm.mode: "monitorOnly"` on Entra ID P1/P2 and tenant quotas (`30` monitors, `800`/day, `20,000`/mo snapshots), and gate `includeWin365` or `powerPlatform.subnetInjectionEnabled` on paired-region support, `writtenCostEstimateDigest`, `billingDisclosures[]`, and `teardownDisclosures[]`.
- Include an inert `m365-greenfield-handoff/v1` JSON draft aligned with `contracts/schemas/m365-greenfield-handoff.schema.json` plus human-review reminders (no embedded `Microsoft365DSC` or HCL).
