#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# End-to-end runs of the ops scripts against the offline Azure/Graph mock in build/tests/offline.
# Each scenario runs in its own pwsh process (the mock replaces Az and Graph globally) and
# prints "RESULT <step> ..." lines. Needs the Bicep CLI on PATH (pre-deployment compiles
# the parameter files).
# Every scenario encodes something a real run taught us; see build/lessons.

BeforeAll {
  $script:pwsh = (Get-Process -Id $PID).Path
  function Invoke-OfflineScenario([string] $Name) {
    $file = Join-Path $PSScriptRoot "offline/$Name.Scenario.ps1"
    # Out-String ends lines with CRLF on Windows; the assertions read LF, as on Linux and macOS.
    $out = (& $script:pwsh -NoProfile -NonInteractive -File $file 2>&1 | Out-String) -replace "`r`n", "`n"
    if ($LASTEXITCODE -ne 0) { throw "Scenario $Name crashed (exit $LASTEXITCODE):`n$out" }
    $out
  }
  # The machine-readable state lines the deployment portal reads (site/portal/README.md).
  function Get-PortalState([string] $Output) {
    @([regex]::Matches($Output, '<<<AVDLZ-STATE (.*?) AVDLZ-STATE>>>') | ForEach-Object { $_.Groups[1].Value | ConvertFrom-Json })
  }
  function Get-StepExit([string] $Output, [string] $Step) {
    $m = [regex]::Match($Output, "RESULT $([regex]::Escape($Step)) EXIT=(\d+)")
    if (-not $m.Success) { throw "No RESULT line for step '$Step'." }
    [int]$m.Groups[1].Value
  }
}

Describe 'Post-deployment quota on a deployed landing zone (real run, 2026-09-30)' {
  BeforeAll { $script:out = Invoke-OfflineScenario 'PostDeployQuota' }

  It 'does not count the deployed host twice: 4 of 4 Easv5 vCPUs used by the host itself passes' {
    Get-StepExit $out 'deployed-host' | Should -Be 0
    $out | Should -Match '\[PASS \] standardEASv5Family vCPU quota\s+0 free, 4 needed \(4 already used by this landing zone''s hosts, so 0 more\)'
  }
  It 'still fails a scale-out beyond the quota, and asks only for the difference' {
    Get-StepExit $out 'scale-out' | Should -Be 1
    $q = (Get-PortalState $out)[1].failures | Where-Object id -eq 'quota'
    $q.data.needed | Should -Be 4
    $q.data.deployed | Should -Be 4
    $q.detail | Should -Be '0 free, 8 needed (4 already used by this landing zone''s hosts, so 4 more)'
  }
}

Describe 'Where did I leave off' {
  BeforeAll { $script:out = Invoke-OfflineScenario 'RunStatus' }

  It 'waits for a running deployment and never deploys again' {
    Get-StepExit $out 'running' | Should -Be 0
    $s = (Get-PortalState $out)[0]
    $s.stage | Should -Be 'resume'
    $s.context.lastStatus | Should -Be 'running'
    $s.context.nextStage | Should -Be 'deploy'
    $s.context.deploymentName | Should -Be 'avdlz-dev-20261020-171800'
  }
  It 'finds the only landing zone and moves on to the post-deployment setup' {
    $s = (Get-PortalState $out)[1]
    $s.context.namePrefix | Should -Be 'avdlz'
    $s.context.nextStage | Should -Be 'postdeploy'
  }
  It 'starts again from the preflight after cleanup' {
    $s = (Get-PortalState $out)[2]
    $s.context.lastStage | Should -Be 'cleanup'
    $s.context.nextStage | Should -Be 'predeploy'
  }
}

Describe 'No landing zone in the subscription' {
  BeforeAll { $script:out = Invoke-OfflineScenario 'NoLandingZone' }

  It 'fails once with a pointer to what is there, not once per missing resource' {
    Get-StepExit $out 'check' | Should -Be 1
    $out | Should -Match '-NamePrefix contoso -Environment prod'
    $out | Should -Match 'Nothing to check until the landing zone exists'
  }
  It 'tells the portal which landing zones do exist' {
    $f = (Get-PortalState $out)[0].failures | Where-Object id -eq 'lz-missing'
    $f.data.found[0].namePrefix | Should -Be 'contoso'
  }
}

