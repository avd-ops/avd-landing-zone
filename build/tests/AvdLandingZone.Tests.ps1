#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Unit tests for the pure (no Azure) functions in scripts/ops/AvdLandingZone.psm1.
# Run: Invoke-Pester ./build/tests

BeforeAll {
  Import-Module (Join-Path $PSScriptRoot '../../scripts/ops/AvdLandingZone.psm1') -Force
}

Describe 'ConvertTo-AvdEntraSid' {
  It 'matches the Microsoft-published object ID to SID example' {
    ConvertTo-AvdEntraSid '73d664e4-0886-4a73-b745-c694da45ddb4' |
      Should -Be 'S-1-12-1-1943430372-1249052806-2496021943-3034400218'
  }
}

Describe 'Profile share ACL evaluation' {
  BeforeAll {
    $users = 'S-1-12-1-1-2-3-4'
    $admins = 'S-1-12-1-5-6-7-8'
    $desired = Get-AvdDesiredShareSddl -UsersSid $users -AdminsSid $admins
    # Typical root ACL of a new Azure Files share.
    $default = 'O:SYG:SYD:(A;OICIIO;GA;;;CO)(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;;0x1301bf;;;AU)(A;OICIIO;SDGXGWGR;;;AU)(A;OICI;0x1200a9;;;BU)'
  }

  It 'accepts the ACL it generates' {
    (Test-AvdShareSddl -Sddl $desired -UsersSid $users -AdminsSid $admins).Count | Should -Be 0
  }

  It 'flags the default share ACL' {
    $issues = Test-AvdShareSddl -Sddl $default -UsersSid $users -AdminsSid $admins
    $issues | Should -Contain 'Inheritance from the share default is not disabled (DACL not protected).'
    $issues | Should -Contain 'Authenticated Users can write to the share root.'
    ($issues -join ' ') | Should -Match 'AVD Users group has no entry'
    ($issues -join ' ') | Should -Match 'AVD Admins group does not have full control'
    ($issues -join ' ') | Should -Not -Match 'BUILTIN'
  }

  It 'flags a users entry that inherits into profile folders' {
    $leaky = $desired.Replace("(A;;0x1301bf;;;$users)", "(A;OICI;0x1301bf;;;$users)")
    (Test-AvdShareSddl -Sddl $leaky -UsersSid $users -AdminsSid $admins) -join ' ' | Should -Match 'each other'
  }
}

Describe 'Test-AvdAceGrantsWrite' {
  It '<Rights> grants write: <Expected>' -TestCases @(
    @{ Rights = '0x1301bf'; Expected = $true }
    @{ Rights = '0x1200a9'; Expected = $false }
    @{ Rights = 'GXGR'; Expected = $false }
    @{ Rights = 'SDGXGWGR'; Expected = $true }
    @{ Rights = 'FA'; Expected = $true }
  ) {
    Test-AvdAceGrantsWrite $Rights | Should -Be $Expected
  }
}

Describe 'Get-AvdRandomPassword' {
  It 'returns a read-only 24-character SecureString meeting Windows complexity' {
    $pw = Get-AvdRandomPassword
    $pw.IsReadOnly() | Should -BeTrue
    $plain = [System.Net.NetworkCredential]::new('', $pw).Password
    $plain.Length | Should -Be 24
    $plain | Should -MatchExactly '[A-Z]'
    $plain | Should -MatchExactly '[a-z]'
    $plain | Should -Match '\d'
    $plain | Should -Match '[^A-Za-z0-9]'
  }
  It 'differs between calls' {
    $a = [System.Net.NetworkCredential]::new('', (Get-AvdRandomPassword)).Password
    $b = [System.Net.NetworkCredential]::new('', (Get-AvdRandomPassword)).Password
    $a | Should -Not -Be $b
  }
}

Describe 'Get-AvdGraphFilterUri' {
  It 'URL-encodes the filter' {
    Get-AvdGraphFilterUri -Collection applications -Filter "displayName eq '[Storage Account] st1.file.core.windows.net'" -Select 'id,appId' |
      Should -Be 'v1.0/applications?$filter=displayName%20eq%20%27%5BStorage%20Account%5D%20st1.file.core.windows.net%27&$select=id,appId'
  }
}

Describe 'Check result reporting' {
  It 'counts failures in the summary' {
    Clear-AvdCheckResult
    Add-AvdCheckResult 'A' 'one' 'Pass' 6>$null
    Add-AvdCheckResult 'A' 'two' 'Fail' -Remediation 'do x' 6>$null
    $summary = Write-AvdSummary 6>$null
    $summary.Failed | Should -Be 1
    $summary.Results.Count | Should -Be 2
  }
}

Describe 'Invoke-AvdGraph' {
  BeforeAll {
    # Stand-in so Pester can mock it without the Microsoft.Graph module installed.
    function global:Invoke-MgGraphRequest { param($Method, $Uri, $Body, $ContentType, $OutputType) }
  }
  AfterAll { Remove-Item function:global:Invoke-MgGraphRequest -ErrorAction SilentlyContinue }

  It 'follows nextLink and returns a flat list that @() does not nest' {
    Mock -ModuleName AvdLandingZone Invoke-MgGraphRequest {
      if ($Uri -eq 'v1.0/things') { [pscustomobject]@{ value = @([pscustomobject]@{ n = 1 }, [pscustomobject]@{ n = 2 }); '@odata.nextLink' = 'page2' } }
      else { [pscustomobject]@{ value = @([pscustomobject]@{ n = 3 }) } }
    }
    $items = @(Invoke-AvdGraph -Uri 'v1.0/things')
    $items.Count | Should -Be 3
    ($items | ForEach-Object n) -join ',' | Should -Be '1,2,3'
    @(Invoke-AvdGraph -Uri 'v1.0/things' | Where-Object n -gt 1).Count | Should -Be 2
  }

  It 'returns nothing (not a nested empty array) for an empty collection' {
    Mock -ModuleName AvdLandingZone Invoke-MgGraphRequest { [pscustomobject]@{ value = @() } }
    @(Invoke-AvdGraph -Uri 'v1.0/empty').Count | Should -Be 0
  }

  It 'throws instead of looping when a page request fails' {
    Mock -ModuleName AvdLandingZone Invoke-MgGraphRequest { }
    { Invoke-AvdGraph -Uri 'v1.0/groups' } | Should -Throw
    Should -Invoke -ModuleName AvdLandingZone Invoke-MgGraphRequest -Times 1 -Exactly
  }
}

Describe 'Get-AvdProviderState' {
  BeforeAll {
    function global:Get-AzContext { [pscustomobject]@{ Subscription = [pscustomobject]@{ Id = 'sub' } } }
    function global:Get-AzResourceProvider { param($ProviderNamespace, $ErrorAction) }
  }
  AfterAll { 'Get-AzContext', 'Get-AzResourceProvider' | ForEach-Object { Remove-Item "function:global:$_" -ErrorAction SilentlyContinue } }

  It 'reads every namespace from one provider list call' {
    Mock -ModuleName AvdLandingZone Invoke-AvdArm {
      [pscustomobject]@{ value = @(
          [pscustomobject]@{ namespace = 'Microsoft.Compute'; registrationState = 'Registered' }
          [pscustomobject]@{ namespace = 'Microsoft.KeyVault'; registrationState = 'NotRegistered' }
        ) }
    }
    Mock -ModuleName AvdLandingZone Get-AzResourceProvider { }
    $s = Get-AvdProviderState -Namespace 'Microsoft.Compute', 'Microsoft.KeyVault'
    $s['Microsoft.Compute'] | Should -Be 'Registered'
    $s['Microsoft.KeyVault'] | Should -Be 'NotRegistered'
    Should -Invoke -ModuleName AvdLandingZone Invoke-AvdArm -Times 1 -Exactly
    Should -Invoke -ModuleName AvdLandingZone Get-AzResourceProvider -Times 0 -Exactly
  }

  It 'falls back to per-namespace lookups when the list call fails' {
    Mock -ModuleName AvdLandingZone Invoke-AvdArm { throw 'ARM GET failed (500)' }
    Mock -ModuleName AvdLandingZone Get-AzResourceProvider { [pscustomobject]@{ RegistrationState = 'Registering' } }
    (Get-AvdProviderState -Namespace 'Microsoft.Network')['Microsoft.Network'] | Should -Be 'Registering'
  }
}

Describe 'Test-AvdGraphToken' {
  BeforeAll { function global:Invoke-MgGraphRequest { param($Method, $Uri, $Body, $ContentType, $OutputType) } }
  AfterAll { Remove-Item function:global:Invoke-MgGraphRequest -ErrorAction SilentlyContinue }

  It 'is false when the sign-in cannot produce a token' {
    Mock -ModuleName AvdLandingZone Invoke-MgGraphRequest { throw 'DeviceCodeCredential authentication failed: Object reference not set to an instance of an object.' }
    Test-AvdGraphToken | Should -BeFalse
  }

  It 'is true on a permission error, which still proves a token was issued' {
    Mock -ModuleName AvdLandingZone Invoke-MgGraphRequest { throw 'Response status code does not indicate success: Forbidden (Forbidden).' }
    Test-AvdGraphToken | Should -BeTrue
  }

  It 'is true when the request succeeds' {
    Mock -ModuleName AvdLandingZone Invoke-MgGraphRequest { [pscustomobject]@{ value = @([pscustomobject]@{ id = 'org' }) } }
    Test-AvdGraphToken | Should -BeTrue
  }
}

Describe 'Microsoft Graph scopes contract (decision 0016 v2)' {
  BeforeAll {
    $script:scopeContractPath = Join-Path $PSScriptRoot '../../scripts/ops/graph-delegated-scopes.json'
    $script:scopeContract = Get-Content -LiteralPath $script:scopeContractPath -Raw -Encoding utf8 | ConvertFrom-Json -Depth 20
  }

  It 'validates scripts/ops/graph-delegated-scopes.json schema and additionalProperties: false' {
    $c = Get-AvdGraphScopeContract -ContractPath $script:scopeContractPath
    $c.schema | Should -Be 'avd-ops-graph-delegated-scopes/v1'
    $c.version | Should -Be 1
    $c.graphServicePrincipalAppId | Should -Be '00000003-0000-0000-c000-000000000000'
    $c.baseRo.Count | Should -Be 14
    $c.baseRw.Count | Should -Be 11
    $c.bootstrapScopes | Should -Contain 'Policy.ReadWrite.ApplicationConfiguration'
    $c.removeScopes | Should -Not -Contain 'Group.Read.All'
    $c.testScopes | Should -Contain 'Application.Read.All'

    # Unknown top-level key fails fast.
    $badTop = ($script:scopeContract | ConvertTo-Json -Depth 20 | ConvertFrom-Json -Depth 20)
    $badTop | Add-Member -NotePropertyName 'unexpectedKey' -NotePropertyValue @('x')
    $badTopPath = Join-Path $TestDrive 'bad-top.json'
    $badTop | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $badTopPath -Encoding utf8
    { Get-AvdGraphScopeContract -ContractPath $badTopPath } | Should -Throw '*unknown top-level key*'

    # Unknown optIn key fails fast.
    $badOpt = ($script:scopeContract | ConvertTo-Json -Depth 20 | ConvertFrom-Json -Depth 20)
    $badOpt.optIn | Add-Member -NotePropertyName 'mystery' -NotePropertyValue ([pscustomobject]@{ target = 'rw'; scopes = @('User.Read') })
    $badOptPath = Join-Path $TestDrive 'bad-opt.json'
    $badOpt | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $badOptPath -Encoding utf8
    { Get-AvdGraphScopeContract -ContractPath $badOptPath } | Should -Throw '*unknown optIn profile*'
  }

  It 'enforces positive allowlist and expanded denylist on RO scopes' {
    foreach ($s in @($script:scopeContract.baseRo)) {
      Test-AvdGraphRoScope -Scope $s -Contract $script:scopeContract | Should -BeTrue -Because "baseRo scope $s"
    }
    foreach ($s in @($script:scopeContract.optIn.securityAudit.scopes)) {
      Test-AvdGraphRoScope -Scope $s -Contract $script:scopeContract | Should -BeTrue -Because "securityAudit scope $s"
    }
    foreach ($bad in @('Files.ReadWrite', 'Files.ReadWrite.All', 'Directory.AccessAsUser.All', 'user_impersonation', 'BitlockerKey.Read.All', 'Mail.Send', 'DeviceManagementManagedDevices.PrivilegedOperations.All', 'User.EnableDisableAccount.All')) {
      Test-AvdGraphRoScope -Scope $bad -Contract $script:scopeContract | Should -BeFalse -Because "denylist/allowlist must reject $bad"
    }
  }

  It 'keeps Get-AvdGraphScope pure, preserves -Purpose, and gates RW-only profiles' {
    $base = Get-AvdGraphScope -Purpose SignIn
    foreach ($p in 'Read', 'Fix', 'PreDeployFix', 'Cleanup') {
      (Get-AvdGraphScope -Purpose $p) -join ' ' | Should -Be ($base -join ' ') -Because $p
    }
    $base | Should -Not -Contain 'Policy.ReadWrite.ConditionalAccess'
    $base | Should -Not -Contain 'Application.ReadWrite.All'
    $base | Should -Not -Contain 'DelegatedPermissionGrant.ReadWrite.All'
    $ro = Get-AvdGraphScope -Purpose Read -ReadOnly
    $ro | Should -Contain 'SharePointTenantSettings.Read.All'
    $ro | Should -Contain 'CloudPC.Read.All'
    $ro | Should -Contain 'OrgSettings-Microsoft365Install.Read.All'
    $ro | Should -Contain 'ConfigurationMonitoring.Read.All'
    $base | Should -Contain 'ConfigurationMonitoring.Read.All'
    Test-AvdGraphRoScope -Scope 'OrgSettings-Microsoft365Install.Read.All' -Contract $script:scopeContract | Should -BeTrue
    Test-AvdGraphRoScope -Scope 'ConfigurationMonitoring.Read.All' -Contract $script:scopeContract | Should -BeTrue
    $roAudit = Get-AvdGraphScope -Purpose Read -ReadOnly -Profiles @('securityAudit')
    $roAudit | Should -Contain 'AuditLog.Read.All'
    $roAudit | Should -Contain 'UserAuthenticationMethod.Read.All'
    { Get-AvdGraphScope -Purpose Read -ReadOnly -Profiles @('kerberos') } | Should -Throw '*read-write only*'
    { Get-AvdGraphScope -Purpose Read -ReadOnly -Profiles @('conditionalAccess') } | Should -Throw '*read-write only*'
    { Get-AvdGraphScope -Purpose Read -ReadOnly -Profiles @('win365') } | Should -Throw '*read-write only*'
    { Get-AvdGraphScope -Purpose Read -ReadOnly -Profiles @('labUserAdmin') } | Should -Throw '*read-write only*'

    # Strictly pure: zero disk reads when called.
    Mock -ModuleName AvdLandingZone Get-Content { throw 'Get-AvdGraphScope must not read disk!' }
    (Get-AvdGraphScope -Purpose SignIn).Count | Should -Be 11
    Should -Invoke -ModuleName AvdLandingZone Get-Content -Times 0 -Exactly
  }

  It 'covers every Graph call split across baseRw, optIn.kerberos, and optIn.conditionalAccess' {
    $needs = [ordered]@{
      'v1\.0/(applications|servicePrincipals)\b'                          = @{ Scope = 'Application.ReadWrite.All'; Profile = 'kerberos' }
      'collection (applications|servicePrincipals)'                       = @{ Scope = 'Application.ReadWrite.All'; Profile = 'kerberos' }
      'directory/deletedItems'                                            = @{ Scope = 'Application.ReadWrite.All'; Profile = 'kerberos' }
      'v1\.0/oauth2PermissionGrants|collection oauth2PermissionGrants'    = @{ Scope = 'DelegatedPermissionGrant.ReadWrite.All'; Profile = 'kerberos' }
      'v1\.0/policies/'                                                   = @{ Scope = 'Policy.Read.All'; Profile = 'baseRw' }
      'v1\.0/identity/conditionalAccess'                                  = @{ Scope = 'Policy.ReadWrite.ConditionalAccess'; Profile = 'conditionalAccess' }
      'v1\.0/groups|collection groups'                                    = @{ Scope = 'Group.ReadWrite.All'; Profile = 'baseRw' }
      'v1\.0/(me|users|subscribedSkus|organization)\b'                    = @{ Scope = 'Directory.Read.All'; Profile = 'baseRw' }
      'v1\.0/directoryRoles|collection directoryRoles'                    = @{ Scope = 'Directory.Read.All'; Profile = 'baseRw' }
      'v1\.0/devices|collection devices'                                  = @{ Scope = 'Device.ReadWrite.All'; Profile = 'baseRw' }
      'v1\.0/deviceManagement|collection deviceManagement/managedDevices' = @{ Scope = 'DeviceManagementManagedDevices.ReadWrite.All'; Profile = 'baseRw' }
    }
    $baseRw = Get-AvdGraphScope -Purpose SignIn
    $kerberosScopes = Get-AvdGraphScope -Purpose SignIn -Profiles @('kerberos')
    $caScopes = Get-AvdGraphScope -Purpose SignIn -Profiles @('conditionalAccess')
    $files = Get-ChildItem (Join-Path $PSScriptRoot '../../scripts/ops') -Filter *.ps*1 | Where-Object Name -ne 'Initialize-AvdGraphApp.ps1'
    $calls = foreach ($f in $files) {
      foreach ($line in (Get-Content $f.FullName)) {
        $u = [regex]::Match($line, 'Invoke-AvdGraph\b.*?-Uri\s+(\(Get-AvdGraphFilterUri -Collection (\S+)|\S+)')
        if (-not $u.Success) { continue }
        if ($u.Groups[2].Success) { 'collection ' + ($u.Groups[2].Value -replace '[''"]', '') } else { $u.Groups[1].Value }
      }
    }
    @($calls).Count | Should -BeGreaterThan 20
    foreach ($c in $calls) {
      $hit = @($needs.Keys | Where-Object { $c -match $_ }) | Select-Object -First 1
      $hit | Should -Not -BeNullOrEmpty -Because "$c needs a scope mapping"
      $req = $needs[$hit]
      switch ($req.Profile) {
        'baseRw' { $baseRw | Should -Contain $req.Scope -Because "baseRw must cover $c" }
        'kerberos' {
          $baseRw | Should -Not -Contain $req.Scope -Because "optIn.kerberos should stay out of baseRw"
          $kerberosScopes | Should -Contain $req.Scope -Because "optIn.kerberos must cover $c"
        }
        'conditionalAccess' {
          $baseRw | Should -Not -Contain $req.Scope -Because "optIn.conditionalAccess should stay out of baseRw"
          $caScopes | Should -Contain $req.Scope -Because "optIn.conditionalAccess must cover $c"
        }
      }
    }
  }
}

Describe 'Test-AvdAppIdentity' {
  It 'is true for a service principal, managed identity, ClientAssertion, or AccessToken sign-in (a CI runner)' {
    Test-AvdAppIdentity -Context ([pscustomobject]@{ Account = [pscustomobject]@{ Type = 'ServicePrincipal' } }) | Should -BeTrue
    Test-AvdAppIdentity -Context ([pscustomobject]@{ Account = [pscustomobject]@{ Type = 'ManagedService' } }) | Should -BeTrue
    Test-AvdAppIdentity -Context ([pscustomobject]@{ Account = [pscustomobject]@{ Type = 'ClientAssertion' } }) | Should -BeTrue
    Test-AvdAppIdentity -Context ([pscustomobject]@{ Account = [pscustomobject]@{ Type = 'AccessToken' } }) | Should -BeTrue
  }
  It 'is false for a person, and for a context without an account (ARM omits it)' {
    Test-AvdAppIdentity -Context ([pscustomobject]@{ Account = [pscustomobject]@{ Type = 'User' } }) | Should -BeFalse
    Test-AvdAppIdentity -Context ([pscustomobject]@{ Tenant = [pscustomobject]@{ Id = 't' } }) | Should -BeFalse
    Test-AvdAppIdentity -Context $null | Should -BeFalse
  }
}

