#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Guards on the remaining compiled Bicep templates (bicep/images/, bicep/recorder/).
# Legacy root bicep/main.bicep and bicep/modules/ were retired under ADR 0078 Wave 1.
# Needs the Bicep CLI on PATH.

BeforeAll {
  $script:bicep = (Get-Command bicep -ErrorAction Stop).Source
  $env:AVD_USERS_GROUP_ID = '00000000-0000-0000-0000-000000000001'
  $env:AVD_ADMINS_GROUP_ID = '00000000-0000-0000-0000-000000000002'
  $env:AVD_SERVICE_PRINCIPAL_ID = '00000000-0000-0000-0000-000000000003'
  $env:AVD_LOCAL_ADMIN_PASSWORD = 'Placeholder-only-for-build-1!'
  function Get-CompiledTemplate([string] $ParameterFile) {
    $raw = & $script:bicep build-params $ParameterFile --stdout 2>&1
    if ($LASTEXITCODE -ne 0) { throw "bicep build-params failed: $raw" }
    (($raw -join "`n") | ConvertFrom-Json -Depth 100).templateJson | ConvertFrom-Json -Depth 100 -AsHashtable
  }
  function Find-Deployment($Template, [string] $Name) {
    foreach ($r in @($Template.resources.Values) + @($Template.resources)) {
      if ($r -is [System.Collections.IDictionary] -and $r['type'] -eq 'Microsoft.Resources/deployments') {
        if ($r['name'] -eq $Name) { return $r }
        $inner = $r['properties']['template']
        if ($inner) { $hit = Find-Deployment $inner $Name; if ($hit) { return $hit } }
      }
    }
  }
}