Describe 'Profile share root that never had an ACL set' {
  BeforeAll { $script:out = Invoke-OfflineScenario 'DefaultShareRoot' }

  It 'reports the default ACL in check mode' {
    Get-StepExit $out 'check' | Should -Be 1
    $out | Should -Match 'still has the default ACL'
  }
  It 'applies the FSLogix ACL with -Fix' {
    Get-StepExit $out 'fix' | Should -Be 0
    $out | Should -Match '\[FIXED\] Profile share root ACL follows FSLogix guidance'
  }
}

Describe 'Well-Architected review of the deployed landing zone' {
  BeforeAll { $script:out = Invoke-OfflineScenario 'WellArchitected' }

  It 'reports findings as warnings, so a dev landing zone is still ready' {
    foreach ($step in 'dev', 'skip-psrule', 'production-grade', 'ama-failed', 'without-switch') { Get-StepExit $out $step | Should -Be 0 }
  }
  It 'marks the dev parameter file''s trade-offs as expected' {
    $s = (Get-PortalState $out)[0]
    $s.context.wellArchitected | Should -BeTrue
    $waf = @($s.warnings | Where-Object { $_.id -like 'waf-*' })
    ($waf | Where-Object { $_.data.accepted } | ForEach-Object id | Sort-Object) -join ',' |
      Should -Be 'waf-budget,waf-defender-plans,waf-host-count,waf-log-retention,waf-profile-backup,waf-storage-redundancy,waf-zones'
    ($waf | Where-Object { -not $_.data.accepted } | ForEach-Object id | Sort-Object) -join ',' |
      Should -Be 'waf-advisor-highavailability,waf-defender-recommendations,waf-policy-compliance,waf-psrule-cost-optimization,waf-psrule-reliability'
  }
  It 'keeps only recommendations for the landing zone (any case), across pages' {
    $out | Should -Match 'Use availability zones for better resiliency'
    $out | Should -Match 'Machines should have vulnerability findings resolved'
    $out | Should -Not -Match 'Right-size underused VM|Other workload'
    $out | Should -Match 'assessmentPages=2'
  }
  It 'reads a region without zones as having none (ARM omits the property; lesson 0021)' {
    $out | Should -Match 'eastus2 has no availability zones'
    $out | Should -Not -Match 'Zones: \r?\n'
  }
  It 'summarizes PSRule export warnings and shows why a rule failed' {
    $out | Should -Not -Match 'WARNING: Failed to get'
    $out | Should -Match 'PSRule could not read 1 optional setting'
    $out | Should -Match "Azure.VM.UseHybridUseBenefit on avdlzdsh-001 \(The field 'properties.licenseType' does not exist.\)"
  }
  It 'runs PSRule on the landing zone resource groups with the repo suppressions, unless skipped' {
    $out | Should -Match 'RESULT dev-calls psruleExport=1 suppressions=0'
    $out | Should -Match 'RESULT skip-psrule-calls psrule=0'
  }
  It 'passes every pillar for a production-grade landing zone' {
    $s = Get-PortalState $out
    @($s[2].warnings).Count | Should -Be 0
    $out | Should -Match 'Reliability\s+7 of 7 pass'
  }
  It 'checks the Azure Monitor Agent directly, and drops PSRule''s AMA finding only where the agent is confirmed' {
    $s = Get-PortalState $out
    ($s[0].warnings | Where-Object { $_.detail -match 'Azure.VM.AMA' }) | Should -BeNullOrEmpty
    ($s[3].warnings | Where-Object id -eq 'waf-monitor-agent').detail | Should -Match 'avdlzdsh-001'
    ($s[3].warnings | Where-Object id -eq 'waf-psrule-operational-excellence').detail | Should -Match 'Azure.VM.AMA on avdlzdsh-001'
  }
  It 'flags a host without vTPM and a host pool that redirects drives' {
    $s = Get-PortalState $out
    ($s[3].warnings | Where-Object id -eq 'waf-host-security').detail | Should -Match 'avdlzdsh-001'
    ($s[3].warnings | Where-Object id -eq 'waf-redirection').detail | Should -Be 'Not turned off: drives'
    ($s[0].warnings | Where-Object id -eq 'waf-redirection') | Should -BeNullOrEmpty
  }
  It 'flags a session host whose OS disk is not Premium SSD' {
    $s = Get-PortalState $out
    ($s[0].warnings | Where-Object id -eq 'waf-os-disk') | Should -BeNullOrEmpty
    ($s[3].warnings | Where-Object id -eq 'waf-os-disk').detail | Should -Match 'avdlzdsh-001'
  }
  It 'adds nothing without -WellArchitected' {
    $s = Get-PortalState $out
    $s[4].context.wellArchitected | Should -BeFalse
    $out.Substring($out.IndexOf('######## without-switch')) | Should -Not -Match 'Well-Architected'
  }
}

