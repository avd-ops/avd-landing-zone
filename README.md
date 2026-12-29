# AVD and Windows 365 Landing Zone Front Door

Part of [avd-ops](https://avd-ops.dev/), the open toolkit for Azure Virtual Desktop.

An **active AI-assisted orchestration front door** for deploying a complete, contract-chained Azure Virtual Desktop (AVD) and Windows 365 landing zone over pinned upstream deployers ([`Azure/missionlz`](https://github.com/Azure/missionlz) and [`Azure/FederalAVD`](https://github.com/Azure/FederalAVD)) and non-Azure `planes/` overlays.

> [!WARNING]
> **Community research project. Use at your own risk. No warranty.**
>
> - Built on my own time for research and learning. Not affiliated with, endorsed by or supported by my employer or Microsoft.
> - Don't run any of it in production or against tenants that matter. Test in a dedicated lab subscription and tenant first.
> - Provided "as is", without warranty of any kind, under the [MIT License](LICENSE). You use it at your own risk and own the Azure charges it incurs.
> - **Contributions and forks are welcome and encouraged.** See [Contributing](#contributing).

> [!IMPORTANT]
> **Active orchestration front door under [ADR 0078](https://github.com/avd-ops/avd-ops/blob/main/docs/knowledge/decisions/0078-reframe-avd-landing-zone-as-ai-assisted-avd-win365-front-door.md).** Legacy root `bicep/main.bicep`, `bicep/modules/`, root `parameters/*.bicepparam`, and the legacy `site/portal/` wizard have been retired from `master` (preserved in the annotated archive tag `v1.2.1-legacy-bicep`). Sandbox runner and measurement fleet orchestration (`scripts/runner/` and `infra/guard/`) remain superseded by [`avd-benchmark`](https://github.com/avd-ops/avd-benchmark) per [ADR 0066](https://github.com/avd-ops/avd-ops/blob/main/docs/knowledge/decisions/0066-avd-benchmark-sandbox-runner-and-fleet-kit.md).

## How it connects

| Direction | Repo | Relationship |
|---|---|---|
| Front door & KB | [avd-ops](https://github.com/avd-ops/avd-ops#readme) | Website, centralized KB (`docs/knowledge/`), reusable CI, retail pricing snapshots, and hosted [deploy stepper](https://avd-ops.app/workbench/deploy/) |
| Platform / Hub (upstream) | [Azure/missionlz](https://github.com/Azure/missionlz) | Pinned SCCA-aligned Hub VNet, Azure Firewall, DNS Proxy, and central Private DNS (`C37`) |
| AVD Spoke (upstream) | [Azure/FederalAVD](https://github.com/Azure/FederalAVD) | Pinned subscription-scoped AVD spoke deployer (`deploy-config/v2` + `federalavd-handoff/v1`) |
| Standards & schemas | [avd-assess](https://github.com/avd-ops/avd-assess#readme) | Zero-Azure standards library and canonical schemas (`C19`, `C37`, `deploy-config/v2`, `win365-handoff/v1`, `avd-pricing-catalog/v1`) |
| Read-only discovery | [avd-current-state](https://github.com/avd-ops/avd-current-state#readme) | Read-only estate collector, validator, drift engine, and `C11`/`C21` producer |
| Benchmark & runner | [avd-benchmark](https://github.com/avd-ops/avd-benchmark#readme) | Benchmark harness, two-tier sandbox runner (`scripts/runner/`), and fleet kit (`infra/guard/`, ADR 0066) |
| Workbench & automation | [avd-swarm](https://github.com/avd-ops/avd-swarm#readme) | Hosted/local AVD Workbench, triage, and L0–L3 governed automation |
| Partner tier (dormant) | [avd-liquidware](https://github.com/avd-ops/avd-liquidware#readme) | Dormant optional Liquidware partner tier |
| Archived references | [avd-hcl](https://github.com/avd-ops/avd-hcl#readme), [avd-second-brain](https://github.com/avd-ops/avd-second-brain#readme) | Archived read-only historical references |

## Architecture at a glance

This repository does **not** ship a competing enterprise AVD hub or session-host Bicep template. It composes pinned upstream deployers and shared control planes through digest-pinned JSON contracts:

| Layer | Responsibility | Owner / Source |
|---|---|---|
| **Layer 0** | Deterministic intake, rightsizing, pricing snapshots, and target placement | `avd-assess` schemas + `avd-ops` snapshot bytes |
| **Layer 1** | Platform / Hub VNet, Firewall, DNS Proxy, Private DNS zones, Ops LAW (`C37`) | Pinned `Azure/missionlz` (MIT) or brownfield Hub |
| **Layer 2** | Subscription-scoped AVD spoke (`deploy-config/v2` -> `federalavd-handoff/v1`) | Pinned `Azure/FederalAVD` (MIT) |
| **Layer 3** | Shared control planes and Windows 365 (`planes/entra`, `planes/intune`, `planes/m365`, `planes/security`, `planes/platform`, `planes/power-platform`, optional `planes/networking` for `anc-mini`) | `avd-landing-zone/planes/` |
| **Layer 4** | Human- and AI-agent front door (`README.md`, `AGENTS.md`, read-only `.claude/skills/`, `.github/prompts/`) | `avd-landing-zone` |
| **Browser UI** | Sole hosted zero-network paste-back stepper and offline `.zip` bundle | [avd-ops.app/workbench/deploy/](https://avd-ops.app/workbench/deploy/) |

Every deployment declares a single mutually exclusive `networkOwner` (`missionlz | brownfield | anc-mini | microsoft-hosted`) and one mutually exclusive cloud profile (`commercial`, dual-pin `w365-gcc`, or strict `usgov-gcch`). Secret and Top Secret rows fail closed with `"not publicly documented — verify with Microsoft account team"`.

## Read-only AI skills and trust model

Repo-native skills and prompts under `.claude/skills/` and `.github/prompts/` are **strictly read-only** and emit inert JSON or operator checklists only. A CI check (`scripts/ci/check_skill_safety.py`) blocks `Invoke-*`, `az deployment`, `Connect-MgGraph`, and `planes/` mutator references inside skill and prompt files.

- **No autonomous mutations or spend:** Humans execute deployment commands directly in a local `pwsh 7` terminal or Azure Cloud Shell after deterministic validation, `-WhatIf`, `written-cost-estimate/v2`, and interactive `go batch <id> $<total> <estimate-sha256>`.
- **Security plane isolation:** `planes/security/` (deterministic L1 containment, ADR 0047) is excluded from agent skills and MCP tooling; it is operated strictly through its own human runbook.
- **Single hosted browser UI:** Use [`https://avd-ops.app/workbench/deploy/`](https://avd-ops.app/workbench/deploy/). The legacy `site/portal/` page now serves a static `no-referrer` link-only retirement notice with zero auto-redirect or query/hash forwarding.

## Quick start

1. **Hosted browser stepper (zero network):** Open [`https://avd-ops.app/workbench/deploy/`](https://avd-ops.app/workbench/deploy/) to configure your Hub/Spoke contract, review pricing, and copy commands to run in your own shell.
2. **Read-only AI planning skills:** Use `.claude/skills/avd-deploy-plan/`, `.claude/skills/win365-readiness/`, or `.claude/skills/landing-zone-teardown-review/` (or the matching `.github/prompts/*.prompt.md` files) to draft inert contracts and preflight checklists.
3. **Standalone CLI deployment harnesses (`scripts/deploy/`):** Run `ConvertFrom-AvdIntakeToDeployConfig.ps1` to turn a `C19` intake manifest into a `deploy-config/v2` file, then run `Invoke-MissionLzDeploy.ps1` (Hub/Platform) and `Invoke-FederalAvdDeploy.ps1` (AVD Spoke) directly in `pwsh 7` or Azure Cloud Shell against vendored SHA-256-locked contracts under `contracts/deploy/` (`baseline.lock.json`).
4. **Control-plane overlays (`planes/`):** Each folder under `planes/` (`entra/`, `intune/`, `m365/`, `networking/`, `platform/`, `power-platform/`, `security/`) is self-contained with its own README, contracts, and tests.

## Legacy root Bicep archive, teardown, and budget shutdown

Wave 1 removed competing root `bicep/main.bicep`, `bicep/modules/`, `bicep/demo/main.bicep`, root `parameters/{dev,lab,prod,test}.bicepparam`, and duplicate PSRule/AVM workflow steps from `master`. Full history stays immutable in the annotated archive tag **`v1.2.1-legacy-bicep`**.

If you still operate a legacy root-Bicep deployment and need teardown or budget-shutdown guidance:

- **Teardown steps:** [`docs/deploy.md#8-teardown`](docs/deploy.md#8-teardown)
- **Cleanup & sole-copy guard (`Remove-AvdDemo.ps1 -IncludeLandingZone -DiscardLastCopy`):** [`docs/operations.md#cleanup`](docs/operations.md#cleanup)
- **Auto-shutdown & budget lock/resume (`scripts/automation/Invoke-AvdPowerAction.ps1`):** [`docs/operations.md#auto-shutdown`](docs/operations.md#auto-shutdown)
- **Teardown gotchas (soft-delete, budget start dates, residual cleanup):** [`docs/gotchas.md#teardown`](docs/gotchas.md#teardown)

## Repo layout

```
avd-landing-zone/
├── planes/                        # self-contained control-plane & Windows 365 overlays
│   ├── entra/                     # security groups, Report-Only CA baselines, Entra Kerberos
│   ├── intune/                    # assignment filters, Settings Catalog, Windows 365 Graph
│   ├── m365/                      # OneDrive KFM, Teams VDI, M365 Apps baselines
│   ├── networking/                # optional minimal ANC spoke (only when networkOwner=anc-mini)
│   ├── platform/                  # optional serverless alert paging (ADR 0040)
│   ├── power-platform/            # optional day-2 environments & DLP baselines
│   └── security/                  # opt-in L1 containment (ADR 0047, separate human runbook)
├── .claude/skills/                # read-only agent skills (CI-checked by check_skill_safety.py)
├── .github/prompts/               # read-only Copilot prompt files (CI-checked)
├── contracts/                     # pinned contract manifests and schemas
│   └── deploy/                    # vendored SHA-256-locked deploy contracts & baseline.lock.json
├── bicep/                         # remaining non-competing templates (images/, bootstrap/, portal/)
│                                  # Note: bicep/recorder/ is frozen under ADR 0066 superseded_paths
├── parameters/                    # images.bicepparam, images-build.bicepparam
├── scripts/
│   ├── ci/
│   │   ├── check_skill_safety.py  # stdlib CI guard banning mutators in skills/prompts
│   │   └── check_deploy_contracts.py # stdlib CI guard verifying contracts/deploy/ & baseline.lock.json
│   ├── deploy/                    # CLI deploy harnesses (Invoke-MissionLzDeploy.ps1,
│   │                              # Invoke-FederalAvdDeploy.ps1, ConvertFrom-AvdIntakeToDeployConfig.ps1)
│   │                              # and control-plane orchestrator (Invoke-AvdControlPlanes.ps1)
│   ├── ops/                       # ops utilities + shared redaction (redact.mjs, redact-core.cjs)
│   ├── automation/                # legacy auto-shutdown runbook (Invoke-AvdPowerAction.ps1)
│   ├── image/                     # golden image customization steps
│   └── sessionhost/               # host configuration helpers
├── docs/                          # architecture, legacy teardown/budget docs, and reference pages
├── site/                          # static retirement notices & avd-ops.dev family redirects
│   └── portal/index.html          # static no-referrer link-only notice -> avd-ops.app/workbench/deploy/
├── build/                         # Pester, Node, and Python CI tests; decisions, lessons, specs
└── .github/workflows/             # hygiene, validate, planes, pages, docs, secret-scan, security
```

## Documentation

- [`avd-ops` ADR 0078](https://github.com/avd-ops/avd-ops/blob/main/docs/knowledge/decisions/0078-reframe-avd-landing-zone-as-ai-assisted-avd-win365-front-door.md) and [Reframe Specification](https://github.com/avd-ops/avd-ops/blob/main/docs/avd-landing-zone-reframe-spec.md)
- [`avd-ops` Knowledge Base](https://github.com/avd-ops/avd-ops/tree/main/docs/knowledge) (shared operational KB; `avd-second-brain` is archived)
- [`docs/deploy.md`](docs/deploy.md), [`docs/operations.md`](docs/operations.md), [`docs/gotchas.md`](docs/gotchas.md): legacy deployment, teardown, and budget-shutdown guidance
- [`docs/architecture.md`](docs/architecture.md), [`docs/design-decisions.md`](docs/design-decisions.md), [`docs/threat-model.md`](docs/threat-model.md), [`docs/out-of-scope.md`](docs/out-of-scope.md)
- [`docs/images.md`](docs/images.md), [`docs/ci.md`](docs/ci.md), [`CHANGELOG.md`](CHANGELOG.md), [`releases/`](releases/README.md)
- [`build/lessons`](build/lessons/README.md), [`build/decisions`](build/decisions/README.md)

## Entry points

Script reference pages live under `docs/reference/` (generated from each script's comment-based help). Edit the script help, not the generated Markdown.

<!-- generated:entry-points begin -->
<!-- Generated by scripts/Update-BrainDocs.ps1. Do not edit between the markers; edit the source and regenerate. -->
| Script | What it does |
|---|---|
| [`scripts/automation/Invoke-AvdPowerAction.ps1`](docs/reference/scripts-automation-Invoke-AvdPowerAction.md) | Stops, locks or resumes the landing zone's session hosts (auto shutdown, decision 0011). |
| [`scripts/automation/Invoke-AvdSandboxDeadline.ps1`](docs/reference/scripts-automation-Invoke-AvdSandboxDeadline.md) | The deadline teardown for a sandbox batch group (decision 0021): runs once, at the group's deadline, whether or not anyone is there. |
| [`scripts/deploy/Invoke-AvdControlPlanes.ps1`](docs/reference/scripts-deploy-Invoke-AvdControlPlanes.md) | Top-level orchestrator for the five AVD control planes (Decision 0009). |
| [`scripts/image/custom/Invoke-CustomImageStep.ps1`](docs/reference/scripts-image-custom-Invoke-CustomImageStep.md) | Golden image: the adopter's own step, run after WDOT and before cleanup (build/specs/image-pipeline-spec.md section 5.3). |
| [`scripts/image/Disable-AutomaticUpdates.ps1`](docs/reference/scripts-image-Disable-AutomaticUpdates.md) | Golden image: Windows and Microsoft 365 Apps don't update themselves on hosts (build/specs/image-pipeline-spec.md section 5.6). |
| [`scripts/image/Disable-StorageSense.ps1`](docs/reference/scripts-image-Disable-StorageSense.md) | Golden image: turns Storage Sense off (build/specs/image-pipeline-spec.md section 5.3). |
| [`scripts/image/Enable-TimeZoneRedirection.ps1`](docs/reference/scripts-image-Enable-TimeZoneRedirection.md) | Golden image: sessions use the client's time zone (build/specs/image-pipeline-spec.md section 5.3). |
| [`scripts/image/Invoke-ImageCleanup.ps1`](docs/reference/scripts-image-Invoke-ImageCleanup.md) | Golden image: a smaller image, cleaned narrowly (build/specs/image-pipeline-spec.md section 5.3). |
| [`scripts/image/Invoke-Wdot.ps1`](docs/reference/scripts-image-Invoke-Wdot.md) | Golden image: runs the Windows Desktop Optimization Tool (WDOT) with the reviewed profile (build/specs/image-pipeline-spec.md section 5.5, scripts/image/wdot/README.md). |
| [`scripts/image/Set-SessionTimeLimit.ps1`](docs/reference/scripts-image-Set-SessionTimeLimit.md) | Golden image: disconnected sessions end after a set time (build/specs/image-pipeline-spec.md section 5.7). |
| [`scripts/image/Test-GoldenImage.ps1`](docs/reference/scripts-image-Test-GoldenImage.md) | Golden image: build-time validation (build/specs/image-pipeline-spec.md section 5.4). |
| [`scripts/image/Update-DefenderSignature.ps1`](docs/reference/scripts-image-Update-DefenderSignature.md) | Golden image: Defender starts with current signatures (build/specs/image-pipeline-spec.md section 5.3). |
| [`scripts/jumpbox/Install-JumpboxTools.ps1`](docs/reference/scripts-jumpbox-Install-JumpboxTools.md) | First boot of the Windows operator jumpbox (build/decisions/0019-jumpbox-bastion-developer.md): installs the Cloud Shell toolchain, the same tools scripts/jumpbox/cloud-init.yaml installs on Linux. |
| [`scripts/ops/Approve-AvdSandboxBatch.ps1`](docs/reference/scripts-ops-Approve-AvdSandboxBatch.md) | Records a person's go on a sandbox batch: checks "go batch <id> $<total>" against batch.json and writes approval.json next to it (docs/sandbox-runs.md). |
| [`scripts/ops/Connect-AvdJumpbox.ps1`](docs/reference/scripts-ops-Connect-AvdJumpbox.md) | Gets the operator jumpbox ready to connect to through Azure Bastion Developer, or stops it (build/decisions/0019-jumpbox-bastion-developer.md). |
| [`scripts/ops/Connect-AvdLandingZone.ps1`](docs/reference/scripts-ops-Connect-AvdLandingZone.md) | Signs in to Microsoft Graph once for the whole Cloud Shell session, so the preflight, -Fix, the demo and the cleanup don't each ask for a device code. |
| [`scripts/ops/ConvertFrom-AvdTargetState.ps1`](docs/reference/scripts-ops-ConvertFrom-AvdTargetState.md) | Turns an approved target-state manifest from the migration factory into the preflight and deploy.sh commands for one host pool. |
| [`scripts/ops/Deploy-AvdDemo.ps1`](docs/reference/scripts-ops-Deploy-AvdDemo.md) | Deploys a demo host pool and session host into an existing landing zone, then validates that a user can sign in. |
| [`scripts/ops/Export-AvdConfiguration.ps1`](docs/reference/scripts-ops-Export-AvdConfiguration.md) | Snapshots the landing zone's configuration that the Bicep doesn't hold, as a recorded run, so a rebuild can put it back (build/specs/recovery-spec.md section 7). |
| [`scripts/ops/Get-AvdRecoveryStatus.ps1`](docs/reference/scripts-ops-Get-AvdRecoveryStatus.md) | If this subscription were gone tomorrow, what would you lose, and is the recovery tier met? (build/specs/recovery-spec.md section 6). |
| [`scripts/ops/Get-AvdRunStatus.ps1`](docs/reference/scripts-ops-Get-AvdRunStatus.md) | Where did I leave off? Reads where a landing zone run stands from Azure and tells the deployment portal the next step (build/specs/run-recorder-spec.md section 4). |
| [`scripts/ops/Get-AvdSandboxBatchStatus.ps1`](docs/reference/scripts-ops-Get-AvdSandboxBatchStatus.md) | Where your sandbox batches stand: approved or not, each group's outcome, open spend runs, and the Cloud Shell block to continue anything that stopped part way (docs/sandbox-runs.md). |
| [`scripts/ops/Initialize-AvdGraphApp.ps1`](docs/reference/scripts-ops-Initialize-AvdGraphApp.md) | One-time setup of the "avd-opsbot" app registration, so operators sign in to Microsoft Graph once per Cloud Shell session with no consent prompts (decision 0016). |
| [`scripts/ops/Initialize-AvdRunStore.ps1`](docs/reference/scripts-ops-Initialize-AvdRunStore.md) | Sets up the run store once per subscription: durable storage for recorded runs (build/specs/run-recorder-spec.md sections 6.3, 9.2 and 9.3). |
| [`scripts/ops/Invoke-AvdHostRotation.ps1`](docs/reference/scripts-ops-Invoke-AvdHostRotation.md) | Replaces the landing zone's session hosts blue/green with a new image version (build/specs/image-pipeline-spec.md section 6.5). |
| [`scripts/ops/Invoke-AvdSandboxBatch.ps1`](docs/reference/scripts-ops-Invoke-AvdSandboxBatch.md) | Runs one group of an approved sandbox batch: opens the spend run, deploys at the pinned commit, runs each item's test, keeps what must survive, tears down, and closes the spend run with teardown evidence (docs/sandbox-runs.md). |
| [`scripts/ops/Move-AvdStandingRegion.ps1`](docs/reference/scripts-ops-Move-AvdStandingRegion.md) | Moves the standing subscription resources (run store, golden image gallery/identities, and source Network Watcher) from one Azure region to another without losing run records. |
| [`scripts/ops/New-AvdMcpConfig.ps1`](docs/reference/scripts-ops-New-AvdMcpConfig.md) | Generates a read-only, zero-secret .mcp.json file for interactive AVD operator investigation in Azure Cloud Shell, a local workstation, or the VNet operator jumpbox. |
| [`scripts/ops/New-AvdSandboxBatch.ps1`](docs/reference/scripts-ops-New-AvdSandboxBatch.md) | Builds a sandbox batch from the ready queue items: pins sources to commits, groups items that can share a deployment, prices the groups, checks the caps, and writes batch.json and batch.md to your records (docs/sandbox-runs.md). |
| [`scripts/ops/Publish-AvdPortal.ps1`](docs/reference/scripts-ops-Publish-AvdPortal.md) | Publishes the deployment portal into your own subscription (optional; decision 0017). |
| [`scripts/ops/Publish-AvdSandboxResult.ps1`](docs/reference/scripts-ops-Publish-AvdSandboxResult.md) | Publishes the results of a finished sandbox batch group to the private companion queue and back to the initiating repository issues (docs/sandbox-runs.md). |
| [`scripts/ops/Remove-AvdDemo.ps1`](docs/reference/scripts-ops-Remove-AvdDemo.md) | Removes the demo host pool deployed by Deploy-AvdDemo.ps1, and optionally the whole landing zone. |
| [`scripts/ops/Set-AvdSpendBudget.ps1`](docs/reference/scripts-ops-Set-AvdSpendBudget.md) | Creates or updates a sandbox subscription's standing cost budget, named sandbox-spend, so Azure emails you even when no landing zone is deployed (docs/sandbox-runs.md). |
| [`scripts/ops/Start-AvdImageBuild.ps1`](docs/reference/scripts-ops-Start-AvdImageBuild.md) | Builds one golden image version with Azure Image Builder (build/specs/image-pipeline-spec.md section 5.2). |
| [`scripts/ops/Start-AvdRecoveryTest.ps1`](docs/reference/scripts-ops-Start-AvdRecoveryTest.md) | A recovery test of the profile share (T-profile, build/specs/recovery-spec.md section 8): restore the newest recovery point into a new storage account, measure the real RPO and restore time, tear down. |
| [`scripts/ops/Start-AvdRunRecorder.ps1`](docs/reference/scripts-ops-Start-AvdRunRecorder.md) | Opens a recorded run: its run ID, run.json and the expected cost (cost.json), checked against the cap before anything is deployed (build/specs/run-recorder-spec.md sections 6, 9.3a and 13a). |
| [`scripts/ops/Start-AvdSpendRun.ps1`](docs/reference/scripts-ops-Start-AvdSpendRun.md) | Before a sandbox run: estimate its cost, check it against your caps, snapshot what exists, and open a run record (docs/sandbox-runs.md). |
| [`scripts/ops/Stop-AvdRunRecorder.ps1`](docs/reference/scripts-ops-Stop-AvdRunRecorder.md) | Closes, updates or copies a recorded run (build/specs/run-recorder-spec.md sections 8.1, 9.2, 9.3 and 9.3a). |
| [`scripts/ops/Stop-AvdSpendRun.ps1`](docs/reference/scripts-ops-Stop-AvdSpendRun.md) | After teardown: prove the run's resources are gone and close its record (docs/sandbox-runs.md). |
| [`scripts/ops/Sync-AvdSandboxQueue.ps1`](docs/reference/scripts-ops-Sync-AvdSandboxQueue.md) | Syncs sandbox-run/v1 test items from an initiating repository's open issues (or a folder of item files) into the private companion repository's sandbox queue (docs/sandbox-runs.md). |
| [`scripts/ops/Test-AvdLandingZoneReadiness.ps1`](docs/reference/scripts-ops-Test-AvdLandingZoneReadiness.md) | Preflight for the AVD landing zone, in two stages: -PreDeployment before deploying: is this subscription and tenant ready for the landing zone described by the parameter file? (default) after deploying: is the landing zone ready for session hosts and users, including the three post-deployment tenant steps? Check mode by default; -Fix remediates what it can. |
| [`scripts/ops/Test-AvdRecoveryCopies.ps1`](docs/reference/scripts-ops-Test-AvdRecoveryCopies.md) | The monthly verify routine (build/specs/recovery-spec.md section 9): copies rot silently, so read every one back. |
| [`scripts/ops/Test-AvdSandboxHealth.ps1`](docs/reference/scripts-ops-Test-AvdSandboxHealth.md) | Is the sandbox ready to spend? Read-only checks before a run or a batch group starts, each failure with what fixes it (docs/sandbox-runs.md). |
| [`scripts/ops/Test-AvdUserConnection.ps1`](docs/reference/scripts-ops-Test-AvdUserConnection.md) | Confirms from Azure telemetry that a user's sign-in reached the landing zone's desktop: the deployment portal's Verify access step (decision 0014, build/specs/verify-access-spec.md). |
<!-- generated:entry-points end -->

## Contributing

Contributions and forks are welcome and encouraged. Fork it and make it your own, or send back what you learn: open an issue for a bug, a question or an idea, or a pull request with a fix, a test, a doc or a lesson from a real run. Small pull requests are easiest to review.

Before you open one, read [CONTRIBUTING.md](CONTRIBUTING.md) and run the checks it lists. Keep tenant data, IDs and secrets out of the repo, issues and pull requests. By contributing, you agree your contributions are licensed under the repo's [MIT License](LICENSE).

## License and disclaimer

[MIT](LICENSE). The software is provided "as is", without warranty of any kind, and the authors are not liable for any claim, damages or other liability arising from its use, including Azure charges and changes it makes to your subscription or tenant.

This is a community research project. Use at your own risk. No warranty. It is not affiliated with, endorsed by or supported by my employer, and it is not an official Microsoft product. Azure, Microsoft Entra, Intune, Windows 365, and FSLogix are trademarks of Microsoft.
