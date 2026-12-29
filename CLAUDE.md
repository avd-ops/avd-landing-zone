@AGENTS.md

> **ACTIVE FRONT DOOR (ADR 0078 / ADR 0066):** `avd-landing-zone` is **active** in `avd-ops/lifecycle.json` as the AI-assisted AVD and Windows 365 landing-zone front door composing pinned `Azure/missionlz` (`C37`), `Azure/FederalAVD` (`deploy-config/v2`), and `planes/` overlays via contracts. Legacy root `bicep/main.bicep`, `bicep/modules/`, `bicep/demo/main.bicep`, root `parameters/{dev,lab,prod,test}.bicepparam`, and the legacy `site/portal/` wizard are retired (archive tag `v1.2.1-legacy-bicep`). Legacy sandbox, detached, and spend scripts (`scripts/automation/`, `scripts/ops/*Sandbox*`, `*Detached*`, `*Spend*`, `bicep/recorder/`) remain superseded by `avd-benchmark` (`scripts/runner/` and `infra/guard/`) per **ADR 0066** and blocked by `check_hygiene.py --check-lifecycle` Rule B.

# CLAUDE.md

AI-assisted AVD and Windows 365 landing-zone orchestration front door: non-Azure `planes/` overlays (`entra`, `intune`, `m365`, `networking`, `platform`, `power-platform`, `security`), read-only agent skills/prompts (`.claude/skills/`, `.github/prompts/`), remaining non-competing templates (`bicep/images/`, `bicep/bootstrap/`, `bicep/portal/`), and PowerShell ops utilities (`scripts/ops/`).