Describe 'Auto shutdown runbook' {
  # decision 0011: scripts/automation/Invoke-AvdPowerAction.ps1, host 001 with two user sessions, 002 idle.
  BeforeAll {
    $script:out = Invoke-OfflineScenario 'AutoShutdown'
    function Get-PowerLine([string] $Step) { [regex]::Match($out, "RESULT $Step-state (.*)").Groups[1].Value }
  }

  It 'Stop deallocates idle hosts and leaves hosts with users running' {
    Get-StepExit $out 'stop' | Should -Be 0
    Get-PowerLine 'stop' | Should -Match 'startVMOnConnect=True locked=False allowNew=True,True state=running,deallocating excluded=False,False deallocateCalls=1'
  }
  It 'changes nothing with -WhatIf' { Get-PowerLine 'lock-whatif' | Should -Match 'deallocateCalls=0 messages=0 changes=0$' }
  It 'Lock drains, excludes from the scaling plan, turns off Start VM on Connect, warns users and deallocates' {
    Get-PowerLine 'lock' | Should -Match 'startVMOnConnect=False locked=True allowNew=False,False state=deallocating,deallocating excluded=True,True deallocateCalls=1 messages=2'
    $out | Should -Match 'RESULT lock-reason budget keptTags=True'   # other host pool tags survive
  }
  It 'the post-deployment check reports the lock with the resume command, and not after Resume' {
    $s = Get-PortalState $out
    $locked = ($s | Where-Object { $_.stage -eq 'postdeploy' })[0]
    ($locked.warnings | Where-Object id -eq 'power-locked').remediation | Should -Match 'Invoke-AvdPowerAction\.ps1 -Action Resume -NamePrefix avdlz -Environment dev'
    ($s | Where-Object { $_.stage -eq 'postdeploy' })[1].warnings | Where-Object id -eq 'power-locked' | Should -BeNullOrEmpty
  }
  It 'Resume (from Cloud Shell, with the operator''s token) undoes the lock without starting hosts' {
    Get-PowerLine 'resume' | Should -Match 'startVMOnConnect=True locked=False allowNew=True,True state=deallocating,deallocating excluded=False,False deallocateCalls=0'
  }
  It 'Resume keeps Start VM on Connect off when the deployment turned it off (host pool tag)' {
    Get-PowerLine 'resume-svmoc-off' | Should -Match 'startVMOnConnect=False locked=False'
    $out | Should -Match 'Clear the lock \(Start VM on Connect stays off, as deployed\)'
  }
  It 'reports what ARM returned when a call fails' { $out | Should -Match 'RESULT error ARM PATCH .*vdpool-avdlz-dev.* failed: .*AuthorizationFailed' }
  It 'prints a portal state line for each action' {
    ((Get-PortalState $out | Where-Object stage -eq 'power') | ForEach-Object status) -join ' ' | Should -Be 'stopped locked locked resumed locked resumed'
  }
}

