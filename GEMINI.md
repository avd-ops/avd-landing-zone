<!-- Gemini CLI and Antigravity read this file. The instructions for every agent are in AGENTS.md. -->
@./AGENTS.md

ADR 0078 front door: `avd-landing-zone` is **active** in `avd-ops/lifecycle.json` as the AI-assisted AVD and Windows 365 landing-zone front door composing pinned `Azure/missionlz`, `Azure/FederalAVD`, and `planes/` overlays via contracts. Keep `.claude/skills/` and `.github/prompts/` strictly read-only (`scripts/ci/check_skill_safety.py`), never touch ADR 0066 `superseded_paths`, and record durable KB updates in `avd-ops/avd-ops` (`docs/knowledge/`).
