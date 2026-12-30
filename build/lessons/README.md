# Lessons from real runs

Each lesson records something a real deployment or Cloud Shell run taught, why it happened, what fixed it, and **the guard that now catches it**. Read the relevant lesson before changing that area.

Add a lesson whenever a real run fails for a reason the tests didn't catch. The retro skill (`.claude/skills/retro/SKILL.md`) is the routine: lesson, guard (a test, scenario or check), then this index.

| # | Lesson | Area | PR | Guard |
|---|---|---|---|---|
| 0001 | [AVM NAT Gateway public IP defaults to zones 1-3](0001-nat-gateway-pip-zones.md) | Bicep | #12 | Template test: NAT IP zones |
| 0002 | [The break-glass password only matters at VM creation](0002-break-glass-password.md) | deploy.sh | #12 | Docs |
| 0003 | [Latency measured from Cloud Shell says nothing about users](0003-region-latency.md) | Region choice | #8 | — |
| 0004 | [`readEnvironmentVariable` returns an empty string, not the default, when the variable is set but empty](0004-empty-env-var.md) | Bicep parameters | #8 | Template test: region override |
| 0005 | [`Get-AzResourceProvider -ProviderNamespace` returns one object per region](0005-provider-per-region.md) | Preflight | #9 | Pester + PreDeployment scenario |
| 0006 | [Provider registration: blocking cmdlets and EncryptionAtHost](0006-provider-registration.md) | Preflight | #9 #10 #12 | Pester: provider registration |
| 0007 | [Microsoft Graph sign-in in Cloud Shell](0007-graph-sign-in.md) | Ops scripts | #6 #10 #11 | Pester: Graph token |
| 0008 | [A non-terminating error inside a loop can loop forever](0008-non-terminating-loops.md) | PowerShell | #11 | Pester: paging throws |
| 0009 | [PowerShell array unrolling in helpers and tests](0009-array-unrolling.md) | PowerShell | #9 and earlier | Pester: flat results |
| 0010 | [Private endpoints live in their target's resource group](0010-private-endpoint-rg.md) | Preflight | #13 | Pester + PostDeployment scenario |
| 0011 | [Azure Files REST with OAuth: x-ms-date and the share root](0011-azure-files-rest.md) | NTFS step | #13 #14 #15 #16 | DefaultShareRoot scenario + Pester |
| 0012 | [Surface the error before guessing a fix](0012-diagnose-first.md) | Process | #13-#16 | Retro skill |
| 0013 | [New subscriptions have no quota for most VM families](0013-vcpu-quota.md) | Preflight | n/a | Preflight quota check + scenario |
| 0014 | [Validate cmdlet parameter sets](0014-cmdlet-parameter-sets.md) | Ops scripts | #5 | — (manual) |
| 0015 | [Commands for Cloud Shell must stand alone](0015-cloud-shell-ergonomics.md) | Operator experience | #10-#16 | CLAUDE.md rule |
| 0016 | [CI's PSScriptAnalyzer is newer than yours](0016-analyzer-version.md) | CI | #14 | CI analyzer + session hook |
| 0017 | [Don't reset the shared branch over an unmerged PR](0017-shared-branch-reset.md) | Git | #12 #13 | CLAUDE.md rule |
| 0018 | [PSRule for Azure specifics](0018-psrule.md) | CI | #3 | CI PSRule gate |
| 0019 | [Bicep authoring traps](0019-bicep-authoring.md) | Bicep | #2 | CI Bicep lint |
| 0020 | [The offline harness must not depend on the machine's tools](0020-hermetic-harness.md) | Tests | portal PR | Hermetic scenarios in CI |
| 0021 | [ARM leaves out empty properties, and `@($null).Count` is 1](0021-arm-omits-empty-properties.md) | Preflight | after #19 | WellArchitected scenario (no-zones region) |
| 0022 | [A purge-protected vault is recovered, not waited out, and recovery needs its resource group](0022-key-vault-recovery.md) | Preflight | after #23 | PreDeployment scenario (vault-recover) |
| 0023 | [Deleting a resource group only soft-deletes its Log Analytics workspace](0023-log-analytics-soft-delete.md) | Cleanup | after #29 | PostDeployment scenario (remove-lz-workspace) + portal fixture |
| 0024 | [A deployed host's vCPUs are already in "used"; the quota check must not count them twice](0024-quota-counts-deployed-hosts.md) | Preflight | after #29 | PostDeployQuota scenario |
| 0025 | [The price list gains lookalike meters; match the product, not just the SKU](0025-retail-price-lookalike-meters.md) | Preflight | after #32 | PreDeployment scenario (lookalike meters; Private Link and NAT Gateway under Global) |
| 0026 | [A redeploy needs the session hosts running; power management keeps them stopped](0026-redeploy-stopped-hosts.md) | deploy.sh | #36 | Deploy scenario (fake az) |
| 0027 | [A repo-wide `*.json` ignore rule kept the image pipeline's data files out of git](0027-gitignore-json-data-files.md) | CI | #37 #39 | Template test: files the templates load are committed |
| 0028 | [Azure Files denies Entra Kerberos sessions when AES-256-GCM is the only channel encryption](0028-smb-channel-encryption-entra-kerberos.md) | Bicep | #45 | Template test: SMB channel encryption; readiness check |
| 0029 | [A cleanup step that fails after its inputs are deleted can't be retried](0029-device-cleanup-rerun.md) | Cleanup | #46 | Offline scenario: device-retry; portal test |
| 0030 | [Microsoft Graph's service principal doesn't list every delegated permission it issues](0030-graph-unlisted-delegated-scope.md) | Ops scripts | #47 | Offline scenario: GraphSignIn (setup, default-to-operator) |
| 0031 | [WDOT returns without an error when it skips work, so its return is never proof it ran](0031-wdot-returns-without-error.md) | Image pipeline | #98 | Pester: WDOT run verification |
| 0032 | [Every field of a pasted state line is input, not only its settings](0032-pasted-state-line-fields.md) | Deployment portal | #111 | Portal test: crafted paste (every field of every state fixture) |
| 0033 | [An unattended teardown must delete device objects with the app's own Graph token](0033-app-identity-graph-cleanup.md) | Ops scripts | #91 | Unit test: Test-AvdAppIdentity |
| 0034 | [A read of a resource in a missing resource group fails with ResourceGroupNotFound, not ResourceNotFound](0034-vm-show-missing-group.md) | deploy.sh | #117 | Offline scenario: Deploy (jumpbox-new, jumpbox-rg-only) |
| 0035 | [The run recorder prices the parameter file's default size unless sizing reaches the plan through -Sizing](0035-recorder-prices-deploy-size.md) | Run recorder | #114 | Offline scenario: RunRecorder `start-sized` |
| 0036 | [A teardown that waits for a second block, run by hand, isn't part of the batch](0036-teardown-needs-no-second-block.md) | Sandbox runs | decision 0021 | Offline scenario: SandboxDeadline; Pester: deadline teardown |
| 0037 | [A second Bicep module reference to the AVM virtual-machine module pushes the subscription template past ARM's 4 MB request limit](0037-subscription-template-4mb-limit.md) | Bicep | — | Template test: 4 MB limit and VM module count |
| 0038 | [When an operator deploys the storage account with Entra Kerberos, Entra sets that operator as the storage app's owner](0038-storage-kerberos-app-operator-owner.md) | Preflight | — | PostDeployment scenario (`storage-app-imposter`) + Pester (`Get-AvdStorageKerberosApp`) |
| 0039 | [A scheduled workflow that needs secrets nobody has set yet must skip, not fail and open issues](0039-scheduled-workflow-unconfigured-secrets.md) | CI | #51 | node --test build/tests/workflows (image build issue step) |
| 0040 | [`int(readEnvironmentVariable(...))` in `.bicepparam` widens to `int` and fails `BCP033` against `@allowed`](0040-bicepparam-env-int-allowed-union.md) | Bicep parameters | #132 | Template test: Estate tripwires (`AVD_TRIPWIRE_ALERT_MINUTES`) |
| 0041 | [Single-key hashtable unrolling and `[OrderedDictionary]` key wrapping in PowerShell](0041-single-key-hashtable-unrolling.md) | PowerShell | #132 | Pester (`Recovery.Tests.ps1`) + offline scenario (`Recovery.Scenario.ps1`) |
| 0042 | [Referencing a module loop `.outputs` inside a `var` comprehension fails `BCP182`](0042-bicep-var-module-outputs-bcp182.md) | Bicep | — | CI Bicep lint + Template test (`cm-resource-parent`) |
| 0043 | [A new Log Analytics workspace can outpace Insights DCR/alert validation, and -Fix KV recovery can recreate extra rg-&lt;prefix&gt;-&lt;env&gt;-* groups](0043-law-propagation-retry-and-extra-rg-teardown.md) | deploy.sh, Cleanup | — | Offline scenarios: Deploy (`law-retry`) + PostDeployment (`remove-lz`) |
| 0044 | [`[decimal]$double` in .NET 10+ keeps binary tail digits, breaking batch hashes across PowerShell versions](0044-batch-hash-dotnet10-decimal.md) | Sandbox runs, PowerShell | #209 | Pester (`SandboxRuns.Tests.ps1`: v1 golden hash and binary float precision) |
| 0045 | [`[Azure.ETag]` fails by name when `Az.Accounts` isolates `Azure.Core.dll`](0045-azure-etag-alc.md) | Ops scripts, Sandbox runs | — | Pester (`SandboxRuns.Tests.ps1`: AST guard against `[Azure.ETag]`) |
| 0046 | [`Start-AvdRecoveryTest.ps1` must stop when `$lz.HostPool` is missing for `T-config` and `T-image`](0046-recovery-test-missing-hostpool.md) | Ops scripts, Recovery | — | Offline scenario: Recovery (`test-config-nohostpool`) |
| 0047 | [WDOT `New-EventLog` duplicate `-Source` binding terminates the script on Windows PowerShell 5.1](0047-wdot-eventlog-parameter-binding-terminates.md) | Image pipeline | #214 | Pester (`ImageScripts.Tests.ps1`: post-fix commit & no `ParameterAlreadyBound` in `knownErrors`) |
| 0048 | [AIB `validation.log` capture, Packer build account under `runAsSystem`, and PS 5.1 `ConvertFrom-Json` array unrolling](0048-aib-validation-log-and-ps51-json-array.md) | Image pipeline | — | Pester (`ImageScripts.Tests.ps1`) + Offline scenario (`ImageBuild`: `separate-validation-log`) |
| 0049 | [Subscription-scope `Administrative` Activity Log Alerts require a top-level leaf filter (`containsAny`), not nested `anyOf`](0049-activity-log-alert-subscription-condition.md) | planes/security, Bicep | — | Pester (`planes/security/tests/AvdSecurity.Tests.ps1`: `containsAny` on `operationName`, no `anyOf`) |
| 0050 | [`az monitor diagnostic-settings subscription delete` prompts `y/n` on stdin without `--yes`](0050-subscription-diag-delete-yes.md) | planes/security, Cleanup | #220 | Pester (`planes/security/tests/AvdSecurity.Tests.ps1`: `subscription delete` requires `--yes`) |
| 0051 | [Subscription Activity Log Alerts reject `containsAny` on `operationName` with `ConditionFieldIsNull`](0051-activity-log-alert-operationname-equals.md) | planes/security, Bicep | — | Pester (`planes/security/tests/AvdSecurity.Tests.ps1`: per-operation `equals`, no `containsAny` or `anyOf`) |
| 0052 | [`az policy assignment delete` rejects `--ids` and requires `--name` plus `--scope`](0052-policy-assignment-delete-scope.md) | planes/security, Cleanup | — | Pester (`planes/security/tests/AvdSecurity.Tests.ps1`: no `--ids`, mocked `az` args check) |
| 0053 | [Subscription diagnostic-setting delete is eventually consistent in Step 4 leftover checks](0053-diagnostic-settings-delete-eventual-consistency.md) | planes/security, Cleanup | — | Pester (`planes/security/tests/AvdSecurity.Tests.ps1`: Step 4 bounded poll loop) |
| 0054 | [Piping a cmdlet into `Select-Object -First 1` inside a `catch` block silently unwinds the caller with `$null`](0054-select-first-unwind-in-catch.md) | PowerShell, Detached runner | #232 | Pester (`DetachedRuns.Tests.ps1`: 2-blob mock + `Sync-AvdRunRecordStore` invocation check) |
| 0055 | [Data-plane blob identities without `containers/read` fail `Get-AzStorageContainer` silently](0055-blob-data-only-container-client-and-prefix-sync.md) | RBAC, Storage, Detached runner | #230, #231, #234 | Pester (`DetachedRuns.Tests.ps1`: null container mock + `AVD_RECORDS_PREFIX` & zero-blob guards) |
| 0056 | [AIB post-Sysprep validation quirks (`0x80240007`, `NoAutoUpdate=0`, M365 SCA) and `Deploy-AvdDemo -SkipTenant`](0056-aib-post-sysprep-validation-and-demo-skip-tenant.md) | Image pipeline, Demo | — | Pester (`ImageScripts.Tests.ps1`) + Offline scenario (`PostDeployment`: `demo-skiptenant`) |
| 0057 | [`Get-AvdLandingZone` and `Find-AvdLandingZone` swallowed `Get-AzResourceGroup` auth errors](0057-get-avdlz-swallowed-rg-auth-error.md) | Ops scripts, Demo | — | Pester (`AvdLandingZone.Tests.ps1`: `Find-AvdLandingZone and Get-AvdLandingZone error propagation`) |
| 0058 | [Compute Gallery image definitions need `DiskControllerTypes` `SCSI, NVMe` for v6 session hosts](0058-gallery-disk-controller-types-nvme.md) | Bicep, Image pipeline | — | Pester (`Template.Tests.ps1`: `DiskControllerTypes` `SCSI, NVMe`) |
| 0059 | [Host rotation `Remove` must delete removed VMs' Entra ID device objects to avoid `0x801c0083`](0059-rotation-entra-device-cleanup-0x801c0083.md) | Ops scripts, Rotation, Entra ID | — | Offline scenario (`Rotation`: `remove-with-graph` in `OfflineScenarios.Tests.ps1`) |
| 0060 | [Host rotation must ignore advisory Windows Update health check (`31`)](0060-rotation-windows-update-healthcheck-31.md) | Ops scripts, Rotation | — | Pester (`Rotation.Tests.ps1`: `Get-AvdFailedHealthCheck`) + Offline scenario (`Rotation`: `extraChecks` `31`/`16`) |
| 0061 | [Federated OIDC `Connect-AzAccount` sets `Account.Type = 'ClientAssertion'`, bypassing `Test-AvdAppIdentity`](0061-oidc-federated-account-type-client-assertion.md) | Ops scripts, Rotation | — | Pester (`AvdLandingZone.Tests.ps1`: `Test-AvdAppIdentity`, `Connect-AvdGraph app identity`) + Offline scenario (`Rotation`: `remove-with-oidc-app`) |
| 0062 | [Entra dynamic device groups use `device.deviceModel`, and partial deploys need write-ahead manifests](0062-entra-dynamic-group-devicemodel-and-partial-teardown.md) | `planes/entra`, Teardown | — | Pester (`Deploy-AvdEntra.Tests.ps1`: `device.deviceModel` & partial manifest; `AvdLandingZone.Tests.ps1`: partial live teardown) |
| 0063 | [Intune and Windows 365 Graph calls need `Microsoft.Graph.Authentication`, and `-IncludeWin365` must preflight before writes](0063-intune-graph-mggraph-auth-and-win365-preflight.md) | `planes/intune`, Auth | — | Pester (`Deploy-AvdIntune.Tests.ps1`: MgGraph routing, Win365 preflight fail-fast, scoped deletes; `AvdLandingZone.Tests.ps1`: `-DeployAssignmentFilters`) |
| 0064 | [Intune assignment filters require `device.operatingSystemSKU` (not `device.osSku`), and compliance `$filter` queries must be URL-encoded](0064-intune-assignment-filter-operatingsystemsku.md) | `planes/intune`, Filters | — | `test_intune.py` (`test_assignment_filter_rejects_invalid_device_property`) + Pester (`Deploy-AvdIntune.Tests.ps1`: encoded compliance `$filter`) |
| 0065 | [Intune compliance PATCH rejects `scheduledActionsForRule`, and Win365 Graph v1.0 requires exact `azureADJoin` casing and current fields](0065-intune-compliance-patch-and-win365-graph-v1-payloads.md) | `planes/intune`, Win365 | — | `test_intune.py` (`test_win365_profile_rejects_invalid_graph_v1_fields`) + Pester (`Deploy-AvdIntune.Tests.ps1`: PATCH stripping & Graph v1.0 Win365 payloads) |
| 0066 | [Windows 365 Cloud PC compliance targeting and secure-by-default redirection policies](0066-win365-cloudpc-compliance-and-default-redirection.md) | `planes/intune`, Win365 | — | `test_intune.py` (`test_win365_compliance_policy_rejects_cloudpc_incompatible_settings`) + Pester (`Deploy-AvdIntune.Tests.ps1`: Win365 compliance targeting & PATCH stripping) |
| 0067 | [Live Graph, Intune, SharePoint, DNS, and Teams API quirks in tenant hardening](0067-tenant-hardening-live-graph-intune-teams-quirks.md) | Tenant hardening | #316 #318 #321 #322 #324 #327 | Pester (`TenantHardening.Tests.ps1`, `AvdLandingZone.Tests.ps1`) + `test_intune.py` |
| 0068 | [M365 service plan names, Settings Catalog `PATCH`, and deployment ledger quirks](0068-m365-service-plans-and-settings-catalog-patch-quirks.md) | `planes/m365`, `planes/power-platform` | #330 #331 | `test_m365.py` + Pester (`UsGovCloud.Tests.ps1`) |
| 0069 | [M365 greenfield handoff Phase 2 schema, redaction, C26, and skill-safety guards](0069-m365-greenfield-handoff-phase2.md) | `contracts/schemas`, `scripts/security`, `planes/power-platform`, CI | Phase 2 | `test_tenant_hardening_schemas.py`, `TenantHardening.Tests.ps1`, `UsGovCloud.Tests.ps1`, `check_skill_safety.py` |

## Template

Copy [`TEMPLATE.md`](TEMPLATE.md), number it next, and add a row above.