Describe 'Golden image build' {
  # build/specs/image-pipeline-spec.md section 5; red-team M1, M2, M3, M5, M7.
  BeforeAll {
    $script:out = Invoke-OfflineScenario 'ImageBuild'
    $script:day = [regex]::Escape([regex]::Match($out, 'RESULT today (\S+)').Groups[1].Value)
    function Get-BuildLine([string] $Step) { [regex]::Match($out, "RESULT $Step-summary (.*)").Groups[1].Value }
  }

  It 'removes a leftover template, builds from the newest source version compared as numbers, and removes its own template' {
    Get-StepExit $out 'build' | Should -Be 0
    Get-BuildLine 'build' | Should -Match "status=succeeded version=$day\.1 source=26100\.10000\.251104 runState=Succeeded validation=3 failedChecks=0 orphans=it-avdlz-2026-901-1 deploys=1 templatesLeft=0 log=True"
  }
  It 'stops when the source image and the commit are unchanged, and -Force builds the day''s next version' {
    Get-StepExit $out 'unchanged' | Should -Be 0
    Get-BuildLine 'unchanged' | Should -Match 'status=unchanged .* deploys=0'
    Get-BuildLine 'force' | Should -Match "status=succeeded version=$day\.2 "
    $out | Should -Match 'RESULT force-emergency-tag True'
  }
  It 'fails with the log''s validation evidence when the build-time validation fails, and still removes the template' {
    Get-StepExit $out 'failed-run' | Should -Be 1
    Get-BuildLine 'failed-run' | Should -Match 'status=failed .* runState=Failed validation=2 failedChecks=1 .* templatesLeft=0 log=True'
  }
  It 'reports a failed run even when the customization log can''t be read, and keeps the template, which holds the only copy of the log' {
    Get-StepExit $out 'log-unreadable' | Should -Be 1
    Get-BuildLine 'log-unreadable' | Should -Match 'status=failed .* runState=Failed .* templatesLeft=1 log=False'
    Get-BuildLine 'inconsistent' | Should -Match 'orphans=it-avdlz-\S+ .* templatesLeft=0'
  }
  It 'removes the template without its log only with -DiscardLastCopy' {
    Get-BuildLine 'discard-last-copy' | Should -Match 'templatesLeft=0 log=False'
  }
  It 'fails safe when AIB reports success but a validation line failed, marks that version, and lets the same inputs be retried' {
    Get-StepExit $out 'inconsistent' | Should -Be 1
    Get-BuildLine 'inconsistent' | Should -Match 'status=failed .* runState=Inconsistent'
    $out | Should -Match 'RESULT inconsistent-tag failed:build'
    Get-BuildLine 'retry-after-inconsistent' | Should -Match 'status=succeeded '
  }
  It 'stops before deploying anything when the gallery is missing or the build VM has no quota' {
    Get-BuildLine 'no-definition' | Should -Match 'status=failed .* deploys=0'
    Get-BuildLine 'quota' | Should -Match 'status=failed .* deploys=0'
  }
  It 'reports ARM''s error when the template deployment fails, and leaves no template behind' {
    Get-StepExit $out 'deploy-fails' | Should -Be 1
    Get-BuildLine 'deploy-fails' | Should -Match 'status=failed .* deploys=1 templatesLeft=0'
    $out | Should -Match 'InvalidTemplateDeployment'
  }
  It 'reads RESULT lines from validation.log when AIB writes customization and validation logs separately' {
    Get-StepExit $out 'separate-validation-log' | Should -Be 1
    Get-BuildLine 'separate-validation-log' | Should -Match 'status=failed .* runState=Failed validation=2 failedChecks=1 .* templatesLeft=0 log=True'
  }
}

Describe 'Verify access: the connection check fails closed (decision 0014)' {
  BeforeAll { $script:out = Invoke-OfflineScenario 'VerifyConnection' }
  It 'verifies a connection that reached Connected, after waiting for it to arrive' {
    Get-StepExit $out 'verified' | Should -Be 0
    $out | Should -Match 'RESULT verified-calls queries=3 first=LAQUERY 66666666-6666-6666-6666-666666666666 admin@contoso\.com /subscriptions/[^ ]+/resourceGroups/rg-avdlz-dev-avd'
    $out | Should -Match 'Connection setup \(Started to Connected\): 12\.4 s'
  }
  It 'reports errors without a connection as failed, after a second look' {
    Get-StepExit $out 'failed' | Should -Be 1
    $out | Should -Match 'RESULT failed-calls queries=2 '
  }
  It 'never passes on no rows, a connection still in progress or a failed query' {
    foreach ($case in 'none', 'inprogress', 'forbidden') { Get-StepExit $out $case | Should -Be 1 -Because $case }
    $out | Should -Match 'RESULT none-calls queries=3 '
    $out | Should -Match 'RESULT forbidden-calls queries=1 '
    $out | Should -Match 'Log Analytics query failed \(403\)'
  }
  It 'checks the demo desktop for another user' {
    Get-StepExit $out 'demo' | Should -Be 0
    $out | Should -Match 'RESULT demo-calls queries=1 first=LAQUERY \S+ alex@contoso\.com /subscriptions/[^ ]+/resourceGroups/rg-avdlz-dev-demo'
  }
  It 'ends every run with a verify state line the portal reads' {
    $s = Get-PortalState $out
    ($s | ForEach-Object { "$($_.stage):$($_.status)" }) -join ' ' |
      Should -Be 'verify:verified verify:failed verify:notverified verify:notverified verify:notverified verify:verified'
    $s[0].context.connections[0].connectionSetupSeconds | Should -Be 12.4
    $s[0].warnings[0].id | Should -Be 'connect-errors'
    $s[1].failures[0].id | Should -Be 'connect-errors'
    $s[2].failures[0].id | Should -Be 'no-connection'
    $s[3].failures[0].id | Should -Be 'in-progress'
    $s[4].failures[0].id | Should -Be 'query-failed'
    $s[4].failures[0].data.status | Should -Be 403
  }
}

