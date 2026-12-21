#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Guards on the compiled Bicep template for failures seen in real deployments.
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

Describe 'NAT Gateway public IP zones' {
  # build/lessons/0001: the AVM nat-gateway module defaults its public IP to zones 1-3,
  # which fails in regions without availability zones (North Central US).
  It 'follows the landing zone availabilityZones instead of the module default' {
    $t = Get-CompiledTemplate 'parameters/dev.bicepparam'
    $network = Find-Deployment $t 'avdlz-network'
    $network['properties']['parameters']['availabilityZones'] | Should -Not -BeNullOrEmpty
    $nat = Find-Deployment $network['properties']['template'] 'nat-gateway'
    $pip = $nat['properties']['parameters']['publicIPAddresses']['value'][0]
    $pip['availabilityZones'] | Should -Match "empty\(parameters\('availabilityZones'\)\)"
  }
}

Describe 'Region override' {
  It 'takes the region from AVD_LOCATION and defaults when it is empty' {
    $env:AVD_LOCATION = 'westus2'
    try { (& $script:bicep build-params 'parameters/dev.bicepparam' --stdout | ConvertFrom-Json).parametersJson | Should -Match '"location":\s*\{\s*"value":\s*"westus2"' }
    finally { $env:AVD_LOCATION = '' }
    (& $script:bicep build-params 'parameters/dev.bicepparam' --stdout | ConvertFrom-Json).parametersJson | Should -Match '"location":\s*\{\s*"value":\s*"northcentralus"'
  }
}

Describe 'Sizing overrides' {
  # The deployment portal's sizing step passes these through deploy.sh and the preflight.
  # Set-but-empty must fall back to the file's value (build/lessons/0004).
  It 'takes host count, size, sessions and profile quota from the environment, and defaults when empty' {
    foreach ($file in 'parameters/dev.bicepparam', 'parameters/test.bicepparam', 'parameters/prod.bicepparam') {
      $env:AVD_SESSION_HOST_COUNT = '3'; $env:AVD_SESSION_HOST_VM_SIZE = 'Standard_D8as_v5'; $env:AVD_MAX_SESSION_LIMIT = '16'; $env:AVD_PROFILE_QUOTA_GIB = '600'
      try { $p = ((& $script:bicep build-params $file --stdout | ConvertFrom-Json).parametersJson | ConvertFrom-Json).parameters }
      finally { $env:AVD_SESSION_HOST_COUNT = ''; $env:AVD_SESSION_HOST_VM_SIZE = ''; $env:AVD_MAX_SESSION_LIMIT = ''; $env:AVD_PROFILE_QUOTA_GIB = '' }
      $p.sessionHostCount.value | Should -Be 3
      $p.sessionHostVmSize.value | Should -Be 'Standard_D8as_v5'
      $p.maxSessionLimit.value | Should -Be 16
      $p.profileShareQuotaGiB.value | Should -Be 600
      $d = ((& $script:bicep build-params $file --stdout | ConvertFrom-Json).parametersJson | ConvertFrom-Json).parameters
      $d.sessionHostVmSize.value | Should -Be 'Standard_E4as_v5'   # memory-optimized default for multi-session
      $d.maxSessionLimit.value | Should -Be 8
    }
  }

  # The portal's Cost step passes these through deploy.sh (--auto-shutdown, --start-vm-on-connect).
  It 'takes the scheduled stop and Start VM on Connect from the environment; none = no scheduled stop' {
    $read = { param($file) ((& $script:bicep build-params $file --stdout | ConvertFrom-Json).parametersJson | ConvertFrom-Json).parameters }
    foreach ($case in @(
        @{ file = 'parameters/dev.bicepparam'; time = ''; svmoc = ''; expectTime = '20:00'; expectSvmoc = $true },
        @{ file = 'parameters/prod.bicepparam'; time = ''; svmoc = ''; expectTime = ''; expectSvmoc = $true },
        @{ file = 'parameters/dev.bicepparam'; time = 'none'; svmoc = 'false'; expectTime = ''; expectSvmoc = $false },
        @{ file = 'parameters/prod.bicepparam'; time = '18:30'; svmoc = 'true'; expectTime = '18:30'; expectSvmoc = $true })) {
      $env:AVD_AUTO_SHUTDOWN_TIME = $case.time; $env:AVD_START_VM_ON_CONNECT = $case.svmoc
      try { $p = & $read $case.file } finally { $env:AVD_AUTO_SHUTDOWN_TIME = ''; $env:AVD_START_VM_ON_CONNECT = '' }
      $p.autoShutdownTime.value | Should -Be $case.expectTime -Because "$($case.file) time='$($case.time)'"
      $p.startVmOnConnect.value | Should -Be $case.expectSvmoc -Because "$($case.file) svmoc='$($case.svmoc)'"
    }
  }
}

Describe 'Auto shutdown' {
  # decision 0011: a runbook started by a schedule and by the budget's action group.
  It 'deploys the runbook, the dev schedule and the runbook identity''s roles' {
    $t = Get-CompiledTemplate 'parameters/dev.bicepparam'
    $auto = Find-Deployment $t 'avdlz-auto-shutdown'
    $auto | Should -Not -BeNullOrEmpty
    $inner = $auto['properties']['template']
    $res = @($inner['resources'].Values) + @($inner['resources']) | Where-Object { $_ -is [System.Collections.IDictionary] }
    ($res | Where-Object type -eq 'Microsoft.Automation/automationAccounts/runbooks')['properties']['runbookType'] | Should -Be 'PowerShell'
    ($res | Where-Object type -eq 'Microsoft.Automation/automationAccounts')['properties']['disableLocalAuth'] | Should -BeTrue
    $wf = @($res | Where-Object type -eq 'Microsoft.Logic/workflows')
    $wf.Count | Should -Be 2
    ($wf | ForEach-Object { $_['properties']['definition']['triggers'] | ConvertTo-Json -Depth 10 }) -join ' ' | Should -Match 'Recurrence'
    # format() escapes the braces: '@{{guid()}}' becomes the Logic Apps expression '@{guid()}'.
    ($inner['functions'] | ConvertTo-Json -Depth 20) | Should -Match 'jobs/@\{\{guid\(\)\}\}'
    ($inner['functions'] | ConvertTo-Json -Depth 20) | Should -Match 'ManagedServiceIdentity'
    $p = ((& $script:bicep build-params 'parameters/dev.bicepparam' --stdout | ConvertFrom-Json).parametersJson | ConvertFrom-Json).parameters
    $p.autoShutdownTime.value | Should -Be '20:00'
    $p.autoShutdownRunbookUri.value | Should -Match '^https://raw\.githubusercontent\.com/.+/scripts/automation/Invoke-AvdPowerAction\.ps1$'
    ($t['variables']['roleIds'] | ConvertTo-Json) | Should -Match '082f0a83-3be5-4ba1-904c-961cca79b387'
    (Find-Deployment $t 'avdlz-auto-shutdown-rbac-hosts') | Should -Not -BeNullOrEmpty
    (Find-Deployment $t 'avdlz-auto-shutdown-rbac-avd') | Should -Not -BeNullOrEmpty
  }
  It 'has the budget call the auto-shutdown action group' {
    $t = Get-CompiledTemplate 'parameters/prod.bicepparam'
    $gov = @($t['resources'].Values) + @($t['resources']) | Where-Object { $_ -is [System.Collections.IDictionary] -and $_['name'] -match 'avdlz-governance' }
    ($gov['properties']['parameters']['budgetActionGroupId'] | ConvertTo-Json) | Should -Match "budgetActionGroupId"
    $budget = @($gov['properties']['template']['resources'].Values) + @($gov['properties']['template']['resources']) | Where-Object { $_ -is [System.Collections.IDictionary] -and $_['type'] -eq 'Microsoft.Consumption/budgets' }
    ($budget['properties']['notifications'] | ConvertTo-Json) | Should -Match 'contactGroups'
  }
  It 'takes an empty AVD_MONTHLY_BUDGET as no budget (build/lessons/0004)' {
    foreach ($file in 'parameters/dev.bicepparam', 'parameters/prod.bicepparam') {
      $env:AVD_MONTHLY_BUDGET = ''
      ((& $script:bicep build-params $file --stdout | ConvertFrom-Json).parametersJson | ConvertFrom-Json).parameters.monthlyBudgetAmount.value | Should -Be 0
    }
  }
}

