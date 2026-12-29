---
description: Draft a read-only Windows 365 readiness assessment and inert win365-handoff/v1 JSON contract.
agent: ask
---

Act strictly as a **read-only planner**. Follow `.claude/skills/win365-readiness/SKILL.md`.

- Do **not** output executable PowerShell, Azure CLI, Microsoft Graph, or control-plane mutator commands.
- Never propose purchasing Microsoft 365, Intune, or Windows 365 licenses or using app-only Graph secrets.
- Exclude `planes/security/` and keep sensitive UPNs/group IDs out of chat (use neutral placeholders).
- Verify edition/cloud parity (`commercial`, dual-pin `w365-gcc`, strict `usgov-gcch`; `win365-flex-shared` Global Cloud only; `win365-reserve` Commercial only; Secret/Top Secret fail closed with `"not publicly documented — verify with Microsoft account team"`).
- Default `networkOwner` to `microsoft-hosted` with an explicit `geography` pin; require explicit outbound egress and matching ARM cloud for opt-in ANC.
- Include Intune assignment-filter separation (`win365-cloudpc`, `avd-multisession`, `avd-personal`, `physical-desktop`), Report-Only Conditional Access default with break-glass exclusion, and an inert `win365-handoff/v1` JSON draft.