Describe 'Same-tenant recovery (build/specs/recovery-spec.md)' {
  BeforeAll { $script:out = Invoke-OfflineScenario 'Recovery' }

  It 'reports a fresh landing zone as not met, item by item, with a recovery state line' {
    Get-StepExit $out 'status-fresh' | Should -Be 1
    $out | Should -Match 'RESULT status-fresh stage=recovery status=notmet met=4/8 ids=dr-config,dr-identity,dr-tested,dr-iac'
  }
  It 'writes the configuration snapshot as a C17 run and never copies the host pool registration token' {
    Get-StepExit $out 'export' | Should -Be 0
    $out | Should -Match 'RESULT export valid=True useCase=recovery kind=snapshot configFiles=12 tokenLeaked=False tokenPresent=True roleAssignments=3'
  }
  It 'reports drift since the previous snapshot by resource and property' {
    $out | Should -Match 'RESULT drift changes=1 path=hostpools\[/subscriptions/.+/hostpools/vdpool-avdlz-dev\]\.properties\.maxSessionLimit before=8 after=10'
  }
  It 'counts a snapshot only once its copy has been read back' { $out | Should -Match 'RESULT status-copied met=5/8 ids=dr-identity,dr-tested,dr-iac' }
  It 'catches a corrupted copy in the companion repo, and repairs nothing' {
    Get-StepExit $out 'verify' | Should -Be 0
    Get-StepExit $out 'verify-corrupted' | Should -Be 1
    $out | Should -Match 'RESULT verify-corrupted mismatch=True'
  }
  It 'plans a recovery test with an estimate and writes nothing' {
    Get-StepExit $out 'test-plan' | Should -Be 0
    $out | Should -Match 'RESULT test-plan writes=0 status=ready estimate=True'
  }
  It 'restores into a new storage account, never over the source, and records the measured RPO' {
    Get-StepExit $out 'test-go' | Should -Be 0
    $out | Should -Match 'RESULT test-go status=passed outcome=passed valid=True recoveryType=AlternateLocation intoNew=True rpoMinutes=True created=2'
  }
  It 'counts a passed test toward the tier' { $out | Should -Match 'RESULT status-tested met=6/8 ids=dr-identity,dr-iac' }
  It 'removes the test resources and records a clean teardown, leaving the source alone' {
    Get-StepExit $out 'test-cleanup' | Should -Be 0
    $out | Should -Match 'RESULT test-cleanup rgGone=True teardown=clean sourceKept=True'
  }
  It 'shows the restore job''s own error when a test fails' {
    Get-StepExit $out 'test-go-failed' | Should -Be 1
    $out | Should -Match 'RESULT test-go-failed errorShown=True'
  }
  It 'fails R1 on a snapshot-only backup and passes it with the vaulted tier and an image replica, warning about capacity' {
    $out | Should -Match 'RESULT status-r1-snapshot ids=dr-profile-offsite,dr-identity,dr-tested,dr-iac,dr-capacity'
    $out | Should -Match 'RESULT status-r1-vaulted ids=dr-identity,dr-tested,dr-iac,dr-capacity'
  }
  It 'is met for R0 with a pushed commit, a copied identity snapshot and a passed test' {
    $out | Should -Match 'RESULT export-identity groups=2 members=1 commit=True'
    Get-StepExit $out 'status-met' | Should -Be 0
    $out | Should -Match '(?m)RESULT status-met status=met met=8/8 ids=\r?$'
  }
  It 'stops with notready instead of false-passing T-config when no host pool exists in the active subscription' {
    Get-StepExit $out 'test-config-nohostpool' | Should -Be 1
    $out | Should -Match '(?m)RESULT test-config-nohostpool status=notready ids=rtest-nohostpool addedRuns=0\r?$'
  }
}