Describe 'A second landing zone beside dev (parameters/test.bicepparam, docs/demo.md)' {
  It 'is dev''s footprint under its own names, and leaves the subscription-wide pieces to dev' {
    $read = { param($file) ((& $script:bicep build-params $file --stdout | ConvertFrom-Json).parametersJson | ConvertFrom-Json).parameters }
    $dev = & $read 'parameters/dev.bicepparam'; $test = & $read 'parameters/test.bicepparam'
    $test.environmentName.value | Should -Be 'test'
    $test.deploySubscriptionSettings.value | Should -BeFalse
    $dev.PSObject.Properties.Name | Should -Not -Contain 'deploySubscriptionSettings'   # dev owns them (default true)
    foreach ($p in 'namePrefix', 'sessionHostCount', 'sessionHostVmSize', 'profileShareQuotaGiB', 'enableProfileBackup', 'enableDefenderForCloud', 'autoShutdownTime') {
      ($test.$p.value | ConvertTo-Json -Compress) | Should -Be ($dev.$p.value | ConvertTo-Json -Compress) -Because $p
    }
  }
  It 'turns off the policy guardrails and the activity log export when deploySubscriptionSettings is false' {
    $t = Get-CompiledTemplate 'parameters/test.bicepparam'
    $gov = Find-Deployment $t "[take(format('avdlz-governance-{0}-{1}', variables('baseName'), parameters('location')), 64)]"
    $gov.properties.parameters.enablePolicyGuardrails.value | Should -Be "[and(parameters('enablePolicyGuardrails'), parameters('deploySubscriptionSettings'))]"
    $gov.properties.parameters.deployActivityLog.value | Should -Be "[parameters('deploySubscriptionSettings')]"
  }
}


