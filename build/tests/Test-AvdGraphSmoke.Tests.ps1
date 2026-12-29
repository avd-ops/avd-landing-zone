#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.
# Offline acceptance, fixture contract, and static safety tests for scripts/ops/Test-AvdGraphSmoke.ps1.
# Run: Import-Module Pester -RequiredVersion 6.0.0; Invoke-Pester ./build/tests/Test-AvdGraphSmoke.Tests.ps1

BeforeAll {
  $script:repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
  $script:smokeScript = Join-Path $script:repoRoot 'scripts/ops/Test-AvdGraphSmoke.ps1'
  $script:fixturesDir = Join-Path $PSScriptRoot 'fixtures/graph'
  $script:savedAvdCloud = $env:AVD_CLOUD
  Import-Module (Join-Path $script:repoRoot 'scripts/ops/AvdLandingZone.psm1') -Force

  # Stand-ins so Pester can mock Graph, Az, and child-script helpers offline.
  function global:Connect-MgGraph {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Pester mock stand-in.')]
    param($Scopes, $ClientId, $TenantId, $ContextScope, $Environment, $LoginHint, [switch]$UseDeviceCode, [switch]$NoWelcome, $ErrorAction)
  }
  function global:Get-MgContext { }
  function global:Invoke-MgGraphRequest {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Pester mock stand-in.')]
    param($Method, $Uri, $Body, $ContentType, $OutputType, $ErrorAction)
  }
  function global:Disconnect-MgGraph {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Pester mock stand-in.')]
    param($ContextScope, $ErrorAction)
  }
  function global:Get-AzContext { }
  function global:Get-AzADUser {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Pester mock stand-in.')]
    param($UserPrincipalName, $ObjectId, $SignedIn, $ErrorAction)
  }
  function global:Invoke-AvdSmokeInitScript {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Pester mock stand-in.')]
    [CmdletBinding()]
    param(
      [Parameter(Mandatory)][string] $ScriptPath,
      [Parameter(Mandatory)][hashtable] $Arguments
    )
  }

  function script:Read-GraphFixture {
    param([Parameter(Mandatory)][string] $Name)
    Get-Content -LiteralPath (Join-Path $script:fixturesDir $Name) -Raw -Encoding utf8 | ConvertFrom-Json -Depth 20
  }
}

AfterAll {
  'Connect-MgGraph', 'Get-MgContext', 'Invoke-MgGraphRequest', 'Disconnect-MgGraph', 'Get-AzContext', 'Get-AzADUser', 'Invoke-AvdSmokeInitScript' |
    ForEach-Object { Remove-Item "function:global:$_" -ErrorAction SilentlyContinue }
  Remove-Variable AvdSmokeTest -Scope Global -ErrorAction SilentlyContinue
  if ($null -eq $script:savedAvdCloud) { Remove-Item Env:AVD_CLOUD -ErrorAction SilentlyContinue }
  else { $env:AVD_CLOUD = $script:savedAvdCloud }
  Remove-Item Env:AVD_GRAPH_CLIENT_ID, Env:AVD_GRAPH_RO_CLIENT_ID -ErrorAction SilentlyContinue
}