Describe 'Golden image pipeline templates' {
  It 'defines a Generation 2, Trusted Launch image with accelerated networking and NVMe disk controllers, and federates the build identity to the images environment only' {
    $t = Get-CompiledTemplate 'parameters/images.bicepparam'
    $g = Find-Deployment $t 'avdlz-images-gallery'
    $res = $g['properties']['template']['resources']; if ($res -is [System.Collections.IDictionary]) { $res = @($res.Values) }
    $def = @($res | Where-Object { $_['type'] -eq 'Microsoft.Compute/galleries/images' })[0]
    $def['properties']['hyperVGeneration'] | Should -Be 'V2'
    $f = @{}; foreach ($x in $def['properties']['features']) { $f[$x['name']] = $x['value'] }
    $f['SecurityType'] | Should -Be 'TrustedLaunch'
    $f['IsAcceleratedNetworkSupported'] | Should -Be 'True'
    $f['DiskControllerTypes'] | Should -Be 'SCSI, NVMe'
    $fed = @($res | Where-Object { $_['type'] -eq 'Microsoft.ManagedIdentity/userAssignedIdentities/federatedIdentityCredentials' })[0]
    $fed['properties']['subject'] | Should -Match 'environment:images'
  }

  It 'inlines every image script and the WDOT profile, fetches nothing from this repo, and never publishes to latest' {
    $o = (& $script:bicep build-params 'parameters/images-build.bicepparam' --stdout) -join "`n" | ConvertFrom-Json
    $raw = $o.templateJson
    $raw | Should -Not -Match 'scriptUri'
    $raw | Should -Not -Match 'raw\.githubusercontent\.com'
    foreach ($f in Get-ChildItem 'scripts/image/wdot/profile' -File) {
      $raw.Contains([Convert]::ToBase64String([IO.File]::ReadAllBytes($f.FullName))) | Should -BeTrue -Because "$($f.Name) must be inlined as it is in the repo"
    }
    $src = Get-Content 'bicep/images/build.bicep' -Raw
    foreach ($s in Get-ChildItem 'scripts/image' -Filter '*.ps1' -Recurse) {
      $rel = [IO.Path]::GetRelativePath((Resolve-Path 'scripts/image'), $s.FullName).Replace('\', '/')
      $src | Should -Match ([regex]::Escape("scripts/image/$rel")) -Because "$rel must be a build step"
    }
    $t = $raw | ConvertFrom-Json -Depth 100 -AsHashtable
    $it = @(@($t['resources'].Values) | Where-Object { $_['type'] -eq 'Microsoft.VirtualMachineImages/imageTemplates' })[0]
    $it['properties']['distribute'][0]['excludeFromLatest'] | Should -BeTrue
    $it['properties']['validate']['continueDistributeOnFailure'] | Should -BeFalse
    $it['properties']['vmProfile']['vnetConfig']['containerInstanceSubnetId'] | Should -Not -BeNullOrEmpty
    (($o.parametersJson | ConvertFrom-Json).parameters.buildTimeoutInMinutes.value) | Should -Be 360
  }
}

Describe 'Files the templates load are committed (build/lessons/0027)' {
  It 'tracks every file a Bicep template loads' {
    $tracked = @(git ls-files --full-name | ForEach-Object { $_ })
    $tracked.Count | Should -BeGreaterThan 0 -Because 'the test needs a git checkout'
    $missing = foreach ($file in Get-ChildItem 'bicep' -Filter '*.bicep' -Recurse) {
      $src = Get-Content $file.FullName -Raw
      foreach ($m in [regex]::Matches($src, "load(?:TextContent|JsonContent|FileAsBase64|YamlContent)\('([^']+)'")) {
        $full = [IO.Path]::GetFullPath((Join-Path $file.DirectoryName $m.Groups[1].Value))
        $rel = [IO.Path]::GetRelativePath((Get-Location).Path, $full).Replace('\', '/')
        if ($tracked -notcontains $rel) { "$rel (loaded by $([IO.Path]::GetRelativePath((Get-Location).Path, $file.FullName)))" }
      }
    }
    @($missing) | Should -BeNullOrEmpty -Because 'git add the file; if .gitignore hides it, narrow the rule'
  }
}

Describe 'Pinned tool versions' {
  BeforeAll {
    $root = Join-Path $PSScriptRoot '../..'
    $workflow = Get-Content (Join-Path $root '.github/workflows/validate.yml') -Raw
    $script:pin = @{}
    foreach ($m in [regex]::Matches($workflow, '(?m)^  ([A-Z_]+_VERSION): (\S+)$')) { $script:pin[$m.Groups[1].Value] = $m.Groups[2].Value }
    $script:hook = Get-Content (Join-Path $root '.claude/hooks/session-start.sh') -Raw
  }
  It 'pins every tool in validate.yml and fetches no latest release' {
    foreach ($k in 'BICEP_VERSION', 'PSSCRIPTANALYZER_VERSION', 'PESTER_VERSION') { $script:pin[$k] | Should -Not -BeNullOrEmpty -Because $k }
    Get-Content (Join-Path $PSScriptRoot '../../.github/workflows/validate.yml') -Raw | Should -Not -Match 'releases/latest|MinimumVersion'
    $script:hook | Should -Not -Match 'releases/latest|MinimumVersion'
  }
  It 'uses the same versions in the session hook' {
    $script:hook | Should -Match ([regex]::Escape("bicep/releases/download/$($script:pin.BICEP_VERSION)/"))
    $script:hook | Should -Match ([regex]::Escape("PSScriptAnalyzer/releases/download/$($script:pin.PSSCRIPTANALYZER_VERSION)/"))
    $script:hook | Should -Match ([regex]::Escape("Save-Module Pester -RequiredVersion $($script:pin.PESTER_VERSION) "))
    $script:hook | Should -Match ([regex]::Escape("grep -q 'version $($script:pin.BICEP_VERSION.TrimStart('v')) '"))
    $script:hook | Should -Match ([regex]::Escape("modules/Pester/$($script:pin.PESTER_VERSION)"))
  }
  It 'reads IDs and emails from secrets, never variables (Actions logs of a public repo print variables unmasked)' {
    foreach ($f in Get-ChildItem (Join-Path $PSScriptRoot '../../.github/workflows') -Filter '*.yml') {
      Get-Content $f.FullName -Raw | Should -Not -Match 'vars\.[A-Z_]*(_ID|EMAIL)\b' -Because $f.Name
    }
  }
  It 'builds images with the Bicep version CI checks' {
    Get-Content (Join-Path $PSScriptRoot '../../.github/workflows/image-build.yml') -Raw | Should -Match ([regex]::Escape("bicep/releases/download/$($script:pin.BICEP_VERSION)/"))
  }
}

Describe 'Deadline teardown for sandbox batches (decision 0021)' {
  BeforeAll {
    $raw = & $script:bicep build bicep/recorder/main.bicep --stdout 2>&1
    if ($LASTEXITCODE -ne 0) { throw "bicep build failed: $raw" }
    $script:t = ($raw -join "`n") | ConvertFrom-Json -Depth 100 -AsHashtable
    $script:role = @($t.resources.Values + @($t.resources) | Where-Object { $_ -is [System.Collections.IDictionary] -and $_['type'] -eq 'Microsoft.Authorization/roleDefinitions' -and $_['properties']['roleName'] -like '*AVD sandbox deadline teardown*' })[0]
  }
  It 'is on unless the operator leaves it out, and needs a pinned runbook' {
    $t.parameters.deadlineRunbookUri.defaultValue | Should -Be ''
    "$($role['condition'])" | Should -Be "[variables('hasDeadline')]"
    $t.variables.hasDeadline | Should -Match 'deadlineRunbookUri'
  }
  It 'lets its identity read and delete resource groups and deallocate VMs, and nothing else' {
    $p = $role['properties']['permissions'][0]
    @($p['actions'] | Sort-Object) | Should -Be @(
      'Microsoft.Compute/virtualMachines/deallocate/action', 'Microsoft.Compute/virtualMachines/read',
      'Microsoft.Resources/subscriptions/resourceGroups/delete', 'Microsoft.Resources/subscriptions/resourceGroups/read')
    @($p['dataActions']) | Where-Object { $_ } | Should -BeNullOrEmpty
  }
  It 'reaches only the records container of the run store' {
    $src = Get-Content bicep/recorder/deadline.bicep -Raw
    $src | Should -Match "scope: records"
    ([regex]::Matches($src, "Microsoft.Authorization/roleAssignments")).Count | Should -Be 1
  }
}

Describe 'Detached sandbox runner guard, central run store, and target RBAC' {
  It 'defines runnerBlobRole in recorder/main.bicep with read/write/add only and no blobs/delete' {
    $raw = (& $script:bicep build bicep/recorder/main.bicep --stdout) -join "`n"
    $m = $raw | ConvertFrom-Json -Depth 50 -AsHashtable
    $runnerRole = @($m.resources.Values + @($m.resources) | Where-Object {
      $_ -is [System.Collections.IDictionary] -and $_['type'] -eq 'Microsoft.Authorization/roleDefinitions' -and $_['properties']['roleName'] -like '*AVD detached runner run-store access*'
    })[0]
    $runnerRole | Should -Not -BeNullOrEmpty
    $p = $runnerRole['properties']['permissions'][0]
    @($p['actions']) | Where-Object { $_ } | Should -BeNullOrEmpty
    @($p['dataActions'] | Sort-Object) | Should -Be @(
      'Microsoft.Storage/storageAccounts/blobServices/containers/blobs/add/action',
      'Microsoft.Storage/storageAccounts/blobServices/containers/blobs/read',
      'Microsoft.Storage/storageAccounts/blobServices/containers/blobs/write'
    )
    ($p['dataActions'] -join ',') | Should -Not -Match 'delete'
    $src = Get-Content bicep/recorder/main.bicep -Raw
    $src | Should -Match "probe/\*"
    $src | Should -Match "approval\.json"
    (Get-Content bicep/recorder/store.bicep -Raw) | Should -Match "detached-logs"
  }

  It 'keeps runner read-only on approvals container in guard.bicep with shared-key disabled' {
    $guardRaw = (& $script:bicep build bicep/recorder/guard.bicep --stdout) -join "`n"
    $guardRaw | Should -Match 'id-avdlz-runner'
    $guardRaw | Should -Match 'aa-avdlz-guard'
    $resSrc = Get-Content bicep/recorder/guard-resources.bicep -Raw
    $resSrc | Should -Match "allowSharedKeyAccess:\s*false"
    $resSrc | Should -Match "name:\s*'approvals'"
    $resSrc | Should -Match 'blobDataReader'
    $resSrc | Should -Match 'runnerApprovalsReader'
  }

  It 'restricts target RBAC assignments and guard stop role in runner-target.bicep' {
    $rtRaw = (& $script:bicep build bicep/recorder/runner-target.bicep --stdout) -join "`n"
    $m = $rtRaw | ConvertFrom-Json -Depth 50 -AsHashtable
    $stopRole = @($m.resources.Values + @($m.resources) | Where-Object {
      $_ -is [System.Collections.IDictionary] -and $_['type'] -eq 'Microsoft.Authorization/roleDefinitions' -and $_['properties']['roleName'] -like '*AVD detached runner guard stop*'
    })[0]
    $stopRole | Should -Not -BeNullOrEmpty
    @($stopRole['properties']['permissions'][0]['actions'] | Sort-Object) | Should -Be @(
      'Microsoft.ContainerInstance/containerGroups/read',
      'Microsoft.ContainerInstance/containerGroups/stop/action'
    )
    $contract = (Get-Content contracts/runner-assignable-roles.json -Raw | ConvertFrom-Json -AsHashtable)
    $contract.roles.Count | Should -BeGreaterOrEqual 11
    $contract.excludedRoleIds.Count | Should -BeGreaterOrEqual 4
    $rtSrc = Get-Content bicep/recorder/runner-target.bicep -Raw
    foreach ($r in $contract.roles) {
      $rtSrc | Should -Match $r.id
    }
    foreach ($ex in $contract.excludedRoleIds) {
      $rtSrc | Should -Not -Match ("assignableRoleGuids\s*=.*$ex")
    }
  }
}
