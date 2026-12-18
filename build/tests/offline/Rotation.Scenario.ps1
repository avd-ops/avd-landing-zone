# Blue/green host rotation (scripts/ops/Invoke-AvdHostRotation.ps1, image pipeline spec section 6.5) against the
# mocked landing zone: two hosts on version 1 (avdlzdsh-001 with one session, 002 idle) move to version 2 as
# generation a, run by run, the way an operator runs it again after each wait. Then a rotation rolled back
# before Remove, and one back to the previous version after it. deploy.sh runs against the fake az in deploybin, as in Deploy.Scenario.ps1.
. (Join-Path $PSScriptRoot 'Initialize-OfflineScenario.ps1')
$global:St.unregistered = @()
$env:PATH = (Join-Path $PSScriptRoot 'deploybin') + [IO.Path]::PathSeparator + $env:PATH
$env:FAKE_AZ_LOG = Join-Path ([IO.Path]::GetTempPath()) "avdlz-rotation-az-$PID.log"
$env:FAKE_HOSTS_RG_EXISTS = 'true'; $env:FAKE_DEPLOY_EXIT = '0'; $env:FAKE_NOT_RUNNING = ''
$gal = '/subscriptions/00000000-aaaa-bbbb-cccc-000000000001/resourceGroups/rg-avdlz-images/providers/Microsoft.Compute/galleries/galavdlz/images/win11-avd'
$v1 = "$gal/versions/2026.1004.1"; $v2 = "$gal/versions/2026.1101.1"
$p = @{ NamePrefix = 'avdlz'; Environment = 'dev' }