Describe 'Sanitized Microsoft Graph v1.0 fixtures (build/tests/fixtures/graph)' {
  BeforeAll {
    $script:expectedFixtures = @(
      'organization.json',
      'me.json',
      'me-directoryRoles.json',
      'applications.json',
      'servicePrincipals.json',
      'oauth2PermissionGrants.json',
      'appRoleAssignedTo.json',
      'appManagementPolicies.json',
      'defaultAppManagementPolicy.json',
      'conditionalAccessPolicies.json',
      'groups.json'
    )
    $script:guidRegex = '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    $script:opaqueIdRegex = '^[A-Za-z0-9_-]{1,128}$'
  }

  It 'includes README.md and parses every JSON fixture cleanly' {
    Test-Path -LiteralPath (Join-Path $script:fixturesDir 'README.md') | Should -BeTrue
    $jsonFiles = @(Get-ChildItem -LiteralPath $script:fixturesDir -Filter '*.json' -File)
    $names = @($jsonFiles | ForEach-Object Name)
    foreach ($expected in $script:expectedFixtures) {
      $names | Should -Contain $expected -Because "fixture $expected is required"
    }
    foreach ($f in $jsonFiles) {
      { Get-Content -LiteralPath $f.FullName -Raw -Encoding utf8 | ConvertFrom-Json -Depth 20 } |
        Should -Not -Throw -Because "$($f.Name) must be valid JSON"
    }
  }

  It 'contains only synthetic/public-safe placeholders (contoso.com, synthetic IDs, and neutral paths)' {
    $allFiles = @(Get-ChildItem -LiteralPath $script:fixturesDir -File)
    $syntheticGuidRegex = '^([0-9a-f]{8}-([0-9a-f])\2{3}-([0-9a-f])\3{3}-([0-9a-f])\4{3}-([0-9a-f])\5{11}|00000000-aaaa-bbbb-cccc-[0-9a-f]{12}|00000003-0000-0000-c000-000000000000|00000000-0000-0000-0000-000000000000)$'
    foreach ($f in $allFiles) {
      $raw = Get-Content -LiteralPath $f.FullName -Raw -Encoding utf8
      $raw | Should -Not -Match '(?i)([A-Z]:\\\\|/home/[a-z]|/Users/[a-z])' -Because "$($f.Name) must not contain local filesystem paths"

      # Every @domain reference outside @odata.context / @odata.type must use contoso.com.
      $emails = [regex]::Matches($raw, '[A-Za-z0-9._%+-]+@([A-Za-z0-9.-]+\.[A-Za-z]{2,})')
      foreach ($m in $emails) {
        $m.Groups[1].Value.ToLowerInvariant() | Should -BeIn @('contoso.com', 'contoso.onmicrosoft.com') -Because "$($f.Name) email $($m.Value) must use contoso.com"
      }

      # Every GUID literal in JSON fixtures must be a synthetic or well-known first-party Microsoft ID.
      if ($f.Extension -eq '.json') {
        $guids = [regex]::Matches($raw, '\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b', 'IgnoreCase')
        foreach ($g in $guids) {
          $g.Value.ToLowerInvariant() | Should -Match $syntheticGuidRegex -Because "$($f.Name) GUID $($g.Value) must be synthetic"
        }
      }
    }

    (Read-GraphFixture 'organization.json').value[0].displayName | Should -Match '^Contoso\b'
    foreach ($g in (Read-GraphFixture 'groups.json').value) {
      $g.displayName | Should -Match '^AVD\s' -Because "group '$($g.displayName)' must be a generic AVD placeholder"
    }
  }

  It 'matches expected Graph v1.0 collection vs singleton shapes across all fixtures' {
    $collections = @(
      'organization.json',
      'me-directoryRoles.json',
      'applications.json',
      'servicePrincipals.json',
      'oauth2PermissionGrants.json',
      'appRoleAssignedTo.json',
      'appManagementPolicies.json',
      'conditionalAccessPolicies.json',
      'groups.json'
    )
    foreach ($name in $collections) {
      $doc = Read-GraphFixture $name
      $doc.PSObject.Properties['@odata.context'] | Should -Not -BeNullOrEmpty -Because "$name @odata.context"
      $doc.PSObject.Properties['value'] | Should -Not -BeNullOrEmpty -Because "$name collection envelope"
      @($doc.value).Count | Should -BeGreaterThan 0 -Because "$name should have sample records"
    }

    # Singleton: me.json
    $me = Read-GraphFixture 'me.json'
    $me.PSObject.Properties['@odata.context'] | Should -Not -BeNullOrEmpty
    $me.PSObject.Properties['value'] | Should -BeNullOrEmpty
    $me.id | Should -Not -BeNullOrEmpty
    $me.userPrincipalName | Should -Match '@contoso\.com$'

    # First-party Microsoft Graph SP present in servicePrincipals.json
    $sps = Read-GraphFixture 'servicePrincipals.json'
    $msGraphSp = @($sps.value | Where-Object { $_.appId -eq '00000003-0000-0000-c000-000000000000' })
    $msGraphSp.Count | Should -Be 1
    @($msGraphSp[0].oauth2PermissionScopes).Count | Should -BeGreaterThan 0

    # Collection vs singleton policy schemas: appManagementPolicies.json vs defaultAppManagementPolicy.json
    $appPolList = Read-GraphFixture 'appManagementPolicies.json'
    $pol = $appPolList.value[0]
    $pol.isEnabled | Should -BeTrue
    $pol.restrictions.passwordCredentials.Count | Should -BeGreaterOrEqual 3
    ($pol.restrictions.passwordCredentials | ForEach-Object restrictionType) | Should -Contain 'passwordAddition'
    ($pol.restrictions.passwordCredentials | ForEach-Object restrictionType) | Should -Contain 'customPasswordAddition'
    ($pol.restrictions.passwordCredentials | ForEach-Object restrictionType) | Should -Contain 'symmetricKeyAddition'

    $defPol = Read-GraphFixture 'defaultAppManagementPolicy.json'
    $defPol.PSObject.Properties['@odata.context'] | Should -Not -BeNullOrEmpty
    $defPol.PSObject.Properties['value'] | Should -BeNullOrEmpty
    $defPol.id | Should -Not -BeNullOrEmpty
    $defPol.PSObject.Properties['applicationRestrictions'] | Should -Not -BeNullOrEmpty
    $defPol.PSObject.Properties['servicePrincipalRestrictions'] | Should -Not -BeNullOrEmpty

    # Conditional Access & Groups shape
    $ca = Read-GraphFixture 'conditionalAccessPolicies.json'
    $ca.value[0].state | Should -Not -BeNullOrEmpty
    $ca.value[0].conditions | Should -Not -BeNullOrEmpty
    $ca.value[0].grantControls | Should -Not -BeNullOrEmpty

    $groups = Read-GraphFixture 'groups.json'
    $groups.value[0].displayName | Should -Not -BeNullOrEmpty
    $groups.value[0].PSObject.Properties['securityEnabled'] | Should -Not -BeNullOrEmpty
  }

  It 'uses non-GUID opaque base64url IDs matching ^[A-Za-z0-9_-]{1,128}$ in oauth2PermissionGrants.json and appRoleAssignedTo.json' {
    $grants = Read-GraphFixture 'oauth2PermissionGrants.json'
    @($grants.value | Where-Object { $_.consentType -eq 'AllPrincipals' }).Count | Should -BeGreaterThan 0
    @($grants.value | Where-Object { $_.consentType -eq 'Principal' }).Count | Should -BeGreaterThan 0
    foreach ($g in $grants.value) {
      $g.id | Should -Match $script:opaqueIdRegex -Because "grant.id '$($g.id)' must match opaque base64url contract"
      $g.id | Should -Not -Match $script:guidRegex -Because "grant.id '$($g.id)' must exercise non-GUID opaque IDs"
    }

    $assigns = Read-GraphFixture 'appRoleAssignedTo.json'
    foreach ($a in $assigns.value) {
      $a.id | Should -Match $script:opaqueIdRegex -Because "assignment.id '$($a.id)' must match opaque base64url contract"
      $a.id | Should -Not -Match $script:guidRegex -Because "assignment.id '$($a.id)' must exercise non-GUID opaque IDs"
      $a.principalId | Should -Not -BeNullOrEmpty
      $a.resourceId | Should -Not -BeNullOrEmpty
    }
  }
}