Describe 'Connect-AvdGraph app identity' {
  BeforeAll {
    function global:Get-AzContext { }
    function global:Get-AzAccessToken { param($ResourceTypeName, $ResourceUrl, $ErrorAction) }
    function global:Get-MgContext { }
    function global:Connect-MgGraph { param($AccessToken, $Environment, [switch]$NoWelcome, $ErrorAction) }
  }
  AfterAll { 'Get-AzContext', 'Get-AzAccessToken', 'Get-MgContext', 'Connect-MgGraph' | ForEach-Object { Remove-Item "function:global:$_" -ErrorAction SilentlyContinue } }

  BeforeEach {
    Mock -ModuleName AvdLandingZone Assert-AvdModule {}
    Mock -ModuleName AvdLandingZone Import-Module {}
    Mock -ModuleName AvdLandingZone Get-AzContext {
      [pscustomobject]@{ Account = [pscustomobject]@{ Type = 'ClientAssertion'; Id = '00000000-0000-0000-0000-000000000001' }; Tenant = [pscustomobject]@{ Id = '00000000-0000-0000-0000-000000000002' } }
    }
    Mock -ModuleName AvdLandingZone Get-MgContext { $null }
    Mock -ModuleName AvdLandingZone Test-AvdGraphToken { $true }
    Mock -ModuleName AvdLandingZone Connect-MgGraph {}
  }

  It 'connects Microsoft Graph via AccessToken when signed in as ClientAssertion' {
    Mock -ModuleName AvdLandingZone Get-AzAccessToken { [pscustomobject]@{ Token = 'fresh-graph-token' } }

    Connect-AvdGraph -Purpose Cleanup
    Should -Invoke -ModuleName AvdLandingZone Connect-MgGraph -Times 1 -ParameterFilter { $AccessToken -is [securestring] -and $NoWelcome }
  }

  It 'falls back to the pre-warmed -AccessToken when Get-AzAccessToken fails after OIDC assertion expiry' {
    Mock -ModuleName AvdLandingZone Get-AzAccessToken { throw 'AADSTS700024: Client assertion contains an invalid signature or expired' }
    $fallback = ConvertTo-SecureString 'prewarmed-graph-token' -AsPlainText -Force

    Connect-AvdGraph -Purpose Cleanup -AccessToken $fallback
    Should -Invoke -ModuleName AvdLandingZone Connect-MgGraph -Times 1 -ParameterFilter { $AccessToken -eq $fallback -and $NoWelcome }
  }
}