function Reset-Rotation {
  $global:St.rotation = @{
    tags = @{ 'avdlz-image' = $v1 }
    hosts = @{ 'avdlzdsh-001' = @{ status = 'Available'; sessions = 1; allowNew = $true }; 'avdlzdsh-002' = @{ status = 'Available'; sessions = 0; allowNew = $true } }
    vmsGone = @(); vmsSlow = @(); excluded = @(); galleryTags = @(); runs = @(); messages = 0; signedOut = 0
    deployment = @{
      sessionHostNamePrefix = @{ value = 'avdlzdsh' }; sessionHostCount = @{ value = 2 }; sessionHostVmSize = @{ value = 'Standard_D4as_v5' }
      maxSessionLimit = @{ value = 4 }; avdUsersGroupObjectId = @{ value = '11111111-1111-1111-1111-111111111111' }
      avdAdminsGroupObjectId = @{ value = '22222222-2222-2222-2222-222222222222' }; startVmOnConnect = @{ value = $true }
    }
  }
}
function Add-Generation([string] $Status, [string[]] $Names = @('avdlzdsha-001', 'avdlzdsha-002')) {
  foreach ($n in $Names) { $global:St.rotation.hosts[$n] = @{ status = $Status; sessions = 0; allowNew = $true } }
}
# The rotation's own deployment record, as Azure keeps it after Cloud Shell disconnects, under the name the
# rotation recorded. A routine deployment just before it never counts as the rotation's.
function Set-RotationRun([string] $State) {
  $name = ($global:St.rotation.tags['avdlz-rotation'] | ConvertFrom-Json).deploy
  $global:St.rotation.runs = @(@{ name = 'avdlz-dev-20261021-000000'; state = 'Succeeded'; timestamp = [datetime]::UtcNow.ToString('o') }, @{ name = $name; state = $State; timestamp = [datetime]::UtcNow.ToString('o') })
}
# Moves the recorded deadline or notice into the past, as if the operator came back later.
function Set-RotationTime([string] $Key) {
  $s = $global:St.rotation.tags['avdlz-rotation'] | ConvertFrom-Json
  $s | Add-Member -NotePropertyName $Key -NotePropertyValue ([datetime]::UtcNow.AddHours(-1).ToString('yyyy-MM-ddTHH:mmZ')) -Force
  $global:St.rotation.tags['avdlz-rotation'] = $s | ConvertTo-Json -Compress
}
function Show-Rotation([string] $Step) {
  $ro = $global:St.rotation; $t = $ro.tags
  $phase = if ($t['avdlz-rotation']) { ($t['avdlz-rotation'] | ConvertFrom-Json).phase } else { '' }
  $hosts = @($ro.hosts.Keys | Sort-Object | Where-Object { -not $ro.hosts[$_].deleted } | ForEach-Object { '{0}:{1}' -f $_, $(if ($ro.hosts[$_].allowNew) { 'open' } else { 'drain' }) })
  Write-Host ("RESULT $Step-state phase={0} image={1} gen={2} next={3} previous={4} hosts={5} vmsGone={6} messages={7} signedOut={8} gallery={9}" -f `
      $phase, ($t['avdlz-image'] -replace '^.*/versions/', ''), $t['avdlz-generation'], ($t['avdlz-image-next'] -replace '^.*/versions/', ''), ($t['avdlz-image-previous'] -replace '^.*/versions/', ''),
      ($hosts -join ','), ($ro.vmsGone -join ','), $ro.messages, $ro.signedOut, (@($ro.galleryTags | ForEach-Object { $_ -replace '^(\w+) .*/versions/', '$1 ' }) -join ','))
  Write-Host "RESULT $Step-excluded $(@($ro.excluded | Where-Object { $_ } | Sort-Object) -join ',')"
  Write-Host "RESULT $Step-deploy $(@(Get-Content $env:FAKE_AZ_LOG -ErrorAction SilentlyContinue | Where-Object { $_ -like 'deploy-env *' -or $_ -like 'az deployment sub create*' } | ForEach-Object { $_ -replace '^az deployment sub create .*', 'create' -replace '/subscriptions/[^"\s]*/versions/', '' }) -join ';')"
  Remove-Item $env:FAKE_AZ_LOG -ErrorAction SilentlyContinue
}

Reset-Rotation
# Refused before anything changes: the version the pool already runs, then too little quota for both generations.
Invoke-ScenarioStep 'same-image' { & ./scripts/ops/Invoke-AvdHostRotation.ps1 @p -ImageId $v1 }
Show-Rotation 'same-image'
Invoke-ScenarioStep 'no-quota' { & ./scripts/ops/Invoke-AvdHostRotation.ps1 @p -ImageId $v2 }
Show-Rotation 'no-quota'
$global:St.quotaLimit = 40
# A parameter file for another landing zone, and Azure CLI on another subscription: refused before any tag changes.
Invoke-ScenarioStep 'wrong-file' { & ./scripts/ops/Invoke-AvdHostRotation.ps1 @p -ImageId $v2 -ParameterFile parameters/test.bicepparam }
Show-Rotation 'wrong-file'
$env:FAKE_AZ_SUB = '99999999-0000-0000-0000-000000000099'
Invoke-ScenarioStep 'cli-sub' { & ./scripts/ops/Invoke-AvdHostRotation.ps1 @p -ImageId $v2 }
Show-Rotation 'cli-sub'
$env:FAKE_AZ_SUB = ''

# deploy.sh never reads the runbook from master (avd-ops decision 0008): pin it as an operator can.
$env:AVD_RUNBOOK_URI = 'https://raw.githubusercontent.com/contoso/avd-landing-zone/0000000/scripts/automation/Invoke-AvdPowerAction.ps1'
# Deploy: deploy.sh adds generation a with the last deployment's settings; the new hosts haven't registered.
Invoke-ScenarioStep 'deploy' { & ./scripts/ops/Invoke-AvdHostRotation.ps1 @p -ImageId $v2 -DeadlineHours 24 }
Show-Rotation 'deploy'
# Cloud Shell disconnected while Azure still deploys: wait for it, don't start another.
Set-RotationRun 'Running'
Invoke-ScenarioStep 'deploy-running' { & ./scripts/ops/Invoke-AvdHostRotation.ps1 @p }
Show-Rotation 'deploy-running'
# It failed with one of two hosts registered: deploy again.
Set-RotationRun 'Failed'
Add-Generation 'Available' @('avdlzdsha-001')
Invoke-ScenarioStep 'deploy-retry' { & ./scripts/ops/Invoke-AvdHostRotation.ps1 @p }
Show-Rotation 'deploy-retry'
Set-RotationRun 'Succeeded'
# Registered but not yet Available, or Available with no health checks reported yet: wait, without deploying again.
Add-Generation 'Unavailable'
$global:St.rotation.hosts['avdlzdsha-001'] = @{ status = 'Available'; sessions = 0; allowNew = $true; noChecks = $true }
Invoke-ScenarioStep 'hosts-wait' { & ./scripts/ops/Invoke-AvdHostRotation.ps1 @p }
Show-Rotation 'hosts-wait'
# Ready: the pool records the new image and generation, and the old hosts drain with a message.
Add-Generation 'Available'
$global:St.rotation.hosts['avdlzdsha-001'].extraChecks = @(@{ healthCheckName = '31'; healthCheckResult = '16'; additionalFailureDetails = @{ errorCode = 0; message = '{"AnyActiveWindowsUpdatePresent":true,"UpdatesAvailable":4}' } })
Invoke-ScenarioStep 'drain' { & ./scripts/ops/Invoke-AvdHostRotation.ps1 @p }
Show-Rotation 'drain'
Write-Host "RESULT gallery-key $($global:St.rotation.galleryKey)"
# The deadline asked for at the start, although the runs since were given no -DeadlineHours.
Write-Host "RESULT drain-deadline $(($global:St.rotation.tags['avdlz-rotation'] | ConvertFrom-Json).deadline)"
# After the deadline: nobody is signed out without -LogOffAtDeadline; with it, a notice, then sign-out.
Set-RotationTime 'deadline'
Invoke-ScenarioStep 'deadline' { & ./scripts/ops/Invoke-AvdHostRotation.ps1 @p }
Show-Rotation 'deadline'
# A budget lock between runs: the rotation waits for Resume. Resume reopens every host; the next run drains
# the retiring ones again.
$global:St.rotation.tags['avdlz-power-lock'] = 'budget 2026-10-21T03:00:00Z'
Invoke-ScenarioStep 'locked' { & ./scripts/ops/Invoke-AvdHostRotation.ps1 @p -Rollback }
Show-Rotation 'locked'
$global:St.rotation.tags.Remove('avdlz-power-lock')
foreach ($n in 'avdlzdsh-001', 'avdlzdsh-002') { $global:St.rotation.hosts[$n].allowNew = $true }
$global:St.rotation.excluded = @()
Invoke-ScenarioStep 'resumed' { & ./scripts/ops/Invoke-AvdHostRotation.ps1 @p }
Show-Rotation 'resumed'
Invoke-ScenarioStep 'notice' { & ./scripts/ops/Invoke-AvdHostRotation.ps1 @p -LogOffAtDeadline }
Show-Rotation 'notice'
Set-RotationTime 'notice'
Invoke-ScenarioStep 'logoff' { & ./scripts/ops/Invoke-AvdHostRotation.ps1 @p -LogOffAtDeadline }
Show-Rotation 'logoff'
# Reopened again after the sign-out, and a user connects before the re-drain: that session counts, so the
# host waits instead of being removed with the user on it.
$global:St.rotation.hosts['avdlzdsh-001'].allowNew = $true
$global:St.rotation.hosts['avdlzdsh-001'].connectOnDrain = $true
Invoke-ScenarioStep 'reopened' { & ./scripts/ops/Invoke-AvdHostRotation.ps1 @p }
Show-Rotation 'reopened'
$global:St.rotation.hosts['avdlzdsh-001'].sessions = 0
# A removal that stopped before deleting anything, then a Lock and Resume reopened a host and a user
# connected: Remove keeps the session gates, so the host waits for the deadline rules, not deletion.
$rs = $global:St.rotation.tags['avdlz-rotation'] | ConvertFrom-Json
$rs.phase = 'Remove'; $rs.PSObject.Properties.Remove('notice')
$global:St.rotation.tags['avdlz-rotation'] = $rs | ConvertTo-Json -Compress
$global:St.rotation.hosts['avdlzdsh-001'].allowNew = $true
$global:St.rotation.hosts['avdlzdsh-001'].connectOnDrain = $true
Invoke-ScenarioStep 'remove-occupied' { & ./scripts/ops/Invoke-AvdHostRotation.ps1 @p -LogOffAtDeadline }
Show-Rotation 'remove-occupied'
$global:St.rotation.hosts['avdlzdsh-001'].sessions = 0
# Remove: the old session hosts and VMs go; the device objects are listed to delete by hand. One VM is still
# deleting when the run stops; the next run finds it by its name although its session host is gone.
$global:St.rotation.vmsSlow = @('avdlzdsh-002')
Invoke-ScenarioStep 'remove' { & ./scripts/ops/Invoke-AvdHostRotation.ps1 @p }
Show-Rotation 'remove'
Invoke-ScenarioStep 'remove-resume' { & ./scripts/ops/Invoke-AvdHostRotation.ps1 @p }
Show-Rotation 'remove-resume'
# After Remove, a rollback is a rotation back to the previous version: it frees the version it leaves.
$global:St.rotation.galleryTags = @()
Invoke-ScenarioStep 'back-deploy' { & ./scripts/ops/Invoke-AvdHostRotation.ps1 @p -Rollback }
Add-Generation 'Available' @('avdlzdshb-001', 'avdlzdshb-002')
Set-RotationRun 'Succeeded'
Invoke-ScenarioStep 'back-finish' { & ./scripts/ops/Invoke-AvdHostRotation.ps1 @p }
Show-Rotation 'back-finish'

# Rolled back before Remove: the original hosts take sessions again, the new ones drain and go.
Reset-Rotation
Invoke-ScenarioStep 'rb-deploy' { & ./scripts/ops/Invoke-AvdHostRotation.ps1 @p -ImageId $v2 -StopBefore Drain }
Show-Rotation 'rb-deploy'
# Not while Azure is still deploying the hosts the rollback would remove.
Set-RotationRun 'Running'
Invoke-ScenarioStep 'rb-running' { & ./scripts/ops/Invoke-AvdHostRotation.ps1 @p -Rollback }
Show-Rotation 'rb-running'
Set-RotationRun 'Succeeded'
Add-Generation 'Available'
# -StopBefore pauses once at each cutover point: before the old hosts drain (nothing on the pool changes;
# the rotation recorded the pause, so this run needs no switch), then, with no one left on them, before
# they are removed. Once past a point, asking to stop before it is refused.
Invoke-ScenarioStep 'rb-paused' { & ./scripts/ops/Invoke-AvdHostRotation.ps1 @p }
Show-Rotation 'rb-paused'
Write-Host "RESULT rb-paused-stop $(($global:St.rotation.tags['avdlz-rotation'] | ConvertFrom-Json).stop)"
$global:St.rotation.hosts['avdlzdsh-001'].sessions = 0
Invoke-ScenarioStep 'rb-drain' { & ./scripts/ops/Invoke-AvdHostRotation.ps1 @p -StopBefore Remove }
Show-Rotation 'rb-drain'
Invoke-ScenarioStep 'stop-past' { & ./scripts/ops/Invoke-AvdHostRotation.ps1 @p -StopBefore Drain }
Show-Rotation 'rb-drain'
# A preview changes nothing.
$global:Calls.Clear()
Invoke-ScenarioStep 'rollback-whatif' { & ./scripts/ops/Invoke-AvdHostRotation.ps1 @p -Rollback -WhatIf }
Write-Host "RESULT rollback-whatif-writes $(@($global:Calls | Where-Object { $_ -match '^ARM (PATCH|PUT|POST|DELETE)' }).Count)"
# The original hosts were stopped meanwhile: the new ones keep serving until they are started again.
$global:St.rotation.hosts['avdlzdsh-001'].status = 'Unavailable'
Invoke-ScenarioStep 'rollback-stopped' { & ./scripts/ops/Invoke-AvdHostRotation.ps1 @p -Rollback }
Show-Rotation 'rollback-stopped'
$global:St.rotation.hosts['avdlzdsh-001'].status = 'Available'
Invoke-ScenarioStep 'rollback' { & ./scripts/ops/Invoke-AvdHostRotation.ps1 @p -Rollback }
Show-Rotation 'rollback'
# The pool runs the previous version again, so there is nothing left to roll back to.
Invoke-ScenarioStep 'rollback-again' { & ./scripts/ops/Invoke-AvdHostRotation.ps1 @p -Rollback }
Show-Rotation 'rollback-again'
# Remove with Microsoft Graph auth: deletes Entra ID devices (by VM tag ID when present, else by displayName) even when Intune fails with 403.
Reset-Rotation
$global:St.rotation.tags = @{
  'avdlz-image'          = $v1
  'avdlz-generation'     = 'a'
  'avdlz-image-next'     = $v2
  'avdlz-image-previous' = $v1
  'avdlz-rotation'       = (ConvertTo-AvdRotationTag @{ phase = 'Wait'; from = 'b'; to = 'a'; version = 'rollback'; deadline = [datetime]::UtcNow.AddHours(1).ToString('yyyy-MM-ddTHH:mm:ssZ'); rollback = $true })
}
$global:St.rotation.hosts = @{
  'avdlzdsha-001' = @{ status = 'Available'; sessions = 0; allowNew = $true }
  'avdlzdshb-001' = @{ status = 'Available'; sessions = 0; allowNew = $false }
  'avdlzdshb-002' = @{ status = 'Available'; sessions = 0; allowNew = $false; entraDeviceId = 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee' }
}
$global:MgCtx = [pscustomobject]@{ TenantId = '55555555-5555-5555-5555-555555555555'; Scopes = @('Device.ReadWrite.All'); ClientId = $null; AuthType = 'Delegated' }
$global:St.intuneForbidden = $true
$global:Calls.Clear()
Invoke-ScenarioStep 'remove-with-graph' { & ./scripts/ops/Invoke-AvdHostRotation.ps1 @p }
Write-Host "RESULT remove-with-graph-deletes $(@($global:Calls | Where-Object { $_ -match '^GRAPH DELETE v1\.0/devices/' }) -join ',')"
# Remove under a federated OIDC app identity (Account.Type = ClientAssertion, no pre-existing MgContext): connects Graph automatically via Get-AzAccessToken.
$global:St.rotation.tags = @{
  'avdlz-image'          = $v1
  'avdlz-generation'     = 'a'
  'avdlz-image-next'     = $v2
  'avdlz-image-previous' = $v1
  'avdlz-rotation'       = (ConvertTo-AvdRotationTag @{ phase = 'Wait'; from = 'b'; to = 'a'; version = 'rollback'; deadline = [datetime]::UtcNow.AddHours(1).ToString('yyyy-MM-ddTHH:mm:ssZ'); rollback = $true })
}
$global:St.rotation.hosts = @{
  'avdlzdsha-001' = @{ status = 'Available'; sessions = 0; allowNew = $true }
  'avdlzdshb-001' = @{ status = 'Available'; sessions = 0; allowNew = $false }
  'avdlzdshb-002' = @{ status = 'Available'; sessions = 0; allowNew = $false; entraDeviceId = 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee' }
}
$global:St.accountType = 'ClientAssertion'
$global:MgCtx = $null
$global:St.intuneForbidden = $true
$global:Calls.Clear()
Invoke-ScenarioStep 'remove-with-oidc-app' { & ./scripts/ops/Invoke-AvdHostRotation.ps1 @p }
Write-Host "RESULT remove-with-oidc-app-deletes $(@($global:Calls | Where-Object { $_ -match '^GRAPH DELETE v1\.0/devices/' }) -join ',')"
$global:St.accountType = $null
$global:MgCtx = $null
$global:St.intuneForbidden = $false
$global:St.rotation = $null
Remove-Item $env:FAKE_AZ_LOG -ErrorAction SilentlyContinue
