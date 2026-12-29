# Review instructions for this repository

Active AI-assisted AVD and Windows 365 landing-zone front door (ADR 0078): non-Azure `planes/` overlays, read-only `.claude/skills/` and `.github/prompts/`, remaining non-competing templates (`bicep/images/`, `bicep/bootstrap/`, `bicep/portal/`), PowerShell ops utilities (`scripts/ops/`), and a static `no-referrer` portal retirement notice (`site/portal/index.html`). Community research project. Use at your own risk. No warranty. Full rules: `CLAUDE.md`; lessons: `build/lessons/`; decisions: `build/decisions/`.

You are an advisory reviewer. Never approve, and never say a change is safe to merge. Report only what the diff introduces. Mark each finding **Important** (a bug or a broken rule below) or **Nit**, and say what fails, when, and the fix.

## Check every PR for

1. **Read-only agent skills/prompts:** `.claude/skills/` and `.github/prompts/` must not reference `Invoke-*`, `az deployment`, `Connect-MgGraph`, or `planes/` mutators (`scripts/ci/check_skill_safety.py`). `planes/security/` stays out of skills and MCP tooling.
2. **ADR 0066 `superseded_paths`:** Never modify `bicep/recorder/*.bicep`, `scripts/automation/Invoke-AvdSandboxDeadline.ps1`, `scripts/automation/Invoke-AvdDetachedGuardStop.ps1`, `scripts/ops/*Sandbox*.ps1`, `*Detached*.ps1`, `*Spend*.ps1`, `AvdSandboxBatch.psm1`, `AvdSpend.psm1`, `Initialize-AvdRunStore.ps1`, `AvdRunRecorder.psm1`, `scripts/deploy/*Sandbox*.ps1`, `scripts/runner/**`, or `infra/guard/**` without owner-approved override.
3. **No competing root Bicep:** Do not reintroduce root `bicep/main.bicep`, `bicep/modules/`, or competing AVD spoke/hub templates.
4. **Static portal notice:** `site/portal/index.html` must keep `<meta name="referrer" content="no-referrer">`, link to `https://avd-ops.app/workbench/deploy/`, and contain zero JS/meta auto-redirects or query/hash forwarding.
5. **Host scripts run in Windows PowerShell 5.1.** No PowerShell 7-only syntax (`??`, `?.`, ternary, `-Parallel`, `ConvertFrom-Json -AsHashtable`) in `scripts/sessionhost/`, `scripts/ops/host/`, `scripts/image/`, or `scripts/automation/`. (lesson 0011)
6. **Optional env vars in `.bicepparam` need an `empty(...)` guard.** (0004)
7. **Count ARM properties with `@($x | Where-Object { $_ }).Count`**, never `@($x).Count`. (0021)
8. **Loops over remote calls must end on an error, an empty page, or a page limit.** (0008)
9. **Emit items, not one array object.** Assign before piping `Get-AvdCheckResult`. (0009)
10. **Never `| Out-Null` `Connect-MgGraph`.** Verify a Graph sign-in with a real request. Identify the Azure user with `Get-AzADUser -SignedIn`. (0007)
11. **Diagnose first:** when an external API call fails, report the step, HTTP status, error code, and body. (0012)
12. **Prefer REST (`Invoke-AvdArm`, `Invoke-AvdGraph`) where a cmdlet reshapes output or blocks.** (decision 0002)
13. **New GUIDs in `bicep/`, `parameters/`, or `scripts/` go into `PUBLIC_IDS` in `scripts/ops/redact-core.cjs`.** New private values need a redaction pattern and a test in `build/tests/portal/report.test.mjs`. (decision 0008)
14. **The offline mock (`build/tests/offline/AzMock.psm1`) must not be more permissive than Azure.** (0020, 0021)
15. **A fix for a real-run failure needs a guard and a lesson.** (decision 0006)
16. **Never make operators remember secrets.** No secrets in the repo, parameter files, logs, or output. (0002)
17. **Well-Architected findings are warnings, never failures.** (decision 0009)
18. **American English** in docs, script output, and comments (`build/tests/portal/spelling.test.mjs`). New entry-point scripts and templates keep the one-line notice.
19. **Stay in the AVD lane.** No Terraform, Packer, or other HCL (`lanes.yml`).
20. **KB capture points to `avd-ops/avd-ops` (`docs/knowledge/`)** (`avd-second-brain` is archived).