Describe 'Test-AvdGraphSmoke.ps1 offline mocked ReadOnly execution and guardrails' {
  BeforeEach {
    $env:AVD_CLOUD = 'commercial'
    $env:AVD_GRAPH_CLIENT_ID = $null
    $env:AVD_GRAPH_RO_CLIENT_ID = $null
    Clear-AvdCheckResult

    $orgDoc = Read-GraphFixture 'organization.json'
    $meDoc = Read-GraphFixture 'me.json'
    $tid = [string]$orgDoc.value[0].id
    $roClientId = '44444444-4444-4444-4444-444444444444'
    $rwClientId = '33333333-3333-3333-3333-333333333333'

    $cfgDir = Join-Path $TestDrive ("smoke-cfg-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $cfgDir -Force | Out-Null
    $cfgPath = Join-Path $cfgDir 'graph-apps.json'
    [ordered]@{
      schema  = 'avd-ops-graph-apps/v1'
      tenants = [ordered]@{
        $tid = [ordered]@{
          cloud     = 'commercial'
          loginHint = [string]$meDoc.userPrincipalName
          rw        = [ordered]@{ displayName = 'avd-opsbot'; clientId = $rwClientId; profiles = @() }
          ro        = [ordered]@{ displayName = 'avd-opsbot-ro'; clientId = $roClientId; profiles = @() }
        }
      }
    } | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $cfgPath -Encoding utf8

    $global:AvdSmokeTest = @{
      tid              = $tid
      cfgDir           = $cfgDir
      cfgPath          = $cfgPath
      orgDoc           = $orgDoc
      meDoc            = $meDoc
      rolesDoc         = Read-GraphFixture 'me-directoryRoles.json'
      appsDoc          = Read-GraphFixture 'applications.json'
      spsDoc           = Read-GraphFixture 'servicePrincipals.json'
      grantsDoc        = Read-GraphFixture 'oauth2PermissionGrants.json'
      assignsDoc       = Read-GraphFixture 'appRoleAssignedTo.json'
      appPolDoc        = Read-GraphFixture 'appManagementPolicies.json'
      defPolDoc        = Read-GraphFixture 'defaultAppManagementPolicy.json'
      caDoc            = Read-GraphFixture 'conditionalAccessPolicies.json'
      groupsDoc        = Read-GraphFixture 'groups.json'
      connected        = $false
      failMe           = $false
      caForbidden      = $false
      lastContextScope = $null
      lastClientId     = $null
      scopes           = @(Get-AvdGraphScope -Purpose SignIn)
    }

    Mock -ModuleName AvdLandingZone Assert-AvdModule {}
    Mock -ModuleName AvdLandingZone Import-Module {}
    Mock -ModuleName AvdLandingZone Test-AvdCloudShell { $false }

    $azMock = {
      $st = $global:AvdSmokeTest
      [pscustomobject]@{
        Account      = [pscustomobject]@{ Type = 'User'; Id = [string]$st.meDoc.userPrincipalName }
        Tenant       = [pscustomobject]@{ Id = $st.tid }
        Environment  = [pscustomobject]@{ Name = 'AzureCloud' }
        Subscription = [pscustomobject]@{ Id = '00000000-aaaa-bbbb-cccc-000000000099' }
      }
    }
    Mock -ModuleName AvdLandingZone Get-AzContext $azMock
    Mock Get-AzContext $azMock
    Mock Get-AzADUser {
      $st = $global:AvdSmokeTest
      [pscustomobject]@{ Id = [string]$st.meDoc.id; UserPrincipalName = [string]$st.meDoc.userPrincipalName }
    }

    $mgCtxMock = {
      $st = $global:AvdSmokeTest
      if (-not $st.connected) { return $null }
      [pscustomobject]@{
        TenantId     = $st.tid
        ClientId     = $st.lastClientId
        Environment  = 'Global'
        ContextScope = $st.lastContextScope
        Account      = [string]$st.meDoc.userPrincipalName
        Scopes       = $st.scopes
      }
    }
    Mock -ModuleName AvdLandingZone Get-MgContext $mgCtxMock
    Mock Get-MgContext $mgCtxMock

    $connectMock = {
      $st = $global:AvdSmokeTest
      $st.connected = $true
      $st.lastContextScope = $ContextScope
      $st.lastClientId = if ($ClientId) { $ClientId } else { '14d82eec-204b-4c2f-b7e8-296a70dab67e' }
      $st.scopes = @($Scopes)
    }
    Mock -ModuleName AvdLandingZone Connect-MgGraph $connectMock
    Mock Connect-MgGraph $connectMock

    $graphRouter = {
      $st = $global:AvdSmokeTest
      $u = [uri]::UnescapeDataString([string]$Uri)
      if ($u -match '^v1\.0/organization\b') { return $st.orgDoc }
      if ($u -match '^v1\.0/me\?') {
        if ($st.failMe) { throw 'Request_ResourceNotFound: simulated /me failure' }
        return $st.meDoc
      }
      if ($u -match '^v1\.0/me/memberOf/') { return $st.rolesDoc }
      if ($u -match '^v1\.0/servicePrincipals/[^/]+/appRoleAssignedTo\b') { return $st.assignsDoc }
      if ($u -match '^v1\.0/servicePrincipals/[^/]+/appManagementPolicies\b') { return $st.appPolDoc }
      if ($u -match '^v1\.0/applications/[^/]+/appManagementPolicies\b') { return $st.appPolDoc }
      if ($u -match '^v1\.0/servicePrincipals\b') { return $st.spsDoc }
      if ($u -match '^v1\.0/applications\b') { return $st.appsDoc }
      if ($u -match '^v1\.0/oauth2PermissionGrants\b') { return $st.grantsDoc }
      if ($u -match '^v1\.0/policies/appManagementPolicies\b') { return $st.appPolDoc }
      if ($u -match '^v1\.0/policies/defaultAppManagementPolicy\b') { return $st.defPolDoc }
      if ($u -match '^v1\.0/identity/conditionalAccess/policies\b') {
        if ($st.caForbidden) { throw 'Response status code does not indicate success: 403 (Forbidden).' }
        return $st.caDoc
      }
      if ($u -match '^v1\.0/groups\b') { return $st.groupsDoc }
      throw "Unmocked Graph URI in ReadOnly test: $Method $u"
    }
    Mock -ModuleName AvdLandingZone Invoke-MgGraphRequest $graphRouter
    Mock Invoke-MgGraphRequest $graphRouter
  }

  It 'passes ReadOnly mode with opaque grant/assignment IDs and enforces -ContextScope Process' {
    $st = $global:AvdSmokeTest
    $out = & $script:smokeScript -Mode ReadOnly -TenantId $st.tid -ConfigPath $st.cfgPath 6>&1
    $LASTEXITCODE | Should -Be 0 -Because ($out -join "`n")
    $st.lastContextScope | Should -Be 'Process'
    Should -Invoke -ModuleName AvdLandingZone Connect-MgGraph -Times 1 -ParameterFilter { $ContextScope -eq 'Process' }
  }

  It 'passes -Mode ReadOnly -ReadOnly using configured RO clientId and -ContextScope Process' {
    $st = $global:AvdSmokeTest
    $out = & $script:smokeScript -Mode ReadOnly -ReadOnly -TenantId $st.tid -ConfigPath $st.cfgPath 6>&1
    $LASTEXITCODE | Should -Be 0 -Because ($out -join "`n")
    $st.lastContextScope | Should -Be 'Process'
    $st.lastClientId | Should -Be '44444444-4444-4444-4444-444444444444'
  }

  It 'passes -Mode ReadOnly -UseDefaultApp using Microsoft default app and -ContextScope Process' {
    $st = $global:AvdSmokeTest
    $out = & $script:smokeScript -Mode ReadOnly -UseDefaultApp -TenantId $st.tid -ConfigPath $st.cfgPath 6>&1
    $LASTEXITCODE | Should -Be 0 -Because ($out -join "`n")
    $st.lastContextScope | Should -Be 'Process'
    $st.lastClientId | Should -Be '14d82eec-204b-4c2f-b7e8-296a70dab67e'
  }

  It 'fails ReadOnly mode (exit 1) when GET v1.0/me errors' {
    $st = $global:AvdSmokeTest
    $st.failMe = $true
    $out = & $script:smokeScript -Mode ReadOnly -TenantId $st.tid -ConfigPath $st.cfgPath 6>&1
    $LASTEXITCODE | Should -Be 1
    ($out -join "`n") | Should -Match 'FAIL'
  }

  It 'warns (does not fail) on HTTP 403 from conditionalAccess/policies' {
    $st = $global:AvdSmokeTest
    $st.caForbidden = $true
    $out = & $script:smokeScript -Mode ReadOnly -TenantId $st.tid -ConfigPath $st.cfgPath 6>&1
    $LASTEXITCODE | Should -Be 0 -Because ($out -join "`n")
    ($out -join "`n") | Should -Match 'WARN'
  }

  It 'fails ReadOnly mode (exit 1) when <Endpoint> returns a malformed ID containing /' -TestCases @(
    @{ Endpoint = 'oauth2PermissionGrants'; BadId = 'bad/grant+id=1' }
    @{ Endpoint = 'appRoleAssignedTo'; BadId = 'bad/assign+id=2' }
  ) {
    $st = $global:AvdSmokeTest
    if ($Endpoint -eq 'oauth2PermissionGrants') {
      $bad = $st.grantsDoc | ConvertTo-Json -Depth 10 | ConvertFrom-Json -Depth 10
      $bad.value[0].id = $BadId
      $st.grantsDoc = $bad
    }
    else {
      $bad = $st.assignsDoc | ConvertTo-Json -Depth 10 | ConvertFrom-Json -Depth 10
      $bad.value[0].id = $BadId
      $st.assignsDoc = $bad
    }

    $out = & $script:smokeScript -Mode ReadOnly -TenantId $st.tid -ConfigPath $st.cfgPath 6>&1
    $LASTEXITCODE | Should -Be 1
    ($out -join "`n") | Should -Match ([regex]::Escape($BadId))
  }

  It 'fails with actionable remediation when -ReadOnly has no tenant or RO client ID' {
    $st = $global:AvdSmokeTest
    Mock -ModuleName AvdLandingZone Get-AzContext { $null }
    Mock Get-AzContext { $null }
    $emptyCfg = Join-Path $st.cfgDir 'empty-graph-apps.json'
    '{ "schema": "avd-ops-graph-apps/v1", "tenants": {} }' | Set-Content -LiteralPath $emptyCfg -Encoding utf8

    $out = & $script:smokeScript -Mode ReadOnly -ReadOnly -ConfigPath $emptyCfg 6>&1 2>&1
    $LASTEXITCODE | Should -Be 1
    ($out -join "`n") | Should -Match 'TenantId|AVD_GRAPH_RO_CLIENT_ID|ClientId'
  }

  It 'rejects -Cloud usgov without -AllowUntestedUsGov, -ReadOnly -UseDefaultApp, and -AppPrefix avd-opsbot' {
    $st = $global:AvdSmokeTest
    { & $script:smokeScript -Mode ReadOnly -Cloud usgov -TenantId $st.tid -ConfigPath $st.cfgPath 6>$null } | Should -Throw '*AllowUntestedUsGov*'
    { & $script:smokeScript -Mode ReadOnly -ReadOnly -UseDefaultApp -TenantId $st.tid -ConfigPath $st.cfgPath 6>$null } | Should -Throw '*ReadOnly*'
    { & $script:smokeScript -Mode ReadOnly -AppPrefix 'avd-opsbot' -TenantId $st.tid -ConfigPath $st.cfgPath 6>$null } | Should -Throw
    { & $script:smokeScript -Mode ReadOnly -AppPrefix 'avd-opsbot-ro' -TenantId $st.tid -ConfigPath $st.cfgPath 6>$null } | Should -Throw
  }
}

Describe 'Test-AvdGraphSmoke.ps1 offline mocked Lifecycle mode' {
  BeforeEach {
    $env:AVD_CLOUD = 'commercial'
    $env:AVD_GRAPH_CLIENT_ID = $null
    $env:AVD_GRAPH_RO_CLIENT_ID = $null
    Clear-AvdCheckResult

    $orgDoc = Read-GraphFixture 'organization.json'
    $meDoc = Read-GraphFixture 'me.json'
    $tid = [string]$orgDoc.value[0].id

    $global:AvdSmokeTest = @{
      tid                     = $tid
      orgDoc                  = $orgDoc
      meDoc                   = $meDoc
      grantsDoc               = Read-GraphFixture 'oauth2PermissionGrants.json'
      assignsDoc              = Read-GraphFixture 'appRoleAssignedTo.json'
      rwAppId                 = '11111111-1111-1111-1111-111111111111'
      rwObjId                 = '11111111-2222-3333-4444-555555555555'
      rwSpId                  = '11111111-2222-3333-4444-666666666666'
      roAppId                 = '22222222-2222-2222-2222-222222222222'
      roObjId                 = '22222222-2222-3333-4444-555555555555'
      roSpId                  = '22222222-2222-3333-4444-666666666666'
      lifecycleCalls          = [System.Collections.Generic.List[object]]::new()
      observedTempConfigPaths = [System.Collections.Generic.List[string]]::new()
    }

    Mock -ModuleName AvdLandingZone Assert-AvdModule {}
    Mock -ModuleName AvdLandingZone Import-Module {}
    Mock -ModuleName AvdLandingZone Test-AvdCloudShell { $false }
    $azMock = {
      $st = $global:AvdSmokeTest
      [pscustomobject]@{
        Account     = [pscustomobject]@{ Type = 'User'; Id = [string]$st.meDoc.userPrincipalName }
        Tenant      = [pscustomobject]@{ Id = $st.tid }
        Environment = [pscustomobject]@{ Name = 'AzureCloud' }
      }
    }
    Mock -ModuleName AvdLandingZone Get-AzContext $azMock
    Mock Get-AzContext $azMock
    $mgCtxMock = {
      $st = $global:AvdSmokeTest
      [pscustomobject]@{
        TenantId     = $st.tid
        ClientId     = '14d82eec-204b-4c2f-b7e8-296a70dab67e'
        Environment  = 'Global'
        ContextScope = 'Process'
        Account      = [string]$st.meDoc.userPrincipalName
        Scopes       = @(Get-AvdGraphScope -Purpose SignIn)
      }
    }
    Mock -ModuleName AvdLandingZone Get-MgContext $mgCtxMock
    Mock Get-MgContext $mgCtxMock
    Mock -ModuleName AvdLandingZone Connect-MgGraph {}
    $lcGraph = {
      $st = $global:AvdSmokeTest
      $u = [uri]::UnescapeDataString([string]$Uri)
      if ($u -match '^v1\.0/organization\b') { return $st.orgDoc }
      if ($u -match '^v1\.0/me\?') { return $st.meDoc }
      if ($u -match '^v1\.0/oauth2PermissionGrants\b') { return $st.grantsDoc }
      if ($u -match '^v1\.0/servicePrincipals/[^/]+/appRoleAssignedTo\b') { return $st.assignsDoc }
      return [pscustomobject]@{ value = @() }
    }
    Mock -ModuleName AvdLandingZone Invoke-MgGraphRequest $lcGraph
    Mock Invoke-MgGraphRequest $lcGraph
  }

  It 'runs Initialize (-Confirm:$false) -> Test -> Remove (-Confirm:$false) with avdlz-ci-rw/-ro, checks $LASTEXITCODE, and cleans up isolated temp ConfigPath' {
    $st = $global:AvdSmokeTest
    Mock Invoke-AvdSmokeInitScript {
      $s = $global:AvdSmokeTest
      $clone = @{}
      foreach ($k in $Arguments.Keys) { $clone[$k] = $Arguments[$k] }
      $s.lifecycleCalls.Add([pscustomobject]@{ ScriptPath = $ScriptPath; Mode = [string]$Arguments['Mode']; Arguments = $clone })
      $cfg = $Arguments['ConfigPath']
      if ($cfg) { $s.observedTempConfigPaths.Add([string]$cfg) }
      if ($Arguments['Mode'] -eq 'Initialize' -and $cfg) {
        [ordered]@{
          schema  = 'avd-ops-graph-apps/v1'
          tenants = [ordered]@{
            $s.tid = [ordered]@{
              cloud = 'commercial'
              rw    = [ordered]@{ displayName = "$($Arguments['RwAppName'])"; clientId = $s.rwAppId; appObjectId = $s.rwObjId; spId = $s.rwSpId; profiles = @() }
              ro    = [ordered]@{ displayName = "$($Arguments['RoAppName'])"; clientId = $s.roAppId; appObjectId = $s.roObjId; spId = $s.roSpId; profiles = @() }
            }
          }
        } | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $cfg -Encoding utf8
      }
      $global:LASTEXITCODE = 0
    }

    $out = & $script:smokeScript -Mode Lifecycle -AppPrefix 'avdlz-ci' -TenantId $st.tid -DiscardLastCopy -Confirm:$false 6>&1
    $LASTEXITCODE | Should -Be 0 -Because ($out -join "`n")
    @($st.lifecycleCalls | ForEach-Object Mode) | Should -Be @('Initialize', 'Test', 'Remove')
    $st.lifecycleCalls[0].Arguments['Confirm'] | Should -BeFalse
    $st.lifecycleCalls[0].Arguments['RwAppName'] | Should -Be 'avdlz-ci-rw'
    $st.lifecycleCalls[0].Arguments['RoAppName'] | Should -Be 'avdlz-ci-ro'
    $st.lifecycleCalls[2].Arguments['Confirm'] | Should -BeFalse
    $st.lifecycleCalls[2].Arguments['DiscardLastCopy'] | Should -BeTrue

    $usedCfg = @($st.observedTempConfigPaths | Select-Object -Unique)
    $usedCfg.Count | Should -Be 1
    $usedCfg[0] | Should -Match 'avdlz-graph-smoke-[0-9a-f]{32}\.json$'
    $usedCfg[0] | Should -Not -Be (Get-AvdGraphConfigPath)
    Test-Path -LiteralPath $usedCfg[0] | Should -BeFalse -Because 'auto-generated temp ConfigPath must be cleaned up after Lifecycle'
  }

  It 'propagates non-zero $LASTEXITCODE from child Test and still runs Remove cleanup' {
    $st = $global:AvdSmokeTest
    Mock Invoke-AvdSmokeInitScript {
      $s = $global:AvdSmokeTest
      $clone = @{}
      foreach ($k in $Arguments.Keys) { $clone[$k] = $Arguments[$k] }
      $s.lifecycleCalls.Add([pscustomobject]@{ ScriptPath = $ScriptPath; Mode = [string]$Arguments['Mode']; Arguments = $clone })
      $cfg = $Arguments['ConfigPath']
      if ($cfg) { $s.observedTempConfigPaths.Add([string]$cfg) }
      if ($Arguments['Mode'] -eq 'Initialize' -and $cfg) {
        [ordered]@{
          schema  = 'avd-ops-graph-apps/v1'
          tenants = [ordered]@{ $s.tid = [ordered]@{ cloud = 'commercial'; rw = [ordered]@{ clientId = $s.rwAppId } } }
        } | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $cfg -Encoding utf8
      }
      $global:LASTEXITCODE = if ($Arguments['Mode'] -eq 'Test') { 1 } else { 0 }
    }

    $null = & $script:smokeScript -Mode Lifecycle -AppPrefix 'avdlz-ci' -TenantId $st.tid -Confirm:$false 6>&1
    $LASTEXITCODE | Should -Be 1
    @($st.lifecycleCalls | ForEach-Object Mode) | Should -Be @('Initialize', 'Test', 'Remove')
  }

  It 'skips Remove when Initialize fails before saving a tenant checkpoint (pre-connect guard)' {
    $st = $global:AvdSmokeTest
    Mock Invoke-AvdSmokeInitScript {
      $s = $global:AvdSmokeTest
      $clone = @{}
      foreach ($k in $Arguments.Keys) { $clone[$k] = $Arguments[$k] }
      $s.lifecycleCalls.Add([pscustomobject]@{ ScriptPath = $ScriptPath; Mode = [string]$Arguments['Mode']; Arguments = $clone })
      $global:LASTEXITCODE = 1
    }

    $null = & $script:smokeScript -Mode Lifecycle -AppPrefix 'avdlz-ci' -TenantId $st.tid -Confirm:$false 6>&1
    $LASTEXITCODE | Should -Be 1
    @($st.lifecycleCalls | ForEach-Object Mode) | Should -Be @('Initialize')
  }

  It 'skips Remove when Initialize fails pre-connect against a pre-existing ConfigPath' {
    $st = $global:AvdSmokeTest
    $existingCfg = Join-Path $TestDrive ("preexisting-" + [guid]::NewGuid().ToString('N') + '.json')
    [ordered]@{
      schema  = 'avd-ops-graph-apps/v1'
      tenants = [ordered]@{
        $st.tid = [ordered]@{
          cloud = 'commercial'
          rw    = [ordered]@{ displayName = 'avd-opsbot'; clientId = $st.rwAppId }
        }
      }
    } | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $existingCfg -Encoding utf8

    Mock Invoke-AvdSmokeInitScript {
      $s = $global:AvdSmokeTest
      $clone = @{}
      foreach ($k in $Arguments.Keys) { $clone[$k] = $Arguments[$k] }
      $s.lifecycleCalls.Add([pscustomobject]@{ ScriptPath = $ScriptPath; Mode = [string]$Arguments['Mode']; Arguments = $clone })
      $global:LASTEXITCODE = 1
    }

    $null = & $script:smokeScript -Mode Lifecycle -AppPrefix 'avdlz-ci' -TenantId $st.tid -ConfigPath $existingCfg -Confirm:$false 6>&1
    $LASTEXITCODE | Should -Be 1
    @($st.lifecycleCalls | ForEach-Object Mode) | Should -Be @('Initialize')
  }

  It 'skips Remove and preserves + prints auto-generated temp ConfigPath when -SkipCleanup is set' {
    $st = $global:AvdSmokeTest
    $preservedCfg = $null
    try {
      Mock Invoke-AvdSmokeInitScript {
        $s = $global:AvdSmokeTest
        $clone = @{}
        foreach ($k in $Arguments.Keys) { $clone[$k] = $Arguments[$k] }
        $s.lifecycleCalls.Add([pscustomobject]@{ ScriptPath = $ScriptPath; Mode = [string]$Arguments['Mode']; Arguments = $clone })
        $cfg = $Arguments['ConfigPath']
        if ($cfg) { $s.observedTempConfigPaths.Add([string]$cfg) }
        if ($Arguments['Mode'] -eq 'Initialize' -and $cfg) {
          [ordered]@{
            schema  = 'avd-ops-graph-apps/v1'
            tenants = [ordered]@{ $s.tid = [ordered]@{ cloud = 'commercial'; rw = [ordered]@{ clientId = $s.rwAppId } } }
          } | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $cfg -Encoding utf8
        }
        $global:LASTEXITCODE = 0
      }

      $out = & $script:smokeScript -Mode Lifecycle -AppPrefix 'avdlz-ci' -TenantId $st.tid -SkipCleanup -Confirm:$false 6>&1
      $LASTEXITCODE | Should -Be 0 -Because ($out -join "`n")
      @($st.lifecycleCalls | ForEach-Object Mode) | Should -Be @('Initialize', 'Test')
      $preservedCfg = $st.observedTempConfigPaths[0]
      Test-Path -LiteralPath $preservedCfg | Should -BeTrue
      ($out -join "`n") | Should -Match ([regex]::Escape($preservedCfg))
    }
    finally {
      if ($preservedCfg -and (Test-Path -LiteralPath $preservedCfg)) {
        Remove-Item -LiteralPath $preservedCfg -Force -ErrorAction SilentlyContinue
      }
    }
  }

  It 'performs zero mutations under -Mode Lifecycle -WhatIf' {
    $st = $global:AvdSmokeTest
    Mock Invoke-AvdSmokeInitScript {
      $s = $global:AvdSmokeTest
      $s.lifecycleCalls.Add([pscustomobject]@{ ScriptPath = $ScriptPath; Mode = [string]$Arguments['Mode'] })
      $global:LASTEXITCODE = 0
    }

    $null = & $script:smokeScript -Mode Lifecycle -AppPrefix 'avdlz-ci' -TenantId $st.tid -WhatIf 6>&1
    $st.lifecycleCalls.Count | Should -Be 0
    Should -Invoke Invoke-AvdSmokeInitScript -Times 0 -Exactly
  }
}

Describe 'Test-AvdGraphSmoke.ps1 static AST and repo contract checks' {
  BeforeAll {
    $script:src = Get-Content -LiteralPath $script:smokeScript -Raw -Encoding utf8
    $tokens = $null
    $errors = $null
    $script:ast = [System.Management.Automation.Language.Parser]::ParseFile($script:smokeScript, [ref]$tokens, [ref]$errors)
    $script:parseErrors = $errors
  }

  It 'parses with zero PowerShell syntax errors and carries required header & ShouldProcess' {
    $script:parseErrors.Count | Should -Be 0
    $script:src | Should -Match '(?m)^#requires -Version 7\.2\b'
    $script:src | Should -Match 'Personal project, not for production use\. Provided as is, without warranty of any kind \(MIT License, see LICENSE\)\. Not affiliated with the author''s employer or with Microsoft\.'
    $script:src | Should -Match 'SupportsShouldProcess'
    $script:src | Should -Match '\$PSCmdlet\.ShouldProcess\('
  }

  It 'never pipes Connect-MgGraph to Out-Null (lesson 0007)' {
    $script:src | Should -Not -Match 'Connect-MgGraph[^\r\n]*\|\s*Out-Null'
    $pipelines = $script:ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.PipelineAst] }, $true)
    foreach ($p in $pipelines) {
      $cmds = @($p.PipelineElements | ForEach-Object { if ($_ -is [System.Management.Automation.Language.CommandAst]) { $_.GetCommandName() } })
      if ($cmds -contains 'Connect-MgGraph') {
        $cmds | Should -Not -Contain 'Out-Null'
      }
    }
  }

  It 'never reads from build/ or site/ (release archive boundary)' {
    $script:src | Should -Not -Match '(?i)(?:build|site)[\\/]'
    $script:src | Should -Not -Match '(?i)\.\.[/\\](?:build|site)\b'
  }
}