Describe 'Golden image pipeline templates' {
  # build/specs/image-pipeline-spec.md. The landing zone only changes when the build subnets are asked for.
  It 'adds the build subnets only with AVD_IMAGE_BUILD_SUBNETS=true (set-but-empty = off, lesson 0004)' {
    $read = { param($v) $env:AVD_IMAGE_BUILD_SUBNETS = $v; try { ((& $script:bicep build-params 'parameters/dev.bicepparam' --stdout | ConvertFrom-Json).parametersJson | ConvertFrom-Json).parameters.deployImageBuildSubnets.value } finally { $env:AVD_IMAGE_BUILD_SUBNETS = '' } }
    & $read '' | Should -BeFalse
    & $read 'true' | Should -BeTrue
    $network = Find-Deployment (Get-CompiledTemplate 'parameters/prod.bicepparam') 'avdlz-network'
    $network['properties']['parameters']['deployImageBuildSubnets'] | Should -Not -BeNullOrEmpty
  }

  It 'gives both build subnets an NSG and the hosts'' egress, and delegates the container subnet to ACI' {
    $raw = (& $script:bicep build 'bicep/modules/network.bicep' --stdout) -join "`n"
    $raw | Should -Match "'snet-image-build'"
    $raw | Should -Match "'snet-image-aci'"
    $raw | Should -Match 'Microsoft.ContainerInstance/containerGroups'
    $raw | Should -Match 'nsg-image-build'
  }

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

Describe 'Connection logs for Verify access (decision 0014)' {
  # Test-AvdUserConnection.ps1 reads WVDConnections (host pool), WVDErrors and WVDCheckpoints (host pool,
  # app group, workspace). They arrive only while each diagnostic setting sends allLogs: the AVM default
  # when logCategoriesAndGroups is left out.
  BeforeAll {
    $t = Get-CompiledTemplate 'parameters/dev.bicepparam'
    $script:cp = Find-Deployment $t 'avdlz-control-plane'
  }
  It 'sends every log category of the host pool, app group and workspace to Log Analytics' {
    $diag = @($cp['properties']['template']['variables']['diagnostics'])
    $diag.Count | Should -Be 1
    $diag[0].Keys | Should -Contain 'workspaceResourceId'
    $diag[0].Keys | Should -Not -Contain 'logCategoriesAndGroups'
    foreach ($name in 'host-pool', 'app-group', 'workspace') {
      $d = Find-Deployment $cp['properties']['template'] $name
      $d['properties']['parameters']['diagnosticSettings']['value'] | Should -Be "[variables('diagnostics')]" -Because $name
      $setting = @($d['properties']['template']['resources'].Values + $d['properties']['template']['resources'] |
          Where-Object { $_ -is [System.Collections.IDictionary] -and "$($_['type'])" -like '*/diagnosticSettings' })[0]
      # The logs are a copy loop over logCategoriesAndGroups, defaulting to allLogs.
      ($setting['properties'] | ConvertTo-Json -Depth 20 -Compress) | Should -Match "logCategoriesAndGroups'\), createArray\(createObject\('categoryGroup', 'allLogs'\)\)" -Because $name
    }
  }
}

Describe 'Files the templates load are committed (build/lessons/0027)' {
  # A file a template reads at compile time (loadTextContent, loadJsonContent, loadFileAsBase64,
  # loadYamlContent) builds locally even when .gitignore keeps it out of git, then fails in CI and
  # for everyone else. A repo-wide *.json rule did exactly that to the image pipeline's data files.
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

Describe 'Profile share SMB channel encryption (build/lessons/0028)' {
  # With AES-256-GCM as the only channel encryption, Azure Files rejects an Entra Kerberos
  # SESSION_SETUP from a cloud-only user with STATUS_ACCESS_DENIED and FSLogix cannot attach.
  It 'allows AES-128-GCM beside AES-256-GCM, and no CCM' {
    $t = Get-CompiledTemplate 'parameters/dev.bicepparam'
    $storage = Find-Deployment $t 'avdlz-storage'
    $account = Find-Deployment $storage['properties']['template'] 'storage-account'
    $channel = $account['properties']['parameters']['fileServices']['value']['protocolSettings']['smb']['channelEncryption']
    $channel | Should -Match 'AES-128-GCM'
    $channel | Should -Match 'AES-256-GCM'
    $channel | Should -Not -Match 'CCM'
  }
}

Describe 'Demo hosts stop on their own (avd-second-brain decision 0017)' {
  # The landing zone auto shutdown runbook covers only vdpool-<base>; the demo pool needs its own schedule.
  It 'gives the demo hosts a daily shutdown by default, and the landing zone hosts none of their own' {
    $raw = & $script:bicep build bicep/demo/main.bicep --stdout 2>&1
    $LASTEXITCODE | Should -Be 0 -Because "$raw"
    $t = ($raw -join "`n") | ConvertFrom-Json -Depth 100 -AsHashtable
    $t['parameters']['autoShutdownTime']['defaultValue'] | Should -Be '2000'
    $hosts = Find-Deployment $t 'avdlz-demo-session-hosts'
    $hosts['properties']['parameters']['autoShutdownTime']['value'] | Should -Be "[parameters('autoShutdownTime')]"
    $lz = Find-Deployment (Get-CompiledTemplate 'parameters/dev.bicepparam') 'avdlz-session-hosts'
    if ($lz) { $lz['properties']['parameters'].Keys | Should -Not -Contain 'autoShutdownTime' }
  }
}

Describe 'Recovery region and profile backup tier (build/specs/recovery-spec.md)' {
  It 'allows non-prod commercial regions by default (prod/usgov: location only), and adds AVD_RECOVERY_LOCATION when set (set-but-empty = none, lesson 0004)' {
    $t = Get-CompiledTemplate 'parameters/dev.bicepparam'
    $t.parameters.recoveryLocation.defaultValue | Should -Be ''
    $t.parameters.allowedLocations.defaultValue | Should -Be "[union(createArray(parameters('location')), if(empty(parameters('recoveryLocation')), createArray(), createArray(parameters('recoveryLocation'))), if(and(not(equals(parameters('environmentName'), 'prod')), equals(parameters('cloud'), 'commercial')), createArray('centralus', 'northcentralus', 'southcentralus', 'eastus2'), createArray()))]"
    foreach ($file in 'parameters/dev.bicepparam', 'parameters/test.bicepparam', 'parameters/prod.bicepparam') {
      $read = { param($v) $env:AVD_RECOVERY_LOCATION = $v; try { ((& $script:bicep build-params $file --stdout | ConvertFrom-Json).parametersJson | ConvertFrom-Json).parameters.recoveryLocation.value } finally { $env:AVD_RECOVERY_LOCATION = '' } }
      & $read '' | Should -Be '' -Because $file
      & $read 'southcentralus' | Should -Be 'southcentralus' -Because $file
    }
  }
  It 'keeps storage key access off unless the vaulted backup tier needs it' {
    $t = Get-CompiledTemplate 'parameters/dev.bicepparam'
    $t.parameters.profileBackupTier.defaultValue | Should -Be 'Snapshot'
    $storage = Find-Deployment $t 'avdlz-storage'
    $storage.properties.parameters.allowSharedKeyAccess.value | Should -Be "[and(parameters('enableProfileBackup'), equals(parameters('profileBackupTier'), 'Vaulted'))]"
    $account = Find-Deployment $storage['properties']['template'] 'storage-account'
    $account.properties.parameters.allowSharedKeyAccess.value | Should -Be "[parameters('allowSharedKeyAccess')]"
    $account.properties.parameters.publicNetworkAccess.value | Should -Be 'Disabled'
    $account.properties.parameters.fileServices.value.protocolSettings.smb.authenticationMethods | Should -Be 'Kerberos;'
  }
}

Describe 'Profile backup tier (build/specs/recovery-spec.md section 4)' {
  BeforeAll {
    $t = Get-CompiledTemplate 'parameters/prod.bicepparam'
    $script:backup = Find-Deployment $t 'avdlz-backup'
    $inner = $script:backup['properties']['template']
    $res = @($inner['resources'].Values) + @($inner['resources']) | Where-Object { $_ -is [System.Collections.IDictionary] }
    $script:vault = $res | Where-Object { $_['type'] -eq 'Microsoft.RecoveryServices/vaults' }
    $script:policy = $res | Where-Object { $_['type'] -eq 'Microsoft.RecoveryServices/vaults/backupPolicies' }
    $script:main = $t
  }
  It 'passes profileBackupTier from main.bicep, defaulting to Snapshot' {
    $script:backup['properties']['parameters']['profileBackupTier']['value'] | Should -Be "[parameters('profileBackupTier')]"
    $script:main['parameters']['profileBackupTier']['defaultValue'] | Should -Be 'Snapshot'
  }
  It 'changes the vault''s redundancy only for the vaulted tier, so the default deployment is unchanged' {
    $script:vault['properties'] | Should -Match "if\(variables\('vaulted'\), createObject\('redundancySettings', createObject\('standardTierStorageRedundancy', 'GeoRedundant', 'crossRegionRestore', 'Enabled'\)\), createObject\(\)\)"
  }
  It 'keeps the snapshot policy name for the default tier and adds a vault retention policy only for Vaulted' {
    $script:policy['name'] | Should -Match "if\(variables\('vaulted'\), 'fslogix-daily-vaulted', 'fslogix-daily'\)"
    $script:policy['properties'] | Should -Match "if\(variables\('vaulted'\), createObject\('vaultRetentionPolicy'"
  }
}

Describe 'Host resource alerts read only what AVD Insights collects' {
  # The disk, memory and CPU alerts query Perf. They fire only for counters the AVD Insights data
  # collection rule sends, so a counter dropped from the rule would silence its alert without an error.
  BeforeAll {
    $script:t = Get-CompiledTemplate 'parameters/dev.bicepparam'
    $script:mon = Find-Deployment $script:t 'avdlz-monitoring'
    $monVars = $script:mon['properties']['template']['variables']
    $dcr = Find-Deployment $script:mon['properties']['template'] 'dcr-avd-insights'
    $script:counters = @($dcr['properties']['parameters']['dataCollectionRuleProperties']['value']['dataSources']['performanceCounters'] |
        ForEach-Object {
          $spec = $_['counterSpecifiers']
          if ($spec -is [string] -and $spec -eq "[variables('perfCounters30sSpecifiers')]") {
            $monVars['basePerfCounters30s']
          } else {
            $spec
          }
        })
    $script:alerts = @($monVars['logAlerts'])
  }
  It 'has the low disk, low memory and high CPU alerts' {
    $alerts.name | Should -Contain 'host-low-disk'
    $alerts.name | Should -Contain 'host-low-memory'
    $alerts.name | Should -Contain 'host-high-cpu'
  }
  It 'collects every counter a Perf alert reads' {
    foreach ($a in @($alerts | Where-Object { $_.query -match '^\s*Perf\b' })) {
      $object = [regex]::Match($a.query, 'ObjectName == "([^"]+)"').Groups[1].Value
      $counter = [regex]::Match($a.query, 'CounterName (?:==|=~) "([^"]+)"').Groups[1].Value
      $object | Should -Not -BeNullOrEmpty -Because $a.name
      $hit = @($counters | Where-Object { $_ -like "\$object(*\$counter" -or $_ -like "\$object\$counter" })
      $hit.Count | Should -BeGreaterThan 0 -Because "$($a.name) reads $object\$counter"
    }
  }
  It 'wires optional dailyQuotaGb and collectProcessInputDelay on monitoring and drops the per-process counter in lab (#222)' {
    $script:mon['properties']['parameters']['dailyQuotaGb']['value'] | Should -Be "[parameters('logDailyQuotaGb')]"
    $script:mon['properties']['parameters']['collectProcessInputDelay']['value'] | Should -Be "[parameters('collectProcessInputDelay')]"
    $script:t['parameters']['logDailyQuotaGb']['defaultValue'] | Should -Be '-1'
    $script:t['parameters']['collectProcessInputDelay']['defaultValue'] | Should -BeTrue

    $env:AVD_LOG_DAILY_QUOTA_GB = '0.5'
    $env:AVD_COLLECT_PROCESS_INPUT_DELAY = 'false'
    try {
      $pDev = ((& $script:bicep build-params 'parameters/dev.bicepparam' --stdout | ConvertFrom-Json).parametersJson | ConvertFrom-Json).parameters
      $pDev.logDailyQuotaGb.value | Should -Be '0.5'
      $pDev.collectProcessInputDelay.value | Should -BeFalse
    } finally {
      $env:AVD_LOG_DAILY_QUOTA_GB = ''
      $env:AVD_COLLECT_PROCESS_INPUT_DELAY = ''
    }

    $pLab = ((& $script:bicep build-params 'parameters/lab.bicepparam' --stdout | ConvertFrom-Json).parametersJson | ConvertFrom-Json).parameters
    $pLab.logDailyQuotaGb.value | Should -Be '-1'
    $pLab.collectProcessInputDelay.value | Should -BeFalse

    $monVars = $script:mon['properties']['template']['variables']
    $monVars['basePerfCounters30s'] | Should -Contain '\User Input Delay per Session(*)\Max Input Delay'
    $monVars['basePerfCounters30s'] | Should -Not -Contain '\User Input Delay per Process(*)\Max Input Delay'
    $monVars['perfCounters30sSpecifiers'] | Should -Match "if\(parameters\('collectProcessInputDelay'\), concat\(variables\('basePerfCounters30s'\), createArray\('\\User Input Delay per Process\(\*\)\\Max Input Delay'\)\), variables\('basePerfCounters30s'\)\)"
  }
}

Describe 'Image and generation for host rotation (build/specs/image-pipeline-spec.md section 6.1)' {
  BeforeAll {
    $script:t = Get-CompiledTemplate 'parameters/dev.bicepparam'
  }
  It 'takes the image, generation and rotation tags from the environment, and defaults to none when empty (lesson 0004)' {
    foreach ($file in 'parameters/dev.bicepparam', 'parameters/test.bicepparam', 'parameters/prod.bicepparam') {
      $env:AVD_SESSION_HOST_IMAGE_ID = '/subscriptions/x/resourceGroups/r/providers/Microsoft.Compute/galleries/g/images/d/versions/2026.1004.1'
      $env:AVD_SESSION_HOST_GENERATION = 'b'
      $env:AVD_HOST_POOL_STATE_TAGS = '{"avdlz-image":"/v/1","avdlz-generation":"a"}'
      try { $p = ((& $script:bicep build-params $file --stdout | ConvertFrom-Json).parametersJson | ConvertFrom-Json).parameters }
      finally { $env:AVD_SESSION_HOST_IMAGE_ID = ''; $env:AVD_SESSION_HOST_GENERATION = ''; $env:AVD_HOST_POOL_STATE_TAGS = '' }
      $p.sessionHostImageId.value | Should -Match '/versions/2026\.1004\.1$'
      $p.sessionHostGeneration.value | Should -Be 'b'
      $p.hostPoolStateTags.value.'avdlz-generation' | Should -Be 'a'
      $p = ((& $script:bicep build-params $file --stdout | ConvertFrom-Json).parametersJson | ConvertFrom-Json).parameters
      $p.sessionHostImageId.value | Should -BeNullOrEmpty
      $p.sessionHostGeneration.value | Should -BeNullOrEmpty
      @($p.hostPoolStateTags.value.PSObject.Properties).Count | Should -Be 0
    }
  }
  It 'keeps the marketplace image and the original host names by default' {
    $t.variables['hostImageReference'] | Should -Match "if\(empty\(parameters\('sessionHostImageId'\)\), parameters\('sessionHostImage'\), createObject\('id', parameters\('sessionHostImageId'\)\)\)"
    $t.variables['hostNamePrefix'] | Should -Match "if\(empty\(parameters\('sessionHostGeneration'\)\), parameters\('sessionHostNamePrefix'\), format\('\{0\}\{1\}', take\(parameters\('sessionHostNamePrefix'\), 10\), parameters\('sessionHostGeneration'\)\)\)"
    $t.parameters['sessionHostGeneration']['allowedValues'] | Should -Be @('', 'a', 'b')
    $hosts = Find-Deployment $t 'avdlz-session-hosts'
    $hosts['properties']['parameters']['namePrefix']['value'] | Should -Be "[variables('hostNamePrefix')]"
    $hosts['properties']['parameters']['imageReference']['value'] | Should -Be "[variables('hostImageReference')]"
  }
  It 'gives each generation valid, distinct names of 15 characters at most' {
    foreach ($prefix in 'avdlzdsh', 'contosoprsh') {
      $names = foreach ($gen in '', 'a', 'b') {
        $p = if ($gen) { $prefix.Substring(0, [Math]::Min(10, $prefix.Length)) + $gen } else { $prefix }
        "$p-001"
      }
      @($names | Sort-Object -Unique).Count | Should -Be 3
      $names | ForEach-Object { $_.Length | Should -BeLessOrEqual 15 }
    }
  }
  It 'keeps only the rotation tags on the host pool, and only when set' {
    $t.variables['rotationTagNames'] | Should -Be @('avdlz-image', 'avdlz-generation', 'avdlz-image-next', 'avdlz-image-previous', 'avdlz-rotation')
    $t.variables['keptHostPoolStateTags'] | Should -Match "contains\(variables\('rotationTagNames'\)"
    $t.variables['keptHostPoolStateTags'] | Should -Match 'not\(empty\('
    $cp = Find-Deployment $t 'avdlz-control-plane'
    $cp['properties']['parameters']['hostPoolStateTags']['value'] | Should -Be "[variables('keptHostPoolStateTags')]"
    $pool = Find-Deployment $cp['properties']['template'] 'host-pool'
    $pool['properties']['parameters']['tags']['value'] | Should -Match "parameters\('hostPoolStateTags'\)"
  }
}

Describe 'Pinned tool versions' {
  # The checks only mean the same everywhere if they run the same tools: CI, the session hook,
  # and the live -WellArchitected review (PSRule) read one set of versions from validate.yml.
  BeforeAll {
    $root = Join-Path $PSScriptRoot '../..'
    $workflow = Get-Content (Join-Path $root '.github/workflows/validate.yml') -Raw
    $script:pin = @{}
    foreach ($m in [regex]::Matches($workflow, '(?m)^  ([A-Z_]+_VERSION): (\S+)$')) { $script:pin[$m.Groups[1].Value] = $m.Groups[2].Value }
    $script:hook = Get-Content (Join-Path $root '.claude/hooks/session-start.sh') -Raw
    $script:module = Get-Content (Join-Path $root 'scripts/ops/AvdLandingZone.psm1') -Raw
  }
  It 'pins every tool in validate.yml and fetches no latest release' {
    foreach ($k in 'BICEP_VERSION', 'PSRULE_VERSION', 'PSRULE_AZURE_VERSION', 'PSSCRIPTANALYZER_VERSION', 'PESTER_VERSION') { $script:pin[$k] | Should -Not -BeNullOrEmpty -Because $k }
    Get-Content (Join-Path $PSScriptRoot '../../.github/workflows/validate.yml') -Raw | Should -Not -Match 'releases/latest|MinimumVersion'
    $script:hook | Should -Not -Match 'releases/latest|MinimumVersion'
  }
  It 'uses the same versions in the session hook' {
    $script:hook | Should -Match ([regex]::Escape("bicep/releases/download/$($script:pin.BICEP_VERSION)/"))
    $script:hook | Should -Match ([regex]::Escape("PSScriptAnalyzer/releases/download/$($script:pin.PSSCRIPTANALYZER_VERSION)/"))
    $script:hook | Should -Match ([regex]::Escape("Save-Module Pester -RequiredVersion $($script:pin.PESTER_VERSION) "))
    # An older cached copy is replaced, not kept.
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
  It 'runs the live PSRule review on the rules version CI uses' {
    $script:module | Should -Match ([regex]::Escape("`$script:PSRuleAzureVersion = '$($script:pin.PSRULE_AZURE_VERSION)'"))
    $script:module | Should -Match ([regex]::Escape("`$script:PSRuleVersion = '$($script:pin.PSRULE_VERSION)'"))
    $rules = Get-Content (Join-Path $PSScriptRoot '../../ps-rule.yaml') -Raw
    $rules | Should -Match ([regex]::Escape("PSRule: '$($script:pin.PSRULE_VERSION)'"))
    $rules | Should -Match ([regex]::Escape("PSRule.Rules.Azure: '$($script:pin.PSRULE_AZURE_VERSION)'"))
  }
}

Describe 'Operator jumpbox through Bastion Developer (decision 0019)' {
  # Off by default, so the landing zone's default deployment is unchanged; on, it stops daily unless
  # kept running until a time (avd-second-brain decision 0017), and has no public IP anywhere.
  It 'is off unless AVD_DEPLOY_JUMPBOX=true (set-but-empty = off, lesson 0004), in every parameter file' {
    foreach ($file in 'parameters/dev.bicepparam', 'parameters/test.bicepparam', 'parameters/prod.bicepparam') {
      $read = { param($v, $until, $exists, $os) $env:AVD_DEPLOY_JUMPBOX = $v; $env:AVD_JUMPBOX_KEEP_RUNNING_UNTIL = $until; $env:AVD_JUMPBOX_EXISTS = $exists; $env:AVD_JUMPBOX_OS = $os
        try { ((& $script:bicep build-params $file --stdout | ConvertFrom-Json).parametersJson | ConvertFrom-Json).parameters }
        finally { $env:AVD_DEPLOY_JUMPBOX = ''; $env:AVD_JUMPBOX_KEEP_RUNNING_UNTIL = ''; $env:AVD_JUMPBOX_EXISTS = ''; $env:AVD_JUMPBOX_OS = '' } }
      $off = & $read '' '' '' ''
      $off.deployJumpbox.value | Should -BeFalse -Because $file
      $off.jumpboxKeepRunningUntil.value | Should -Be '' -Because $file
      $off.jumpboxExists.value | Should -BeFalse -Because $file
      $off.jumpboxOs.value | Should -Be 'Linux' -Because $file
      $on = & $read 'true' '2026-10-22T02:00Z' 'true' 'Windows'
      $on.jumpboxOs.value | Should -Be 'Windows' -Because $file
      $on.deployJumpbox.value | Should -BeTrue -Because $file
      $on.jumpboxKeepRunningUntil.value | Should -Be '2026-10-22T02:00Z' -Because $file
      $on.jumpboxExists.value | Should -BeTrue -Because $file
    }
  }

  It 'deploys the jumpbox, its resource group, subnet and Bastion only when deployJumpbox is true' {
    $t = Get-CompiledTemplate 'parameters/dev.bicepparam'
    $t['variables']['deployJumpboxEffective'] | Should -Be "[and(parameters('deployJumpbox'), not(variables('useExistingNetwork')))]"
    foreach ($name in 'avdlz-bastion', 'avdlz-jumpbox') {
      (Find-Deployment $t $name)['condition'] | Should -Be "[variables('deployJumpboxEffective')]" -Because $name
    }
    $rg = @($t['resources'].Values | Where-Object { $_['type'] -eq 'Microsoft.Resources/resourceGroups' -and $_['name'] -eq "[variables('names').rgJumpbox]" })
    $rg.Count | Should -Be 1
    $rg[0]['condition'] | Should -Be "[variables('deployJumpboxEffective')]"
    (Find-Deployment $t 'avdlz-network')['properties']['parameters']['deployJumpboxSubnet']['value'] | Should -Be "[variables('deployJumpboxEffective')]"
    $t['parameters']['deployJumpbox']['defaultValue'] | Should -BeFalse
  }

  It 'uses the Developer SKU, attached to the VNet, with no subnet and no public IP' {
    $raw = (& $script:bicep build 'bicep/modules/bastionDeveloper.bicep' --stdout) -join "`n"
    $m = $raw | ConvertFrom-Json -Depth 50 -AsHashtable
    $all = if ($m['resources'] -is [System.Collections.IDictionary]) { @($m['resources'].Values) } else { @($m['resources']) }
    $b = @($all | Where-Object { $_['type'] -eq 'Microsoft.Network/bastionHosts' })[0]
    $b['sku']['name'] | Should -Be 'Developer'
    $b['properties']['virtualNetwork']['id'] | Should -Be "[parameters('vnetResourceId')]"
    $b['properties'].Keys | Should -Not -Contain 'ipConfigurations'
    $raw | Should -Not -Match 'Microsoft.Network/publicIPAddresses'
  }

  It 'builds a Linux Trusted Launch jumpbox with no public IP, a daily stop, and the stop off only when kept running' {
    $raw = (& $script:bicep build 'bicep/modules/jumpbox.bicep' --stdout) -join "`n"
    $m = $raw | ConvertFrom-Json -Depth 100 -AsHashtable
    $all = if ($m['resources'] -is [System.Collections.IDictionary]) { @($m['resources'].Values) } else { @($m['resources']) }
    $deployment = @($all | Where-Object { $_['type'] -eq 'Microsoft.Resources/deployments' })[0]
    # An existing VM is never re-sent: Azure refuses a change to its custom data and admin password.
    $deployment['condition'] | Should -Be "[not(parameters('vmExists'))]"
    $vm = $deployment['properties']['parameters']
    $vm['osType']['value'] | Should -Be "[parameters('osType')]"
    $m['parameters']['osType']['defaultValue'] | Should -Be 'Linux'
    $vm['securityType']['value'] | Should -Be 'TrustedLaunch'
    $vm.Keys | Should -Not -Contain 'autoShutdownConfig'
    # The daily stop is its own resource, always deployed: Disabled (not absent) while kept running,
    # so a redeploy turns off a stop that exists.
    $stop = @($all | Where-Object { $_['type'] -eq 'Microsoft.DevTestLab/schedules' })
    $stop.Count | Should -Be 1
    $stop[0].Keys | Should -Not -Contain 'condition'
    $stop[0]['name'] | Should -Be "[format('shutdown-computevm-{0}', parameters('vmName'))]"
    $stop[0]['properties']['status'] | Should -Be "[if(variables('keepRunning'), 'Disabled', 'Enabled')]"
    $tags = @($all | Where-Object { $_['type'] -eq 'Microsoft.Resources/tags' })
    $tags[0]['condition'] | Should -Be "[parameters('vmExists')]"
    ($vm['nicConfigurations'] | ConvertTo-Json -Depth 20) | Should -Not -Match 'pipConfiguration|publicIP'
    $m['variables']['vmTags'] | Should -Match 'avdlz-keep-running-until'
    $t = Get-CompiledTemplate 'parameters/dev.bicepparam'
    $t['parameters']['jumpboxAutoShutdownTime']['defaultValue'] | Should -Be '2000'
    $t['parameters']['jumpboxVmSize']['defaultValue'] | Should -Be ''
    $t['parameters']['jumpboxOs']['defaultValue'] | Should -Be 'Linux'
    (Find-Deployment $t 'avdlz-jumpbox')['properties']['parameters']['vmSize'] | Should -Be "[if(not(empty(parameters('jumpboxVmSize'))), createObject('value', parameters('jumpboxVmSize')), if(equals(parameters('jumpboxOs'), 'Windows'), createObject('value', 'Standard_B2as_v2'), createObject('value', 'Standard_B2als_v2')))]"
  }

  It 'builds the Windows jumpbox from Windows Server 2025, with its first boot as a Run Command only when it is created' {
    $raw = (& $script:bicep build 'bicep/modules/jumpbox.bicep' --stdout) -join "`n"
    $m = $raw | ConvertFrom-Json -Depth 100 -AsHashtable
    $m['variables']['images']['Windows']['sku'] | Should -Be '2025-datacenter-azure-edition'
    $m['variables']['images']['Linux']['offer'] | Should -Be 'ubuntu-24_04-lts'
    $all = if ($m['resources'] -is [System.Collections.IDictionary]) { @($m['resources'].Values) } else { @($m['resources']) }
    $vm = @($all | Where-Object { $_['type'] -eq 'Microsoft.Resources/deployments' })[0]['properties']['parameters']
    $vm['customData'] | Should -Match "^\[if\(variables\('windows'\), createObject\('value', ''\), "
    $run = @($all | Where-Object { $_['type'] -eq 'Microsoft.Compute/virtualMachines/runCommands' })
    $run.Count | Should -Be 1
    $run[0]['condition'] | Should -Be "[and(variables('windows'), not(parameters('vmExists')))]"
    $run[0]['properties']['asyncExecution'] | Should -BeTrue
    $script = Get-Content 'scripts/jumpbox/Install-JumpboxTools.ps1' -Raw
    $ref = [regex]::Match($run[0]['properties']['source']['script'], "^\[variables\('(.+)'\)\]$").Groups[1].Value
    $m['variables'][$ref] | Should -Be $script
    $pin = [regex]::Match((Get-Content '.github/workflows/validate.yml' -Raw), '(?m)^  BICEP_VERSION: (\S+)$').Groups[1].Value
    $script | Should -Match ([regex]::Escape("bicep/releases/download/$pin/bicep-win-x64.exe"))
    $script | Should -Not -Match 'releases/latest|(?i)git clone'
    $script | Should -Match "Write-Step 'ready'"
    # A 15-character computer name, the platform's patching without a customer schedule, no legacy antimalware extension.
    $vm['computerName'] | Should -Be "[if(variables('windows'), createObject('value', 'jumpbox'), createObject('value', parameters('vmName')))]"
    $vm['bypassPlatformSafetyChecksOnUserSchedule']['value'] | Should -BeFalse
    $vm['extensionAntiMalwareConfig']['value']['enabled'] | Should -BeFalse
  }

  It 'keeps the per-OS size and disk the preflight prices in step with the template' {
    Import-Module (Join-Path $PSScriptRoot '../../scripts/ops/AvdLandingZone.psm1') -Force
    $t = Get-CompiledTemplate 'parameters/dev.bicepparam'
    $size = (Find-Deployment $t 'avdlz-jumpbox')['properties']['parameters']['vmSize']
    $m = (& $script:bicep build 'bicep/modules/jumpbox.bicep' --stdout) -join "`n" | ConvertFrom-Json -Depth 100 -AsHashtable
    $all = if ($m['resources'] -is [System.Collections.IDictionary]) { @($m['resources'].Values) } else { @($m['resources']) }
    $disk = @($all | Where-Object { $_['type'] -eq 'Microsoft.Resources/deployments' })[0]['properties']['parameters']['osDisk']['value']['diskSizeGB']
    $tiers = @{ E4 = 32; E10 = 128 }
    foreach ($os in 'Linux', 'Windows') {
      $spec = Get-AvdJumpboxSpec -Plan @{ jumpboxOs = $os; jumpboxVmSize = '' }
      $size | Should -Match ([regex]::Escape("'$($spec.VmSize)'")) -Because $os
      $disk | Should -Match "$($tiers[$spec.Disk])" -Because $os
    }
    $disk | Should -Be "[if(variables('windows'), 128, 32)]"
    $size | Should -Match "if\(equals\(parameters\('jumpboxOs'\), 'Windows'\), createObject\('value', 'Standard_B2as_v2'\), createObject\('value', 'Standard_B2als_v2'\)\)"
  }

  It 'gives the jumpbox subnet an NSG that denies the internet and onward RDP and SSH, and the hosts'' egress' {
    $raw = (& $script:bicep build 'bicep/modules/network.bicep' --stdout) -join "`n"
    $raw | Should -Match "'snet-jumpbox'"
    $m = $raw | ConvertFrom-Json -Depth 100 -AsHashtable
    $nsg = $m['resources']['jumpboxNsg']
    $nsg['condition'] | Should -Be "[parameters('deployJumpboxSubnet')]"
    $rules = $nsg['properties']['parameters']['securityRules']['value']
    @($rules | Where-Object { $_['properties']['access'] -eq 'Allow' }).Count | Should -Be 0
    ($rules | ForEach-Object { $_['name'] }) | Should -Be @('Deny-Internet-Inbound', 'Deny-VirtualNetwork-RDP-SSH-Outbound')
    $m['parameters']['jumpboxSubnetPrefix']['defaultValue'] | Should -Be '10.100.2.32/28'
  }

  It 'installs the Bicep version CI pins, and no credentials, at first boot' {
    $workflow = Get-Content '.github/workflows/validate.yml' -Raw
    $pin = [regex]::Match($workflow, '(?m)^  BICEP_VERSION: (\S+)$').Groups[1].Value
    $init = Get-Content 'scripts/jumpbox/cloud-init.yaml' -Raw
    $init | Should -Match ([regex]::Escape("bicep/releases/download/$pin/"))
    $init | Should -Not -Match 'releases/latest'
    $init | Should -Not -Match '(?i)password|secret|token|git clone'
    $init | Should -Match '^#cloud-config'
  }
}

Describe 'Session host baseline: Trusted Launch, network rules, role assignments (security review gap security-run-evidence)' {
  BeforeAll {
    function Get-ModuleTemplate([string] $Path) {
      $raw = (& $script:bicep build $Path --stdout) -join "`n"
      if ($LASTEXITCODE -ne 0) { throw "bicep build $Path failed" }
      $raw | ConvertFrom-Json -Depth 100 -AsHashtable
    }
    function Get-Resource($Template) { if ($Template['resources'] -is [System.Collections.IDictionary]) { @($Template['resources'].Values) } else { @($Template['resources']) } }
    $script:hosts = Get-ModuleTemplate 'bicep/modules/sessionHosts.bicep'
    $script:net = Get-ModuleTemplate 'bicep/modules/network.bicep'
  }

  It 'builds every host as Trusted Launch with secure boot and vTPM' {
    $vm = @(Get-Resource $script:hosts | Where-Object { $_['type'] -eq 'Microsoft.Resources/deployments' -and $_['properties']['parameters'].Keys -contains 'securityType' })
    $vm.Count | Should -Be 1
    $p = $vm[0]['properties']['parameters']
    $p['securityType']['value'] | Should -Be 'TrustedLaunch'
    $p['secureBootEnabled']['value'] | Should -BeTrue
    $p['vTpmEnabled']['value'] | Should -BeTrue
  }

  It 'tags session hosts and run commands with cm-resource-parent set to the host pool resource ID (ref:avd-tagging#cm-resource-parent)' {
    $vm = @(Get-Resource $script:hosts | Where-Object { $_['type'] -eq 'Microsoft.Resources/deployments' -and $_['properties']['parameters'].Keys -contains 'securityType' })[0]
    $vm['properties']['parameters']['tags'] | Should -Match 'cm-resource-parent'
    $runs = @(Get-Resource $script:hosts | Where-Object { $_['type'] -eq 'Microsoft.Compute/virtualMachines/runCommands' })
    $runs | ForEach-Object { $_['tags'] | Should -Match 'cm-resource-parent' }
    $t = Get-CompiledTemplate 'parameters/dev.bicepparam'
    $sh = Find-Deployment $t 'avdlz-session-hosts'
    $sh['properties']['parameters']['hostPoolResourceId']['value'] | Should -Be "[reference('controlPlane').outputs.hostPoolResourceId.value]"
    $demoRaw = (& $script:bicep build 'bicep/demo/main.bicep' --stdout) -join "`n" | ConvertFrom-Json -Depth 100 -AsHashtable
    $demoSh = Find-Deployment $demoRaw 'avdlz-demo-session-hosts'
    $demoSh['properties']['parameters']['hostPoolResourceId']['value'] | Should -Be "[reference('controlPlane').outputs.hostPoolResourceId.value]"
  }

  It 'gives the host subnet an NSG with no default allow rule that denies internet inbound, onward RDP and SSH, and east-west traffic' {
    $rules = $script:net['resources']['sessionHostNsg']['properties']['parameters']['securityRules']['value']
    if ($rules -is [string]) {
      $rules | Should -Match '^\[concat\('
      # Everything before the opt-in restrictSessionHostEgress branch must contain zero Allow rules.
      $marker = "if(and(parameters('restrictSessionHostEgress')"
      $idx = $rules.IndexOf($marker)
      $idx | Should -BeGreaterThan 0
      $defaultPart = $rules.Substring(0, $idx)
      $defaultPart | Should -Not -Match "'Allow'"
      $defaultPart | Should -Match "'name', 'Deny-Internet-Inbound'.*'direction', 'Inbound', 'access', 'Deny', 'protocol', '\*', 'sourceAddressPrefix', 'Internet', 'sourcePortRange', '\*', 'destinationAddressPrefix', '\*', 'destinationPortRange', '\*'"
      $defaultPart | Should -Match "'name', 'Deny-VirtualNetwork-RDP-SSH-Outbound'.*'direction', 'Outbound', 'access', 'Deny', 'protocol', 'Tcp', 'sourceAddressPrefix', '\*', 'sourcePortRange', '\*', 'destinationAddressPrefix', 'VirtualNetwork', 'destinationPortRanges', createArray\('22', '3389'\)"
      $defaultPart | Should -Match "'name', 'Deny-SessionHost-IntraSubnet-Inbound'"
      $defaultPart | Should -Match "'name', 'Deny-SessionHost-IntraSubnet-Outbound'"
    }
    else {
      @($rules | Where-Object { $_['properties']['access'] -eq 'Allow' }).Count | Should -Be 0
      ($rules | ForEach-Object { $_['name'] }) | Should -Be @('Deny-Internet-Inbound', 'Deny-VirtualNetwork-RDP-SSH-Outbound')
      $in = $rules[0]['properties']
      $in['direction'] | Should -Be 'Inbound'; $in['sourceAddressPrefix'] | Should -Be 'Internet'; $in['destinationPortRange'] | Should -Be '*'
      $out = $rules[1]['properties']
      $out['direction'] | Should -Be 'Outbound'; $out['destinationAddressPrefix'] | Should -Be 'VirtualNetwork'
      $out['destinationPortRanges'] | Should -Be @('22', '3389')
    }
  }

  It 'grants exactly three roles on the hosts resource group: user login, admin login, power on/off for the AVD service principal' {
    $ra = @(Get-Resource $script:hosts | Where-Object { $_['type'] -eq 'Microsoft.Authorization/roleAssignments' })
    $ra.Count | Should -Be 3
    $ra | ForEach-Object { $_['condition'] | Should -Be "[parameters('deployRoleAssignments')]"; $_.Keys | Should -Not -Contain 'scope' }
    $roles = $script:hosts['variables']['roles']
    # Built-in role IDs from Microsoft's role reference (PUBLIC_IDS).
    $roles['vmUserLogin'] | Should -Be 'fb879df8-f326-4884-b1cf-06f3ad86be52'
    $roles['vmAdminLogin'] | Should -Be '1c0163c0-47e6-4577-8991-ea5c82e286e4'
    $roles['powerOnOffContributor'] | Should -Be '40c5ff49-9181-41f8-ae61-143b0e78555e'
    $byRole = @{}
    foreach ($r in $ra) { $byRole[[regex]::Match($r['properties']['roleDefinitionId'], "variables\('roles'\)\.(\w+)").Groups[1].Value] = $r['properties'] }
    $byRole.Keys | Sort-Object | Should -Be @('powerOnOffContributor', 'vmAdminLogin', 'vmUserLogin')
    $byRole['vmUserLogin']['principalId'] | Should -Be "[parameters('usersGroupObjectId')]"
    $byRole['vmAdminLogin']['principalId'] | Should -Be "[parameters('adminsGroupObjectId')]"
    $byRole['powerOnOffContributor']['principalId'] | Should -Be "[parameters('avdServicePrincipalObjectId')]"
    $byRole['powerOnOffContributor']['principalType'] | Should -Be 'ServicePrincipal'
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

Describe 'Multi-pool topology, Private Link and per-zone Private DNS' {
  It 'reads AVD_TOPOLOGY_JSON in every parameter file and defaults to an empty object' {
    foreach ($file in 'parameters/dev.bicepparam', 'parameters/test.bicepparam', 'parameters/prod.bicepparam') {
      $env:AVD_TOPOLOGY_JSON = '{"hostPools":[{"name":"general","hostPoolType":"Pooled","sessionHostCount":2}],"privateLink":{"enableFeedPrivateEndpoint":true,"enableGlobalPrivateEndpoint":true}}'
      try { $p = ((& $script:bicep build-params $file --stdout | ConvertFrom-Json).parametersJson | ConvertFrom-Json).parameters }
      finally { $env:AVD_TOPOLOGY_JSON = '' }
      $p.topology.value.hostPools[0].name | Should -Be 'general' -Because $file
      $p.topology.value.privateLink.enableFeedPrivateEndpoint | Should -BeTrue -Because $file
      $p.topology.value.privateLink.enableGlobalPrivateEndpoint | Should -BeTrue -Because $file
      $empty = ((& $script:bicep build-params $file --stdout | ConvertFrom-Json).parametersJson | ConvertFrom-Json).parameters
      @($empty.topology.value.PSObject.Properties).Count | Should -Be 0 -Because "$file default"
    }
  }

  It 'supports per-zone new vs existing Private DNS zones and the privatelink-global.wvd.microsoft.com zone' {
    $raw = (& $script:bicep build 'bicep/modules/privateDns.bicep' --stdout) -join "`n"
    $m = $raw | ConvertFrom-Json -Depth 50 -AsHashtable
    foreach ($flag in 'deployFileZone', 'deployKeyVaultZone', 'deployAvdZone', 'deployAvdGlobalZone') {
      $m['parameters'].Keys | Should -Contain $flag
    }
    $raw | Should -Match 'privatelink-global\.wvd\.microsoft\.com'
    $m['outputs'].Keys | Should -Contain 'avdGlobalZoneResourceId'
  }

  It 'compiles additionalPool.bicep, registerPoolHosts.bicep and controlPlane.bicep with multi-workspace, multi-app-group, feed and global Private Link' {
    $poolRaw = (& $script:bicep build 'bicep/modules/additionalPool.bicep' --stdout) -join "`n"
    $poolMod = $poolRaw | ConvertFrom-Json -Depth 50 -AsHashtable
    $poolMod['outputs']['registrationToken']['type'] | Should -Be 'securestring'
    $regRaw = (& $script:bicep build 'bicep/modules/registerPoolHosts.bicep' --stdout) -join "`n"
    $regMod = $regRaw | ConvertFrom-Json -Depth 50 -AsHashtable
    $regMod['parameters']['hostPoolRegistrationToken']['type'] | Should -Be 'securestring'
    $cpRaw = (& $script:bicep build 'bicep/modules/controlPlane.bicep' --stdout) -join "`n"
    $cpMod = $cpRaw | ConvertFrom-Json -Depth 50 -AsHashtable
    foreach ($p in 'primaryPool', 'primaryAppGroup', 'primaryWorkspace', 'additionalAppGroups', 'additionalWorkspaces', 'enableAvdFeedPrivateLink', 'enableAvdGlobalPrivateLink', 'avdGlobalPrivateDnsZoneResourceId') {
      $cpMod['parameters'].Keys | Should -Contain $p
    }
  }

  It 'keeps every compiled subscription template under Azure Resource Manager''s 4 MB request limit (build/lessons/0037)' {
    $armLimitBytes = 4194304
    foreach ($file in 'parameters/dev.bicepparam', 'parameters/test.bicepparam', 'parameters/prod.bicepparam') {
      $raw = (& $script:bicep build-params $file --stdout) -join "`n" | ConvertFrom-Json
      $bytes = [Text.Encoding]::UTF8.GetByteCount($raw.templateJson)
      $bytes | Should -BeLessThan $armLimitBytes -Because "$file compiled templateJson must fit inside ARM's 4 MB HTTP request body limit"
      # Only sessionHosts and jumpbox inline the AVM virtual-machine module; additionalSessionHosts must not duplicate it.
      ([regex]::Matches($raw.templateJson, '"vm_nic":\s*\{')).Count | Should -BeLessOrEqual 2 -Because "$file must not duplicate the AVM virtual-machine module for additional pools"
    }
  }
}

Describe 'Estate tripwires (avd-swarm/docs/tripwires.md)' {
  It 'is off by default, and reads AVD_DEPLOY_TRIPWIRES, AVD_TRIPWIRE_SECRET_NAME and AVD_TRIPWIRE_ALERT_MINUTES when set' {
    foreach ($file in 'parameters/dev.bicepparam', 'parameters/test.bicepparam', 'parameters/prod.bicepparam') {
      $env:AVD_DEPLOY_TRIPWIRES = 'true'
      $env:AVD_TRIPWIRE_SECRET_NAME = 'svc-legacy-sql-ro'
      $env:AVD_TRIPWIRE_ALERT_MINUTES = '15'
      try { $p = ((& $script:bicep build-params $file --stdout | ConvertFrom-Json).parametersJson | ConvertFrom-Json).parameters }
      finally { $env:AVD_DEPLOY_TRIPWIRES = ''; $env:AVD_TRIPWIRE_SECRET_NAME = ''; $env:AVD_TRIPWIRE_ALERT_MINUTES = '' }
      $p.deployTripwires.value | Should -BeTrue -Because $file
      $p.tripwireSecretName.value | Should -Be 'svc-legacy-sql-ro' -Because $file
      $p.tripwireAlertMinutes.value | Should -Be 15 -Because $file
      $off = ((& $script:bicep build-params $file --stdout | ConvertFrom-Json).parametersJson | ConvertFrom-Json).parameters
      $off.deployTripwires.value | Should -BeFalse -Because "$file default"
      $off.tripwireSecretName.value | Should -Be '' -Because "$file default"
      $off.tripwireAlertMinutes.value | Should -Be 0 -Because "$file default"
    }
  }
}

Describe 'Security review baseline guards (avd-assess security-review.yaml)' {
  BeforeAll {
    function Get-ModuleTemplate([string] $Path) {
      $raw = (& $script:bicep build $Path --stdout) -join "`n"
      if ($LASTEXITCODE -ne 0) { throw "bicep build $Path failed" }
      $raw | ConvertFrom-Json -Depth 100 -AsHashtable
    }
    function Get-Resource($Template) { if ($Template['resources'] -is [System.Collections.IDictionary]) { @($Template['resources'].Values) } else { @($Template['resources']) } }
    $script:main = Get-CompiledTemplate 'parameters/dev.bicepparam'
    $script:gov = Get-ModuleTemplate 'bicep/modules/governance.bicep'
    $script:govRbac = Get-ModuleTemplate 'bicep/modules/governanceRbac.bicep'
    $script:storage = Get-ModuleTemplate 'bicep/modules/storage.bicep'
    $script:cp = Get-ModuleTemplate 'bicep/modules/controlPlane.bicep'
    $script:kv = Get-ModuleTemplate 'bicep/modules/keyVault.bicep'
    $script:bkp = Get-ModuleTemplate 'bicep/modules/backup.bicep'
    $script:sh = Get-ModuleTemplate 'bicep/modules/sessionHosts.bicep'
  }

  It 'deploys subscription-scoped policy and role assignments in governance.bicep (lz-deploy-owner)' {
    $script:gov['$schema'] | Should -Match 'subscriptionDeploymentTemplate\.json'
    $res = Get-Resource $script:gov
    $policies = @($res | Where-Object { $_['type'] -eq 'Microsoft.Authorization/policyAssignments' })
    $policies.Count | Should -BeGreaterOrEqual 3
    ($policies | Where-Object { $_['name'] -eq 'avdlz-allowed-locations' })['properties']['parameters']['listOfAllowedLocations']['value'] | Should -Be "[parameters('allowedLocations')]"
    ($policies | Where-Object { $_['name'] -eq 'avdlz-allowed-rg-locations' })['properties']['parameters']['listOfAllowedLocations']['value'] | Should -Be "[parameters('allowedLocations')]"
    @($res | Where-Object { $_['type'] -eq 'Microsoft.Resources/deployments' -and $_['name'] -match 'inherit-rg-tag-rbac' }).Count | Should -BeGreaterOrEqual 1
    $rbacRes = Get-Resource $script:govRbac
    $ra = @($rbacRes | Where-Object { $_['type'] -eq 'Microsoft.Authorization/roleAssignments' })
    $ra.Count | Should -Be 1
    $ra[0]['name'] | Should -Match "guid\(subscription\(\)\.id, 'avdlz-inherit-rg-tag', parameters\('tag'\), parameters\('principalId'\)\)"
  }

  It 'grants least-privilege built-in RBAC roles on storage, control plane, and Key Vault (lz-rbac)' {
    $script:storage['variables']['roles']['smbShareContributor'] | Should -Be '0c867c2a-1d8c-454a-a3db-ab2ea1bdc8bb'
    $script:storage['variables']['roles']['smbShareElevatedContributor'] | Should -Be 'a7264617-510b-434b-a828-9731dc254ea7'
    $stAcct = @(Get-Resource $script:storage | Where-Object { $_['name'] -eq 'storage-account' })[0]
    $stRoles = $stAcct['properties']['parameters']['roleAssignments']['value']
    $stRoles.Count | Should -Be 2
    $script:cp['variables']['roles']['desktopVirtualizationUser'] | Should -Be '1d18fff3-a72a-46b5-b4a9-0b38a3cd7e63'
    $script:cp['variables']['roles']['powerOnOffContributor'] | Should -Be '40c5ff49-9181-41f8-ae61-143b0e78555e'
    $ag = @(Get-Resource $script:cp | Where-Object { $_['name'] -eq 'app-group' })[0]
    $ag['properties']['parameters']['roleAssignments']['value'].Count | Should -Be 1
    $cpRa = @(Get-Resource $script:cp | Where-Object { $_['type'] -eq 'Microsoft.Authorization/roleAssignments' })
    $cpRa.Count | Should -Be 1
    $script:kv['variables']['keyVaultSecretsUserRoleId'] | Should -Be '4633458b-17de-408a-b874-0445c86b69e6'
  }

  It 'enables host pool Private Link for session hosts by default while keeping the workspace feed public (lz-private-link)' {
    $script:main['parameters']['enableAvdPrivateLink']['defaultValue'] | Should -BeTrue
    $script:cp['parameters']['defaultHostPoolPublicNetworkAccess']['defaultValue'] | Should -Be 'EnabledForClientsOnly'
    $script:cp['parameters']['defaultWorkspacePublicNetworkAccess']['defaultValue'] | Should -Be 'Enabled'
    $script:cp['parameters']['enableAvdFeedPrivateLink']['defaultValue'] | Should -BeFalse
    $hp = @(Get-Resource $script:cp | Where-Object { $_['name'] -eq 'host-pool' })[0]
    $hp['properties']['parameters']['publicNetworkAccess']['value'] | Should -Be "[variables('primaryHpAccess')]"
    ($hp['properties']['parameters']['privateEndpoints'] | ConvertTo-Json -Depth 10 -Compress) | Should -Match "variables\('primaryEnablePe'\)"
  }

  It 'disables public network access on profile storage, Key Vault, and the backup vault (lz-private-data-plane)' {
    $stAcct = @(Get-Resource $script:storage | Where-Object { $_['name'] -eq 'storage-account' })[0]
    $stAcct['properties']['parameters']['publicNetworkAccess']['value'] | Should -Be 'Disabled'
    $stAcct['properties']['parameters']['networkAcls']['value']['defaultAction'] | Should -Be 'Deny'
    $stAcct['properties']['parameters']['privateEndpoints']['value'][0]['service'] | Should -Be 'file'
    $kvMod = @(Get-Resource $script:kv | Where-Object { $_['name'] -eq 'key-vault' })[0]
    $kvMod['properties']['parameters']['publicNetworkAccess']['value'] | Should -Be 'Disabled'
    $kvMod['properties']['parameters']['networkAcls']['value']['defaultAction'] | Should -Be 'Deny'
    $kvMod['properties']['parameters']['privateEndpoints']['value'].Count | Should -Be 1
    $bkpVault = @(Get-Resource $script:bkp | Where-Object { $_['type'] -eq 'Microsoft.RecoveryServices/vaults' })[0]
    ($bkpVault['properties'] | ConvertTo-Json -Depth 10 -Compress) | Should -Match "'publicNetworkAccess', 'Disabled'"
  }

  It 'enables encryption at host by default for session hosts (lz-encryption-at-host)' {
    $script:main['parameters']['encryptionAtHost']['defaultValue'] | Should -BeTrue
    $vm = @(Get-Resource $script:sh | Where-Object { $_['type'] -eq 'Microsoft.Resources/deployments' -and $_['properties']['parameters'].Keys -contains 'encryptionAtHost' })[0]
    $vm['properties']['parameters']['encryptionAtHost']['value'] | Should -Match 'encryptionAtHost'
  }

  It 'disables drive, USB, and COM port redirection in default RDP properties while keeping clipboard, printers, smart cards, WebAuthn, and camera on (lz-redirection)' {
    $rdp = $script:main['parameters']['rdpProperties']['defaultValue']
    $rdp | Should -Match '(^|;)drivestoredirect:s:(;|$)'
    $rdp | Should -Match '(^|;)usbdevicestoredirect:s:(;|$)'
    $rdp | Should -Match 'redirectcomports:i:0'
    $rdp | Should -Match 'redirectclipboard:i:1'
    $rdp | Should -Match 'redirectprinters:i:1'
    $rdp | Should -Match 'redirectsmartcards:i:1'
    $rdp | Should -Match 'redirectwebauthn:i:1'
    $rdp | Should -Match 'camerastoredirect:s:\*'
  }

  It 'enables Intune enrollment by default and turns Defender for Cloud on in prod and off in dev and test (lz-defender-intune)' {
    $script:main['parameters']['enrollInIntune']['defaultValue'] | Should -BeTrue
    $script:sh['variables']['intuneMdmId'] | Should -Be '0000000a-0000-0000-c000-000000000000'
    $readDef = { param($file) ((& $script:bicep build-params $file --stdout | ConvertFrom-Json).parametersJson | ConvertFrom-Json).parameters.enableDefenderForCloud.value }
    & $readDef 'parameters/dev.bicepparam' | Should -BeFalse
    & $readDef 'parameters/test.bicepparam' | Should -BeFalse
    & $readDef 'parameters/prod.bicepparam' | Should -BeTrue
  }

  It 'sets the host pool registration token validity to 4 hours (lz-registration-token)' {
    $hp = @(Get-Resource $script:cp | Where-Object { $_['name'] -eq 'host-pool' })[0]
    $hp['properties']['parameters']['tokenValidityLength']['value'] | Should -Be 'PT4H'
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

Describe 'AOF session-host NSG isolation and egress restriction (ADR 0047)' {
  It 'denies intra-subnet east-west session-host traffic by default and enables opt-in egress allowlist in Standalone' {
    $netRaw = (& $script:bicep build bicep/modules/network.bicep --stdout) -join "`n"
    $netRaw | Should -Match 'Deny-SessionHost-IntraSubnet-Inbound'
    $netRaw | Should -Match 'Deny-SessionHost-IntraSubnet-Outbound'
    $netRaw | Should -Match 'Allow-AVD-ControlPlane-Outbound'
    $netRaw | Should -Match 'Allow-PrivateEndpoints-Outbound'
    $netRaw | Should -Match 'Deny-Internet-Outbound'
    $netRaw | Should -Match 'WindowsVirtualDesktop'

    $mainRaw = (& $script:bicep build bicep/main.bicep --stdout) -join "`n"
    $mainRaw | Should -Match 'denySessionHostEastWest'
    $mainRaw | Should -Match 'restrictSessionHostEgress'
  }
}

Describe 'Brownfield hooks (existing subnets, Log Analytics workspace, and profile share)' {
  It 'declares all 4 optional brownfield parameters defaulting to empty and gates modules cleanly' {
    $raw = (& $script:bicep build bicep/main.bicep --stdout) -join "`n"
    $t = $raw | ConvertFrom-Json -Depth 100 -AsHashtable
    foreach ($p in @('existingSessionHostSubnetId', 'existingPrivateEndpointSubnetId', 'existingLogAnalyticsWorkspaceId', 'existingProfileShareUncPath')) {
      $t['parameters'].Keys | Should -Contain $p -Because $p
      $t['parameters'][$p]['defaultValue'] | Should -Be '' -Because $p
    }
    $net = Find-Deployment $t 'avdlz-network'
    $net['condition'] | Should -Match 'useExistingNetwork'
    $st = Find-Deployment $t 'avdlz-storage'
    $st['condition'] | Should -Match 'useExistingProfileShare'
    $bk = Find-Deployment $t 'avdlz-backup'
    $bk['condition'] | Should -Match 'useExistingProfileShare'
    $mon = Find-Deployment $t 'avdlz-monitoring'
    $law = Find-Deployment $mon['properties']['template'] 'law'
    $law['condition'] | Should -Match 'useExistingWorkspace'
  }

  It 'compiles a .bicepparam file with all 4 brownfield hooks populated' {
    # Keep the temporary .bicepparam on the same drive as bicep/main.bicep: on Windows
    # GitHub runners, $TestDrive is on C:\ while the checkout is on D:\, which causes
    # [IO.Path]::GetRelativePath to return an absolute D:\ path that Bicep rejects (BCP189).
    $paramFile = Join-Path (Resolve-Path 'parameters').Path ".brownfield-test-$([guid]::NewGuid().ToString('N')).bicepparam"
    try {
      @(
        "using '../bicep/main.bicep'"
        "param namePrefix = 'avdbf'"
        "param environmentName = 'dev'"
        "param location = 'eastus2'"
        "param avdUsersGroupObjectId = '00000000-0000-0000-0000-000000000001'"
        "param avdAdminsGroupObjectId = '00000000-0000-0000-0000-000000000002'"
        "param avdServicePrincipalObjectId = '00000000-0000-0000-0000-000000000003'"
        "param localAdminPassword = 'Placeholder-only-for-build-1!'"
        "param existingSessionHostSubnetId = '/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-net/providers/Microsoft.Network/virtualNetworks/vnet-spoke/subnets/snet-hosts'"
        "param existingPrivateEndpointSubnetId = '/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-net/providers/Microsoft.Network/virtualNetworks/vnet-spoke/subnets/snet-pe'"
        "param existingLogAnalyticsWorkspaceId = '/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-mon/providers/Microsoft.OperationalInsights/workspaces/law-shared'"
        "param existingProfileShareUncPath = '\\\\stcontoso.file.core.windows.net\\profiles'"
      ) | Set-Content -LiteralPath $paramFile -Encoding utf8
      $out = & $script:bicep build-params $paramFile --stdout 2>&1
      $LASTEXITCODE | Should -Be 0 -Because ($out | Out-String)
    }
    finally {
      Remove-Item -LiteralPath $paramFile -Force -ErrorAction SilentlyContinue
    }
  }
}