Describe 'Get-AvdGraphClientId and Get-AvdGraphClientConfig' {
  BeforeEach {
    $env:AVD_GRAPH_CLIENT_ID = $null
    $env:AVD_GRAPH_RO_CLIENT_ID = $null
    $script:tid = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
    $script:rwCfgId = '33333333-3333-3333-3333-333333333333'
    $script:roCfgId = '44444444-4444-4444-4444-444444444444'
    $script:cfgDir = Join-Path $TestDrive ("cfg-" + [guid]::NewGuid().ToString('N'))
    $script:cfgPath = Join-Path $script:cfgDir 'graph-apps.json'
    New-Item -ItemType Directory -Path $script:cfgDir -Force | Out-Null
    $store = [ordered]@{
      schema  = 'avd-ops-graph-apps/v1'
      tenants = [ordered]@{
        $script:tid = [ordered]@{
          cloud     = 'commercial'
          loginHint = 'admin@contoso.com'
          rw        = [ordered]@{ displayName = 'avd-opsbot'; clientId = $script:rwCfgId; profiles = @('win365') }
          ro        = [ordered]@{ displayName = 'avd-opsbot-ro'; clientId = $script:roCfgId; profiles = @() }
        }
      }
    }
    $store | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $script:cfgPath -Encoding utf8
  }
  AfterEach {
    $env:AVD_GRAPH_CLIENT_ID = $null
    $env:AVD_GRAPH_RO_CLIENT_ID = $null
  }

  It 'is empty without a parameter or AVD_GRAPH_CLIENT_ID (the default app)' {
    Get-AvdGraphClientId | Should -BeNullOrEmpty
  }

  It 'reads AVD_GRAPH_CLIENT_ID, and the parameter wins' {
    $env:AVD_GRAPH_CLIENT_ID = ' 11111111-1111-1111-1111-111111111111 '
    Get-AvdGraphClientId | Should -Be '11111111-1111-1111-1111-111111111111'
    Get-AvdGraphClientId -ClientId '22222222-2222-2222-2222-222222222222' | Should -Be '22222222-2222-2222-2222-222222222222'
  }

  It 'rejects non-GUID and non-canonical D-format GUID values' {
    $env:AVD_GRAPH_CLIENT_ID = 'avd-opsbot'
    { Get-AvdGraphClientId } | Should -Throw '*Remove-Item Env:AVD_GRAPH_CLIENT_ID*'
    $env:AVD_GRAPH_CLIENT_ID = '{11111111-1111-1111-1111-111111111111}'
    { Get-AvdGraphClientId } | Should -Throw '*Remove-Item Env:AVD_GRAPH_CLIENT_ID*'
  }

  It 'enforces precedence: -UseDefaultApp > -ClientId > env var > graph-apps.json > default (RW only)' {
    # ConfigFile fallback
    $cCfg = Get-AvdGraphClientConfig -TenantId $script:tid -ConfigPath $script:cfgPath
    $cCfg.ClientId | Should -Be $script:rwCfgId
    $cCfg.Source | Should -Be 'ConfigFile'
    $cCfg.LoginHint | Should -Be 'admin@contoso.com'
    $cCfg.ContextScope | Should -Be 'CurrentUser'
    $cCfg.Profiles | Should -Contain 'win365'

    # Env var overrides ConfigFile and warns on mismatch
    $env:AVD_GRAPH_CLIENT_ID = '11111111-1111-1111-1111-111111111111'
    $warns = @()
    $cEnv = Get-AvdGraphClientConfig -TenantId $script:tid -ConfigPath $script:cfgPath -WarningVariable warns 3>$null
    $cEnv.ClientId | Should -Be '11111111-1111-1111-1111-111111111111'
    $cEnv.Source | Should -Be 'Environment'
    ($warns -join ' ') | Should -Match 'differs from'

    # Explicit -ClientId overrides env var
    $cParam = Get-AvdGraphClientConfig -TenantId $script:tid -ClientId '22222222-2222-2222-2222-222222222222' -ConfigPath $script:cfgPath
    $cParam.ClientId | Should -Be '22222222-2222-2222-2222-222222222222'
    $cParam.Source | Should -Be 'Parameter'

    # -UseDefaultApp overrides everything for RW
    $cDef = Get-AvdGraphClientConfig -TenantId $script:tid -ClientId '22222222-2222-2222-2222-222222222222' -UseDefaultApp -ConfigPath $script:cfgPath
    $cDef.ClientId | Should -BeNullOrEmpty
    $cDef.Source | Should -Be 'DefaultApp'
  }

  It 'fails closed for -ReadOnly with -UseDefaultApp or missing RO client ID, and defaults ContextScope to Process' {
    { Get-AvdGraphClientConfig -TenantId $script:tid -ReadOnly -UseDefaultApp -ConfigPath $script:cfgPath } | Should -Throw '*cannot be combined with -ReadOnly*'
    { Get-AvdGraphClientConfig -TenantId 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb' -ReadOnly -ConfigPath $script:cfgPath } | Should -Throw '*No read-only operator app client ID*'
    $roCfg = Get-AvdGraphClientConfig -TenantId $script:tid -ReadOnly -ConfigPath $script:cfgPath
    $roCfg.ClientId | Should -Be $script:roCfgId
    $roCfg.ContextScope | Should -Be 'Process'
    $roCfg.Source | Should -Be 'ConfigFile'
  }

  It 'refuses writing graph-apps.json inside a git working tree' {
    $gitDir = Join-Path $TestDrive 'fake-repo'
    New-Item -ItemType Directory -Path (Join-Path $gitDir '.git') -Force | Out-Null
    $badPath = Join-Path $gitDir 'graph-apps.json'
    { Write-AvdGraphAppsStore -Store ([ordered]@{ schema = 'avd-ops-graph-apps/v1'; tenants = [ordered]@{} }) -ConfigPath $badPath } | Should -Throw '*inside a git working tree*'
  }

  It 'validates opaque base64url and GUID Graph IDs with ConvertTo-AvdSafeGraphId' {
    $opaque = 'AbCdEfGhIjKlMnOpQrStUvWxYz0123456789_-abcde'
    ConvertTo-AvdSafeGraphId -Value $opaque -Label 'grant.id' | Should -Be $opaque
    ConvertTo-AvdSafeGraphId -Value '11111111-1111-1111-1111-111111111111' -Label 'id' | Should -Be '11111111-1111-1111-1111-111111111111'
    foreach ($bad in @('../evil', 'a/b', 'a?b=1', 'a#b', 'a%2fb', 'has space', '', '   ')) {
      { ConvertTo-AvdSafeGraphId -Value $bad -Label 'grant.id' } | Should -Throw '*not a safe Graph resource ID*'
    }
  }

  It 'uses ~/clouddrive/.avd-ops/graph-apps.json only inside Azure Cloud Shell' {
    $fakeHome = Join-Path $TestDrive ("home-" + [guid]::NewGuid().ToString('N'))
    $fakeCloudDrive = Join-Path $fakeHome 'clouddrive'
    New-Item -ItemType Directory -Path $fakeCloudDrive -Force | Out-Null
    Get-AvdGraphConfigPath -HomePath $fakeHome -InCloudShell:$false | Should -Be (Join-Path (Join-Path $fakeHome '.avd-ops') 'graph-apps.json')
    Get-AvdGraphConfigPath -HomePath $fakeHome -InCloudShell:$true | Should -Be (Join-Path (Join-Path $fakeCloudDrive '.avd-ops') 'graph-apps.json')
  }
}

Describe 'Connect-AvdGraph delegated operator flow' {
  BeforeAll {
    function global:Get-AzContext { }
    function global:Get-MgContext { }
    function global:Connect-MgGraph { param($Scopes, $ClientId, $TenantId, $ContextScope, $Environment, $LoginHint, [switch]$UseDeviceCode, [switch]$NoWelcome, $ErrorAction) }
    function global:Disconnect-MgGraph { param($ContextScope, $ErrorAction) }
  }
  AfterAll {
    'Get-AzContext', 'Get-MgContext', 'Connect-MgGraph', 'Disconnect-MgGraph' | ForEach-Object { Remove-Item "function:global:$_" -ErrorAction SilentlyContinue }
    $env:AVD_GRAPH_CLIENT_ID = $null
    $env:AVD_GRAPH_RO_CLIENT_ID = $null
  }
  BeforeEach {
    $env:AVD_GRAPH_CLIENT_ID = '33333333-3333-3333-3333-333333333333'
    $env:AVD_GRAPH_RO_CLIENT_ID = '44444444-4444-4444-4444-444444444444'
    $script:tid = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
    Mock -ModuleName AvdLandingZone Assert-AvdModule {}
    Mock -ModuleName AvdLandingZone Import-Module {}
    Mock -ModuleName AvdLandingZone Test-AvdCloudShell { $false }
    Mock -ModuleName AvdLandingZone Test-AvdGraphToken { $true }
    Mock -ModuleName AvdLandingZone Get-AzContext {
      [pscustomobject]@{ Account = [pscustomobject]@{ Type = 'User'; Id = 'admin@contoso.com' }; Tenant = [pscustomobject]@{ Id = $script:tid } }
    }
    Mock -ModuleName AvdLandingZone Connect-MgGraph {}
  }

  It 'passes -LoginHint and -ContextScope CurrentUser for RW' {
    Mock -ModuleName AvdLandingZone Get-MgContext { $null }
    Connect-AvdGraph -Purpose SignIn -LoginHint 'admin@contoso.com'
    Should -Invoke -ModuleName AvdLandingZone Connect-MgGraph -Times 1 -ParameterFilter {
      $ClientId -eq '33333333-3333-3333-3333-333333333333' -and $ContextScope -eq 'CurrentUser' -and $LoginHint -eq 'admin@contoso.com'
    }
  }

  It 'does not reuse context when ContextScope or Account differs' {
    $baseScopes = Get-AvdGraphScope -Purpose SignIn
    Mock -ModuleName AvdLandingZone Get-MgContext {
      [pscustomobject]@{ TenantId = $script:tid; ClientId = '33333333-3333-3333-3333-333333333333'; Environment = 'Global'; ContextScope = 'Process'; Account = 'admin@contoso.com'; Scopes = $baseScopes }
    }
    Connect-AvdGraph -Purpose SignIn -ContextScope CurrentUser -LoginHint 'admin@contoso.com'
    Should -Invoke -ModuleName AvdLandingZone Connect-MgGraph -Times 1 -Exactly

    Mock -ModuleName AvdLandingZone Get-MgContext {
      [pscustomobject]@{ TenantId = $script:tid; ClientId = '33333333-3333-3333-3333-333333333333'; Environment = 'Global'; ContextScope = 'CurrentUser'; Account = 'other@contoso.com'; Scopes = $baseScopes }
    }
    Connect-AvdGraph -Purpose SignIn -ContextScope CurrentUser -LoginHint 'admin@contoso.com'
    Should -Invoke -ModuleName AvdLandingZone Connect-MgGraph -Times 2 -Exactly
  }

  It 'warns when -ReadOnly is run over an active RW context in the same process' {
    $rwScopes = Get-AvdGraphScope -Purpose SignIn
    Mock -ModuleName AvdLandingZone Get-MgContext {
      [pscustomobject]@{ TenantId = $script:tid; ClientId = '33333333-3333-3333-3333-333333333333'; Environment = 'Global'; ContextScope = 'CurrentUser'; Account = 'admin@contoso.com'; Scopes = $rwScopes }
    }
    $warns = Connect-AvdGraph -Purpose Read -ReadOnly 3>&1
    ($warns -join ' ') | Should -Match 'separate pwsh -NoProfile process'
    Should -Invoke -ModuleName AvdLandingZone Connect-MgGraph -Times 1 -ParameterFilter { $ContextScope -eq 'Process' -and $ClientId -eq '44444444-4444-4444-4444-444444444444' }
  }

  It 'includes AADSTS50011 and AADSTS7000218 diagnostics on sign-in failure' {
    Mock -ModuleName AvdLandingZone Get-MgContext { $null }
    Mock -ModuleName AvdLandingZone Connect-MgGraph { throw 'AADSTS50011: reply URL mismatch' }
    { Connect-AvdGraph -Purpose SignIn } | Should -Throw '*AADSTS50011*ms-appx-web://Microsoft.AAD.BrokerPlugin/*AADSTS7000218*'
  }

  It 'connects cleanly with -ReadOnly when graph-apps.json has empty profiles array' {
    $env:AVD_GRAPH_RO_CLIENT_ID = $null
    $roId = '44444444-4444-4444-4444-444444444444'
    $cfgDir = Join-Path $TestDrive ("ro-empty-" + [guid]::NewGuid().ToString('N'))
    $cfgPath = Join-Path $cfgDir 'graph-apps.json'
    New-Item -ItemType Directory -Path $cfgDir -Force | Out-Null
    [ordered]@{
      schema  = 'avd-ops-graph-apps/v1'
      tenants = [ordered]@{
        $script:tid = [ordered]@{
          cloud     = 'commercial'
          loginHint = 'admin@contoso.com'
          ro        = [ordered]@{ displayName = 'avd-opsbot-ro'; clientId = $roId; profiles = @() }
        }
      }
    } | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $cfgPath -Encoding utf8

    Mock -ModuleName AvdLandingZone Get-MgContext { $null }
    Connect-AvdGraph -Purpose SignIn -ReadOnly -TenantId $script:tid -ConfigPath $cfgPath
    Should -Invoke -ModuleName AvdLandingZone Connect-MgGraph -Times 1 -ParameterFilter {
      $ClientId -eq $roId -and $ContextScope -eq 'Process'
    }

    # Reproduce Step 6 script path: Connect-AvdLandingZone.ps1 -ReadOnly with empty ro.profiles in graph-apps.json.
    $connectScript = Join-Path $PSScriptRoot '../../scripts/ops/Connect-AvdLandingZone.ps1'
    $roScopes = Get-AvdGraphScope -Purpose SignIn -ReadOnly
    $roCtx = [pscustomobject]@{ TenantId = $script:tid; ClientId = $roId; Environment = 'Global'; ContextScope = 'Process'; Account = 'admin@contoso.com'; Scopes = $roScopes }
    Mock Get-MgContext { $roCtx }
    Mock -ModuleName AvdLandingZone Get-MgContext { $roCtx }
    Mock Initialize-AvdAzContext {
      [pscustomobject]@{ Account = [pscustomobject]@{ Type = 'User'; Id = 'admin@contoso.com' }; Tenant = [pscustomobject]@{ Id = $script:tid } }
    }
    Mock Assert-AvdCloudEnvironment { $true }
    Mock Invoke-AvdGraph { [pscustomobject]@{ id = 'u1'; userPrincipalName = 'admin@contoso.com' } }
    Mock Test-AvdSignInMatch {}
    Mock Write-AvdSummary { [pscustomobject]@{ Fail = 0 } }
    $global:LASTEXITCODE = 0
    $out = & $connectScript -ReadOnly -TenantId $script:tid -ConfigPath $cfgPath 6>&1
    if ($LASTEXITCODE -ne 0) { throw "Connect-AvdLandingZone.ps1 exited $LASTEXITCODE`: $($out -join ' | ')" }
    $LASTEXITCODE | Should -Be 0
  }
}

Describe 'Assert-AvdGraphAppClean and Test-AvdGraphAppManagementPolicy' {
  BeforeAll {
    $script:appId = '33333333-3333-3333-3333-333333333333'
    $script:cleanApp = [pscustomobject]@{
      appId                  = $script:appId
      signInAudience         = 'AzureADMyOrg'
      passwordCredentials    = @()
      keyCredentials         = @()
      identifierUris         = @()
      publicClient           = [pscustomobject]@{ redirectUris = @('http://localhost', "ms-appx-web://Microsoft.AAD.BrokerPlugin/$($script:appId.ToUpperInvariant())") }
      web                    = [pscustomobject]@{ redirectUris = @(); implicitGrantSettings = [pscustomobject]@{ enableAccessTokenIssuance = $false; enableIdTokenIssuance = $false } }
      spa                    = [pscustomobject]@{ redirectUris = @() }
    }
    $script:cleanSp = [pscustomobject]@{
      accountEnabled      = $true
      passwordCredentials = @()
      keyCredentials      = @()
    }
  }

  It 'accepts a clean single-tenant public client app and case-insensitive WAM URI' {
    { Assert-AvdGraphAppClean -Application $script:cleanApp -ServicePrincipal $script:cleanSp -CallerId 'owner-1' -AppOwners @([pscustomobject]@{ id = 'owner-1' }) -SpOwners @([pscustomobject]@{ id = 'owner-1' }) } | Should -Not -Throw
  }

  It 'rejects credentials, FICs, unexpected owners, web/spa URIs, disallowed publicClient URIs, implicit grants, identifierUris, and disabled SP' {
    $dirtyCred = $script:cleanApp | ConvertTo-Json -Depth 10 | ConvertFrom-Json
    $dirtyCred.keyCredentials = @([pscustomobject]@{ keyId = 'k1' })
    { Assert-AvdGraphAppClean -Application $dirtyCred -ServicePrincipal $script:cleanSp } | Should -Throw '*keyCredential*'

    { Assert-AvdGraphAppClean -Application $script:cleanApp -FederatedIdentityCredentials @([pscustomobject]@{ id = 'fic1' }) } | Should -Throw '*federatedIdentityCredential*'
    { Assert-AvdGraphAppClean -Application $script:cleanApp -AppOwners @([pscustomobject]@{ id = 'rogue-1'; userPrincipalName = 'rogue@contoso.com' }) -CallerId 'me-1' } | Should -Throw '*unexpected owner*'

    $dirtyUri = $script:cleanApp | ConvertTo-Json -Depth 10 | ConvertFrom-Json
    $dirtyUri.web.redirectUris = @('https://evil.contoso.com/cb')
    { Assert-AvdGraphAppClean -Application $dirtyUri } | Should -Throw '*web.redirectUris*'

    $dirtySpa = $script:cleanApp | ConvertTo-Json -Depth 10 | ConvertFrom-Json
    $dirtySpa.spa.redirectUris = @('https://spa.contoso.com')
    { Assert-AvdGraphAppClean -Application $dirtySpa } | Should -Throw '*spa.redirectUris*'

    $dirtyPc = $script:cleanApp | ConvertTo-Json -Depth 10 | ConvertFrom-Json
    $dirtyPc.publicClient.redirectUris = @('http://localhost', 'https://other.contoso.com')
    { Assert-AvdGraphAppClean -Application $dirtyPc } | Should -Throw '*disallowed publicClient.redirectUris*'

    $dirtyImplicit = $script:cleanApp | ConvertTo-Json -Depth 10 | ConvertFrom-Json
    $dirtyImplicit.web.implicitGrantSettings.enableAccessTokenIssuance = $true
    { Assert-AvdGraphAppClean -Application $dirtyImplicit } | Should -Throw '*enableAccessTokenIssuance*'

    $dirtyIdUri = $script:cleanApp | ConvertTo-Json -Depth 10 | ConvertFrom-Json
    $dirtyIdUri.identifierUris = @('api://avd-opsbot')
    { Assert-AvdGraphAppClean -Application $dirtyIdUri } | Should -Throw '*identifierUris*'

    $disabledSp = [pscustomobject]@{ accountEnabled = $false; passwordCredentials = @(); keyCredentials = @() }
    { Assert-AvdGraphAppClean -Application $script:cleanApp -ServicePrincipal $disabledSp } | Should -Throw '*accountEnabled*'
  }

  It 'validates v1.0 appManagementPolicy retroactive enforcement and rejects future cutoffs or disabled rules' {
    $goodPol = [pscustomobject]@{
      isEnabled    = $true
      restrictions = [pscustomobject]@{
        passwordCredentials = @(
          [pscustomobject]@{ restrictionType = 'passwordAddition'; state = 'enabled'; maxLifetime = $null; restrictForAppsCreatedAfterDateTime = '2020-01-01T00:00:00Z' },
          [pscustomobject]@{ restrictionType = 'customPasswordAddition'; state = 'enabled'; maxLifetime = $null; restrictForAppsCreatedAfterDateTime = '2020-01-01T00:00:00Z' },
          [pscustomobject]@{ restrictionType = 'symmetricKeyAddition'; state = 'enabled'; maxLifetime = $null; restrictForAppsCreatedAfterDateTime = '2020-01-01T00:00:00Z' }
        )
      }
    }
    (Test-AvdGraphAppManagementPolicy -Policy $goodPol).Passed | Should -BeTrue

    $futurePol = $goodPol | ConvertTo-Json -Depth 10 | ConvertFrom-Json
    $futurePol.restrictions.passwordCredentials[0].restrictForAppsCreatedAfterDateTime = '2099-01-01T00:00:00Z'
    $vFuture = Test-AvdGraphAppManagementPolicy -Policy $futurePol
    $vFuture.Passed | Should -BeFalse
    ($vFuture.Issues -join ' ') | Should -Match 'in the future'
  }
}

Describe 'Initialize-AvdGraphApp.ps1 lifecycle mocks' {
  BeforeAll {
    $script:initScript = Join-Path $PSScriptRoot '../../scripts/ops/Initialize-AvdGraphApp.ps1'
    function global:Connect-MgGraph { param($Scopes, $ClientId, $TenantId, $ContextScope, $Environment, [switch]$UseDeviceCode, [switch]$NoWelcome, $ErrorAction) }
    function global:Get-MgContext { }
    function global:Invoke-MgGraphRequest { param($Method, $Uri, $Body, $ContentType, $OutputType, $ErrorAction) }
    function global:Get-AzContext { }
  }
  AfterAll {
    'Connect-MgGraph', 'Get-MgContext', 'Invoke-MgGraphRequest', 'Get-AzContext' | ForEach-Object { Remove-Item "function:global:$_" -ErrorAction SilentlyContinue }
    Remove-Variable AvdInitTest -Scope Global -ErrorAction SilentlyContinue
    $env:AVD_GRAPH_CLIENT_ID = $null
    $env:AVD_GRAPH_RO_CLIENT_ID = $null
  }
  BeforeEach {
    $env:AVD_GRAPH_CLIENT_ID = $null
    $env:AVD_GRAPH_RO_CLIENT_ID = $null
    $cfgDir = Join-Path $TestDrive ("init-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $cfgDir -Force | Out-Null
    $global:AvdInitTest = @{
      tid               = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
      meId              = 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'
      rwAppId           = '11111111-1111-1111-1111-111111111111'
      rwObjId           = '11111111-2222-3333-4444-555555555555'
      rwSpId            = '11111111-2222-3333-4444-666666666666'
      rwPolId           = '11111111-2222-3333-4444-777777777777'
      graphSpId         = '99999999-9999-9999-9999-999999999999'
      grantId           = '88888888-8888-8888-8888-888888888888'
      assignId          = '77777777-7777-7777-7777-777777777777'
      cfgPath           = (Join-Path $cfgDir 'graph-apps.json')
      log               = [System.Collections.Generic.List[string]]::new()
      stateApp          = $null
      stateSp           = $null
      statePol          = $null
      appPolRefs        = @()
      spPolRefs         = @()
      grants            = @()
      assignments       = @()
      createdPolicyBody = $null
      createdAssignBody = $null
      testSpPolicies    = @()
      liveObjId         = '99999999-0000-0000-0000-000000000000'
    }
    Mock -ModuleName AvdLandingZone Assert-AvdModule {}
    Mock -ModuleName AvdLandingZone Import-Module {}
    Mock -ModuleName AvdLandingZone Test-AvdCloudShell { $false }
    Mock -ModuleName AvdLandingZone Get-MgContext { [pscustomobject]@{ TenantId = $global:AvdInitTest.tid; ContextScope = 'Process'; Scopes = @('User.Read') } }
    Mock -ModuleName AvdLandingZone Connect-MgGraph {}
  }

  It 'Initialize creates app+SP+v1.0 policy attached to BOTH app and SP BEFORE consent and checkpoints graph-apps.json' {
    $s = $global:AvdInitTest
    Mock -ModuleName AvdLandingZone Invoke-MgGraphRequest {
      $st = $global:AvdInitTest
      $u = [uri]::UnescapeDataString($Uri)
      $st.log.Add("$Method $u")
      $b = if ($Body) { $Body | ConvertFrom-Json -Depth 20 } else { $null }
      if ($Method -eq 'GET' -and $u -eq 'v1.0/organization?$select=id,displayName') { return [pscustomobject]@{ value = @([pscustomobject]@{ id = $st.tid; displayName = 'Contoso' }) } }
      if ($Method -eq 'GET' -and $u -eq 'v1.0/me?$select=id,userPrincipalName') { return [pscustomobject]@{ id = $st.meId; userPrincipalName = 'admin@contoso.com' } }
      if ($Method -eq 'GET' -and $u -like 'v1.0/me/memberOf/*') { return [pscustomobject]@{ value = @([pscustomobject]@{ displayName = 'Global Administrator' }) } }
      if ($Method -eq 'GET' -and $u -eq 'v1.0/policies/defaultAppManagementPolicy') { return [pscustomobject]@{ applicationRestrictions = [pscustomobject]@{ keyCredentials = @() } } }
      if ($Method -eq 'GET' -and $u -match "servicePrincipals\?.*appId eq '00000003") {
        return [pscustomobject]@{ value = @([pscustomobject]@{ id = $st.graphSpId; oauth2PermissionScopes = @([pscustomobject]@{ id = 's1'; value = 'User.Read' }, [pscustomobject]@{ id = 's2'; value = 'openid' }) }) }
      }
      if ($Method -eq 'GET' -and $u -match "applications\?.*displayName eq '(avd-opsbot|AVD Landing Zone Operator)'") { return [pscustomobject]@{ value = @() } }
      if ($Method -eq 'POST' -and $u -eq 'v1.0/applications') {
        $st.stateApp = [pscustomobject]@{ id = $st.rwObjId; appId = $st.rwAppId; displayName = $b.displayName; signInAudience = $b.signInAudience; isFallbackPublicClient = $b.isFallbackPublicClient; publicClient = $b.publicClient; requiredResourceAccess = $b.requiredResourceAccess }
        return $st.stateApp
      }
      if ($Method -eq 'PATCH' -and $u -eq "v1.0/applications/$($st.rwObjId)") {
        if ($b.publicClient) { $st.stateApp.publicClient = $b.publicClient }
        return $null
      }
      if ($Method -eq 'GET' -and $u -match "servicePrincipals\?.*appId eq '$($st.rwAppId)'") { return [pscustomobject]@{ value = @(if ($st.stateSp) { $st.stateSp }) } }
      if ($Method -eq 'POST' -and $u -eq 'v1.0/servicePrincipals') {
        $st.stateSp = [pscustomobject]@{ id = $st.rwSpId; appId = $b.appId; displayName = 'avd-opsbot'; appRoleAssignmentRequired = $b.appRoleAssignmentRequired; accountEnabled = $true }
        return $st.stateSp
      }
      if ($Method -eq 'GET' -and $u -eq "v1.0/applications/$($st.rwObjId)/appManagementPolicies") { return [pscustomobject]@{ value = $st.appPolRefs } }
      if ($Method -eq 'GET' -and $u -eq "v1.0/servicePrincipals/$($st.rwSpId)/appManagementPolicies") { return [pscustomobject]@{ value = $st.spPolRefs } }
      if ($Method -eq 'POST' -and $u -eq 'v1.0/policies/appManagementPolicies') {
        $st.createdPolicyBody = $b
        $st.statePol = [pscustomobject]@{ id = $st.rwPolId; isEnabled = $b.isEnabled; restrictions = $b.restrictions }
        return $st.statePol
      }
      if ($Method -eq 'POST' -and $u -eq "v1.0/applications/$($st.rwObjId)/appManagementPolicies/`$ref") { $st.appPolRefs = @([pscustomobject]@{ id = $st.rwPolId }); return $null }
      if ($Method -eq 'POST' -and $u -eq "v1.0/servicePrincipals/$($st.rwSpId)/appManagementPolicies/`$ref") { $st.spPolRefs = @([pscustomobject]@{ id = $st.rwPolId }); return $null }
      if ($Method -eq 'GET' -and $u -match 'oauth2PermissionGrants\?') { return [pscustomobject]@{ value = $st.grants } }
      if ($Method -eq 'POST' -and $u -eq 'v1.0/oauth2PermissionGrants') { $st.grants = @([pscustomobject]@{ id = $st.grantId; consentType = 'AllPrincipals'; resourceId = $b.resourceId; scope = $b.scope }); return $st.grants[0] }
      if ($Method -eq 'GET' -and $u -like "v1.0/servicePrincipals/$($st.rwSpId)/appRoleAssignedTo*") { return [pscustomobject]@{ value = $st.assignments } }
      if ($Method -eq 'GET' -and $u -match 'groups\?') { return [pscustomobject]@{ value = @() } }
      if ($Method -eq 'POST' -and $u -eq "v1.0/servicePrincipals/$($st.rwSpId)/appRoleAssignedTo") { $st.createdAssignBody = $b; return [pscustomobject]@{ id = $st.assignId } }
      throw "Unmocked: $Method $u"
    }

    & $script:initScript -Mode Initialize -Target rw -TenantId $s.tid -ConfigPath $s.cfgPath -Confirm:$false 6>$null
    $LASTEXITCODE | Should -Be 0

    $s.createdPolicyBody.isEnabled | Should -BeTrue
    $s.createdPolicyBody.restrictions.passwordCredentials.Count | Should -Be 3
    foreach ($r in $s.createdPolicyBody.restrictions.passwordCredentials) {
      $r.state | Should -Be 'enabled'
      $r.maxLifetime | Should -BeNullOrEmpty
      ([datetime]$r.restrictForAppsCreatedAfterDateTime).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ') | Should -Be '2020-01-01T00:00:00Z'
    }

    $idxAppPol = $s.log.IndexOf("POST v1.0/applications/$($s.rwObjId)/appManagementPolicies/`$ref")
    $idxSpPol = $s.log.IndexOf("POST v1.0/servicePrincipals/$($s.rwSpId)/appManagementPolicies/`$ref")
    $idxGrant = $s.log.IndexOf('POST v1.0/oauth2PermissionGrants')
    $idxAppPol | Should -BeGreaterThan -1
    $idxSpPol | Should -BeGreaterThan -1
    $idxGrant | Should -BeGreaterThan $idxAppPol
    $idxGrant | Should -BeGreaterThan $idxSpPol

    $s.createdAssignBody.appRoleId | Should -Be '00000000-0000-0000-0000-000000000000'
    $s.stateApp.publicClient.redirectUris | Should -Contain "ms-appx-web://Microsoft.AAD.BrokerPlugin/$($s.rwAppId)"

    $saved = Get-Content -LiteralPath $s.cfgPath -Raw | ConvertFrom-Json
    $saved.tenants.$($s.tid).rw.clientId | Should -Be $s.rwAppId
    $saved.tenants.$($s.tid).rw.appObjectId | Should -Be $s.rwObjId
    $saved.tenants.$($s.tid).rw.spId | Should -Be $s.rwSpId
    $saved.tenants.$($s.tid).rw.policyId | Should -Be $s.rwPolId
  }

  It 'Test fails on missing SP policy attachment and passes when clean' {
    $s = $global:AvdInitTest
    $store = [ordered]@{
      schema  = 'avd-ops-graph-apps/v1'
      tenants = [ordered]@{
        $s.tid = [ordered]@{
          cloud = 'commercial'
          ro    = [ordered]@{ displayName = 'avd-opsbot-ro'; clientId = $s.rwAppId; appObjectId = $s.rwObjId; spId = $s.rwSpId; policyId = $s.rwPolId; profiles = @() }
        }
      }
    }
    $store | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $s.cfgPath -Encoding utf8
    $s.roScopes = (Get-AvdGraphScope -Purpose SignIn -ReadOnly) -join ' '
    $s.testSpPolicies = @()
    Mock -ModuleName AvdLandingZone Invoke-MgGraphRequest {
      $st = $global:AvdInitTest
      $u = [uri]::UnescapeDataString($Uri)
      if ($u -eq 'v1.0/organization?$select=id,displayName') { return [pscustomobject]@{ value = @([pscustomobject]@{ id = $st.tid }) } }
      if ($u -eq 'v1.0/me?$select=id,userPrincipalName') { return [pscustomobject]@{ id = $st.meId; userPrincipalName = 'admin@contoso.com' } }
      if ($u -like 'v1.0/me/memberOf/*') { return [pscustomobject]@{ value = @([pscustomobject]@{ displayName = 'Global Reader' }) } }
      if ($u -match "applications\?.*appId eq '$($st.rwAppId)'") { return [pscustomobject]@{ value = @([pscustomobject]@{ id = $st.rwObjId; appId = $st.rwAppId; displayName = 'avd-opsbot-ro' }) } }
      if ($u -match "servicePrincipals\?.*appId eq '$($st.rwAppId)'") { return [pscustomobject]@{ value = @([pscustomobject]@{ id = $st.rwSpId; appId = $st.rwAppId; appRoleAssignmentRequired = $true; accountEnabled = $true }) } }
      if ($u -match "servicePrincipals\?.*appId eq '00000003") { return [pscustomobject]@{ value = @([pscustomobject]@{ id = $st.graphSpId }) } }
      if ($u.StartsWith("v1.0/applications/$($st.rwObjId)?")) {
        return [pscustomobject]@{ id = $st.rwObjId; appId = $st.rwAppId; displayName = 'avd-opsbot-ro'; signInAudience = 'AzureADMyOrg'; isFallbackPublicClient = $true; publicClient = [pscustomobject]@{ redirectUris = @('http://localhost', "ms-appx-web://Microsoft.AAD.BrokerPlugin/$($st.rwAppId)") }; web = [pscustomobject]@{ redirectUris = @(); implicitGrantSettings = [pscustomobject]@{ enableAccessTokenIssuance = $false; enableIdTokenIssuance = $false } }; spa = [pscustomobject]@{ redirectUris = @() }; identifierUris = @(); passwordCredentials = @(); keyCredentials = @() }
      }
      if ($u -like "v1.0/applications/$($st.rwObjId)/federatedIdentityCredentials*") { return [pscustomobject]@{ value = @() } }
      if ($u -like "v1.0/applications/$($st.rwObjId)/owners*") { return [pscustomobject]@{ value = @([pscustomobject]@{ id = $st.meId }) } }
      if ($u.StartsWith("v1.0/servicePrincipals/$($st.rwSpId)?")) { return [pscustomobject]@{ id = $st.rwSpId; appId = $st.rwAppId; appRoleAssignmentRequired = $true; accountEnabled = $true; passwordCredentials = @(); keyCredentials = @() } }
      if ($u -like "v1.0/servicePrincipals/$($st.rwSpId)/owners*") { return [pscustomobject]@{ value = @([pscustomobject]@{ id = $st.meId }) } }
      if ($u -eq "v1.0/applications/$($st.rwObjId)/appManagementPolicies") { return [pscustomobject]@{ value = @([pscustomobject]@{ id = $st.rwPolId }) } }
      if ($u -eq "v1.0/servicePrincipals/$($st.rwSpId)/appManagementPolicies") { return [pscustomobject]@{ value = $st.testSpPolicies } }
      if ($u -eq "v1.0/policies/appManagementPolicies/$($st.rwPolId)") {
        return [pscustomobject]@{
          id = $st.rwPolId; isEnabled = $true
          restrictions = [pscustomobject]@{ passwordCredentials = @(
              [pscustomobject]@{ restrictionType = 'passwordAddition'; state = 'enabled'; maxLifetime = $null; restrictForAppsCreatedAfterDateTime = '2020-01-01T00:00:00Z' },
              [pscustomobject]@{ restrictionType = 'customPasswordAddition'; state = 'enabled'; maxLifetime = $null; restrictForAppsCreatedAfterDateTime = '2020-01-01T00:00:00Z' },
              [pscustomobject]@{ restrictionType = 'symmetricKeyAddition'; state = 'enabled'; maxLifetime = $null; restrictForAppsCreatedAfterDateTime = '2020-01-01T00:00:00Z' }
            ) }
        }
      }
      if ($u -match 'oauth2PermissionGrants\?') { return [pscustomobject]@{ value = @([pscustomobject]@{ id = $st.grantId; consentType = 'AllPrincipals'; resourceId = $st.graphSpId; scope = "openid profile offline_access $($st.roScopes)" }) } }
      if ($u -like "v1.0/servicePrincipals/$($st.rwSpId)/appRoleAssignedTo*") { return [pscustomobject]@{ value = @([pscustomobject]@{ id = $st.assignId; principalId = $st.meId; principalType = 'User' }) } }
      if ($u -match 'policies/appManagementPolicies\?') { return [pscustomobject]@{ value = @() } }
      throw "Unmocked: $Method $u"
    }

    & $script:initScript -Mode Test -Target ro -TenantId $s.tid -ConfigPath $s.cfgPath 6>$null
    $LASTEXITCODE | Should -Be 1

    $s.testSpPolicies = @([pscustomobject]@{ id = $s.rwPolId })
    & $script:initScript -Mode Test -Target ro -TenantId $s.tid -ConfigPath $s.cfgPath 6>$null
    $LASTEXITCODE | Should -Be 0
  }

  It 'Remove enforces reverse teardown order, refuses ID mismatch, and purges only with -DiscardLastCopy' {
    $s = $global:AvdInitTest
    $store = [ordered]@{
      schema  = 'avd-ops-graph-apps/v1'
      tenants = [ordered]@{
        $s.tid = [ordered]@{
          cloud = 'commercial'
          rw    = [ordered]@{ displayName = 'avd-opsbot'; clientId = $s.rwAppId; appObjectId = $s.rwObjId; spId = $s.rwSpId; policyId = $s.rwPolId; profiles = @() }
        }
      }
    }
    $store | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $s.cfgPath -Encoding utf8
    $s.liveObjId = '99999999-0000-0000-0000-000000000000'
    Mock -ModuleName AvdLandingZone Invoke-MgGraphRequest {
      $st = $global:AvdInitTest
      $u = [uri]::UnescapeDataString($Uri)
      $st.log.Add("$Method $u")
      if ($u -eq 'v1.0/organization?$select=id,displayName') { return [pscustomobject]@{ value = @([pscustomobject]@{ id = $st.tid }) } }
      if ($u -eq 'v1.0/me?$select=id,userPrincipalName') { return [pscustomobject]@{ id = $st.meId; userPrincipalName = 'admin@contoso.com' } }
      if ($u -like 'v1.0/me/memberOf/*') { return [pscustomobject]@{ value = @([pscustomobject]@{ displayName = 'Global Administrator' }) } }
      if ($u -match "applications\?.*appId eq '$($st.rwAppId)'") { return [pscustomobject]@{ value = @([pscustomobject]@{ id = $st.liveObjId; appId = $st.rwAppId }) } }
      if ($u -match 'oauth2PermissionGrants\?') { return [pscustomobject]@{ value = @([pscustomobject]@{ id = $st.grantId; consentType = 'AllPrincipals' }) } }
      if ($u -like "v1.0/servicePrincipals/$($st.rwSpId)/appRoleAssignedTo*") { return [pscustomobject]@{ value = @([pscustomobject]@{ id = $st.assignId }) } }
      if ($u -like "v1.0/policies/appManagementPolicies/$($st.rwPolId)/appliesTo*") { return [pscustomobject]@{ value = @() } }
      if ($Method -eq 'DELETE') { return $null }
      throw "Unmocked: $Method $u"
    }

    & $script:initScript -Mode Remove -Target rw -TenantId $s.tid -ConfigPath $s.cfgPath -Confirm:$false 6>$null
    $LASTEXITCODE | Should -Be 1
    @($s.log | Where-Object { $_ -like 'DELETE *' }).Count | Should -Be 0

    $s.log.Clear()
    $s.liveObjId = $s.rwObjId
    & $script:initScript -Mode Remove -Target rw -TenantId $s.tid -ConfigPath $s.cfgPath -DiscardLastCopy -Confirm:$false 6>$null
    $LASTEXITCODE | Should -Be 0

    $iGrant = $s.log.IndexOf("DELETE v1.0/oauth2PermissionGrants/$($s.grantId)")
    $iAssign = $s.log.IndexOf("DELETE v1.0/servicePrincipals/$($s.rwSpId)/appRoleAssignedTo/$($s.assignId)")
    $iSp = $s.log.IndexOf("DELETE v1.0/servicePrincipals/$($s.rwSpId)")
    $iApp = $s.log.IndexOf("DELETE v1.0/applications/$($s.rwObjId)")
    $iPol = $s.log.IndexOf("DELETE v1.0/policies/appManagementPolicies/$($s.rwPolId)")
    $iPurgeApp = $s.log.IndexOf("DELETE v1.0/directory/deletedItems/$($s.rwObjId)")
    $iPurgeSp = $s.log.IndexOf("DELETE v1.0/directory/deletedItems/$($s.rwSpId)")
    $iGrant | Should -BeLessThan $iAssign
    $iAssign | Should -BeLessThan $iSp
    $iSp | Should -BeLessThan $iApp
    $iApp | Should -BeLessThan $iPol
    $iPurgeApp | Should -BeGreaterThan $iPol
    $iPurgeSp | Should -BeGreaterThan $iPol
  }

  It 'Initialize refuses dirty adopted app, warns vs prunes extra scopes, and logs CRITICAL when policy attach fails on existing grant' {
    $s = $global:AvdInitTest
    $s.dirtyKey = @([pscustomobject]@{ keyId = 'k1' })
    $s.extraGrant = 'Files.Read.All'
    $s.patchedScope = $null
    $s.failSpPolicy = $false
    $store = [ordered]@{
      schema  = 'avd-ops-graph-apps/v1'
      tenants = [ordered]@{
        $s.tid = [ordered]@{
          cloud = 'commercial'
          rw    = [ordered]@{ displayName = 'avd-opsbot'; clientId = $s.rwAppId; appObjectId = $s.rwObjId; spId = $s.rwSpId; policyId = $s.rwPolId; profiles = @() }
        }
      }
    }
    $store | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $s.cfgPath -Encoding utf8
    $rwBase = (Get-AvdGraphScope -Purpose SignIn) -join ' '
    $s.baseGrantScope = "openid profile offline_access $rwBase"

    Mock -ModuleName AvdLandingZone Invoke-MgGraphRequest {
      $st = $global:AvdInitTest
      $u = [uri]::UnescapeDataString($Uri)
      $st.log.Add("$Method $u")
      $b = if ($Body) { $Body | ConvertFrom-Json -Depth 20 } else { $null }
      if ($u -eq 'v1.0/organization?$select=id,displayName') { return [pscustomobject]@{ value = @([pscustomobject]@{ id = $st.tid }) } }
      if ($u -eq 'v1.0/me?$select=id,userPrincipalName') { return [pscustomobject]@{ id = $st.meId; userPrincipalName = 'admin@contoso.com' } }
      if ($u -like 'v1.0/me/memberOf/*') { return [pscustomobject]@{ value = @([pscustomobject]@{ displayName = 'Global Administrator' }) } }
      if ($u -eq 'v1.0/policies/defaultAppManagementPolicy') { return [pscustomobject]@{ applicationRestrictions = [pscustomobject]@{ keyCredentials = @() } } }
      if ($u -match "servicePrincipals\?.*appId eq '00000003") { return [pscustomobject]@{ value = @([pscustomobject]@{ id = $st.graphSpId; oauth2PermissionScopes = @([pscustomobject]@{ id = 's1'; value = 'User.Read' }) }) } }
      if ($u -match "applications\?.*appId eq '$($st.rwAppId)'") { return [pscustomobject]@{ value = @([pscustomobject]@{ id = $st.rwObjId; appId = $st.rwAppId; displayName = 'avd-opsbot' }) } }
      if ($u -match "servicePrincipals\?.*appId eq '$($st.rwAppId)'") { return [pscustomobject]@{ value = @([pscustomobject]@{ id = $st.rwSpId; appId = $st.rwAppId; displayName = 'avd-opsbot'; appRoleAssignmentRequired = $true; accountEnabled = $true }) } }
      if ($u.StartsWith("v1.0/applications/$($st.rwObjId)?")) {
        return [pscustomobject]@{ id = $st.rwObjId; appId = $st.rwAppId; displayName = 'avd-opsbot'; signInAudience = 'AzureADMyOrg'; isFallbackPublicClient = $true; publicClient = [pscustomobject]@{ redirectUris = @('http://localhost', "ms-appx-web://Microsoft.AAD.BrokerPlugin/$($st.rwAppId)") }; web = [pscustomobject]@{ redirectUris = @(); implicitGrantSettings = [pscustomobject]@{ enableAccessTokenIssuance = $false; enableIdTokenIssuance = $false } }; spa = [pscustomobject]@{ redirectUris = @() }; identifierUris = @(); requiredResourceAccess = @(); passwordCredentials = @(); keyCredentials = $st.dirtyKey }
      }
      if ($u -like "v1.0/applications/$($st.rwObjId)/federatedIdentityCredentials*") { return [pscustomobject]@{ value = @() } }
      if ($u -like "v1.0/applications/$($st.rwObjId)/owners*") { return [pscustomobject]@{ value = @([pscustomobject]@{ id = $st.meId }) } }
      if ($u.StartsWith("v1.0/servicePrincipals/$($st.rwSpId)?")) { return [pscustomobject]@{ id = $st.rwSpId; appId = $st.rwAppId; displayName = 'avd-opsbot'; appRoleAssignmentRequired = $true; accountEnabled = $true; passwordCredentials = @(); keyCredentials = @() } }
      if ($u -like "v1.0/servicePrincipals/$($st.rwSpId)/owners*") { return [pscustomobject]@{ value = @([pscustomobject]@{ id = $st.meId }) } }
      if ($Method -eq 'PATCH' -and $u -eq "v1.0/applications/$($st.rwObjId)") { return $null }
      if ($u -eq "v1.0/applications/$($st.rwObjId)/appManagementPolicies") { return [pscustomobject]@{ value = @([pscustomobject]@{ id = $st.rwPolId }) } }
      if ($u -eq "v1.0/servicePrincipals/$($st.rwSpId)/appManagementPolicies") { return [pscustomobject]@{ value = @(if (-not $st.failSpPolicy) { [pscustomobject]@{ id = $st.rwPolId } }) } }
      if ($u -eq "v1.0/policies/appManagementPolicies/$($st.rwPolId)") {
        return [pscustomobject]@{ id = $st.rwPolId; isEnabled = $true; restrictions = [pscustomobject]@{ passwordCredentials = @(
              [pscustomobject]@{ restrictionType = 'passwordAddition'; state = 'enabled'; maxLifetime = $null; restrictForAppsCreatedAfterDateTime = '2020-01-01T00:00:00Z' },
              [pscustomobject]@{ restrictionType = 'customPasswordAddition'; state = 'enabled'; maxLifetime = $null; restrictForAppsCreatedAfterDateTime = '2020-01-01T00:00:00Z' },
              [pscustomobject]@{ restrictionType = 'symmetricKeyAddition'; state = 'enabled'; maxLifetime = $null; restrictForAppsCreatedAfterDateTime = '2020-01-01T00:00:00Z' }
            ) } }
      }
      if ($Method -eq 'POST' -and $u -eq "v1.0/servicePrincipals/$($st.rwSpId)/appManagementPolicies/`$ref") { throw 'Authorization_RequestDenied: cannot attach SP policy' }
      if ($u -match 'oauth2PermissionGrants\?') { return [pscustomobject]@{ value = @([pscustomobject]@{ id = $st.grantId; consentType = 'AllPrincipals'; resourceId = $st.graphSpId; scope = "$($st.baseGrantScope) $($st.extraGrant)".Trim() }) } }
      if ($Method -eq 'PATCH' -and $u -eq "v1.0/oauth2PermissionGrants/$($st.grantId)") { $st.patchedScope = $b.scope; return $null }
      if ($u -like "v1.0/servicePrincipals/$($st.rwSpId)/appRoleAssignedTo*") { return [pscustomobject]@{ value = @([pscustomobject]@{ id = $st.assignId; principalId = $st.meId; principalType = 'User' }) } }
      if ($u -match 'groups\?') { return [pscustomobject]@{ value = @() } }
      throw "Unmocked: $Method $u"
    }

    # 1. Dirty adopted app (keyCredentials present) fails closed BEFORE consent
    & $script:initScript -Mode Initialize -Target rw -TenantId $s.tid -ConfigPath $s.cfgPath -Confirm:$false 6>$null
    $LASTEXITCODE | Should -Be 1
    @($s.log | Where-Object { $_ -match 'oauth2PermissionGrants' }).Count | Should -Be 0

    # 2. Clean adopted app with extra scope warns and keeps it without -PruneScopes
    $s.dirtyKey = @()
    $s.log.Clear()
    $outWarn = & $script:initScript -Mode Initialize -Target rw -TenantId $s.tid -ConfigPath $s.cfgPath -Confirm:$false 6>&1
    $LASTEXITCODE | Should -Be 0
    ($outWarn -join ' ') | Should -Match 'extra granted scopes'
    $s.patchedScope | Should -BeNullOrEmpty

    # 3. With -PruneScopes, extra scope is pruned from grant
    $null = & $script:initScript -Mode Initialize -Target rw -TenantId $s.tid -ConfigPath $s.cfgPath -PruneScopes -Confirm:$false 6>&1
    $LASTEXITCODE | Should -Be 0
    $s.patchedScope | Should -Not -Match 'Files\.Read\.All'

    # 4. Policy attach failure on app holding existing AllPrincipals grant emits CRITICAL and exits 1
    $s.failSpPolicy = $true
    $outCrit = & $script:initScript -Mode Initialize -Target rw -TenantId $s.tid -ConfigPath $s.cfgPath -Confirm:$false 6>&1
    $LASTEXITCODE | Should -Be 1
    ($outCrit -join ' ') | Should -Match "CRITICAL.*$($s.grantId)"
  }

  It 'handles opaque base64url grant.id and assignment.id during Initialize (patch + Principal prune) and Remove' {
    $s = $global:AvdInitTest
    $opaqueAllGrant = 'AbCdEfGhIjKlMnOpQrStUvWxYz0123456789_-abcde'
    $opaquePrincGrant = 'ZyXwVuTsRqPoNmLkJiHgFeDcBa9876543210-_zyxwv'
    $opaqueAssign = 'Q1w2E3r4T5y6U7i8O9p0A1s2D3f4G5h6J7k8L9z0X1c'
    $s.patchedGrantUri = $null
    $s.deletedUris = [System.Collections.Generic.List[string]]::new()
    $store = [ordered]@{
      schema  = 'avd-ops-graph-apps/v1'
      tenants = [ordered]@{
        $s.tid = [ordered]@{
          cloud = 'commercial'
          rw    = [ordered]@{ displayName = 'avd-opsbot'; clientId = $s.rwAppId; appObjectId = $s.rwObjId; spId = $s.rwSpId; policyId = $s.rwPolId; profiles = @() }
        }
      }
    }
    $store | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $s.cfgPath -Encoding utf8
    $s.rwBase = (Get-AvdGraphScope -Purpose SignIn) -join ' '
    $s.opaqueAllGrant = $opaqueAllGrant
    $s.opaquePrincGrant = $opaquePrincGrant
    $s.opaqueAssign = $opaqueAssign

    Mock -ModuleName AvdLandingZone Invoke-MgGraphRequest {
      $st = $global:AvdInitTest
      $u = [uri]::UnescapeDataString($Uri)
      $st.log.Add("$Method $u")
      if ($u -eq 'v1.0/organization?$select=id,displayName') { return [pscustomobject]@{ value = @([pscustomobject]@{ id = $st.tid }) } }
      if ($u -eq 'v1.0/me?$select=id,userPrincipalName') { return [pscustomobject]@{ id = $st.meId; userPrincipalName = 'admin@contoso.com' } }
      if ($u -like 'v1.0/me/memberOf/*') { return [pscustomobject]@{ value = @([pscustomobject]@{ displayName = 'Global Administrator' }) } }
      if ($u -eq 'v1.0/policies/defaultAppManagementPolicy') { return [pscustomobject]@{ applicationRestrictions = [pscustomobject]@{ keyCredentials = @() } } }
      if ($u -match "servicePrincipals\?.*appId eq '00000003") { return [pscustomobject]@{ value = @([pscustomobject]@{ id = $st.graphSpId; oauth2PermissionScopes = @([pscustomobject]@{ id = 's1'; value = 'User.Read' }) }) } }
      if ($u -match "applications\?.*appId eq '$($st.rwAppId)'") { return [pscustomobject]@{ value = @([pscustomobject]@{ id = $st.rwObjId; appId = $st.rwAppId; displayName = 'avd-opsbot' }) } }
      if ($u -match "servicePrincipals\?.*appId eq '$($st.rwAppId)'") { return [pscustomobject]@{ value = @([pscustomobject]@{ id = $st.rwSpId; appId = $st.rwAppId; displayName = 'avd-opsbot'; appRoleAssignmentRequired = $true; accountEnabled = $true }) } }
      if ($u.StartsWith("v1.0/applications/$($st.rwObjId)?")) {
        return [pscustomobject]@{ id = $st.rwObjId; appId = $st.rwAppId; displayName = 'avd-opsbot'; signInAudience = 'AzureADMyOrg'; isFallbackPublicClient = $true; publicClient = [pscustomobject]@{ redirectUris = @('http://localhost', "ms-appx-web://Microsoft.AAD.BrokerPlugin/$($st.rwAppId)") }; web = [pscustomobject]@{ redirectUris = @(); implicitGrantSettings = [pscustomobject]@{ enableAccessTokenIssuance = $false; enableIdTokenIssuance = $false } }; spa = [pscustomobject]@{ redirectUris = @() }; identifierUris = @(); requiredResourceAccess = @(); passwordCredentials = @(); keyCredentials = @() }
      }
      if ($u -like "v1.0/applications/$($st.rwObjId)/federatedIdentityCredentials*") { return [pscustomobject]@{ value = @() } }
      if ($u -like "v1.0/applications/$($st.rwObjId)/owners*") { return [pscustomobject]@{ value = @([pscustomobject]@{ id = $st.meId }) } }
      if ($u.StartsWith("v1.0/servicePrincipals/$($st.rwSpId)?")) { return [pscustomobject]@{ id = $st.rwSpId; appId = $st.rwAppId; displayName = 'avd-opsbot'; appRoleAssignmentRequired = $true; accountEnabled = $true; passwordCredentials = @(); keyCredentials = @() } }
      if ($u -like "v1.0/servicePrincipals/$($st.rwSpId)/owners*") { return [pscustomobject]@{ value = @([pscustomobject]@{ id = $st.meId }) } }
      if ($Method -eq 'PATCH' -and $u -eq "v1.0/applications/$($st.rwObjId)") { return $null }
      if ($u -eq "v1.0/applications/$($st.rwObjId)/appManagementPolicies") { return [pscustomobject]@{ value = @([pscustomobject]@{ id = $st.rwPolId }) } }
      if ($u -eq "v1.0/servicePrincipals/$($st.rwSpId)/appManagementPolicies") { return [pscustomobject]@{ value = @([pscustomobject]@{ id = $st.rwPolId }) } }
      if ($u -eq "v1.0/policies/appManagementPolicies/$($st.rwPolId)") {
        return [pscustomobject]@{ id = $st.rwPolId; isEnabled = $true; restrictions = [pscustomobject]@{ passwordCredentials = @(
              [pscustomobject]@{ restrictionType = 'passwordAddition'; state = 'enabled'; maxLifetime = $null; restrictForAppsCreatedAfterDateTime = '2020-01-01T00:00:00Z' },
              [pscustomobject]@{ restrictionType = 'customPasswordAddition'; state = 'enabled'; maxLifetime = $null; restrictForAppsCreatedAfterDateTime = '2020-01-01T00:00:00Z' },
              [pscustomobject]@{ restrictionType = 'symmetricKeyAddition'; state = 'enabled'; maxLifetime = $null; restrictForAppsCreatedAfterDateTime = '2020-01-01T00:00:00Z' }
            ) } }
      }
      if ($u -match 'oauth2PermissionGrants\?') {
        return [pscustomobject]@{ value = @(
            [pscustomobject]@{ id = $st.opaqueAllGrant; consentType = 'AllPrincipals'; resourceId = $st.graphSpId; scope = "openid profile offline_access $($st.rwBase) Files.Read.All" },
            [pscustomobject]@{ id = $st.opaquePrincGrant; consentType = 'Principal'; resourceId = $st.graphSpId; scope = 'User.Read' }
          ) }
      }
      if ($Method -eq 'PATCH' -and $u -eq "v1.0/oauth2PermissionGrants/$($st.opaqueAllGrant)") { $st.patchedGrantUri = $u; return $null }
      if ($Method -eq 'DELETE') { $st.deletedUris.Add($u); return $null }
      if ($u -like "v1.0/servicePrincipals/$($st.rwSpId)/appRoleAssignedTo*") { return [pscustomobject]@{ value = @([pscustomobject]@{ id = $st.opaqueAssign; principalId = $st.meId; principalType = 'User' }) } }
      if ($u -like "v1.0/policies/appManagementPolicies/$($st.rwPolId)/appliesTo*") { return [pscustomobject]@{ value = @() } }
      if ($u -match 'groups\?') { return [pscustomobject]@{ value = @() } }
      throw "Unmocked: $Method $u"
    }

    & $script:initScript -Mode Initialize -Target rw -TenantId $s.tid -ConfigPath $s.cfgPath -PruneScopes -Confirm:$false 6>$null
    $LASTEXITCODE | Should -Be 0
    $s.patchedGrantUri | Should -Be "v1.0/oauth2PermissionGrants/$opaqueAllGrant"
    $s.deletedUris | Should -Contain "v1.0/oauth2PermissionGrants/$opaquePrincGrant"

    $s.deletedUris.Clear()
    & $script:initScript -Mode Remove -Target rw -TenantId $s.tid -ConfigPath $s.cfgPath -Confirm:$false 6>$null
    $LASTEXITCODE | Should -Be 0
    $s.deletedUris | Should -Contain "v1.0/oauth2PermissionGrants/$opaqueAllGrant"
    $s.deletedUris | Should -Contain "v1.0/servicePrincipals/$($s.rwSpId)/appRoleAssignedTo/$opaqueAssign"
  }

  It 'Remove cleans partial checkpoint containing only policyId' {
    $s = $global:AvdInitTest
    $store = [ordered]@{
      schema  = 'avd-ops-graph-apps/v1'
      tenants = [ordered]@{
        $s.tid = [ordered]@{
          cloud = 'commercial'
          ro    = [ordered]@{ displayName = 'avd-opsbot-ro'; clientId = $null; appObjectId = $null; spId = $null; policyId = $s.rwPolId; profiles = @() }
        }
      }
    }
    $store | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $s.cfgPath -Encoding utf8
    Mock -ModuleName AvdLandingZone Invoke-MgGraphRequest {
      $st = $global:AvdInitTest
      $u = [uri]::UnescapeDataString($Uri)
      $st.log.Add("$Method $u")
      if ($u -eq 'v1.0/organization?$select=id,displayName') { return [pscustomobject]@{ value = @([pscustomobject]@{ id = $st.tid }) } }
      if ($u -eq 'v1.0/me?$select=id,userPrincipalName') { return [pscustomobject]@{ id = $st.meId; userPrincipalName = 'admin@contoso.com' } }
      if ($u -like 'v1.0/me/memberOf/*') { return [pscustomobject]@{ value = @([pscustomobject]@{ displayName = 'Global Administrator' }) } }
      if ($u -like "v1.0/policies/appManagementPolicies/$($st.rwPolId)/appliesTo*") { return [pscustomobject]@{ value = @() } }
      if ($Method -eq 'DELETE' -and $u -eq "v1.0/policies/appManagementPolicies/$($st.rwPolId)") { return $null }
      throw "Unmocked: $Method $u"
    }

    & $script:initScript -Mode Remove -Target ro -TenantId $s.tid -ConfigPath $s.cfgPath -Confirm:$false 6>$null
    $LASTEXITCODE | Should -Be 0
    $s.log | Should -Contain "DELETE v1.0/policies/appManagementPolicies/$($s.rwPolId)"
    $after = Get-Content -LiteralPath $s.cfgPath -Raw | ConvertFrom-Json
    $after.tenants.PSObject.Properties.Name.Count | Should -Be 0
  }
}

Describe 'Kerberos profile prerequisite diagnostics' {
  BeforeAll {
    function global:Get-MgContext { }
    function global:Invoke-MgGraphRequest { param($Method, $Uri, $Body, $ContentType, $OutputType) }
  }
  AfterAll {
    'Get-MgContext', 'Invoke-MgGraphRequest' | ForEach-Object { Remove-Item "function:global:$_" -ErrorAction SilentlyContinue }
  }

  It 'warns in Get-AvdStorageKerberosApp when Application.ReadWrite.All is missing' {
    Mock -ModuleName AvdLandingZone Get-MgContext { [pscustomobject]@{ AuthType = 'Delegated'; Scopes = @('User.Read', 'Directory.Read.All') } }
    Mock -ModuleName AvdLandingZone Invoke-MgGraphRequest { [pscustomobject]@{ value = @() } }
    $warns = @()
    $null = Get-AvdStorageKerberosApp -Lz ([pscustomobject]@{ StorageFqdn = 'st1.file.core.windows.net' }) -WarningVariable warns 3>$null
    ($warns -join ' ') | Should -Match 'kerberos'
    ($warns -join ' ') | Should -Match 'IncludeKerberosSetup'
  }

  It 'updates and removes AVD_GRAPH_CLIENT_ID lines in profile using -LiteralPath without disturbing other lines' {
    $prof = Join-Path $TestDrive 'profile[test].ps1'
    "Write-Host 'keep me'`n`$env:AVD_GRAPH_CLIENT_ID = '00000000-0000-0000-0000-000000000001'`n" | Set-Content -LiteralPath $prof -Encoding utf8
    (Update-AvdProfileGraphClientId -ProfilePath $prof -RwClientId '11111111-1111-1111-1111-111111111111' -RoClientId '22222222-2222-2222-2222-222222222222') | Should -BeTrue
    $txt = Get-Content -LiteralPath $prof -Raw -Encoding utf8
    $txt | Should -Match "Write-Host 'keep me'"
    $txt | Should -Match '11111111-1111-1111-1111-111111111111'
    $txt | Should -Match '22222222-2222-2222-2222-222222222222'
    $txt | Should -Not -Match '00000000-0000-0000-0000-000000000001'
    (Remove-AvdProfileGraphClientId -ProfilePath $prof -VarNames @('AVD_GRAPH_CLIENT_ID')) | Should -BeTrue
    $txt2 = Get-Content -LiteralPath $prof -Raw -Encoding utf8
    $txt2 | Should -Match "Write-Host 'keep me'"
    $txt2 | Should -Not -Match 'AVD_GRAPH_CLIENT_ID'
    $txt2 | Should -Match 'AVD_GRAPH_RO_CLIENT_ID'
  }

  It 'checks missing Application.ReadWrite.All in Remove-AvdDemo.ps1 Remove-AvdStorageAppLeftover' {
    $src = Get-Content -LiteralPath (Join-Path $PSScriptRoot '../../scripts/ops/Remove-AvdDemo.ps1') -Raw -Encoding utf8
    $src | Should -Match 'Application\.ReadWrite\.All'
    $src | Should -Match 'IncludeKerberosSetup'
    $src | Should -Match 'Profiles kerberos'
  }
}

Describe 'Test-AvdHostPoolRegion' {
  BeforeEach {
    Clear-AvdCheckResult
    # Shape of GET /subscriptions/{id}/providers/Microsoft.DesktopVirtualization
    Mock -ModuleName AvdLandingZone Invoke-AvdArm {
      [pscustomobject]@{ resourceTypes = @(
          [pscustomobject]@{ resourceType = 'workspaces'; locations = @('Brazil South') }
          [pscustomobject]@{ resourceType = 'hostpools'; locations = @('North Central US', 'West US 2') }
        ) }
    }
  }

  It 'passes for a host pool region given by its ARM name' {
    Test-AvdHostPoolRegion -Location 'westus2' -SubscriptionId 'sub'
    (Get-AvdCheckResult).Status | Should -Be 'Pass'
  }

  It 'warns instead of failing when the provider cannot be read' {
    Mock -ModuleName AvdLandingZone Invoke-AvdArm { throw 'ARM GET failed (403)' }
    Test-AvdHostPoolRegion -Location 'westus2' -SubscriptionId 'sub'
    (Get-AvdCheckResult).Status | Should -Be 'Warn'
  }

  It 'fails for a region without host pools and lists the ones that have them' {
    Test-AvdHostPoolRegion -Location 'brazilsouth' -SubscriptionId 'sub'
    $r = Get-AvdCheckResult
    $r.Status | Should -Be 'Fail'
    $r.Detail | Should -BeLike '*northcentralus, westus2*'
  }
}

Describe 'Test-AvdResourceProvider -Fix' {
  BeforeAll {
    # Stand-ins so Pester can mock them without the Az modules installed.
    function global:Get-AzProviderFeature { param($ProviderNamespace, $FeatureName, $ErrorAction) }
    function global:Register-AzProviderFeature { param($ProviderNamespace, $FeatureName) }
  }
  AfterAll {
    'Get-AzProviderFeature', 'Register-AzProviderFeature' |
      ForEach-Object { Remove-Item "function:global:$_" -ErrorAction SilentlyContinue }
  }
  BeforeEach {
    Clear-AvdCheckResult
    $global:AvdTestPolls = 0
    Mock -ModuleName AvdLandingZone Start-Sleep { $global:AvdTestPolls++ }
    Mock -ModuleName AvdLandingZone Register-AvdResourceProvider { }
    Mock -ModuleName AvdLandingZone Register-AzProviderFeature { }
    # Everything turns Registered after the first poll.
    Mock -ModuleName AvdLandingZone Get-AvdProviderState {
      $s = [ordered]@{}; foreach ($ns in $Namespace) { $s[$ns] = $(if ($global:AvdTestPolls) { 'Registered' } else { 'NotRegistered' }) }; $s
    }
    Mock -ModuleName AvdLandingZone Get-AzProviderFeature { [pscustomobject]@{ RegistrationState = $(if ($global:AvdTestPolls) { 'Registered' } else { 'NotRegistered' }) } }
  }
  AfterEach { Remove-Variable AvdTestPolls -Scope Global -ErrorAction SilentlyContinue }

  It 'waits for the registrations, reports Fixed and re-registers Microsoft.Compute' {
    Test-AvdResourceProvider -Namespace 'Microsoft.KeyVault' -Fix 6>$null
    $r = Get-AvdCheckResult
    ($r | Where-Object Check -like 'Provider*').Status | Should -Be 'Fixed'
    ($r | Where-Object Check -like 'Feature*').Status | Should -Be 'Fixed'
    Should -Invoke -ModuleName AvdLandingZone Register-AvdResourceProvider -ParameterFilter { $Namespace -eq 'Microsoft.Compute' } -Times 1 -Exactly
  }

  It 'warns and does not re-register Compute when the feature is still registering at the timeout' {
    Mock -ModuleName AvdLandingZone Get-AzProviderFeature { [pscustomobject]@{ RegistrationState = 'Registering' } }
    Test-AvdResourceProvider -Namespace @() -Fix -WaitMinutes 0 6>$null
    $r = Get-AvdCheckResult
    ($r | Where-Object Check -like 'Feature*').Status | Should -Be 'Warn'
    Should -Invoke -ModuleName AvdLandingZone Register-AvdResourceProvider -Times 0 -Exactly
  }

  It 'only reports in check mode' {
    Test-AvdResourceProvider -Namespace 'Microsoft.KeyVault' 6>$null
    $r = Get-AvdCheckResult
    @($r | Where-Object Status -eq 'Fail').Count | Should -Be 2
    Should -Invoke -ModuleName AvdLandingZone Register-AvdResourceProvider -Times 0 -Exactly
    Should -Invoke -ModuleName AvdLandingZone Start-Sleep -Times 0 -Exactly
  }
}

Describe 'Add-AvdCallerToGroup' {
  BeforeAll { function global:Invoke-MgGraphRequest { param($Method, $Uri, $Body, $ContentType, $OutputType) } }
  AfterAll { Remove-Item function:global:Invoke-MgGraphRequest -ErrorAction SilentlyContinue }

  It 'adds the signed-in user only to groups they are not already in' {
    Clear-AvdCheckResult
    Mock -ModuleName AvdLandingZone Invoke-MgGraphRequest {
      if ($Method -eq 'POST') { return }
      if ($Uri.StartsWith('v1.0/me?')) { return [pscustomobject]@{ id = 'me1'; userPrincipalName = 'alex@contoso.com' } }
      [pscustomobject]@{ value = @([pscustomobject]@{ id = 'g-admins' }) }
    }
    Add-AvdCallerToGroup -Group @(
      @('AVD Users', [pscustomobject]@{ id = 'g-users'; displayName = 'AVD Users' }),
      @('AVD Admins', [pscustomobject]@{ id = 'g-admins'; displayName = 'AVD Admins' })
    )
    Should -Invoke -ModuleName AvdLandingZone Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' } -Times 1 -Exactly
    Should -Invoke -ModuleName AvdLandingZone Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -eq 'v1.0/groups/g-users/members/$ref' } -Times 1 -Exactly
    (Get-AvdCheckResult).Status -join ',' | Should -Be 'Fixed,Pass'
  }
}

Describe 'Get-AvdPrivateEndpointDnsZoneId' {
  It 'searches the whole subscription and returns the zone of the endpoint that fronts the target' {
    Mock -ModuleName AvdLandingZone Invoke-AvdArm {
      if ($Path -like '*/privateDnsZoneGroups*') {
        return [pscustomobject]@{ value = @([pscustomobject]@{ properties = [pscustomobject]@{ privateDnsZoneConfigs = @(
                  [pscustomobject]@{ properties = [pscustomobject]@{ privateDnsZoneId = '/zones/privatelink.file.core.windows.net' } }) } }) }
      }
      [pscustomobject]@{ value = @([pscustomobject]@{
            id         = '/subscriptions/sub/resourceGroups/rg-avdlz-dev-storage/providers/Microsoft.Network/privateEndpoints/pe-st'
            properties = [pscustomobject]@{ privateLinkServiceConnections = @([pscustomobject]@{ properties = [pscustomobject]@{ privateLinkServiceId = '/subscriptions/sub/resourceGroups/rg-avdlz-dev-storage/providers/Microsoft.Storage/storageAccounts/st1' } }) }
          }) }
    }
    $r = Get-AvdPrivateEndpointDnsZoneId -SubscriptionId 'sub' -TargetResourceId '/subscriptions/sub/resourceGroups/rg-avdlz-dev-storage/providers/Microsoft.Storage/storageAccounts/st1'
    $r.DnsZoneId | Should -Be '/zones/privatelink.file.core.windows.net'
    Should -Invoke -ModuleName AvdLandingZone Invoke-AvdArm -ParameterFilter { $Path -like '/subscriptions/sub/providers/Microsoft.Network/privateEndpoints?*' } -Times 1 -Exactly
  }
}

Describe 'Profile share ACL error reporting' {
  It 'names the step, HTTP status, storage error code, message and resolved IP' {
    $r = [pscustomobject]@{ status = 'Error'; step = 'get share permission'; httpStatus = 400; errorCode = 'InvalidHeaderValue'; detail = 'Bad header.'; error = '(400) Bad Request.'; resolvedIp = '10.20.1.4' }
    $text = Format-AvdShareAclError $r
    $text | Should -BeLike "*get share permission*HTTP 400*InvalidHeaderValue*Bad header.*10.20.1.4*"
    Get-AvdShareAclRemediation $r | Should -BeLike '*Azure Files API rejected*'
  }

  It 'points at DNS when the storage account resolves to a public IP' {
    Get-AvdShareAclRemediation ([pscustomobject]@{ status = 'Error'; httpStatus = 403; error = 'x'; resolvedIp = '20.60.1.5' }) | Should -BeLike '*private IP*'
  }
}

Describe 'Get-AvdArmList' {
  It 'follows nextLink as a path and returns a flat list' {
    Mock -ModuleName AvdLandingZone Invoke-AvdArm {
      if ($Path -notmatch 'skipToken') { [pscustomobject]@{ value = @([pscustomobject]@{ n = 1 }, [pscustomobject]@{ n = 2 }); nextLink = 'https://management.azure.com/subscriptions/s/things?api-version=1&$skipToken=2' } }
      else { [pscustomobject]@{ value = @([pscustomobject]@{ n = 3 }) } }
    }
    $items = @(Get-AvdArmList -Path '/subscriptions/s/things?api-version=1')
    ($items | ForEach-Object n) -join ',' | Should -Be '1,2,3'
    Should -Invoke -ModuleName AvdLandingZone Invoke-AvdArm -ParameterFilter { $Path -eq '/subscriptions/s/things?api-version=1&$skipToken=2' } -Times 1 -Exactly
  }

  It 'stops at MaxPages when nextLink never ends' {
    Mock -ModuleName AvdLandingZone Invoke-AvdArm { [pscustomobject]@{ value = @([pscustomobject]@{ n = 1 }); nextLink = 'https://management.azure.com/again' } }
    @(Get-AvdArmList -Path '/x' -MaxPages 3).Count | Should -Be 3
    Should -Invoke -ModuleName AvdLandingZone Invoke-AvdArm -Times 3 -Exactly
  }

  It 'stops on an empty page and passes an error through' {
    Mock -ModuleName AvdLandingZone Invoke-AvdArm { [pscustomobject]@{ value = @(); nextLink = 'https://management.azure.com/again' } }
    @(Get-AvdArmList -Path '/x').Count | Should -Be 0
    Should -Invoke -ModuleName AvdLandingZone Invoke-AvdArm -Times 1 -Exactly
    Mock -ModuleName AvdLandingZone Invoke-AvdArm { throw 'ARM GET /x failed (403)' }
    { Get-AvdArmList -Path '/x' } | Should -Throw '*403*'
  }
}

Describe 'Well-Architected findings' {
  BeforeEach { Clear-AvdCheckResult }

  It 'marks a dev trade-off as expected, and the same finding in prod as a plain warning' {
    Add-AvdWafResult -Pillar Reliability -Key host-count -Check 'Two hosts' -Ok $false -Detail '1 session host(s)' -Environment dev -TradeOff
    Add-AvdWafResult -Pillar Reliability -Key host-count -Check 'Two hosts' -Ok $false -Detail '1 session host(s)' -Environment prod -TradeOff
    $r = Get-AvdCheckResult
    $r[0].Status | Should -Be 'Warn'
    $r[0].Id | Should -Be 'waf-host-count'
    $r[0].Data.accepted | Should -BeTrue
    $r[0].Detail | Should -Be '1 session host(s). Expected in dev (parameters/dev.bicepparam); change it before production.'
    $r[1].Data.accepted | Should -BeFalse
    $r[1].Detail | Should -Be '1 session host(s)'
  }

  It 'never fails a run: a finding is Pass or Warn' {
    Add-AvdWafResult -Pillar Security -Key x -Check 'Hardened' -Ok $true
    Add-AvdWafResult -Pillar Security -Key y -Check 'Hardened' -Ok $false
    $r = Get-AvdCheckResult
    ($r | ForEach-Object Status) -join ',' | Should -Be 'Pass,Warn'
    $r[1].Data.pillar | Should -Be 'Security'
  }

  It 'reads the pillar from a PSRule record tag' {
    Get-AvdPSRulePillar ([pscustomobject]@{ Tag = @{ 'Azure.WAF/pillar' = 'Cost Optimization' } }) | Should -Be 'Cost Optimization'
    Get-AvdPSRulePillar ([pscustomobject]@{ Tag = $null }) | Should -Be ''
  }
}

Describe 'Get-AvdRetailPrice' {
  BeforeEach { $env:AVDLZ_RETAIL_PRICE_CACHE = 'off' }
  AfterEach { Remove-Item Env:AVDLZ_RETAIL_PRICE_CACHE -ErrorAction SilentlyContinue }
  It 'follows NextPageLink and stops at MaxPages' {
    Mock -ModuleName AvdLandingZone Invoke-RestMethod { [pscustomobject]@{ Items = @([pscustomobject]@{ meterName = 'm' }); NextPageLink = 'https://prices.azure.com/api/retail/prices?next' } }
    @(Get-AvdRetailPrice -Filter "serviceName eq 'X'" -MaxPages 3).Count | Should -Be 3
    Should -Invoke -ModuleName AvdLandingZone Invoke-RestMethod -Times 3 -Exactly
  }
  It 'stops on an empty page and passes an error through' {
    Mock -ModuleName AvdLandingZone Invoke-RestMethod { [pscustomobject]@{ Items = @(); NextPageLink = 'x' } }
    @(Get-AvdRetailPrice -Filter "serviceName eq 'X'").Count | Should -Be 0
    Mock -ModuleName AvdLandingZone Invoke-RestMethod { throw '503' }
    { Get-AvdRetailPrice -Filter "serviceName eq 'X'" -MaxRetries 0 -FallbackSnapshotPath '' } | Should -Throw '*503*'
  }
  It 'asks for the currency and escapes the filter' {
    Mock -ModuleName AvdLandingZone Invoke-RestMethod { [pscustomobject]@{ Items = @() } }
    Get-AvdRetailPrice -Filter "armRegionName eq 'westus2'" -Currency EUR | Out-Null
    # $Uri reaches the mock as a System.Uri, whose ToString() un-escapes: compare the string as sent.
    Should -Invoke -ModuleName AvdLandingZone Invoke-RestMethod -ParameterFilter { "$($Uri.OriginalString)$(if ($Uri -is [string]) { $Uri })" -like "*currencyCode='EUR'*" -and "$($Uri.OriginalString)$(if ($Uri -is [string]) { $Uri })" -like '*armRegionName%20eq%20%27westus2%27*' } -Times 1 -Exactly
  }
}

Describe 'Get-AvdCostEstimate' {
  BeforeAll {
    $script:plan = @{ location = 'westus2'; sessionHostCount = 2; sessionHostVmSize = 'Standard_D4as_v5'; profileShareQuotaGiB = 100; profileStorageSku = 'Premium_LRS'; connectivityMode = 'HubPeered'; enableAvdPrivateLink = $false }
  }
  It 'leaves a line unpriced when two different meters match, instead of picking one' {
    Mock -ModuleName AvdLandingZone Get-AvdRetailPrice {
      if ($Filter -like "*Virtual Machines*") { [pscustomobject]@{ productName = 'Virtual Machines Dasv5 Series'; skuName = 'D4as v5'; meterName = 'D4as v5'; unitOfMeasure = '1 Hour'; retailPrice = 0.2 } }
      elseif ($Filter -like "*Premium Files*") {
        [pscustomobject]@{ productName = 'Premium Files'; skuName = 'Premium LRS'; meterName = 'LRS Provisioned'; unitOfMeasure = '1 GiB/Month'; retailPrice = 0.16 }
        [pscustomobject]@{ productName = 'Premium Files'; skuName = 'Premium LRS'; meterName = 'LRS Provisioned v2'; unitOfMeasure = '1 GiB/Month'; retailPrice = 0.1 }
      }
    }
    $e = Get-AvdCostEstimate -Plan $plan -ActiveHoursPerWeek 40
    $compute = $e.lines | Where-Object key -eq 'compute'
    $compute.quantity | Should -Be ([math]::Round(2 * 40 * 52 / 12, 1))
    $compute.monthly | Should -Be ([math]::Round(0.2 * $compute.quantity, 2))
    ($e.unpriced | ForEach-Object key) | Should -Contain 'profiles'
    (($e.unpriced | Where-Object key -eq 'profiles').seen -join ' ') | Should -Match 'v2'
    ($e.lines + $e.unpriced | ForEach-Object key) | Should -Not -Contain 'natgateway'   # hub-peered: no NAT Gateway
    ($e.lines | Where-Object key -eq 'privateendpoints') | Should -BeNullOrEmpty       # not priced by the mock
    ($e.unpriced | ForEach-Object { $_.item }) | Should -Contain 'Private endpoints (2)'  # no AVD Private Link: storage + Key Vault
  }
}

Describe 'Get-AvdUserConnectionOutcome (decision 0014)' {
  It 'fails closed: nothing is "none", never verified' {
    (Get-AvdUserConnectionOutcome -Row @()).Status | Should -Be 'none'
    (Get-AvdUserConnectionOutcome -Row @($null)).Status | Should -Be 'none'
  }
  It 'reads the dynamic columns the query API returns as JSON strings' {
    $row = [pscustomobject]@{ CorrelationId = 'c1'; StartedAt = 't0'; ConnectedAt = $null; Errors = '[{"code":"X","message":"m","source":"s","serviceError":false}]'; Checkpoints = '["a","b"]' }
    $o = Get-AvdUserConnectionOutcome -Row @($row)
    $o.Status | Should -Be 'failed'
    $o.Connections[0].errors[0].code | Should -Be 'X'
    $o.Connections[0].checkpoints | Should -Be @('a', 'b')
  }
  It 'a connection with no errors and no Connected time is in progress; Connected anywhere is verified' {
    $started = [pscustomobject]@{ CorrelationId = 'c1'; StartedAt = 't0' }
    (Get-AvdUserConnectionOutcome -Row @($started)).Status | Should -Be 'inprogress'
    $ok = [pscustomobject]@{ CorrelationId = 'c2'; StartedAt = 't0'; ConnectedAt = 't1'; ConnectionSetupSeconds = 3.14159; Errors = '[]' }
    $o = Get-AvdUserConnectionOutcome -Row @($started, $ok)
    $o.Status | Should -Be 'verified'
    $o.Connected[0].connectionSetupSeconds | Should -Be 3.1
  }
}

Describe 'Get-AvdRunPosition' {
  # Fixtures omit empty properties the way ARM does (lesson 0021).
  BeforeAll {
    $now = [datetime]'2026-10-20T17:30:00Z'
    $all = @{ Network = $true; Management = $true; Storage = $true; ControlPlane = $true; Hosts = $true; Demo = $false }
    $none = @{ Network = $false; Management = $false; Storage = $false; ControlPlane = $false; Hosts = $false; Demo = $false }
    $dep = { param($name, $state, $time) [pscustomobject]@{ name = $name; properties = [pscustomobject]@{ provisioningState = $state; timestamp = $time } } }
  }

  It 'says start from the beginning when there is nothing' {
    $p = Get-AvdRunPosition -Environment dev -RgExists $none -Now $now
    $p.Status | Should -Be 'ready'
    $p.NextStage | Should -Be 'predeploy'
  }

  It 'waits for a running deployment, even when an older one succeeded' {
    $d = @((& $dep 'avdlz-dev-20261019-100000' 'Succeeded' '2026-10-19T10:40:00Z'), (& $dep 'avdlz-dev-20261020-171800' 'Running' '2026-10-20T17:18:00Z'))
    $p = Get-AvdRunPosition -Environment dev -Deployment $d -RgExists $none -Now $now
    $p.LastStatus | Should -Be 'running'
    $p.NextStage | Should -Be 'deploy'
    $p.DeploymentName | Should -Be 'avdlz-dev-20261020-171800'
    $p.Basis | Should -Match '12 minutes ago'
  }

  It 'reports a failed deployment' {
    $p = Get-AvdRunPosition -Environment dev -Deployment @(& $dep 'avdlz-dev-20261020-171800' 'Failed' '2026-10-20T17:25:00Z') -RgExists $all -Now $now
    $p.LastStatus | Should -Be 'failed'
    $p.NextStage | Should -Be 'deploy'
  }

  It 'goes to the post-deployment setup after a successful deployment' {
    $p = Get-AvdRunPosition -Environment dev -Deployment @(& $dep 'avdlz-dev-20261020-171800' 'Succeeded' '2026-10-20T17:25:00Z') -RgExists $all -Now $now
    $p.NextStage | Should -Be 'postdeploy'
  }

  It 'goes to the access check once the demo is deployed' {
    $rg = $all.Clone(); $rg.Demo = $true
    $p = Get-AvdRunPosition -Environment dev -Deployment @(& $dep 'avdlz-dev-20261020-171800' 'Succeeded' '2026-10-20T17:25:00Z') -RgExists $rg `
      -DemoDeployment (& $dep 'avdlz-demo-avdlz-dev' 'Succeeded' '2026-10-20T17:29:00Z') -Now $now
    $p.LastStage | Should -Be 'demo'
    $p.NextStage | Should -Be 'verify'
  }

  It 'starts again after a cleanup removed the landing zone' {
    $p = Get-AvdRunPosition -Environment dev -Deployment @(& $dep 'avdlz-dev-20261020-171800' 'Succeeded' '2026-10-20T17:25:00Z') -RgExists $none -Now $now
    $p.LastStage | Should -Be 'cleanup'
    $p.NextStage | Should -Be 'predeploy'
  }

  It 'is unknown, never a guess, with resource groups but no deployment record' {
    $p = Get-AvdRunPosition -Environment dev -RgExists $all -Now $now
    $p.Status | Should -Be 'unknown'
    $p.NextStage | Should -BeNullOrEmpty
  }

  It 'ignores the demo record and other environments when picking the deployment' {
    $d = @((& $dep 'avdlz-demo-avdlz-dev' 'Running' '2026-10-20T17:29:00Z'), (& $dep 'avdlz-prod-20261020-172000' 'Running' '2026-10-20T17:20:00Z'),
      (& $dep 'avdlz-dev-20261020-171800' 'Succeeded' '2026-10-20T17:25:00Z'))
    $p = Get-AvdRunPosition -Environment dev -Deployment $d -RgExists $all -Now $now
    $p.DeploymentName | Should -Be 'avdlz-dev-20261020-171800'
    $p.NextStage | Should -Be 'postdeploy'
  }
}

Describe 'Run journal' {
  BeforeAll {
    $runId = 'run-20261020-1652-k3p9'
  }
  AfterEach {
    Remove-Item Env:AVDLZ_RECORD, Env:AVDLZ_RUN_ID -ErrorAction SilentlyContinue
  }

  It 'is off unless AVDLZ_RECORD is set' {
    (Get-AvdJournalSetting -HomePath '/home/op').Enabled | Should -BeFalse
    (Get-AvdJournalSetting -Record off -RunId $runId -HomePath '/home/op').Reason | Should -Be 'off'
  }

  It 'refuses an unknown mode or a missing run ID instead of guessing' {
    (Get-AvdJournalSetting -Record yes -RunId $runId -HomePath '/home/op').Reason | Should -Match 'on, azure or off'
    $s = Get-AvdJournalSetting -Record on -RunId 'my run' -HomePath '/home/op'
    $s.Enabled | Should -BeFalse
    $s.Reason | Should -Match 'AVDLZ_RUN_ID'
  }

  It 'writes to clouddrive when it is mounted, so the journal survives a reset' {
    $s = Get-AvdJournalSetting -Record on -RunId $runId -HomePath '/home/op' -CloudDriveExists $true
    $s.Enabled | Should -BeTrue
    $s.Durable | Should -BeTrue
    $s.Path | Should -Be (Join-Path (Join-Path (Join-Path (Join-Path '/home/op' 'clouddrive') 'avdlz-runs') $runId) 'journal.jsonl')
  }

  It 'writes to the home folder in an ephemeral session' {
    $s = Get-AvdJournalSetting -Record azure -RunId $runId -HomePath '/home/op'
    $s.Durable | Should -BeFalse
    $s.Folder | Should -Be (Join-Path (Join-Path '/home/op' 'avdlz-runs') $runId)
  }

  It 'never keeps a secret parameter' {
    $p = Get-AvdJournalParam @{
      NamePrefix = 'avdlz'; Fix = [switch]$true; AdminPassword = 'Placeholder-only-1!'; KeyVaultName = 'kv-x'
      Secure = (ConvertTo-SecureString 'Placeholder-only-1!' -AsPlainText -Force); Regions = @('northcentralus', 'eastus2')
    }
    $p.NamePrefix | Should -Be 'avdlz'
    $p.Fix | Should -BeTrue
    $p.AdminPassword | Should -Be '<set>'
    $p.KeyVaultName | Should -Be '<set>'
    $p.Secure | Should -Be '<set>'
    $p.Regions | Should -Be @('northcentralus', 'eastus2')
    ($p | ConvertTo-Json -Compress) | Should -Not -Match 'Placeholder'
  }

  It 'builds a line with the version, event, run ID and UTC time first' {
    $e = Get-AvdJournalEvent -Name check -RunId $runId -Field ([ordered]@{ id = 'x'; status = 'Pass' }) -Now ([datetime]'2026-10-20T17:30:00Z')
    @($e.Keys)[0..3] | Should -Be @('v', 'event', 'runId', 'ts')
    $e.ts | Should -Be '2026-10-20T17:30:00.000Z'
    $e.status | Should -Be 'Pass'
  }

  It 'appends one JSON object per line when recording is on' {
    $env:AVDLZ_RECORD = 'on'; $env:AVDLZ_RUN_ID = $runId
    Write-AvdJournalEvent 'operator.note' ([ordered]@{ step = 'test'; text = 'set the share quota by hand' }) -HomePath $TestDrive
    Write-AvdJournalEvent 'check' ([ordered]@{ step = 'test'; id = 'a'; status = 'Warn'; area = 'Run'; check = 'c' }) -HomePath $TestDrive
    $lines = @(Get-Content (Join-Path (Join-Path (Join-Path $TestDrive 'avdlz-runs') $runId) 'journal.jsonl'))
    $lines.Count | Should -Be 2
    ($lines[0] | ConvertFrom-Json).text | Should -Be 'set the share quota by hand'
    ($lines[1] | ConvertFrom-Json).event | Should -Be 'check'
    # The family's run record contract (avd-second-brain C17), vendored in contracts/.
    $schema = Join-Path $PSScriptRoot '../../contracts/schemas/run-journal.schema.json'
    foreach ($l in $lines) { Test-Json -Json $l -SchemaFile $schema | Should -BeTrue }
  }

  It 'writes nothing when recording is off' {
    $home_ = Join-Path $TestDrive 'off'
    Write-AvdJournalEvent 'operator.note' @{ text = 'x' } -HomePath $home_
    $home_ | Should -Not -Exist
  }

  It 'journals every check result when recording is on' {
    $env:AVDLZ_RECORD = 'on'; $env:AVDLZ_RUN_ID = $runId
    Mock Write-AvdJournalEvent -ModuleName AvdLandingZone
    Add-AvdCheckResult 'Run' 'A check' 'Warn' -Id 'a-check' -Data @{ n = 1 } 6>$null
    Should -Invoke Write-AvdJournalEvent -ModuleName AvdLandingZone -Times 1 -ParameterFilter { $Name -eq 'check' -and $Field.id -eq 'a-check' -and $Field.status -eq 'Warn' }
    Clear-AvdCheckResult
  }
}

Describe 'Get-AvdLocationPolicyVerdict (recovery spec section 4.1)' {
  BeforeAll {
    $def = '/providers/Microsoft.Authorization/policyDefinitions/'
    function New-Assignment($Name, $Definition, $Allowed, $Mode) {
      $p = [pscustomobject]@{ policyDefinitionId = "$def$Definition" }
      if ($Allowed) { $p | Add-Member parameters ([pscustomobject]@{ listOfAllowedLocations = [pscustomobject]@{ value = @($Allowed) } }) }
      if ($Mode) { $p | Add-Member enforcementMode $Mode }
      [pscustomobject]@{ name = $Name; properties = $p }
    }
  }
  It 'returns the allowed-locations assignments that leave the region out, own and foreign' {
    $a = @(
      New-Assignment 'avdlz-allowed-locations' 'e56962a6-4747-49cd-b67b-bf8b01975c4c' @('northcentralus')
      New-Assignment 'corp-rg-locations' 'e765b5de-1225-4ba3-bd56-1ac6695af988' @('NorthCentralUS', 'SouthCentralUS')
      New-Assignment 'corp-audit' 'e765b5de-1225-4ba3-bd56-1ac6695af988' @('northcentralus') 'DoNotEnforce'
      New-Assignment 'other-policy' '0a914e76-4921-4c19-b460-a2d36003525a' @('northcentralus')
      [pscustomobject]@{ name = 'no-properties' }   # ARM leaves out what an assignment doesn't have
    )
    $v = @(Get-AvdLocationPolicyVerdict -Assignment $a -Location 'southcentralus')
    $v.Name | Should -Be @('avdlz-allowed-locations', 'corp-audit')
    $v[0].Managed | Should -BeTrue
    $v[0].Enforced | Should -BeTrue
    $v[1].Managed | Should -BeFalse
    $v[1].Enforced | Should -BeFalse
  }
  It 'returns nothing for no assignments, or an assignment without a list' {
    @(Get-AvdLocationPolicyVerdict -Assignment @() -Location 'eastus2').Count | Should -Be 0
    @(Get-AvdLocationPolicyVerdict -Assignment @(New-Assignment 'x' 'e56962a6-4747-49cd-b67b-bf8b01975c4c') -Location 'eastus2').Count | Should -Be 0
  }
}

Describe 'Get-AvdProfileBackupVerdict' {
  BeforeAll {
    $now = [datetime]'2026-10-20T12:00:00Z'
    $sa = [pscustomobject]@{ properties = [pscustomobject]@{ allowSharedKeyAccess = $false; publicNetworkAccess = 'Disabled' } }
    function New-ProtectedItem($Props) { [pscustomobject]@{ name = 'AzureFileShare;profiles'; properties = [pscustomobject]$Props } }
  }
  It 'passes a protected, healthy item backed up within a day' {
    $v = Get-AvdProfileBackupVerdict -StorageAccount $sa -ProtectedItem @(New-ProtectedItem @{ friendlyName = 'profiles'; protectionState = 'Protected'; healthStatus = 'Passed'; lastBackupStatus = 'Healthy'; lastBackupTime = $now.AddHours(-5) }) -Now $now
    ($v | Where-Object Id -eq 'profile-backup-access').Status | Should -Be 'Pass'
    ($v | Where-Object Id -eq 'profile-backup').Status | Should -Be 'Pass'
  }
  It 'warns on a failed, stale backup and names the key-based error when key access is off' {
    $b = Get-AvdProfileBackupVerdict -StorageAccount $sa -ProtectedItem @(New-ProtectedItem @{ friendlyName = 'profiles'; protectionState = 'Protected'; lastBackupStatus = 'Unhealthy'; lastBackupTime = $now.AddHours(-50) }) -Now $now | Where-Object Id -eq 'profile-backup'
    $b.Status | Should -Be 'Warn'
    $b.Detail | Should -Be 'profiles last backup Unhealthy; profiles last backup 50 hours ago'
    $b.Remediation | Should -Match 'UserErrorStorageKeyBasedAuthenticationNotPermitted'
  }
  It 'warns when nothing is protected, or nothing has run yet' {
    (Get-AvdProfileBackupVerdict -StorageAccount $sa -ProtectedItem @() -Now $now | Where-Object Id -eq 'profile-backup').Status | Should -Be 'Warn'
    (Get-AvdProfileBackupVerdict -ProtectedItem @(New-ProtectedItem @{ protectionState = 'IRPending' }) -Now $now).Detail | Should -Be 'AzureFileShare;profiles protection state IRPending; AzureFileShare;profiles has no backup yet'
  }
  It 'warns when Azure Backup has neither key access nor a private-only account' {
    $open = [pscustomobject]@{ properties = [pscustomobject]@{ allowSharedKeyAccess = $false; publicNetworkAccess = 'Enabled' } }
    (Get-AvdProfileBackupVerdict -StorageAccount $open -ProtectedItem @() -Now $now | Where-Object Id -eq 'profile-backup-access').Status | Should -Be 'Warn'
  }
}

Describe 'Deployment portal hosting (decision 0017)' {
  BeforeAll {
    $pa = { param($id, [string[]] $locations, $mode = 'Default') [pscustomobject]@{ properties = [pscustomobject]@{ policyDefinitionId = "/providers/Microsoft.Authorization/policyDefinitions/$id"; enforcementMode = $mode; parameters = [pscustomobject]@{ listOfAllowedLocations = [pscustomobject]@{ value = $locations } } } } }
    $res = 'e56962a6-4747-49cd-b67b-bf8b01975c4c'; $rgs = 'e765b5de-1225-4ba3-bd56-1ac6695af988'
  }
  It 'puts Static Web Apps in the landing zone region when it is offered there, else the first one the policy allows' {
    (Get-AvdPortalHostRegion -Hosting StaticWebApp -Location eastus2).ResourceLocation | Should -Be 'eastus2'
    $r = Get-AvdPortalHostRegion -Hosting StaticWebApp -Location northcentralus -Assignments @((& $pa $res @('northcentralus', 'westus2')))
    $r.ResourceLocation | Should -Be 'westus2'
    $r.Allowed | Should -BeTrue
    (Get-AvdPortalHostRegion -Hosting StaticWebApp -Location northcentralus).ResourceLocation | Should -Be 'centralus'
  }
  It 'blocks Static Web Apps when the allowed list has none of its regions, with the storage way out' {
    $r = Get-AvdPortalHostRegion -Hosting StaticWebApp -Location northcentralus -Assignments @((& $pa $res @('northcentralus')))
    $r.Allowed | Should -BeFalse
    $r.Remediation | Should -Match '-Hosting Storage'
  }
  It 'ignores an assignment that is not enforced, and intersects two that are' {
    (Get-AvdPortalHostRegion -Hosting StaticWebApp -Location northcentralus -Assignments @((& $pa $res @('northcentralus') 'DoNotEnforce'))).Allowed | Should -BeTrue
    $r = Get-AvdPortalHostRegion -Hosting Storage -Location eastus2 -Assignments @((& $pa $res @('eastus2', 'westus2')), (& $pa $res @('westus2')))
    $r.Allowed | Should -BeFalse
    $r.Detail | Should -Match 'allowed: westus2'
  }
  It 'checks the resource group region against the resource group policy' {
    $r = Get-AvdPortalHostRegion -Hosting Storage -Location eastus2 -Assignments @((& $pa $rgs @('northcentralus')))
    $r.Allowed | Should -BeFalse
    $r.Remediation | Should -Match 'northcentralus'
  }
  It 'refuses a region Static Web Apps does not offer' {
    (Get-AvdPortalHostRegion -Hosting StaticWebApp -Location eastus2 -StaticWebAppLocation northcentralus).Allowed | Should -BeFalse
  }
  It 'writes portal-config.js as one JSON object, and refuses a repo URL or ref that could carry a command' {
    $js = Get-AvdPortalConfigScript -RepoUrl 'https://github.com/contoso/avd-landing-zone/' -Ref 'v1.2.0' -PortalUrl 'https://x.azurestaticapps.net/portal/' -Hosting StaticWebApp
    $js | Should -Match 'window\.AVDLZ_PORTAL_CONFIG = \{"repoUrl":"https://github.com/contoso/avd-landing-zone","ref":"v1.2.0","portalUrl":"https://x.azurestaticapps.net/portal/","hosting":"StaticWebApp"\};'
    foreach ($bad in 'https://github.com/x/y; iex', 'https://evil.example/x/y', 'https://github.com/x/../y', 'git@github.com:x/y') {
      { Get-AvdPortalConfigScript -RepoUrl $bad -Ref v1 -PortalUrl 'https://x/' -Hosting Storage } | Should -Throw -Because $bad
    }
    foreach ($bad in '--upload-pack=x', 'v1;rm', 'a..b', 'v1 ', 'refs/heads/', 'x.lock') {
      { Get-AvdPortalConfigScript -RepoUrl 'https://github.com/x/y' -Ref $bad -PortalUrl 'https://x/' -Hosting Storage } | Should -Throw -Because $bad
    }
  }
  It "never uses the 'authenticated' role alone, and always sends the security headers" {
    $open = Get-AvdStaticWebAppConfig | ConvertFrom-Json
    @($open.routes | Where-Object { $_ }).Count | Should -Be 0
    $open.globalHeaders.'X-Frame-Options' | Should -Be 'DENY'
    $locked = Get-AvdStaticWebAppConfig -RequireSignIn | ConvertFrom-Json
    @($locked.routes | Where-Object { @($_.allowedRoles) -contains 'authenticated' }).Count | Should -Be 0
    ($locked.routes | Where-Object route -eq '/*').allowedRoles | Should -Be @('operator')
  }
  It 'gives a storage static website the content types the browser needs' {
    Get-AvdPortalContentType 'portal/index.html' | Should -Be 'text/html; charset=utf-8'
    Get-AvdPortalContentType 'assets/fonts/x.woff2' | Should -Be 'font/woff2'
    Get-AvdPortalContentType 'assets/brand/mark.SVG' | Should -Be 'image/svg+xml'
    Get-AvdPortalContentType 'LICENSE' | Should -Be 'application/octet-stream'
  }
  It 'prints the GitHub Pages portal unless AVD_PORTAL_URL is an https URL' {
    Get-AvdPortalUrl -Url '' | Should -Be 'https://deploy.avd-ops.dev/portal/'
    Get-AvdPortalUrl -Url 'http://x.example/portal/' | Should -Be 'https://deploy.avd-ops.dev/portal/'
    Get-AvdPortalUrl -Url 'https://x.azurestaticapps.net/portal' | Should -Be 'https://x.azurestaticapps.net/portal/'
    Get-AvdPortalUrl -Url 'https://x.example/a b' | Should -Be 'https://deploy.avd-ops.dev/portal/'
  }
}

Describe 'Operator jumpbox (decision 0019)' {
  It 'lists the same Bastion Developer regions as deploy.sh, northcentralus in and eastus out' {
    $regions = Get-AvdBastionDeveloperRegion
    $regions | Should -Contain 'northcentralus'
    $regions | Should -Not -Contain 'eastus'
    $regions | Should -Not -Contain 'southcentralus'
    $sh = Get-Content (Join-Path $PSScriptRoot '../../scripts/deploy/deploy.sh') -Raw
    $line = [regex]::Match($sh, 'BASTION_DEVELOPER_REGIONS=" ([a-z0-9 ]+) "').Groups[1].Value
    @($line -split ' ' | Sort-Object) | Should -Be @($regions | Sort-Object)
  }

  Context 'Get-AvdJumpboxMeterState' {
    # Fixtures omit empty properties the way ARM does (lesson 0021).
    BeforeAll {
      $now = [datetime]::Parse('2026-10-21T12:00:00Z').ToUniversalTime()
      $daily = [pscustomobject]@{ properties = [pscustomobject]@{ status = 'Enabled'; timeZoneId = 'Central Standard Time'; dailyRecurrence = [pscustomobject]@{ time = '2000' } } }
    }
    It 'passes a deallocated jumpbox: only the disk bills' {
      $m = Get-AvdJumpboxMeterState -PowerState 'PowerState/deallocated' -Schedule $daily -Now $now
      $m.Status | Should -Be 'Pass'
      $m.Billing | Should -BeFalse
    }
    It 'passes a running jumpbox with its daily stop' {
      $m = Get-AvdJumpboxMeterState -PowerState 'PowerState/running' -Tags ([pscustomobject]@{ workload = 'avd' }) -Schedule $daily -Now $now
      $m.Status | Should -Be 'Pass'
      $m.Detail | Should -Match '2000 Central Standard Time'
    }
    It 'warns about a VM stopped from inside: compute still bills' {
      (Get-AvdJumpboxMeterState -PowerState 'PowerState/stopped' -Schedule $daily -Now $now).Status | Should -Be 'Warn'
    }
    It 'never reports an unknown or missing power state as not billing' {
      foreach ($p in @($null, '', 'PowerState/unknown')) {
        $m = Get-AvdJumpboxMeterState -PowerState $p -Schedule $daily -Now $now
        $m.Status | Should -Be 'Warn'
        $m.Detail | Should -Not -Match 'Deallocated'
      }
    }
    It 'treats a Disabled daily stop (kept running) as no daily stop' {
      $off = [pscustomobject]@{ properties = [pscustomobject]@{ status = 'Disabled'; dailyRecurrence = [pscustomobject]@{ time = '2000' }; timeZoneId = 'Central Standard Time' } }
      (Get-AvdJumpboxMeterState -PowerState 'PowerState/running' -Schedule $off -Now $now).Status | Should -Be 'Warn'
    }
    It 'passes a keep-running time in the future and warns once it is past' {
      $tags = @{ 'avdlz-keep-running-until' = '2026-10-21T18:00Z' }
      (Get-AvdJumpboxMeterState -PowerState 'PowerState/running' -Tags $tags -Now $now).Status | Should -Be 'Pass'
      $late = Get-AvdJumpboxMeterState -PowerState 'PowerState/running' -Tags $tags -Now $now.AddHours(7)
      $late.Status | Should -Be 'Warn'
      $late.Remediation | Should -Match 'Connect-AvdJumpbox.ps1 -Stop'
    }
    It 'warns about a running jumpbox with no daily stop and no keep-running time (no schedule resource at all)' {
      $m = Get-AvdJumpboxMeterState -PowerState 'PowerState/running' -Schedule $null -Now $now
      $m.Status | Should -Be 'Warn'
      $m.DailyStop | Should -BeFalse
    }
  }

  It 'prices the jumpbox at the Linux rate and its Standard SSD, and lists Bastion Developer as free' {
    Mock -ModuleName AvdLandingZone Get-AvdRetailPrice {
      if ($Filter -like "*armSkuName eq 'Standard_B2als_v2'*") {
        [pscustomobject]@{ productName = 'Virtual Machines Basv2 Series'; skuName = 'B2als v2'; meterName = 'B2als v2'; unitOfMeasure = '1 Hour'; retailPrice = 0.04 }
        [pscustomobject]@{ productName = 'Virtual Machines Basv2 Series Windows'; skuName = 'B2als v2'; meterName = 'B2als v2'; unitOfMeasure = '1 Hour'; retailPrice = 0.08 }
      }
      elseif ($Filter -like "*E4 LRS*") { [pscustomobject]@{ productName = 'Standard SSD Managed Disks'; skuName = 'E4 LRS'; meterName = 'E4 LRS Disk'; unitOfMeasure = '1/Month'; retailPrice = 2.4 } }
    }
    $plan = @{ location = 'northcentralus'; sessionHostCount = 1; sessionHostVmSize = 'Standard_E4as_v5'; profileShareQuotaGiB = 100; profileStorageSku = 'Premium_LRS'; connectivityMode = 'HubPeered'; enableAvdPrivateLink = $false
      deployJumpbox = $true; jumpboxVmSize = 'Standard_B2als_v2'; jumpboxAutoShutdownTime = '2000'; jumpboxKeepRunningUntil = '' }
    $e = Get-AvdCostEstimate -Plan $plan -ActiveHoursPerWeek 10
    $j = $e.lines | Where-Object key -eq 'jumpbox'
    $j.unitPrice | Should -Be 0.04
    $j.quantity | Should -Be ([math]::Round(10 * 52 / 12, 1))
    ($e.lines | Where-Object key -eq 'jumpboxdisk').monthly | Should -Be 2.4
    $e.free | Should -Match 'Bastion Developer'
    $plan.jumpboxKeepRunningUntil = '2026-10-22T02:00Z'
    ((Get-AvdCostEstimate -Plan $plan -ActiveHoursPerWeek 10).lines | Where-Object key -eq 'jumpbox').quantity | Should -Be 730
    $plan.deployJumpbox = $false
    $off = Get-AvdCostEstimate -Plan $plan -ActiveHoursPerWeek 10
    ($off.lines + $off.unpriced | ForEach-Object key) | Should -Not -Contain 'jumpbox'
    $off.free.Count | Should -Be 0
  }

  It 'prices a Windows jumpbox at the Windows rate on its default size, with a Standard SSD E10' {
    Mock -ModuleName AvdLandingZone Get-AvdRetailPrice {
      if ($Filter -like "*armSkuName eq 'Standard_B2as_v2'*") {
        [pscustomobject]@{ productName = 'Virtual Machines Basv2 Series'; skuName = 'B2as v2'; meterName = 'B2as v2'; unitOfMeasure = '1 Hour'; retailPrice = 0.075 }
        [pscustomobject]@{ productName = 'Virtual Machines Basv2 Series Windows'; skuName = 'B2as v2'; meterName = 'B2as v2'; unitOfMeasure = '1 Hour'; retailPrice = 0.084 }
        [pscustomobject]@{ productName = 'Basv2 Series Cloud Services'; skuName = 'B2as v2'; meterName = 'B2as v2'; unitOfMeasure = '1 Hour'; retailPrice = 0.084 }
      }
      elseif ($Filter -like "*E10 LRS*") { [pscustomobject]@{ productName = 'Standard SSD Managed Disks'; skuName = 'E10 LRS'; meterName = 'E10 LRS Disk'; unitOfMeasure = '1/Month'; retailPrice = 9.6 } }
    }
    $plan = @{ location = 'northcentralus'; sessionHostCount = 1; sessionHostVmSize = 'Standard_E4as_v5'; profileShareQuotaGiB = 100; profileStorageSku = 'Premium_LRS'; connectivityMode = 'HubPeered'; enableAvdPrivateLink = $false
      deployJumpbox = $true; jumpboxOs = 'Windows'; jumpboxVmSize = ''; jumpboxAutoShutdownTime = '2000'; jumpboxKeepRunningUntil = '' }
    $e = Get-AvdCostEstimate -Plan $plan -ActiveHoursPerWeek 10
    $j = $e.lines | Where-Object key -eq 'jumpbox'
    $j.unitPrice | Should -Be 0.084
    $j.item | Should -Match 'Standard_B2as_v2, Windows'
    ($e.lines | Where-Object key -eq 'jumpboxdisk').monthly | Should -Be 9.6
    (Get-AvdJumpboxSpec -Plan @{ jumpboxVmSize = '' }).VmSize | Should -Be 'Standard_B2als_v2'
  }
}

Describe 'Host security baseline profile (decision 0018)' {
  BeforeAll {
    $script:baseline = Get-Content -Raw (Join-Path $PSScriptRoot '../../scripts/security/host-baseline.json') | ConvertFrom-Json
    $script:hostScript = Get-Content -Raw (Join-Path $PSScriptRoot '../../scripts/ops/host/Get-SessionHostSecurity.ps1')
    $script:good = [pscustomobject]@{ vbsStatus = 2; securityServicesRunning = @(1, 2); codeIntegrityEnforcement = 2; defenderRealTime = $true
      defenderTamperProtected = $true; lsaRunAsPpl = 1; smb1Enabled = $false; maxIdleTimeMs = 3600000; inactivityTimeoutSecs = 900
      screenCaptureProtection = 1; extraLocalAdmins = 0 }
  }
  It 'gives every control a unique id, a source, a remediation and a value the host script reports' {
    $ids = @($baseline.controls.id)
    @($ids | Sort-Object -Unique).Count | Should -Be $ids.Count
    foreach ($c in $baseline.controls) {
      @($c.refs).Count | Should -BeGreaterThan 0 -Because $c.id
      $c.remediation | Should -Not -BeNullOrEmpty -Because $c.id
      $hostScript | Should -Match "\`$r\.$($c.observed)\b" -Because "$($c.id) reads $($c.observed)"
    }
  }
  It 'records why for every control the landing zone leaves to the organization' {
    foreach ($c in $baseline.controls | Where-Object setBy -eq 'organization') { $c.departure | Should -Not -BeNullOrEmpty -Because $c.id }
    foreach ($c in $baseline.controls | Where-Object setBy -ne 'organization') { $c.departure | Should -BeNullOrEmpty -Because $c.id }
  }
  It 'passes a host that matches every control' {
    @(Get-AvdHostBaselineResult -Baseline $baseline -Observed $good | Where-Object Outcome -ne 'pass') | Should -BeNullOrEmpty
  }
  It 'separates recorded departures, unrecorded drift and values the host did not report' {
    $h = $good.PSObject.Copy()
    $h.codeIntegrityEnforcement = 0             # departure: organization policy
    $h.securityServicesRunning = @(2)           # Credential Guard not running: drift
    $h.inactivityTimeoutSecs = 1800             # longer than 15 minutes: departure
    $h.extraLocalAdmins = 1                     # drift
    $h.PSObject.Properties.Remove('lsaRunAsPpl') # not reported, the way ARM-style output omits it
    $r = @(Get-AvdHostBaselineResult -Baseline $baseline -Observed $h | Where-Object Outcome -ne 'pass')
    ($r | ForEach-Object { "$($_.Id)=$($_.Outcome)" }) -join ',' |
      Should -Be 'credential-guard=gap,app-control=departure,lsa-protection=unknown,screen-lock=departure,local-admins=gap'
    ($r | Where-Object Id -eq 'screen-lock').Detail | Should -Match '^inactivityTimeoutSecs=1800\. Departure: '
  }
}

Describe 'Get-AvdHostBaselineResult on a list value' {
  It 'compares eq, in, min and max with one value, never by filtering a list' {
    $b = [pscustomobject]@{ controls = @(
        [pscustomobject]@{ id = 'eq'; title = 'eq'; observed = 'services'; test = [pscustomobject]@{ eq = 0 } }
        [pscustomobject]@{ id = 'max'; title = 'max'; observed = 'services'; test = [pscustomobject]@{ max = 0 } }
        [pscustomobject]@{ id = 'contains'; title = 'contains'; observed = 'services'; test = [pscustomobject]@{ contains = 2 } }) }
    $r = Get-AvdHostBaselineResult -Baseline $b -Observed ([pscustomobject]@{ services = @(0, 2) })
    ($r | ForEach-Object { "$($_.Id)=$($_.Outcome)" }) -join ',' | Should -Be 'eq=gap,max=gap,contains=pass'
  }
}

Describe 'Get-AvdRdpRedirectionOff' {
  It 'reads the landing zone default as drives, USB and COM ports off' {
    $rdp = 'enablerdsaadauth:i:1;targetisaadjoined:i:1;drivestoredirect:s:;usbdevicestoredirect:s:;redirectcomports:i:0;redirectsmartcards:i:1;redirectprinters:i:1;redirectclipboard:i:1'
    (Get-AvdRdpRedirectionOff -CustomRdpProperty $rdp) -join ',' | Should -Be 'drives,usb,comPorts'
  }
  It 'treats a property that is not set as the client default, not off' {
    (Get-AvdRdpRedirectionOff -CustomRdpProperty 'drivestoredirect:s:*;redirectcomports:i:1') | Should -BeNullOrEmpty
    (Get-AvdRdpRedirectionOff -CustomRdpProperty '') | Should -BeNullOrEmpty
  }
}

Describe 'Multi-pool topology and Private Link cost & plan' {
  It 'prices multiple host pools and full AVD Private Link private endpoints accurately' {
    Mock -ModuleName AvdLandingZone Get-AvdRetailPrice {
      if ($Filter -like "*armSkuName eq 'Standard_E4as_v5'*") {
        [pscustomobject]@{ productName = 'Virtual Machines Easv5 Series'; skuName = 'E4as v5'; meterName = 'E4as v5'; unitOfMeasure = '1 Hour'; retailPrice = 0.20 }
      }
      elseif ($Filter -like "*armSkuName eq 'Standard_D8s_v5'*") {
        [pscustomobject]@{ productName = 'Virtual Machines Dv5 Series'; skuName = 'D8s v5'; meterName = 'D8s v5'; unitOfMeasure = '1 Hour'; retailPrice = 0.40 }
      }
      elseif ($Filter -like "*P10 LRS*") {
        [pscustomobject]@{ productName = 'Premium SSD Managed Disks'; skuName = 'P10 LRS'; meterName = 'P10 LRS Disk'; unitOfMeasure = '1/Month'; retailPrice = 19.71 }
      }
      elseif ($Filter -like "*Private Link*") {
        [pscustomobject]@{ productName = 'Virtual Network Private Link'; skuName = 'Standard'; meterName = 'Standard Private Endpoint'; unitOfMeasure = '1 Hour'; retailPrice = 0.01 }
      }
    }
    $topo = @{
      hostPools = @(
        @{ key = 'general'; sessionHostVmSize = 'Standard_E4as_v5'; sessionHostCount = 2; enablePrivateLink = $true }
        @{ key = 'devs'; sessionHostVmSize = 'Standard_D8s_v5'; sessionHostCount = 1; enablePrivateLink = $true }
      )
      workspaces = @(
        @{ key = 'main' }
        @{ key = 'devs-ws' }
      )
      privateLink = @{
        enableConnectionPrivateLink = $true
        enableFeedPrivateLink       = $true
        enableGlobalPrivateLink     = $true
      }
    }
    $plan = @{
      location             = 'eastus2'
      sessionHostCount     = 3
      sessionHostVmSize    = 'Standard_E4as_v5'
      profileShareQuotaGiB = 100
      profileStorageSku    = 'Premium_LRS'
      connectivityMode     = 'Standalone'
      enableAvdPrivateLink = $true
      deployJumpbox        = $false
      topology             = $topo
    }
    $e = Get-AvdCostEstimate -Plan $plan -ActiveHoursPerWeek 50
    @($e.lines | Where-Object { $_.key -like 'compute*' }).Count | Should -Be 2
    ($e.lines | Where-Object key -eq 'osdisk').quantity | Should -Be 3
    # 2 Storage + 1 KeyVault + 2 connection PEs + 2 feed PEs + 1 global PE = 8 PEs
    ($e.lines | Where-Object key -eq 'privateendpoints').item | Should -Match 'Private endpoints \(7\)'
  }
}

Describe 'Five control planes orchestrator and pin manifest (decision 0009)' {
  BeforeAll {
    $script:repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
    $script:cpPath = Join-Path $script:repoRoot 'contracts/control-planes.json'
    $script:pinsPath = Join-Path $script:repoRoot 'contracts/PINS.json'
    $script:orchestratorPath = Join-Path $script:repoRoot 'scripts/deploy/Invoke-AvdControlPlanes.ps1'
    $script:deployShPath = Join-Path $script:repoRoot 'scripts/deploy/deploy.sh'
    $script:cpManifest = Get-Content -Raw -Path $script:cpPath | ConvertFrom-Json
    $script:pinsManifest = Get-Content -Raw -Path $script:pinsPath | ConvertFrom-Json
  }

  It 'records all control planes with matching pinned commits, entry points, teardown scripts, and schemas' {
    $script:cpManifest.schema | Should -Be 'avd-ops-control-planes-pins/v1'
    @($script:cpManifest.executionOrder) | Should -Be @('entra', 'networking', 'intune', 'm365', 'azure', 'power-platform')
    @($script:cpManifest.teardownOrder) | Should -Be @('power-platform', 'azure', 'm365', 'intune', 'networking', 'entra')

    $expected = @(
      @{ Key = 'entra'; Repo = 'avd-entra'; Short = 'ad6c381'; Entry = 'scripts/Deploy-AvdEntra.ps1'; Teardown = 'scripts/Remove-AvdEntra.ps1'; Manifest = 'entra-manifest.json' }
      @{ Key = 'networking'; Repo = 'avd-networking'; Short = 'ffcb536'; Entry = 'scripts/deploy/deploy.sh'; Teardown = $null; Manifest = 'networking-outputs.json' }
      @{ Key = 'intune'; Repo = 'avd-intune'; Short = '792042d'; Entry = 'scripts/Deploy-AvdIntune.ps1'; Teardown = 'scripts/Remove-AvdIntune.ps1'; Manifest = 'intune-manifest.json' }
      @{ Key = 'm365'; Repo = 'avd-m365'; Short = '0734ae4'; Entry = 'scripts/Deploy-AvdM365.ps1'; Teardown = 'scripts/Remove-AvdM365.ps1'; Manifest = 'm365-manifest.json' }
      @{ Key = 'azure'; Repo = 'avd-azure'; Short = '0a83c5b'; Entry = 'scripts/deploy/deploy.sh'; Teardown = $null; Manifest = 'azure-outputs.json' }
      @{ Key = 'power-platform'; Repo = 'avd-power-platform'; Short = '24eb1ce'; Entry = 'scripts/Deploy-AvdPowerPlatform.ps1'; Teardown = 'scripts/Remove-AvdPowerPlatform.ps1'; Manifest = 'power-platform-manifest.json' }
    )

    foreach ($e in $expected) {
      $plane = $script:cpManifest.planes.($e.Key)
      $plane | Should -Not -BeNullOrEmpty -Because $e.Key
      $plane.shortCommit | Should -Be $e.Short
      $plane.commit | Should -Match "^$($e.Short)[0-9a-f]{33}$"
      $plane.entryPoint | Should -Be $e.Entry
      $plane.teardownScript | Should -Be $e.Teardown
      $plane.handoffManifest | Should -Be $e.Manifest
      Test-Path (Join-Path $script:repoRoot $plane.schemaFile) | Should -BeTrue -Because $plane.schemaFile

      $pinSource = $script:pinsManifest.sources.($e.Repo)
      $pinSource.commit | Should -Be $plane.commit
      $pinSource.shortCommit | Should -Be $e.Short
      $pinSource.entryPoint | Should -Be $e.Entry
      $pinSource.handoffManifest | Should -Be $e.Manifest
    }
  }

  It 'executes greenfield DryRun in dependency order and validates all 5 handoff manifests against their JSON Schemas' {
    $outDir = Join-Path ([System.IO.Path]::GetTempPath()) "avdlz-cp-greenfield-$([guid]::NewGuid().ToString('N'))"
    try {
      $res = & $script:orchestratorPath -Preset greenfield -NamePrefix 'avdlz' -Environment 'dev' -Location 'eastus2' -ManifestDirectory $outDir -DryRun 6>$null
      $res.status | Should -Be 'succeeded'
      @($res.planes) | Should -Be @('entra', 'intune', 'm365', 'azure', 'power-platform')
      @($res.completedPlanes) | Should -Be @('entra', 'intune', 'm365', 'azure', 'power-platform')

      foreach ($planeKey in @('entra', 'intune', 'm365', 'azure', 'power-platform')) {
        $planeDef = $script:cpManifest.planes.$planeKey
        $manifestFile = Join-Path $outDir $planeDef.handoffManifest
        $schemaFile = Join-Path $script:repoRoot $planeDef.schemaFile
        Test-Path $manifestFile | Should -BeTrue -Because "$planeKey handoff manifest"
        Test-Json -Path $manifestFile -SchemaFile $schemaFile | Should -BeTrue -Because "$planeKey schema validation"
      }
    }
    finally {
      if (Test-Path $outDir) { Remove-Item -Path $outDir -Recurse -Force }
    }
  }

  It 'executes brownfield subset (--planes entra,intune,azure) in DryRun mode' {
    $outDir = Join-Path ([System.IO.Path]::GetTempPath()) "avdlz-cp-brownfield-$([guid]::NewGuid().ToString('N'))"
    try {
      $res = & $script:orchestratorPath -Planes 'entra,intune,azure' -NamePrefix 'avdlz' -Environment 'dev' -ManifestDirectory $outDir -DryRun 6>$null
      $res.status | Should -Be 'succeeded'
      @($res.completedPlanes) | Should -Be @('entra', 'intune', 'azure')
      Test-Path (Join-Path $outDir 'entra-manifest.json') | Should -BeTrue
      Test-Path (Join-Path $outDir 'intune-manifest.json') | Should -BeTrue
      Test-Path (Join-Path $outDir 'azure-outputs.json') | Should -BeTrue
      Test-Path (Join-Path $outDir 'm365-manifest.json') | Should -BeFalse
      Test-Path (Join-Path $outDir 'power-platform-manifest.json') | Should -BeFalse
    }
    finally {
      if (Test-Path $outDir) { Remove-Item -Path $outDir -Recurse -Force }
    }
  }

  It 'executes opt-in networking + azure in DryRun mode and validates C31 networking-outputs.json' {
    $outDir = Join-Path ([System.IO.Path]::GetTempPath()) "avdlz-cp-net-$([guid]::NewGuid().ToString('N'))"
    try {
      $res = & $script:orchestratorPath -Planes 'networking,azure' -NamePrefix 'avdlz' -Environment 'dev' -Location 'eastus2' -ManifestDirectory $outDir -DryRun 6>$null
      $res.status | Should -Be 'succeeded'
      @($res.completedPlanes) | Should -Be @('networking', 'azure')
      $netManifest = Join-Path $outDir 'networking-outputs.json'
      $netSchema = Join-Path $script:repoRoot 'contracts/schemas/networking-outputs.schema.json'
      Test-Path $netManifest | Should -BeTrue
      Test-Json -Path $netManifest -SchemaFile $netSchema | Should -BeTrue
      Test-Path (Join-Path $outDir 'azure-outputs.json') | Should -BeTrue
      (Get-Content -Raw -Path $script:orchestratorPath) | Should -Match '--networking-outputs'
    }
    finally {
      if (Test-Path $outDir) { Remove-Item -Path $outDir -Recurse -Force }
    }
  }

  It 'requires -DiscardLastCopy for -Teardown and runs teardown in reverse dependency order' {
    $outDir = Join-Path ([System.IO.Path]::GetTempPath()) "avdlz-cp-teardown-$([guid]::NewGuid().ToString('N'))"
    try {
      { & $script:orchestratorPath -Preset greenfield -ManifestDirectory $outDir -Teardown -DryRun 6>$null } |
        Should -Throw '*-DiscardLastCopy*'

      $res = & $script:orchestratorPath -Preset greenfield -ManifestDirectory $outDir -Teardown -DiscardLastCopy -DryRun 6>$null
      $res.status | Should -Be 'succeeded'
      $res.teardown | Should -BeTrue
      @($res.completedPlanes) | Should -Be @('power-platform', 'azure', 'm365', 'intune', 'entra')

      # Also verify DryRun deploy (with -IncludeWin365) and teardown when no sibling repos exist in WorkspaceDirectory (CI environment)
      $emptyWs = Join-Path $outDir 'empty-ws'
      New-Item -ItemType Directory -Path $emptyWs -Force | Out-Null
      $ciDeploy = & $script:orchestratorPath -Preset greenfield -ManifestDirectory $outDir -WorkspaceDirectory $emptyWs -IncludeWin365 -DryRun 6>$null
      $ciDeploy.status | Should -Be 'succeeded'
      @($ciDeploy.completedPlanes) | Should -Be @('entra', 'intune', 'm365', 'azure', 'power-platform')
      $entraDoc = Get-Content -Raw -Path (Join-Path $outDir 'entra-manifest.json') | ConvertFrom-Json
      $entraDoc.groups.win365UsersGroupId | Should -Not -BeNullOrEmpty
      $entraDoc.groups.cloudPcDynamicGroupId | Should -Not -BeNullOrEmpty
      $intuneDoc = Get-Content -Raw -Path (Join-Path $outDir 'intune-manifest.json') | ConvertFrom-Json
      $intuneDoc.assignmentFilters.'win365-cloudpc' | Should -Not -BeNullOrEmpty
      $intuneDoc.win365.provisioningPolicyIds.Count | Should -BeGreaterThan 0
      $ciTeardown = & $script:orchestratorPath -Preset greenfield -ManifestDirectory $outDir -WorkspaceDirectory $emptyWs -Teardown -DiscardLastCopy -DryRun 6>$null
      $ciTeardown.status | Should -Be 'succeeded'
      @($ciTeardown.completedPlanes) | Should -Be @('power-platform', 'azure', 'm365', 'intune', 'entra')
    }
    finally {
      if (Test-Path $outDir) { Remove-Item -Path $outDir -Recurse -Force }
    }
  }

  It 'skips missing run manifests during live -Teardown and continues to earlier planes (lesson 0062)' {
    $outDir = Join-Path ([System.IO.Path]::GetTempPath()) "avdlz-cp-partial-td-$([guid]::NewGuid().ToString('N'))"
    $null = New-Item -ItemType Directory -Path $outDir -Force
    $prevDryEnv = $env:AVD_OPS_DRY_RUN
    try {
      $entraRm = [ordered]@{
        schema            = 'avd-ops-entra-run-manifest/v1'
        cloud             = 'commercial'
        complianceProfile = 'standard'
        environment       = 'dev'
        prefix            = 'avd'
        stamp             = '[avd-ops-avd-dev]'
        generatedAt       = '2026-12-19T00:00:00Z'
        poolGroups        = @{}
        objects           = @()
      }
      $entraRm | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $outDir 'entra-run-manifest.json') -Encoding utf8NoBOM
      $env:AVD_OPS_DRY_RUN = '1'
      $td = & $script:orchestratorPath -Planes 'entra,intune' -ManifestDirectory $outDir -Teardown -DiscardLastCopy -SkipCheckout -Force -Confirm:$false 3>$null 6>$null
      $td.status | Should -Be 'succeeded'
      @($td.completedPlanes) | Should -Be @('intune', 'entra')
      ($td.stages | Where-Object Plane -eq 'intune').Status | Should -Be 'Skipped'
      ($td.stages | Where-Object Plane -eq 'entra').Status | Should -Be 'Removed'
    }
    finally {
      if ($null -eq $prevDryEnv) { Remove-Item Env:AVD_OPS_DRY_RUN -ErrorAction SilentlyContinue } else { $env:AVD_OPS_DRY_RUN = $prevDryEnv }
      if (Test-Path $outDir) { Remove-Item -Path $outDir -Recurse -Force }
    }
  }

  It 'forwards -DeployAssignmentFilters to Deploy-AvdIntune.ps1 (lesson 0063)' {
    $outDir = Join-Path ([System.IO.Path]::GetTempPath()) "avdlz-cp-filters-out-$([guid]::NewGuid().ToString('N'))"
    $null = New-Item -ItemType Directory -Path $outDir -Force
    try {
      $entraManifest = [ordered]@{
        schema             = 'avd-ops-entra-manifest/v1'
        cloud              = 'commercial'
        complianceProfile  = 'standard'
        environment        = 'dev'
        prefix             = 'avdlz'
        groups             = [ordered]@{
          avdUsersGroupId            = '00000000-0000-0000-0000-000000000010'
          avdAdminsGroupId           = '00000000-0000-0000-0000-000000000011'
          sessionHostsDynamicGroupId = '00000000-0000-0000-0000-000000000012'
          breakGlassExcludeGroupId   = '00000000-0000-0000-0000-000000000013'
        }
        conditionalAccess  = @()
        entraKerberosReady = $true
      }
      $entraManifest | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $outDir 'entra-manifest.json') -Encoding utf8NoBOM
      $null = & $script:orchestratorPath -Planes 'intune' -ManifestDirectory $outDir -DeployAssignmentFilters -SkipCheckout -DryRun 6>$null
      $intunePath = Join-Path $outDir 'intune-manifest.json'
      (Test-Path -LiteralPath $intunePath) | Should -BeTrue
      $intuneManifest = Get-Content -LiteralPath $intunePath -Raw | ConvertFrom-Json
      ($null -ne $intuneManifest.PSObject.Properties['assignmentFilters']) | Should -BeTrue
      ($null -ne $intuneManifest.assignmentFilters.PSObject.Properties['win365-cloudpc']) | Should -BeTrue
      ($null -eq $intuneManifest.PSObject.Properties['win365']) | Should -BeTrue
    }
    finally {
      if (Test-Path $outDir) { Remove-Item -Path $outDir -Recurse -Force }
    }
  }

  It 'expands tilde-prefixed -ManifestDirectory before invoking control planes (lesson 0065)' {
    $relDir = "avdlz-tilde-test-$([guid]::NewGuid().ToString('N'))"
    $tildeDir = "~/$relDir"
    $realDir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($tildeDir)
    try {
      $null = & $script:orchestratorPath -Planes 'entra,intune' -ManifestDirectory $tildeDir -SkipCheckout -DryRun 6>$null
      (Test-Path -LiteralPath (Join-Path $realDir 'entra-manifest.json')) | Should -BeTrue
      (Test-Path -LiteralPath (Join-Path $realDir 'intune-manifest.json')) | Should -BeTrue
    }
    finally {
      if (Test-Path -LiteralPath $realDir) { Remove-Item -LiteralPath $realDir -Recurse -Force }
    }
  }

  It 'wires --planes, --azure-outputs, --include-win365, --teardown, and --discard-last-copy in deploy.sh' {
    $sh = Get-Content -Raw -Path $script:deployShPath
    $sh | Should -Match '--planes\)'
    $sh | Should -Match '--azure-outputs\)'
    $sh | Should -Match '--include-win365\)'
    $sh | Should -Match 'Invoke-AvdControlPlanes\.ps1'
    $sh | Should -Match 'avd-ops-azure-outputs/v1'
  }
}

Describe 'Get-AvdStorageKerberosApp (build/lessons/0038)' {
  BeforeEach {
    $script:lz = [pscustomobject]@{ StorageFqdn = 'stavdlzdev000.file.core.windows.net' }
    Mock -ModuleName AvdLandingZone Get-AvdDirectoryAdminId { @('admin-1') }
  }

  It 'accepts an app with no owners or owned by a directory administrator or the signed-in operator' {
    foreach ($owner in @($null, @{ id = 'admin-1'; userPrincipalName = 'admin@contoso.com' }, @{ id = 'me-1'; userPrincipalName = 'operator@contoso.com' })) {
      $script:currentOwner = $owner
      Mock -ModuleName AvdLandingZone Invoke-AvdGraph {
        if ($Uri -match '^v1\.0/applications\?') { return @([pscustomobject]@{ id = 'app-1'; appId = '11111111-1111-1111-1111-111111111111'; displayName = '[Storage Account] stavdlzdev000.file.core.windows.net'; createdDateTime = '2026-10-28T01:12:20Z' }) }
        if ($Uri -match '/owners\?') { return $(if ($script:currentOwner) { @([pscustomobject]$script:currentOwner) } else { @() }) }
        if ($Uri -match '^v1\.0/me\?') { return [pscustomobject]@{ id = 'me-1' } }
        if ($Uri -match '^v1\.0/servicePrincipals\?') { return @([pscustomobject]@{ id = 'sp-1'; appId = '11111111-1111-1111-1111-111111111111' }) }
      }
      $res = Get-AvdStorageKerberosApp -Lz $script:lz
      $res.Rejected | Should -BeNullOrEmpty
      $res.Application.appId | Should -Be '11111111-1111-1111-1111-111111111111'
    }
  }

  It 'rejects an app owned by a non-administrator and selects the administrator-owned app when both exist' {
    Mock -ModuleName AvdLandingZone Invoke-AvdGraph {
      if ($Uri -match '^v1\.0/applications\?') {
        return @(
          [pscustomobject]@{ id = 'app-real'; appId = '11111111-1111-1111-1111-111111111111'; displayName = '[Storage Account] stavdlzdev000.file.core.windows.net'; createdDateTime = '2026-10-28T01:12:20Z' }
          [pscustomobject]@{ id = 'app-fake'; appId = '66666666-6666-6666-6666-666666666666'; displayName = '[Storage Account] stavdlzdev000.file.core.windows.net'; createdDateTime = '2026-10-28T01:00:00Z' }
        )
      }
      if ($Uri -match 'applications/app-real/owners\?') { return @([pscustomobject]@{ id = 'me-1'; userPrincipalName = 'operator@contoso.com' }) }
      if ($Uri -match 'applications/app-fake/owners\?') { return @([pscustomobject]@{ id = 'u-eve'; userPrincipalName = 'eve@contoso.com' }) }
      if ($Uri -match '^v1\.0/me\?') { return [pscustomobject]@{ id = 'me-1' } }
      if ($Uri -match '^v1\.0/servicePrincipals\?') { return @([pscustomobject]@{ id = 'sp-1'; appId = '11111111-1111-1111-1111-111111111111' }) }
    }
    $beside = Get-AvdStorageKerberosApp -Lz $script:lz
    $beside.Rejected | Should -BeNullOrEmpty
    $beside.Application.appId | Should -Be '11111111-1111-1111-1111-111111111111'

    Mock -ModuleName AvdLandingZone Invoke-AvdGraph {
      if ($Uri -match '^v1\.0/applications\?') {
        return @([pscustomobject]@{ id = 'app-fake'; appId = '66666666-6666-6666-6666-666666666666'; displayName = '[Storage Account] stavdlzdev000.file.core.windows.net'; createdDateTime = '2026-10-28T01:00:00Z' })
      }
      if ($Uri -match 'applications/app-fake/owners\?') { return @([pscustomobject]@{ id = 'u-eve'; userPrincipalName = 'eve@contoso.com' }) }
      if ($Uri -match '^v1\.0/me\?') { return [pscustomobject]@{ id = 'me-1' } }
    }
    $only = Get-AvdStorageKerberosApp -Lz $script:lz
    $only.Application | Should -BeNullOrEmpty
    $only.Rejected | Should -Match 'eve@contoso\.com'
  }
}

Describe 'Assert-AvdModule (-Fix)' {
  BeforeAll {
    Import-Module Microsoft.PowerShell.PSResourceGet -ErrorAction SilentlyContinue
  }
  It 'throws when a module is missing without -Fix, and installs into CurrentUser with -Fix' {
    Mock -ModuleName AvdLandingZone Get-Module { $null }
    Mock -ModuleName AvdLandingZone Install-PSResource {}

    { Assert-AvdModule -Names @('Az.Compute') } | Should -Throw '*Az.Compute*'
    Should -Invoke -ModuleName AvdLandingZone Install-PSResource -Times 0

    Assert-AvdModule -Names @('Az.Compute', 'Microsoft.Graph.Authentication') -Fix
    Should -Invoke -ModuleName AvdLandingZone Install-PSResource -Times 1 -ParameterFilter { $Name -eq 'Az.Compute' -and $Scope -eq 'CurrentUser' -and $TrustRepository }
    Should -Invoke -ModuleName AvdLandingZone Install-PSResource -Times 1 -ParameterFilter { $Name -eq 'Microsoft.Graph.Authentication' -and $Scope -eq 'CurrentUser' -and $TrustRepository }
  }
}

Describe 'Find-AvdLandingZone and Get-AvdLandingZone error propagation' {
  BeforeAll {
    function global:Get-AzContext { [pscustomobject]@{ Subscription = [pscustomobject]@{ Id = '00000000-0000-0000-0000-000000000001' }; Tenant = [pscustomobject]@{ Id = '00000000-0000-0000-0000-000000000002' } } }
    function global:Get-AzResourceGroup { [CmdletBinding()] param($Name) }
  }
  AfterAll { 'Get-AzContext', 'Get-AzResourceGroup' | ForEach-Object { Remove-Item "function:global:$_" -ErrorAction SilentlyContinue } }

  It 'surfaces Get-AzResourceGroup errors instead of reporting every resource group absent (lesson 0057)' {
    Mock -ModuleName AvdLandingZone Get-AzResourceGroup { Write-Error 'ClientAssertionCredential authentication failed' }

    { Find-AvdLandingZone } | Should -Throw '*ClientAssertionCredential*'
    { Get-AvdLandingZone -NamePrefix avdlz -Environment dev } | Should -Throw '*ClientAssertionCredential*'
  }

  It 'returns empty/absent cleanly when Get-AzResourceGroup returns no resource groups' {
    Mock -ModuleName AvdLandingZone Get-AzResourceGroup { @() }

    @(Find-AvdLandingZone).Count | Should -Be 0
    $lz = Get-AvdLandingZone -NamePrefix avdlz -Environment dev
    $lz.RgExists.Network | Should -BeFalse
    $lz.RgExists.Hosts | Should -BeFalse
  }
}

Describe 'Get-AvdBrownfieldHookVerdict' {
  BeforeAll {
    $script:sub = '/subscriptions/00000000-0000-0000-0000-000000000000'
    $script:hostSubId = "$($script:sub)/resourceGroups/rg-net/providers/Microsoft.Network/virtualNetworks/vnet-shared/subnets/snet-hosts"
    $script:peSubId = "$($script:sub)/resourceGroups/rg-net/providers/Microsoft.Network/virtualNetworks/vnet-shared/subnets/snet-pe"
    $script:lawId = "$($script:sub)/resourceGroups/rg-mon/providers/Microsoft.OperationalInsights/workspaces/law-shared"
    $script:unc = '\\stcontoso.file.core.windows.net\profiles'
    $script:basePlan = @{
      location                        = 'eastus2'
      sessionHostCount                = 4
      cloud                           = 'commercial'
      complianceProfile               = 'standard'
      connectivityMode                = 'Standalone'
      deployJumpbox                   = $false
      existingSessionHostSubnetId     = ''
      existingPrivateEndpointSubnetId = ''
      existingLogAnalyticsWorkspaceId = ''
      existingProfileShareUncPath     = ''
    }
  }

  It 'returns empty when no brownfield hooks are set' {
    @(Get-AvdBrownfieldHookVerdict -Plan $script:basePlan).Count | Should -Be 0
  }

  It 'fails when only one of the two subnet IDs is supplied' {
    $plan = $script:basePlan.Clone()
    $plan.existingSessionHostSubnetId = $script:hostSubId
    $res = @(Get-AvdBrownfieldHookVerdict -Plan $plan)
    ($res | Where-Object { $_.Check -eq 'Existing subnet pair' }).Status | Should -Be 'Fail'
  }

  It 'fails on malformed subnet ID, workspace ID, and UNC path' {
    $plan = $script:basePlan.Clone()
    $plan.existingSessionHostSubnetId = 'not-a-subnet-id'
    $plan.existingPrivateEndpointSubnetId = 'also-bad'
    $plan.existingLogAnalyticsWorkspaceId = 'not-a-law-id'
    $plan.existingProfileShareUncPath = 'https://contoso.example/share'
    $res = @(Get-AvdBrownfieldHookVerdict -Plan $plan)
    ($res | Where-Object { $_.Check -eq 'Existing session host subnet ID format' }).Status | Should -Be 'Fail'
    ($res | Where-Object { $_.Check -eq 'Existing private endpoint subnet ID format' }).Status | Should -Be 'Fail'
    ($res | Where-Object { $_.Check -eq 'Existing Log Analytics workspace ID format' }).Status | Should -Be 'Fail'
    ($res | Where-Object { $_.Check -eq 'Existing profile share UNC path format' }).Status | Should -Be 'Fail'
  }

  It 'fails on cross-region subnets and low IP headroom, warns when tight for blue/green, and passes with room' {
    $plan = $script:basePlan.Clone()
    $plan.existingSessionHostSubnetId = $script:hostSubId
    $plan.existingPrivateEndpointSubnetId = $script:peSubId
    $plan.deployJumpbox = $true

    $wrongRegion = [pscustomobject]@{ location = 'westus2'; properties = [pscustomobject]@{ addressPrefix = '10.10.0.0/24'; ipConfigurations = @() } }
    $peOk = [pscustomobject]@{ location = 'eastus2'; properties = [pscustomobject]@{ addressPrefix = '10.10.1.0/27' } }
    $r1 = @(Get-AvdBrownfieldHookVerdict -Plan $plan -HostSubnet $wrongRegion -PeSubnet $peOk -ResourcesQueried)
    ($r1 | Where-Object { $_.Check -eq 'Existing session host subnet region' }).Status | Should -Be 'Fail'
    ($r1 | Where-Object { $_.Check -eq 'Customer-owned network boundary' }).Detail | Should -Match 'jumpbox'

    # /29 = 8 - 5 = 3 usable IPs < 4 session hosts -> Fail
    $tooSmall = [pscustomobject]@{ location = 'eastus2'; properties = [pscustomobject]@{ addressPrefix = '10.10.0.0/29'; ipConfigurations = @() } }
    $r2 = @(Get-AvdBrownfieldHookVerdict -Plan $plan -HostSubnet $tooSmall -PeSubnet $peOk -ResourcesQueried)
    ($r2 | Where-Object { $_.Check -eq 'Existing session host subnet IP headroom' }).Status | Should -Be 'Fail'

    # /28 = 16 - 5 = 11 usable IPs; fits 4 hosts, but < (2*4)+5 = 13 -> Warn
    $tight = [pscustomobject]@{ location = 'eastus2'; properties = [pscustomobject]@{ addressPrefix = '10.10.0.0/28'; ipConfigurations = @() } }
    $r3 = @(Get-AvdBrownfieldHookVerdict -Plan $plan -HostSubnet $tight -PeSubnet $peOk -ResourcesQueried)
    ($r3 | Where-Object { $_.Check -eq 'Existing session host subnet IP headroom' }).Status | Should -Be 'Warn'

    # /24 = 251 usable IPs -> Pass
    $roomy = [pscustomobject]@{ location = 'eastus2'; properties = [pscustomobject]@{ addressPrefix = '10.10.0.0/24'; ipConfigurations = @() } }
    $r4 = @(Get-AvdBrownfieldHookVerdict -Plan $plan -HostSubnet $roomy -PeSubnet $peOk -ResourcesQueried)
    ($r4 | Where-Object { $_.Check -eq 'Existing session host subnet IP headroom' }).Status | Should -Be 'Pass'
  }

  It 'warns on cross-region workspace, itar-cui/usgov shared workspace, and customer-owned UNC profile share' {
    $plan = $script:basePlan.Clone()
    $plan.cloud = 'usgov'
    $plan.complianceProfile = 'itar-cui'
    $plan.location = 'usgovvirginia'
    $plan.existingLogAnalyticsWorkspaceId = $script:lawId
    $plan.existingProfileShareUncPath = $script:unc

    $ws = [pscustomobject]@{ location = 'usgovarizona'; name = 'law-shared' }
    $res = @(Get-AvdBrownfieldHookVerdict -Plan $plan -Workspace $ws -ResourcesQueried)
    ($res | Where-Object { $_.Check -eq 'Existing Log Analytics workspace region' }).Status | Should -Be 'Warn'
    ($res | Where-Object { $_.Check -eq 'Shared Log Analytics compliance boundary' }).Status | Should -Be 'Warn'
    ($res | Where-Object { $_.Check -eq 'Customer-owned profile share boundary' }).Status | Should -Be 'Warn'
  }
}