Describe 'Sandbox batches from Cloud Shell (decision 0020)' {
  BeforeAll { $script:out = Invoke-OfflineScenario 'SandboxBatch' }

  It 'builds a priced batch from item files, sharing one deployment between items with the same key' {
    Get-StepExit $out 'build' | Should -Be 0
    $out | Should -Match 'RESULT build groups=3 total=5.5 g1=1\+2 unattended=True md=True'
  }
  It 'runs nothing without a go, and refuses a go for the wrong amount' {
    Get-StepExit $out 'no-approval' | Should -Be 2
    Get-StepExit $out 'wrong-go' | Should -Be 1
    $out | Should -Match 'REFUSED The go is for 0.01'
    Get-StepExit $out 'approve' | Should -Be 0
  }
  It 'opens the spend run, deploys once, runs every test, tears down and closes, and reports a failed test' {
    Get-StepExit $out 'g1' | Should -Be 3
    $out | Should -Match 'RESULT g1 outcome=tests-failed steps=start:0,deploy:0,test:0,test:1,teardown:0,close:0 spend=True tests=11'
  }
  It 'never starts a group a second time on the same approval' {
    Get-StepExit $out 'g1-again' | Should -Be 2
    Get-StepExit $out 'g3-start-again' | Should -Be 2
  }
  It 'starts no later group after one stopped the batch, until the operator says it was dealt with' {
    $out | Should -Match 'Not starting: group G2 stopped the batch\..*-ContinueAfterStop'
  }
  It 'prints blocks that run the same from Cloud Shell''s PowerShell or Bash prompt' {
    $out | Should -Match "pwsh -NoLogo -Command 'if \(-not \(Test-Path ~/avd-landing-zone\)\).*\`$HOME/avd-landing-zone.*Invoke-AvdSandboxBatch\.ps1 -BatchId b20261021-0100 -Group G1 -MonthlyCap 150 -RunCap 25 -Local -NoDeadlineTeardown'"
    $out | Should -Match "pwsh -NoLogo -Command 'Set-Location ~/avd-landing-zone; \./scripts/ops/Invoke-AvdSandboxBatch\.ps1 -BatchId b20261021-0100 -Group G3 -Resume'"
  }
  It 'stops the batch when the close finds a leftover, and closes clean after cleanup' {
    Get-StepExit $out 'g2-leftover' | Should -Be 2
    $out | Should -Match 'RESULT g2-leftover outcome=stop-batch'
    Get-StepExit $out 'g2-cleaned' | Should -Be 0
  }
  It 'gives each spend run its own record, even when two start in the same minute' {
    $ids = @([regex]::Matches($out, 'Run \*\*(\d{8}-\d{4}[b-z]?-avd)\*\* is open') | ForEach-Object { $_.Groups[1].Value })
    $ids.Count | Should -BeGreaterOrEqual 3
    @($ids | Select-Object -Unique).Count | Should -Be $ids.Count
  }
  It 'shows a group Cloud Shell dropped, and how to resume it, even after a stopped group' {
    $out | Should -Match 'G3  #4 .* stopped part way: last step test \(#4\) was interrupted'
    $out | Should -Match 'Invoke-AvdSandboxBatch\.ps1 -BatchId b20261021-0100 -Group G3 -Resume'
    $out | Should -Match 'batch b20261021-0100 G3'
  }
  It 'resumes without deploying again, runs the interrupted test again, and closes' {
    Get-StepExit $out 'g3-resume' | Should -Be 0
    $out | Should -Match 'RESULT g3-resume outcome=passed deploys=1 tests=1 teardowns=1'
  }
  It 'does nothing in the safety net after a clean close' {
    Get-StepExit $out 'g3-teardown-only' | Should -Be 0
    $out | Should -Match 'RESULT g3-teardown-only teardowns=1'
  }

  It 'pins the run recorder in the batch, so the approval covers it' {
    $out | Should -Match 'RESULT build2 recorder=contoso/avd-landing-zone@True'
  }
  It 'opens the recorded run before spending, exports logs before teardown, and closes it after' {
    Get-StepExit $out 'recorded' | Should -Be 0
    $out | Should -Match 'RESULT recorded outcome=passed runId=run-\d{8}-\d{4}-q001 steps=record-open,start,deploy,test,record-export,teardown,close,record-close'
    $out | Should -Match 'RESULT recorded order=Start-AvdRunRecorder -RunId\|deploy rg-lz-d\|test 5\|Stop-AvdRunRecorder -RunId\|teardown rg-lz-d\|Stop-AvdRunRecorder -RunId'
  }
  It 'reports a host device an earlier run left, but not one whose VM still exists, and deletes nothing' {
    Get-StepExit $out 'health-device' | Should -Be 1
    $out | Should -Match 'FAIL \] Devices from earlier runs: Still there with no VM of that name in any subscription you can read: avdlzdsh-001\. '
    $out | Should -Match 'Nothing here deletes them for you'
    $out | Should -Not -Match 'DELETE https://graph'
  }
  It 'refuses an unhealthy group before its claim, so the same block runs again once it is fixed' {
    Get-StepExit $out 'unhealthy-group' | Should -Be 2
    $out | Should -Match 'RESULT unhealthy-group claimed=False deploys=0'
    Get-StepExit $out 'healthy-group' | Should -Be 0
    $out | Should -Match 'RESULT healthy-group outcome=passed deploys=1'
  }
  It 'reports a failed Graph read as it came back, a leftover resource group and a missing run store' {
    Get-StepExit $out 'health-graph' | Should -Be 1
    $out | Should -Match 'Reading devices returned 403: .*Authorization_RequestDenied'
    Get-StepExit $out 'health-group' | Should -Be 1
    $out | Should -Match 'Resource groups from earlier runs: Still there: rg-avdlz-dev-hosts\.'
    Get-StepExit $out 'health-store' | Should -Be 1
    $out | Should -Match 'Run store: No run store'
    Get-StepExit $out 'health-ok' | Should -Be 0
    $out | Should -Match 'RESULT health-ok healthy=True'
  }
  It 'spends nothing when the recorder refuses the run' {
    Get-StepExit $out 'recorder-refused' | Should -Be 2
    $out | Should -Match 'RESULT recorder-refused outcome=stop-batch deploys=0'
  }
  It 'refuses to keep private output on Cloud Shell''s disk alone' {
    Get-StepExit $out 'keep-local' | Should -Be 2
    $out | Should -Match 'RESULT keep-local deploys=0'
  }
  It 'syncs initiating repo issues into the queue, runs the batch, and builds the redacted report back to the initiating issue' {
    Get-StepExit $out 'queue-sync' | Should -Be 0
    Get-StepExit $out 'build4' | Should -Be 0
    Get-StepExit $out 'approve4' | Should -Be 0
    Get-StepExit $out 'run4' | Should -Be 0
    Get-StepExit $out 'publish-result' | Should -Be 0
    $out | Should -Match 'RESULT publish-result ref=contoso/lab-tests#95 passed=True qlabel=queue:done'
  }
}