## Read first
- `build/lessons/README.md`: what real runs taught. **Read the lesson for the area you're changing.** The SessionStart hook prints the index.
- `build/decisions/README.md`: why things are the way they are.
- `docs/operations.md`, `docs/deploy.md`: legacy deployment, teardown, and budget-shutdown guidance.
- `avd-ops` [ADR 0078](https://github.com/avd-ops/avd-ops/blob/main/docs/knowledge/decisions/0078-reframe-avd-landing-zone-as-ai-assisted-avd-win365-front-door.md) and [Reframe Spec](https://github.com/avd-ops/avd-ops/blob/main/docs/avd-landing-zone-reframe-spec.md).

## Validate before pushing
CI (`.github/workflows/validate.yml`, `hygiene.yml`, `planes.yml`) runs these; run the relevant ones locally first:

```bash
bicep lint bicep/images/main.bicep && bicep lint bicep/images/build.bicep
python3 scripts/ci/check_skill_safety.py
python3 -m unittest discover -s build/tests/ci -v
pwsh -c "Invoke-ScriptAnalyzer -Path scripts -Recurse -Settings ./PSScriptAnalyzerSettings.psd1 -EnableExit"
# plus the compatibility passes in validate.yml: build/analyzer/Portable.psd1 (scripts/ops) and WindowsPowerShell.psd1 (in-Azure scripts)
pwsh -c "Invoke-Pester -Path ./build/tests -CI"            # unit tests, offline scenarios, remaining template guards
shellcheck scripts/deploy/deploy.sh .claude/hooks/session-start.sh .githooks/pre-commit
gitleaks git --redact .                                    # secret scan, as the secret-scan workflow runs it
node --test "build/tests/portal/*.test.mjs" "build/tests/workflows/*.test.mjs"
```

## Rules (each came from a real failure; see the lesson)
- **Read-only agent skills and prompts:** `.claude/skills/` and `.github/prompts/` emit inert JSON or checklists only. Never add `Invoke-*`, `az deployment`, `Connect-MgGraph`, or `planes/` mutator references there (`scripts/ci/check_skill_safety.py` enforces this in CI). Exclude `planes/security/` L1 containment from skills and MCP tooling.
- **No competing root Bicep:** Do not reintroduce root `bicep/main.bicep`, `bicep/modules/`, or competing AVD spoke/hub templates. Compose pinned `Azure/missionlz` and `Azure/FederalAVD` via contracts; keep `planes/networking/` limited to `networkOwner: anc-mini`.
- **Single hosted browser UI:** `https://avd-ops.app/workbench/deploy/` is the sole hosted browser deployment UI. Keep `site/portal/index.html` as a static `no-referrer` link-only notice with zero JS/meta auto-redirect or query/hash forwarding.
- **Shared redaction core:** `scripts/ops/redact-core.cjs` (moved from retired `site/portal/report.js`) powers `scripts/ops/redact.mjs`. New GUIDs in remaining `bicep/`, `parameters/`, or `scripts/` go into `PUBLIC_IDS` in `scripts/ops/redact-core.cjs`; new private values get a redaction pattern and a line in `build/tests/portal/fixtures/pii-sample.txt`.
- **Real runs are the source of truth.** When one fails for a reason tests didn't catch: fix it, add a guard (Pester test, `build/tests/offline` scenario, template test, or preflight check), and write a lesson. Use `.claude/skills/retro/SKILL.md`. (decision 0006)
- **Diagnose before guessing.** When an external API fails, the first change reports everything it returned: step, HTTP status, error code, body, relevant headers. (lesson 0012)
- **Prefer REST where a cmdlet reshapes or blocks.** Use `Invoke-AvdArm` / `Invoke-AvdGraph`; check cmdlet output shapes and parameter sets against the docs. (0005, 0006, 0014, decision 0002)
- **Anything slow prints a line before it starts; "Fixed" means done.** (0006)
- **Loops over remote calls must end on error or empty results.** (0008)
- **Emit items, not a single array object; assign before piping `Get-AvdCheckResult`.** (0009)
- **Never `| Out-Null` `Connect-MgGraph`; verify a Graph sign-in with a real request; identify the Azure user with `Get-AzADUser -SignedIn`.** (0007)
- **Host scripts (`scripts/ops/host`, `scripts/sessionhost`) run in Windows PowerShell 5.1.** No PowerShell 7-only syntax; capture error bodies from the response stream. (0011)
- **PSScriptAnalyzer:** approved verbs (`Get-` for functions that only build data), singular nouns. (0016)
- **Optional env vars in `.bicepparam`:** guard with `empty(...)`, because the default argument doesn't cover set-but-empty. (0004)
- **Never make operators remember secrets.** (0002)
- **When the offline mock disagrees with a real run, fix the mock and add the case.** `build/tests/offline/AzMock.psm1` must not be more permissive than Azure. (0020, 0021)
- **Count ARM properties with `@($x | Where-Object { $_ }).Count`, never `@($x).Count`.** (0021)
- **Well-Architected findings (`-WellArchitected`) are warnings, never failures.** (decision 0009)
- **Target-state manifests (contract C14) are read, never trusted:** `scripts/ops/ConvertFrom-AvdTargetState.ps1` refuses whatever `contracts/target-state-capabilities.json` doesn't list. Contract files in `contracts/` are byte-identical copies at the commits in `contracts/PINS.json`.
- **Auto shutdown (`scripts/automation/Invoke-AvdPowerAction.ps1`) is an Automation runbook: Windows PowerShell 5.1, no modules, ARM REST with the managed identity's token.** (decision 0011)
- **Never delete the last copy** (`avd-ops` policy). A step that deletes data checks that a durable copy exists outside what it deletes, or requires `-DiscardLastCopy` (which `-Force` never implies).
- **Never leave the meter running** (`avd-ops` policy). Anything that bills by time is removed, stopped, or scheduled off at the end of a run unless the operator opts in with an expiry.
- **ADR 0066 `superseded_paths`:** Never modify files matching `avd-ops/lifecycle.json` `superseded_paths` without an explicit owner-approved `Superseded-Path-Override:` reason.
- **Community research project. Use at your own risk. No warranty.** The MIT `LICENSE`, the README warning, the static portal notice footer, and the one-line notice at the top of entry-point code stay in place (`build/tests/portal/disclaimer.test.mjs`).
- **American English** in docs, script output, and comments (`build/tests/portal/spelling.test.mjs`).
- **Stay in the AVD lane** (`docs/out-of-scope.md`). No Terraform, Packer, or other HCL (`lanes.yml`).

## Git and PRs
- Work on a designated branch; open PRs only when asked.
- **Knowledge capture and handoffs** ([AGENTS.md](AGENTS.md)): a PR that changes code carries `KB: <link>` to [`avd-ops/avd-ops` `docs/knowledge/`](https://github.com/avd-ops/avd-ops/tree/main/docs/knowledge), or a `No KB entry: <reason>` line (`no-kb` label optional; `kb-capture` check, Stop hook). Before starting work, check open `handoff` issues (`python3 scripts/kb/handoffs.py session-start`).
- **Before resetting the branch to `origin/master`, check that no open PR still needs it:** `git merge-base --is-ancestor origin/<branch> origin/master` must succeed. (0017)