Describe 'Offline: teardown that does not depend on the shell (decision 0021)' {
  BeforeAll { $script:out = Invoke-OfflineScenario 'SandboxDeadline' }

  It 'keeps records in the run store' {
    $out | Should -Match 'RESULT build groups=3 inStore=True'
  }
  It 'refuses before the claim, spending nothing, when the deadline teardown is missing or cannot be armed' {
    Get-StepExit $out 'no-runbook' | Should -Be 2
    $out | Should -Match 'RESULT no-runbook claimed=False deploys=0'
    $out | Should -Match 'Run Initialize-AvdRunStore\.ps1 again to add it'
    Get-StepExit $out 'arm-fails' | Should -Be 2
    $out | Should -Match 'RESULT arm-fails claimed=False deploys=0 schedules= jobSchedules=0'
    $out | Should -Match 'could not be armed: PUT .*/schedules/deadline-b20261021-0100-G1.* failed \(400\): .*at least 5 minutes'
  }
  It 'arms the deadline after the deadline and teardown budget, deleting only when the approved teardown discards the last copy' {
    $out | Should -Match 'Deadline teardown armed: at .* it deletes rg-lz[0-9a-f]{4}-dev-b20261021-0100-\*, unless this group has closed clean\.'
  }
  It 'tears the group down and closes it when the runner stops on an error, then disarms the deadline' {
    Get-StepExit $out 'crash' | Should -Be 2
    $out | Should -Match 'The runner stopped on an error: .*ServerBusy'
    $out | Should -Match 'RESULT crash outcome=stop-batch steps=start:0,deploy:0,test:0,teardown:0,close:0 teardowns=1 action=Delete prefix=rg-lz[0-9a-f]{4}-dev-b20261021-0100- armed=False schedules= jobSchedules=0'
  }
  It 'does nothing at the deadline for a group that closed clean' {
    Get-StepExit $out 'runbook-closed' | Should -Be 0
    $out | Should -Match 'RESULT runbook-closed outcome=not-needed'
  }
  It 'deletes a dead group''s landing zone at the deadline, and records what it did' {
    Get-StepExit $out 'runbook-whatif' | Should -Be 0
    $out | Should -Match 'RESULT runbook-whatif rgLeft=True recorded=False'
    Get-StepExit $out 'runbook-dead' | Should -Be 0
    $out | Should -Match 'RESULT runbook-dead outcome=torn-down found=rg-avdlz-dev-hosts deleted=rg-avdlz-dev-hosts rgLeft=False'
    $out | Should -Match 'deadline teardown ran at .*: torn-down'
  }
  It 'only deallocates when the approved teardown keeps the last copy' {
    Get-StepExit $out 'runbook-deallocate' | Should -Be 0
    $out | Should -Match 'RESULT runbook-deallocate outcome=deallocated deallocated=avdlzdsh-001 rgLeft=True'
  }
  It 'deletes non-prefix resource groups tagged with batch-id while protecting standing groups by name or tag' {
    Get-StepExit $out 'runbook-tag-match' | Should -Be 0
    $out | Should -Match 'RESULT runbook-tag-match outcome=torn-down found=rg-custom-ext-usc deleted=rg-custom-ext-usc extLeft=False otherLeft=True imagesLeft=True standingLeft=True'
  }
  It 'closes a group whose runner is gone as part of the next block, before deciding anything else' {
    Get-StepExit $out 'g3' | Should -Be 2
    $out | Should -Match 'Group G2 stopped part way and its runner is gone: tearing it down'
    $out | Should -Match 'RESULT g3 g2outcome=stop-batch g2closed=True g3claimed=False'
    $out | Should -Match 'Not starting: group G1 stopped the batch'
  }
  It 'runs, closes clean and disarms its deadline' {
    Get-StepExit $out 'g3-continue' | Should -Be 0
    $out | Should -Match 'RESULT g3-continue outcome=passed armed=False disarmed=True schedules= jobSchedules=0'
  }
}

Describe 'Offline: detached ACI sandbox runs, free gate, holds, and Layer 4 stop' {
  BeforeAll { $script:out = Invoke-OfflineScenario 'DetachedRuns' }

  It 'builds a sandbox-batch/v2 batch with regional ACI runner pricing' {
    $out | Should -Match 'RESULT build schema=sandbox-batch/v2 total=2\.25 runnerCost=0\.24 hasNote=True'
    $out | Should -Match 'RESULT approve-env saved=True inApprovals=False'
    $out | Should -Match 'RESULT approve inApprovals=True'
  }
  It 'blocks shared-key, blob-delete, or missing Cost Management Reader at the gate and passes when clean' {
    Get-StepExit $out 'gate-bad' | Should -Be 1
    Get-StepExit $out 'gate-no-cost-reader' | Should -Be 1
    Get-StepExit $out 'gate-good' | Should -Be 0
    $out | Should -Match 'RESULT gate-good EXIT=0 stored=True'
  }
  It 'cleans up failed-start before claim at $0.00, sets an item hold, and blocks until Clear-AvdDetachedHold' {
    Get-StepExit $out 'failed-start' | Should -Be 2
    $out | Should -Match 'RESULT failed-start EXIT=2 exists=True cost=0(\.0+)? hold=True rgs=0 sched=0 dlSched=0'
    Get-StepExit $out 'gate-held' | Should -Be 1
    $out | Should -Match 'RESULT hold-cleared present=False'
    Get-StepExit $out 'gate-after-clear' | Should -Be 0
  }
  It 'starts detached ACI without secrets in env, tracks Still billing, refuses collect while Running, then cleans up verified finish' {
    Get-StepExit $out 'start' | Should -Be 0
    $out | Should -Match 'RESULT start EXIT=0 guardSched=1 dlSched=1 hasSecret=False hasDigest=True'
    $out | Should -Match 'RESULT status rgs=1 scheds=2'
    Get-StepExit $out 'collect-running' | Should -Be 1
    Get-StepExit $out 'collect-clean' | Should -Be 0
    $out | Should -Match 'RESULT collect-clean EXIT=0 rgs=0 scheds=0 dlSched=0 holds=False'
  }
}
