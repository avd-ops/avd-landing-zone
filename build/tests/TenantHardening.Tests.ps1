# Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.
# Offline Pester acceptance and regression tests for Cross-Plane Microsoft Tenant & Control-Plane Hardening Sweep.
# Run: Invoke-Pester -Path ./build/tests/TenantHardening.Tests.ps1 -CI

BeforeAll {
  $script:root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
  Import-Module (Join-Path $script:root 'scripts/ops/AvdLandingZone.psm1') -Force
  Import-Module (Join-Path $script:root 'scripts/security/AvdTenantHardening.psm1') -Force

  $script:hardeningScript = Join-Path $script:root 'scripts/security/Invoke-AvdTenantHardening.ps1'
  $script:reportSchemaPath = Join-Path $script:root 'contracts/schemas/tenant-hardening-report.schema.json'
  $script:snapshotSchemaPath = Join-Path $script:root 'contracts/schemas/tenant-hardening-snapshot.schema.json'

  # Synthetic non-real test identifiers (never real tenant/user/sub IDs).
  $script:testTenantId = '11111111-1111-4111-8111-111111111111'
  $script:otherTenantId = '22222222-2222-4222-8222-222222222222'
  $script:testSubId = '33333333-3333-4333-8333-333333333333'
  $script:operatorOid = '44444444-4444-4444-8444-444444444444'
  $script:bgUser1 = '55555555-5555-4555-8555-555555555551'
  $script:bgUser2 = '55555555-5555-4555-8555-555555555552'
  $script:bgGroupId = '66666666-6666-4666-8666-666666666661'
  $script:reviewerGroupId = '77777777-7777-4777-8777-777777777771'
  $script:kerberosAppId = '88888888-8888-4888-8888-888888888881'
  $script:kerberosSpObjId = '88888888-8888-4888-8888-888888888882'
  $script:syncAppDomainGuid = '99999999-9999-4999-8999-999999999991'

  function script:New-MockMgContext {
    param(
      [string] $TenantId = $script:testTenantId,
      [string] $Environment = 'Global',
      [string] $AuthType = 'Delegated'
    )
    return [pscustomobject]@{
      TenantId    = $TenantId
      Environment = $Environment
      AuthType    = $AuthType
      Account     = 'operator@example.com'
    }
  }

  function script:New-MockAzContext {
    param(
      [string] $TenantId = $script:testTenantId,
      [string] $SubscriptionId = $script:testSubId,
      [string] $EnvironmentName = 'AzureCloud',
      [string] $AccountType = 'User'
    )
    return [pscustomobject]@{
      Environment  = [pscustomobject]@{ Name = $EnvironmentName }
      Tenant       = [pscustomobject]@{ Id = $TenantId }
      Subscription = [pscustomobject]@{ Id = $SubscriptionId }
      Account      = [pscustomobject]@{ Type = $AccountType; Id = 'operator@example.com' }
    }
  }

  function script:New-FullLicenseSkuList {
    return @(
      [pscustomobject]@{
        skuPartNumber    = 'ENTERPRISEPREMIUM'
        capabilityStatus = 'Enabled'
        prepaidUnits     = [pscustomobject]@{ enabled = 25; warning = 0 }
        servicePlans     = @(
          [pscustomobject]@{ servicePlanName = 'AAD_PREMIUM_P2'; provisioningStatus = 'Success' },
          [pscustomobject]@{ servicePlanName = 'INTUNE_A'; provisioningStatus = 'Success' },
          [pscustomobject]@{ servicePlanName = 'THREAT_INTELLIGENCE'; provisioningStatus = 'Success' },
          [pscustomobject]@{ servicePlanName = 'OFFICESUBSCRIPTION'; provisioningStatus = 'Success' },
          [pscustomobject]@{ servicePlanName = 'SHAREPOINTENTERPRISE'; provisioningStatus = 'Success' },
          [pscustomobject]@{ servicePlanName = 'TEAMS1'; provisioningStatus = 'Success' },
          [pscustomobject]@{ servicePlanName = 'M365_ADVANCED_AUDITING'; provisioningStatus = 'Success' },
          [pscustomobject]@{ servicePlanName = 'EXCHANGE_S_ENTERPRISE'; provisioningStatus = 'Success' }
        )
      },
      [pscustomobject]@{
        skuPartNumber    = 'CPC_E_2C_8GB_128GB'
        capabilityStatus = 'Enabled'
        prepaidUnits     = [pscustomobject]@{ enabled = 10; warning = 0 }
        servicePlans     = @()
      }
    )
  }

  function script:New-StatefulMockBackend {
    param(
      [switch] $Compliant,
      [string] $Cloud = 'commercial'
    )
    $calls = [System.Collections.Generic.List[object]]::new()
    $state = [ordered]@{
      nextId                = 100
      skus                  = New-FullLicenseSkuList
      me                    = [pscustomobject]@{ id = $script:operatorOid; userPrincipalName = 'operator@example.com' }
      users                 = @{
        $script:bgUser1     = [pscustomobject]@{ id = $script:bgUser1; accountEnabled = $true; userType = 'Member'; onPremisesSyncEnabled = $null }
        $script:bgUser2     = [pscustomobject]@{ id = $script:bgUser2; accountEnabled = $true; userType = 'Member'; onPremisesSyncEnabled = $false }
        $script:operatorOid = [pscustomobject]@{ id = $script:operatorOid; accountEnabled = $true; userType = 'Member'; onPremisesSyncEnabled = $false }
      }
      directoryRoles        = @(
        [pscustomobject]@{
          id             = 'role-ga'
          roleTemplateId = '62e90394-69f5-4237-9190-012177145e10'
          displayName    = 'Global Administrator'
          members        = @(
            [pscustomobject]@{ id = $script:bgUser1; '@odata.type' = '#microsoft.graph.user' },
            [pscustomobject]@{ id = $script:bgUser2; '@odata.type' = '#microsoft.graph.user' }
          )
        }
      )
      authorizationPolicy   = [pscustomobject]@{
        id                                        = 'authorizationPolicy'
        allowEmailVerifiedUsersToJoinOrganization = (-not $Compliant)
        allowedToSignUpEmailBasedSubscriptions    = (-not $Compliant)
        allowInvitesFrom                          = $(if ($Compliant) { 'adminsAndGuestInviters' } else { 'everyone' })
        blockMsolPowerShell                       = [bool]$Compliant
        guestUserRoleId                           = $(if ($Compliant) { '2af84b1e-32c8-42b7-82bc-daa82404023b' } else { 'a0b1b346-4d3e-4e8b-98f8-753987be4970' })
        allowUserConsentForRiskyApps              = (-not $Compliant)
        defaultUserRolePermissions                = [pscustomobject]@{
          allowedToCreateApps                      = (-not $Compliant)
          allowedToCreateSecurityGroups            = (-not $Compliant)
          allowedToCreateTenants                   = (-not $Compliant)
          allowedToReadBitlockerKeysForOwnedDevice = (-not $Compliant)
          allowedToReadOtherUsers                  = $true
          permissionGrantPoliciesAssigned          = $(if ($Compliant) { @() } else { @('ManagePermissionGrantsForSelf.microsoft-user-default-low') })
          customPreservedFlag                      = 'keep-me'
        }
      }
      adminConsentPolicy    = [pscustomobject]@{
        '@odata.context'      = 'https://graph.microsoft.com/v1.0/$metadata#policies/adminConsentRequestPolicy/$entity'
        isEnabled             = [bool]$Compliant
        notifyReviewers       = [bool]$Compliant
        remindersEnabled      = [bool]$Compliant
        requestDurationInDays = 30
        version               = 2
        reviewers             = $(if ($Compliant) { @([pscustomobject]@{ query = "/groups/$($script:reviewerGroupId)/transitiveMembers"; queryType = 'MicrosoftGraph' }) } else { @() })
      }
      authMethodsPolicy     = [pscustomobject]@{
        policyMigrationState             = $(if ($Compliant) { 'migrationComplete' } else { 'premigration' })
        authenticationMethodConfigurations = @(
          [pscustomobject]@{
            id             = 'MicrosoftAuthenticator'
            '@odata.type'  = '#microsoft.graph.microsoftAuthenticatorAuthenticationMethodConfiguration'
            state          = $(if ($Compliant) { 'enabled' } else { 'disabled' })
            includeTargets = @([pscustomobject]@{ id = 'group-target-1'; targetType = 'group' })
          },
          [pscustomobject]@{
            id             = 'Fido2'
            '@odata.type'  = '#microsoft.graph.fido2AuthenticationMethodConfiguration'
            state          = $(if ($Compliant) { 'enabled' } else { 'disabled' })
            includeTargets = @([pscustomobject]@{ id = 'all_users'; targetType = 'group' })
          },
          [pscustomobject]@{
            id             = 'TemporaryAccessPass'
            '@odata.type'  = '#microsoft.graph.temporaryAccessPassAuthenticationMethodConfiguration'
            state          = $(if ($Compliant) { 'enabled' } else { 'disabled' })
            includeTargets = @()
          },
          [pscustomobject]@{
            id    = 'Sms'
            state = $(if ($Compliant) { 'disabled' } else { 'enabled' })
          }
        )
      }
      securityDefaults      = [pscustomobject]@{ isEnabled = (-not $Compliant) }
      caPolicies            = @()
      intuneSettings        = [pscustomobject]@{ secureByDefault = [bool]$Compliant }
      managedDevices        = @(
        [pscustomobject]@{ id = 'dev-1'; complianceState = 'compliant'; lastSyncDateTime = '2026-12-29T00:00:00Z' }
      )
      enrollmentConfigs     = @(
        [pscustomobject]@{
          id            = 'defaultPlatformRestrictions'
          '@odata.type' = '#microsoft.graph.deviceEnrollmentPlatformRestrictionsConfiguration'
          displayName   = 'All users and all devices'
          priority      = 0
          windowsRestriction        = [pscustomobject]@{ platformBlocked = $false; personalDeviceEnrollmentBlocked = [bool]$Compliant }
          windowsHomeSkuRestriction = [pscustomobject]@{ platformBlocked = [bool]$Compliant }
        },
        [pscustomobject]@{
          id            = 'defaultLimit'
          '@odata.type' = '#microsoft.graph.deviceEnrollmentLimitConfiguration'
          displayName   = 'All users'
          priority      = 0
          limit         = 15
        },
        [pscustomobject]@{
          id            = 'custom-enroll-1'
          '@odata.type' = '#microsoft.graph.deviceEnrollmentLimitConfiguration'
          displayName   = 'Existing Custom Limit'
          priority      = 1
          limit         = 10
          assignments   = @([pscustomobject]@{ target = [pscustomobject]@{ '@odata.type' = '#microsoft.graph.allLicensedUsersAssignmentTarget' } })
        }
      )
      assignmentFilters     = @()
      compliancePolicies    = @()
      win365Provisioning    = @(
        [pscustomobject]@{
          id                     = 'w365-pp-1'
          enableSingleSignOn     = [bool]$Compliant
          domainJoinConfigurations = @([pscustomobject]@{ domainJoinType = 'hybridAzureADJoin'; onPremisesConnectionId = 'anc-1' })
          microsoftManagedDesktop = [pscustomobject]@{ managedType = 'notManaged'; profile = '' }
        }
      )
      win365UserSettings    = @(
        [pscustomobject]@{
          id                  = 'w365-us-1'
          localAdminEnabled   = (-not $Compliant)
          restorePointSetting = [pscustomobject]@{ frequencyType = $(if ($Compliant) { 'fourHours' } else { 'invalidFreq' }) }
        }
      )
      sharePointSettings    = [pscustomobject]@{
        sharingCapability                               = $(if ($Compliant) { 'existingExternalUserSharingOnly' } else { 'externalUserAndGuestSharing' })
        isRequireAcceptingUserToMatchInvitedUserEnabled = [bool]$Compliant
        excludedFileExtensionsForSyncApp                = $(if ($Compliant) { @('pst', 'ost') } else { @('.zip') })
        isResharingByExternalUsersEnabled               = (-not $Compliant)
        isUnmanagedSyncAppForTenantRestricted           = [bool]$Compliant
        allowedDomainGuidsForSyncApp                    = $(if ($Compliant) { @($script:syncAppDomainGuid) } else { @() })
        isFileActivityNotificationEnabled               = [bool]$Compliant
        isLegacyAuthProtocolsEnabled                    = (-not $Compliant)
        idleSessionSignOut                              = [pscustomobject]@{
          isEnabled               = [bool]$Compliant
          warnAfterInSeconds      = $(if ($Compliant) { 2700 } else { 3600 })
          signOutAfterInSeconds   = $(if ($Compliant) { 3600 } else { 7200 })
        }
      }
      exoAuditConfig        = [pscustomobject]@{ UnifiedAuditLogIngestionEnabled = [bool]$Compliant }
      exoOrgConfig          = [pscustomobject]@{ IsDehydrated = $false; OAuth2ClientProfileEnabled = [bool]$Compliant }
      exoTransportConfig    = [pscustomobject]@{ SmtpClientAuthenticationDisabled = [bool]$Compliant }
      exoRemoteDomains      = @([pscustomobject]@{ Name = 'Default'; AutoForwardEnabled = (-not $Compliant) })
      exoOutboundSpam       = @(
        [pscustomobject]@{ Name = 'Default'; AutoForwardingMode = $(if ($Compliant) { 'Off' } else { 'Automatic' }); RecommendedPolicyType = $null; ManagedByPreset = $false },
        [pscustomobject]@{ Name = 'Standard Preset Security Policy'; AutoForwardingMode = 'Off'; RecommendedPolicyType = 'Standard'; ManagedByPreset = $true }
      )
      exoDkimConfigs        = @([pscustomobject]@{ Domain = 'fabricam-test.example'; Enabled = [bool]$Compliant })
      exoAntiPhish          = @(
        [pscustomobject]@{ Name = 'Office365 AntiPhish Default'; EnableSpoofIntelligence = [bool]$Compliant; HonorDmarcPolicy = [bool]$Compliant; EnableMailboxIntelligenceProtection = [bool]$Compliant; RecommendedPolicyType = $null; ManagedByPreset = $false },
        [pscustomobject]@{ Name = 'Strict Preset Security Policy'; EnableSpoofIntelligence = $false; HonorDmarcPolicy = $false; EnableMailboxIntelligenceProtection = $false; RecommendedPolicyType = 'Strict'; ManagedByPreset = $true }
      )
      teamsFederation       = [pscustomobject]@{
        AllowTeamsConsumer             = (-not $Compliant)
        AllowTeamsConsumerInbound      = (-not $Compliant)
        ExternalAccessWithTrialTenants = $(if ($Compliant) { 'Blocked' } else { 'Allowed' })
        AllowAllKnownDomains           = $true
        AllowedDomains                 = [pscustomobject]@{ AllowedDomain = @() }
        AllowedDomainsAsAList          = $null
      }
      teamsMeetingPolicy    = [pscustomobject]@{
        AllowAnonymousUsersToJoinMeeting         = (-not $Compliant)
        AllowExternalParticipantGiveRequestControl = (-not $Compliant)
      }
    }

    $graphInvoker = {
      param($Method, $Uri, $Body)
      $calls.Add([pscustomobject]@{ Plane = 'graph'; Method = $Method; Uri = $Uri; Body = $Body })
      if ($Method -eq 'GET') {
        switch -Regex ($Uri) {
          '^/?v1\.0/me' { return $state.me }
          '^/?v1\.0/subscribedSkus' { return [pscustomobject]@{ value = $state.skus } }
          '^/?v1\.0/users/([^/?]+)' {
            $uid = $Matches[1]
            return $state.users[$uid]
          }
          '^/?v1\.0/directoryRoles$' { return [pscustomobject]@{ value = $state.directoryRoles } }
          '^/?v1\.0/servicePrincipals' {
            if ($Uri -match [regex]::Escape($script:kerberosAppId)) {
              return [pscustomobject]@{ value = @([pscustomobject]@{ id = $script:kerberosSpObjId; appId = $script:kerberosAppId }) }
            }
            return [pscustomobject]@{ value = @() }
          }
          '^/?v1\.0/policies/authorizationPolicy' { return $state.authorizationPolicy }
          '^/?v1\.0/policies/adminConsentRequestPolicy' { return $state.adminConsentPolicy }
          '^/?v1\.0/policies/authenticationMethodsPolicy/authenticationMethodConfigurations/([^/?]+)$' {
            $mid = $Matches[1]
            return ($state.authMethodsPolicy.authenticationMethodConfigurations | Where-Object { $_.id -eq $mid } | Select-Object -First 1)
          }
          '^/?v1\.0/policies/authenticationMethodsPolicy$' { return $state.authMethodsPolicy }
          '^/?v1\.0/policies/identitySecurityDefaultsEnforcementPolicy' { return $state.securityDefaults }
          '^/?v1\.0/identity/conditionalAccess/policies/([^/?]+)$' {
            $caPolId = $Matches[1]
            return ($state.caPolicies | Where-Object { $_.id -eq $caPolId } | Select-Object -First 1)
          }
          '^/?v1\.0/identity/conditionalAccess/policies' { return [pscustomobject]@{ value = $state.caPolicies } }
          '^/?v1\.0/deviceManagement/settings' { return $state.intuneSettings }
          '^/?v1\.0/deviceManagement/managedDevices' { return [pscustomobject]@{ value = $state.managedDevices } }
          '^/?(v1\.0|beta)/deviceManagement/deviceEnrollmentConfigurations/([^/?]+)$' {
            $eid = $Matches[2]
            return ($state.enrollmentConfigs | Where-Object { $_.id -eq $eid } | Select-Object -First 1)
          }
          '^/?(v1\.0|beta)/deviceManagement/deviceEnrollmentConfigurations' { return [pscustomobject]@{ value = $state.enrollmentConfigs } }
          '^/?beta/deviceManagement/assignmentFilters' { return [pscustomobject]@{ value = $state.assignmentFilters } }
          '^/?beta/deviceManagement/configurationPolicies' { return [pscustomobject]@{ value = @() } }
          '^/?beta/deviceManagement/intents' { return [pscustomobject]@{ value = @() } }
          '^/?v1\.0/deviceManagement/deviceCompliancePolicies' { return [pscustomobject]@{ value = $state.compliancePolicies } }
          '^/?v1\.0/deviceManagement/virtualEndpoint/provisioningPolicies/([^/?]+)$' {
            $ppid = $Matches[1]
            return ($state.win365Provisioning | Where-Object { $_.id -eq $ppid } | Select-Object -First 1)
          }
          '^/?v1\.0/deviceManagement/virtualEndpoint/provisioningPolicies' { return [pscustomobject]@{ value = $state.win365Provisioning } }
          '^/?v1\.0/deviceManagement/virtualEndpoint/userSettings/([^/?]+)$' {
            $usid = $Matches[1]
            return ($state.win365UserSettings | Where-Object { $_.id -eq $usid } | Select-Object -First 1)
          }
          '^/?v1\.0/deviceManagement/virtualEndpoint/userSettings' { return [pscustomobject]@{ value = $state.win365UserSettings } }
          '^/?v1\.0/deviceManagement/virtualEndpoint/onPremisesConnections' { return [pscustomobject]@{ value = @() } }
          '^/?v1\.0/admin/sharepoint/settings' { return $state.sharePointSettings }
          '^/?beta/admin/microsoft365Apps/installationOptions' { return [pscustomobject]@{ updateChannel = 'MonthlyEnterprise' } }
          '^/?v1\.0/domains' { return [pscustomobject]@{ value = @([pscustomobject]@{ id = 'fabricam-test.example'; isVerified = $true }) } }
          '^/?v1\.0/roleManagement/directory/roleEligibilitySchedules' { return [pscustomobject]@{ value = @() } }
          default { return [pscustomobject]@{ value = @() } }
        }
      }
      elseif ($Method -eq 'PATCH') {
        if ($Uri -match '^/?v1\.0/policies/authorizationPolicy') {
          $cur = $state.authorizationPolicy
          foreach ($k in $Body.Keys) {
            if ($k -eq 'defaultUserRolePermissions') {
              foreach ($dk in $Body[$k].Keys) {
                $cur.defaultUserRolePermissions | Add-Member -NotePropertyName $dk -NotePropertyValue $Body[$k][$dk] -Force
              }
            }
            else {
              $cur | Add-Member -NotePropertyName $k -NotePropertyValue $Body[$k] -Force
            }
          }
          return $cur
        }
        if ($Uri -match '^/?v1\.0/policies/authenticationMethodsPolicy/authenticationMethodConfigurations/([^/?]+)') {
          $mid = $Matches[1]
          $cfg = $state.authMethodsPolicy.authenticationMethodConfigurations | Where-Object { $_.id -eq $mid } | Select-Object -First 1
          if ($cfg) { $cfg.state = $Body.state }
          return $cfg
        }
        if ($Uri -match '^/?v1\.0/deviceManagement$') {
          $state.intuneSettings.secureByDefault = [bool]$Body.settings.secureByDefault
          return $state.intuneSettings
        }
        if ($Uri -match '^/?(v1\.0|beta)/deviceManagement/deviceEnrollmentConfigurations/([^/?]+)$') {
          $eid = $Matches[2]
          $ec = $state.enrollmentConfigs | Where-Object { $_.id -eq $eid } | Select-Object -First 1
          return $ec
        }
        if ($Uri -match '^/?v1\.0/deviceManagement/virtualEndpoint/provisioningPolicies/([^/?]+)$') {
          $ppid = $Matches[1]
          $pp = $state.win365Provisioning | Where-Object { $_.id -eq $ppid } | Select-Object -First 1
          if ($pp) { $pp.enableSingleSignOn = $Body.enableSingleSignOn }
          return $pp
        }
        if ($Uri -match '^/?v1\.0/deviceManagement/virtualEndpoint/userSettings/([^/?]+)$') {
          $usid = $Matches[1]
          $us = $state.win365UserSettings | Where-Object { $_.id -eq $usid } | Select-Object -First 1
          if ($us) {
            $us.localAdminEnabled = $Body.localAdminEnabled
            $us.restorePointSetting = [pscustomobject]$Body.restorePointSetting
          }
          return $us
        }
        if ($Uri -match '^/?v1\.0/admin/sharepoint/settings') {
          foreach ($k in $Body.Keys) {
            $val = if ($Body[$k] -is [System.Collections.IDictionary]) { [pscustomobject]$Body[$k] } else { $Body[$k] }
            $state.sharePointSettings | Add-Member -NotePropertyName $k -NotePropertyValue $val -Force
          }
          return $state.sharePointSettings
        }
        return $Body
      }
      elseif ($Method -eq 'PUT') {
        if ($Uri -match '^/?v1\.0/policies/adminConsentRequestPolicy') {
          $obj = [pscustomobject]$Body
          $state.adminConsentPolicy = $obj
          return $obj
        }
        return $Body
      }
      elseif ($Method -eq 'POST') {
        $newId = "created-$($state.nextId)"
        $state.nextId++
        if ($Uri -match '^/?v1\.0/identity/conditionalAccess/policies$') {
          $created = $Body | ConvertTo-Json -Depth 20 | ConvertFrom-Json -Depth 20
          $created | Add-Member -NotePropertyName 'id' -NotePropertyValue $newId -Force
          $state.caPolicies += $created
          return $created
        }
        if ($Uri -match '^/?(v1\.0|beta)/deviceManagement/deviceEnrollmentConfigurations$') {
          $created = $Body | ConvertTo-Json -Depth 20 | ConvertFrom-Json -Depth 20
          $created | Add-Member -NotePropertyName 'id' -NotePropertyValue $newId -Force
          if (-not $created.PSObject.Properties['priority']) {
            $created | Add-Member -NotePropertyName 'priority' -NotePropertyValue $state.enrollmentConfigs.Count -Force
          }
          if ($created.'@odata.type' -eq '#microsoft.graph.deviceEnrollmentPlatformRestrictionConfiguration' -and $created.platformRestriction -and $created.platformRestriction.platformBlocked -eq $true) {
            $created.platformRestriction.personalDeviceEnrollmentBlocked = $false
          }
          $state.enrollmentConfigs += $created
          return $created
        }
        if ($Uri -match '^/?beta/deviceManagement/assignmentFilters$') {
          $created = [pscustomobject]$Body
          $created | Add-Member -NotePropertyName 'id' -NotePropertyValue $newId -Force
          $state.assignmentFilters += $created
          return $created
        }
        if ($Uri -match '^/?v1\.0/deviceManagement/deviceCompliancePolicies$') {
          $created = $Body | ConvertTo-Json -Depth 20 | ConvertFrom-Json -Depth 20
          $created | Add-Member -NotePropertyName 'id' -NotePropertyValue $newId -Force
          $state.compliancePolicies += $created
          return $created
        }
        return [pscustomobject]@{ id = $newId }
      }
      elseif ($Method -eq 'DELETE') {
        $state.caPolicies = @($state.caPolicies | Where-Object { $Uri -notmatch [regex]::Escape($_.id) })
        $state.enrollmentConfigs = @($state.enrollmentConfigs | Where-Object { $Uri -notmatch [regex]::Escape($_.id) })
        $state.assignmentFilters = @($state.assignmentFilters | Where-Object { $Uri -notmatch [regex]::Escape($_.id) })
        $state.compliancePolicies = @($state.compliancePolicies | Where-Object { $Uri -notmatch [regex]::Escape($_.id) })
        return $null
      }
    }

    $armInvoker = {
      param($Method, $Path, $Body)
      $calls.Add([pscustomobject]@{ Plane = 'arm'; Method = $Method; Path = $Path; Body = $Body })
      switch -Regex ($Path) {
        'roleAssignments' { return [pscustomobject]@{ value = @() } }
        'pricings' { return [pscustomobject]@{ value = @([pscustomobject]@{ name = 'VirtualMachines'; properties = [pscustomobject]@{ pricingTier = 'Standard'; subPlan = 'P2'; extensions = @() } }) } }
        'policyAssignments' {
          return [pscustomobject]@{
            value = @(
              [pscustomobject]@{ properties = [pscustomobject]@{ policyDefinitionId = '/providers/Microsoft.Authorization/policySetDefinitions/1f3afdf9-d0c9-4c3d-847f-89da613e70a8' } },
              [pscustomobject]@{ properties = [pscustomobject]@{ policyDefinitionId = '/providers/Microsoft.Authorization/policySetDefinitions/d5264498-16f4-418a-b659-fa7ef418175f' } },
              [pscustomobject]@{ properties = [pscustomobject]@{ policyDefinitionId = '/providers/Microsoft.Authorization/policySetDefinitions/179d1daa-458f-4e47-8086-2a68d0d6c38f' } }
            )
          }
        }
        'policyStates/latest/summarize' { return [pscustomobject]@{ value = @([pscustomobject]@{ results = [pscustomobject]@{ nonCompliantResources = 0 } }) } }
        'diagnosticSettings' {
          return [pscustomobject]@{
            value = @([pscustomobject]@{ name = 'actlog'; properties = [pscustomobject]@{ logs = @([pscustomobject]@{ categoryGroup = 'allLogs'; enabled = $true; retentionPolicy = [pscustomobject]@{ enabled = $true; days = 365 } }) } })
          }
        }
        'storageAccounts' { return [pscustomobject]@{ value = @() } }
        'vaults' { return [pscustomobject]@{ value = @() } }
        'budgets' { return [pscustomobject]@{ value = @([pscustomobject]@{ name = 'monthly' }) } }
        'locks' { return [pscustomobject]@{ value = @([pscustomobject]@{ name = 'sub-lock' }) } }
        default { return [pscustomobject]@{ value = @() } }
      }
    }

    $exoEnvName = if ($Cloud -eq 'usgov') { 'O365USGovGCCHigh' } else { 'O365Default' }
    $exoUri = if ($Cloud -eq 'usgov') { 'https://outlook.office365.us/powershell-liveid/' } else { 'https://outlook.office365.com/powershell-liveid/' }
    $exoInvoker = {
      param($Command, $Parameters)
      $calls.Add([pscustomobject]@{ Plane = 'exo'; Command = $Command; Parameters = $Parameters })
      switch ($Command) {
        'Get-ConnectionInformation' { return @([pscustomobject]@{ ExchangeEnvironmentName = $exoEnvName; ConnectionUri = $exoUri; TenantId = $script:testTenantId }) }
        'Get-AdminAuditLogConfig' { return $state.exoAuditConfig }
        'Get-OrganizationConfig' { return $state.exoOrgConfig }
        'Get-TransportConfig' { return $state.exoTransportConfig }
        'Get-RemoteDomain' { return $state.exoRemoteDomains }
        'Get-HostedOutboundSpamFilterPolicy' { return $state.exoOutboundSpam }
        'Get-DkimSigningConfig' { return $state.exoDkimConfigs }
        'Get-AntiPhishPolicy' { return $state.exoAntiPhish }
        'Set-AdminAuditLogConfig' { $state.exoAuditConfig.UnifiedAuditLogIngestionEnabled = $Parameters.UnifiedAuditLogIngestionEnabled; return $null }
        'Set-OrganizationConfig' { $state.exoOrgConfig.OAuth2ClientProfileEnabled = $Parameters.OAuth2ClientProfileEnabled; return $null }
        'Set-TransportConfig' { $state.exoTransportConfig.SmtpClientAuthenticationDisabled = $Parameters.SmtpClientAuthenticationDisabled; return $null }
        'Set-RemoteDomain' {
          $rd = $state.exoRemoteDomains | Where-Object { $_.Name -eq $Parameters.Identity } | Select-Object -First 1
          if ($rd) { $rd.AutoForwardEnabled = $Parameters.AutoForwardEnabled }
          return $null
        }
        'Set-HostedOutboundSpamFilterPolicy' {
          $osp = $state.exoOutboundSpam | Where-Object { $_.Name -eq $Parameters.Identity } | Select-Object -First 1
          if ($osp) { $osp.AutoForwardingMode = $Parameters.AutoForwardingMode }
          return $null
        }
        'Set-AntiPhishPolicy' {
          $ap = $state.exoAntiPhish | Where-Object { $_.Name -eq $Parameters.Identity } | Select-Object -First 1
          if ($ap) {
            if ($Parameters.ContainsKey('EnableSpoofIntelligence')) { $ap.EnableSpoofIntelligence = $Parameters.EnableSpoofIntelligence }
            if ($Parameters.ContainsKey('HonorDmarcPolicy')) { $ap.HonorDmarcPolicy = $Parameters.HonorDmarcPolicy }
            if ($Parameters.ContainsKey('EnableMailboxIntelligenceProtection')) { $ap.EnableMailboxIntelligenceProtection = $Parameters.EnableMailboxIntelligenceProtection }
          }
          return $null
        }
        default { return $null }
      }
    }

    $teamsEnvName = if ($Cloud -eq 'usgov') { 'TeamsGCCH' } else { '' }
    $teamsInvoker = {
      param($Command, $Parameters)
      $calls.Add([pscustomobject]@{ Plane = 'teams'; Command = $Command; Parameters = $Parameters })
      switch ($Command) {
        'Get-CsTenant' { return [pscustomobject]@{ TenantId = $script:testTenantId; TeamsEnvironmentName = $teamsEnvName } }
        'Get-CsTenantFederationConfiguration' { return $state.teamsFederation }
        'Get-CsTeamsMeetingPolicy' { return $state.teamsMeetingPolicy }
        'Set-CsTenantFederationConfiguration' {
          foreach ($k in $Parameters.Keys) {
            $state.teamsFederation | Add-Member -NotePropertyName $k -NotePropertyValue $Parameters[$k] -Force
          }
          return $null
        }
        'Set-CsTeamsMeetingPolicy' {
          foreach ($k in $Parameters.Keys) {
            if ($k -ne 'Identity') {
              $state.teamsMeetingPolicy | Add-Member -NotePropertyName $k -NotePropertyValue $Parameters[$k] -Force
            }
          }
          return $null
        }
        default { return $null }
      }
    }

    $spfHost = if ($Cloud -eq 'usgov') { 'spf.protection.office365.us' } else { 'spf.protection.outlook.com' }
    $dnsInvoker = {
      param($Name, $RecordType)
      $calls.Add([pscustomobject]@{ Plane = 'dns'; Name = $Name; RecordType = $RecordType })
      if ($Name -like '_dmarc.*') { return @('v=DMARC1; p=reject; rua=mailto:dmarc@fabricam-test.example') }
      return @("v=spf1 include:$spfHost -all")
    }

    return [pscustomobject]@{
      State        = $state
      Calls        = $calls
      GraphInvoker = $graphInvoker.GetNewClosure()
      ArmInvoker   = $armInvoker.GetNewClosure()
      ExoInvoker   = $exoInvoker.GetNewClosure()
      TeamsInvoker = $teamsInvoker.GetNewClosure()
      DnsInvoker   = $dnsInvoker.GetNewClosure()
    }
  }

  function script:Assert-MatchesJsonSchema {
    param(
      [Parameter(Mandatory)][string] $JsonPath,
      [Parameter(Mandatory)][string] $SchemaPath
    )
    $code = "import json, sys; from jsonschema import Draft202012Validator; schema = json.load(open(sys.argv[1], encoding='utf-8')); data = json.load(open(sys.argv[2], encoding='utf-8')); Draft202012Validator(schema).validate(data)"
    $py = Get-Command py -ErrorAction SilentlyContinue
    if ($py) {
      $out = & $py.Source -3 -c $code $SchemaPath $JsonPath 2>&1
    }
    else {
      $py3 = Get-Command python3 -ErrorAction SilentlyContinue
      if (-not $py3) { $py3 = Get-Command python -ErrorAction SilentlyContinue }
      if (-not $py3) { return }
      $out = & $py3.Source -c $code $SchemaPath $JsonPath 2>&1
    }
    $LASTEXITCODE | Should -Be 0 -Because "Schema validation failed for '$JsonPath': $out"
  }
}

# =====================================================================
# 1. Shared Plumbing: Resolve-AvdCloudEnvironment & Invoke-AvdGraph
# =====================================================================
Describe 'Shared Plumbing Extensions (AvdLandingZone.psm1)' {
  It 'adds M365 endpoint and SPF metadata on Resolve-AvdCloudEnvironment for commercial and usgov' {
    $comm = Resolve-AvdCloudEnvironment -Cloud 'commercial'
    $comm.AzEnvironment | Should -Be 'AzureCloud'
    $comm.MgEnvironment | Should -Be 'Global'
    $comm.M365.ExchangeEnvironmentName | Should -Be 'O365Default'
    $comm.M365.TeamsAdminEnvironment | Should -BeNullOrEmpty
    $comm.M365.SpfInclude | Should -Be 'spf.protection.outlook.com'

    $gov = Resolve-AvdCloudEnvironment -Cloud 'usgov'
    $gov.AzEnvironment | Should -Be 'AzureUSGovernment'
    $gov.MgEnvironment | Should -Be 'USGov'
    $gov.M365.ExchangeEnvironmentName | Should -Be 'O365USGovGCCHigh'
    $gov.M365.TeamsAdminEnvironment | Should -Be 'TeamsGCCH'
    $gov.M365.SpfInclude | Should -Be 'spf.protection.office365.us'
  }

  Context 'Invoke-AvdGraph PUT and existing GET pagination' {
    BeforeAll {
      function global:Invoke-MgGraphRequest { param($Method, $Uri, $Body, $ContentType, $OutputType) $null = $Method, $Uri, $Body, $ContentType, $OutputType }
    }
    AfterAll {
      Remove-Item function:global:Invoke-MgGraphRequest -ErrorAction SilentlyContinue
    }

    It 'supports PUT requests with JSON body while preserving GET pagination' {
      $seen = [System.Collections.Generic.List[object]]::new()
      Mock -ModuleName AvdLandingZone Invoke-MgGraphRequest {
        $seen.Add([pscustomobject]@{ Method = $Method; Uri = $Uri; ContentType = $ContentType; Body = $Body })
        if ($Method -eq 'PUT') { return [pscustomobject]@{ isEnabled = $true } }
        if ($Uri -eq 'v1.0/items') { return [pscustomobject]@{ value = @(@{ id = 1 }); '@odata.nextLink' = 'v1.0/items?page=2' } }
        return [pscustomobject]@{ value = @(@{ id = 2 }) }
      }

      $putRes = Invoke-AvdGraph -Uri 'v1.0/policies/adminConsentRequestPolicy' -Method 'PUT' -Body @{ isEnabled = $true }
      $putRes.isEnabled | Should -BeTrue
      ($seen | Where-Object Method -eq 'PUT').ContentType | Should -Be 'application/json'

      $getRes = @(Invoke-AvdGraph -Uri 'v1.0/items' -Method 'GET')
      $getRes.Count | Should -Be 2
    }
  }
}

# =====================================================================
# 2. Zero-Write Audit Mode Choke Point & 3. -WhatIf Support
# =====================================================================
Describe 'Zero-Write Audit Choke Point and -WhatIf Support' {
  It 'blocks mutating Graph verbs in audit/whatif but allows GET and directoryObjects/getByIds POST' {
    $invoker = { param($M, $U, $B) $null = $M, $U, $B; [pscustomobject]@{ ok = $true } }
    (Invoke-TenantHardeningGraph -Uri '/v1.0/me' -Method 'GET' -Mode 'audit' -GraphInvoker $invoker).ok | Should -BeTrue
    (Invoke-TenantHardeningGraph -Uri '/v1.0/directoryObjects/getByIds' -Method 'POST' -Body @{ ids = @($script:bgUser1) } -Mode 'audit' -GraphInvoker $invoker).ok | Should -BeTrue

    foreach ($verb in @('PATCH', 'PUT', 'DELETE')) {
      { Invoke-TenantHardeningGraph -Uri '/v1.0/policies/authorizationPolicy' -Method $verb -Body @{} -Mode 'audit' -GraphInvoker $invoker } | Should -Throw '*Audit-mode mutation blocked*'
      { Invoke-TenantHardeningGraph -Uri '/v1.0/policies/authorizationPolicy' -Method $verb -Body @{} -Mode 'whatif' -GraphInvoker $invoker } | Should -Throw '*Audit-mode mutation blocked*'
    }
    { Invoke-TenantHardeningGraph -Uri '/v1.0/identity/conditionalAccess/policies' -Method 'POST' -Body @{} -Mode 'audit' -GraphInvoker $invoker } | Should -Throw '*Audit-mode mutation blocked*'
  }

  It 'blocks mutating ARM verbs in audit/whatif but allows PolicyInsights summarize POST' {
    $invoker = { param($M, $P, $B) $null = $M, $P, $B; [pscustomobject]@{ value = @(); ok = $true } }
    (Invoke-TenantHardeningArm -Path "/subscriptions/$($script:testSubId)/providers/Microsoft.Authorization/roleAssignments" -Method 'GET' -Mode 'audit' -ArmInvoker $invoker).ok | Should -BeTrue
    (Invoke-TenantHardeningArm -Path "/subscriptions/$($script:testSubId)/providers/Microsoft.PolicyInsights/policyStates/latest/summarize?api-version=2019-10-01" -Method 'POST' -Body @{} -Mode 'audit' -ArmInvoker $invoker).ok | Should -BeTrue

    foreach ($verb in @('PATCH', 'PUT', 'DELETE')) {
      { Invoke-TenantHardeningArm -Path "/subscriptions/$($script:testSubId)/providers/Microsoft.Security/pricings/VirtualMachines" -Method $verb -Body @{} -Mode 'audit' -ArmInvoker $invoker } | Should -Throw '*Audit-mode mutation blocked*'
    }
    { Invoke-TenantHardeningArm -Path "/subscriptions/$($script:testSubId)/providers/Microsoft.Authorization/locks/l1" -Method 'POST' -Body @{} -Mode 'audit' -ArmInvoker $invoker } | Should -Throw '*Audit-mode mutation blocked*'
  }

  It 'blocks non-read EXO and Teams cmdlets in audit/whatif while allowing Get-* and Test-*' {
    $exoInv = { param($C, $P) $null = $P; [pscustomobject]@{ cmd = $C } }
    $teamsInv = { param($C, $P) $null = $P; [pscustomobject]@{ cmd = $C } }
    (Invoke-TenantHardeningExo -Command 'Get-TransportConfig' -Mode 'audit' -ExoInvoker $exoInv).cmd | Should -Be 'Get-TransportConfig'
    (Invoke-TenantHardeningTeams -Command 'Get-CsTenant' -Mode 'audit' -TeamsInvoker $teamsInv).cmd | Should -Be 'Get-CsTenant'

    foreach ($badExo in @('Set-TransportConfig', 'New-RemoteDomain', 'Remove-RemoteDomain', 'Enable-OrganizationCustomization', 'Disable-JournalRule')) {
      { Invoke-TenantHardeningExo -Command $badExo -Mode 'audit' -ExoInvoker $exoInv } | Should -Throw '*Audit-mode mutation blocked*'
    }
    foreach ($badTeams in @('Set-CsTenantFederationConfiguration', 'New-CsTeamsMeetingPolicy', 'Remove-CsTeamsMeetingPolicy')) {
      { Invoke-TenantHardeningTeams -Command $badTeams -Mode 'whatif' -TeamsInvoker $teamsInv } | Should -Throw '*Audit-mode mutation blocked*'
    }
  }

  Context 'End-to-end CLI audit and -WhatIf via Invoke-AvdTenantHardening.ps1' {
    BeforeAll {
      $tid = $script:testTenantId
      $sub = $script:testSubId
      Set-Item -Path function:global:Get-MgContext -Value ({
        [pscustomobject]@{ TenantId = $tid; Environment = 'Global'; AuthType = 'Delegated'; Account = 'operator@example.com' }
      }.GetNewClosure())
      Set-Item -Path function:global:Get-AzContext -Value ({
        [pscustomobject]@{
          Environment  = [pscustomobject]@{ Name = 'AzureCloud' }
          Tenant       = [pscustomobject]@{ Id = $tid }
          Subscription = [pscustomobject]@{ Id = $sub }
          Account      = [pscustomobject]@{ Type = 'User'; Id = 'operator@example.com' }
        }
      }.GetNewClosure())
    }
    AfterAll {
      Remove-Item function:global:Get-MgContext, function:global:Get-AzContext -ErrorAction SilentlyContinue
    }

    It 'executes zero mutating calls in default audit mode across all 4 domains while allowing AZURE-03 summarize POST' {
      $b = New-StatefulMockBackend
      $outDir = Join-Path $TestDrive 'cli-audit-out'
      $snapDir = Join-Path $TestDrive 'cli-audit-snap'

      $res = & $script:hardeningScript `
        -OutputDir $outDir -SnapshotPath $snapDir `
        -IncludeExoChecks -IncludeTeamsChecks -IncludeDnsChecks `
        -GraphInvoker $b.GraphInvoker -ArmInvoker $b.ArmInvoker -ExoInvoker $b.ExoInvoker -TeamsInvoker $b.TeamsInvoker -DnsInvoker $b.DnsInvoker

      $res.Mode | Should -Be 'audit'
      $res.ApplyResult | Should -BeNullOrEmpty
      @($b.Calls | Where-Object { $_.Plane -eq 'graph' -and $_.Method -ne 'GET' }).Count | Should -Be 0
      @($b.Calls | Where-Object { $_.Plane -eq 'arm' -and $_.Method -ne 'GET' -and $_.Path -notmatch 'policyStates/latest/summarize' }).Count | Should -Be 0
      @($b.Calls | Where-Object { $_.Plane -eq 'arm' -and $_.Method -eq 'POST' -and $_.Path -match 'policyStates/latest/summarize' }).Count | Should -Be 1
      @($b.Calls | Where-Object { $_.Plane -eq 'exo' -and $_.Command -notmatch '^(Get|Test)-' }).Count | Should -Be 0
      @($b.Calls | Where-Object { $_.Plane -eq 'teams' -and $_.Command -notmatch '^(Get|Test)-' }).Count | Should -Be 0
      Test-Path (Join-Path $outDir 'scorecard.json') | Should -BeTrue
      Assert-MatchesJsonSchema -JsonPath (Join-Path $outDir 'scorecard.json') -SchemaPath $script:reportSchemaPath
    }

    It 'supports -WhatIf with ConfirmImpact=High, marks Planned controls, and creates zero snapshot files' {
      $cmd = Get-Command $script:hardeningScript
      $cmd.Parameters.ContainsKey('WhatIf') | Should -BeTrue
      $cmd.Parameters.ContainsKey('Confirm') | Should -BeTrue

      $b = New-StatefulMockBackend
      $outDir = Join-Path $TestDrive 'cli-whatif-out'
      $snapDir = Join-Path $TestDrive 'cli-whatif-snap'

      $res = & $script:hardeningScript `
        -Apply -IncludeDisruptiveChanges -ExpectedTenantId $script:testTenantId `
        -AdminConsentReviewerGroupIds @($script:reviewerGroupId) `
        -BreakGlassUserIds @($script:bgUser1, $script:bgUser2) -ExcludedAvdKerberosAppIds @($script:kerberosAppId) `
        -OutputDir $outDir -SnapshotPath $snapDir -WhatIf `
        -GraphInvoker $b.GraphInvoker -ArmInvoker $b.ArmInvoker -ExoInvoker $b.ExoInvoker -TeamsInvoker $b.TeamsInvoker

      $res.Mode | Should -Be 'whatif'
      $res.ApplyResult.SnapshotPath | Should -BeNullOrEmpty
      Test-Path $snapDir | Should -BeFalse
      @($b.Calls | Where-Object { $_.Plane -eq 'graph' -and $_.Method -ne 'GET' }).Count | Should -Be 0
      ($res.Report.controls | Where-Object controlId -eq 'ENTRA-01').status | Should -Be 'Planned'
      ($res.Report.controls | Where-Object controlId -eq 'ENTRA-13').status | Should -Be 'Planned'
      ($res.Report.controls | Where-Object controlId -eq 'INTUNE-01').status | Should -Be 'Planned'
    }
  }
}

# =====================================================================
# 4. Per-Property Tier A vs Tier B Gating & Never Weakening Stronger
# =====================================================================
Describe 'Per-Property Tier A vs Tier B Gating and Stronger Preservation' {
  It 'applies only Tier A flags on -Apply without -IncludeDisruptiveChanges even when Tier B ControlIds are specified' {
    $b = New-StatefulMockBackend
    $preflight = Test-TenantHardeningPreflight -Domains @('entra', 'intune', 'm365') -Mode 'apply' -ExpectedTenantId $script:testTenantId -OutputDir (Join-Path $TestDrive 'tierA-out') -SnapshotPath (Join-Path $TestDrive 'tierA-snap') -MgContext (New-MockMgContext) -GraphInvoker $b.GraphInvoker
    $caps = Resolve-TenantLicenseCapabilities -GraphInvoker $b.GraphInvoker
    $base = Get-TenantHardeningBaseline
    $audit = Invoke-TenantHardeningAudit -Domains @('entra', 'intune', 'm365') -Preflight $preflight -Capabilities $caps -Baselines $base -IncludeExoChecks -IncludeTeamsChecks -GraphInvoker $b.GraphInvoker -ExoInvoker $b.ExoInvoker -TeamsInvoker $b.TeamsInvoker

    $null = Invoke-TenantHardeningApply -Domains @('entra', 'intune', 'm365') -ControlIds @('ENTRA-01', 'ENTRA-08', 'INTUNE-01', 'INTUNE-03', 'M365-01', 'M365-04', 'M365-05') -ExecutionId 'exec-tier-a' -Preflight $preflight -Capabilities $caps -Baselines $base -AuditResult $audit -IncludeExoChecks -IncludeTeamsChecks -GraphInvoker $b.GraphInvoker -ExoInvoker $b.ExoInvoker -TeamsInvoker $b.TeamsInvoker -Confirm:$false

    # ENTRA-08: Tier A flags patched; Tier B flags & ENTRA-01 untouched.
    $authzPatch = $b.Calls | Where-Object { $_.Plane -eq 'graph' -and $_.Method -eq 'PATCH' -and $_.Uri -eq '/v1.0/policies/authorizationPolicy' } | Select-Object -First 1
    $authzPatch | Should -Not -BeNullOrEmpty
    $authzPatch.Body['allowEmailVerifiedUsersToJoinOrganization'] | Should -BeFalse
    $authzPatch.Body['allowedToSignUpEmailBasedSubscriptions'] | Should -BeFalse
    $authzPatch.Body.Contains('allowInvitesFrom') | Should -BeFalse
    $authzPatch.Body.Contains('blockMsolPowerShell') | Should -BeFalse
    $b.State.authorizationPolicy.defaultUserRolePermissions.allowedToCreateApps | Should -BeTrue

    # INTUNE-01 (Tier B) untouched despite -ControlIds; INTUNE-03 (Tier A) created.
    @($b.Calls | Where-Object { $_.Plane -eq 'graph' -and $_.Uri -eq '/v1.0/deviceManagement' -and $_.Method -eq 'PATCH' }).Count | Should -Be 0
    @($b.Calls | Where-Object { $_.Plane -eq 'graph' -and $_.Uri -eq '/beta/deviceManagement/assignmentFilters' -and $_.Method -eq 'POST' }).Count | Should -BeGreaterThan 0

    # M365-01: Tier A only; M365-04: UnifiedAuditLogIngestionEnabled (Tier A) yes, OAuth2 (Tier B) no; M365-05 (Tier B) no.
    $spPatch = $b.Calls | Where-Object { $_.Plane -eq 'graph' -and $_.Uri -eq '/v1.0/admin/sharepoint/settings' -and $_.Method -eq 'PATCH' } | Select-Object -First 1
    $spPatch.Body['isRequireAcceptingUserToMatchInvitedUserEnabled'] | Should -BeTrue
    $spPatch.Body['excludedFileExtensionsForSyncApp'] | Should -Contain 'pst'
    $spPatch.Body['excludedFileExtensionsForSyncApp'] | Should -Contain 'ost'
    $spPatch.Body.Contains('sharingCapability') | Should -BeFalse
    $b.State.exoAuditConfig.UnifiedAuditLogIngestionEnabled | Should -BeTrue
    $b.State.exoOrgConfig.OAuth2ClientProfileEnabled | Should -BeFalse
    @($b.Calls | Where-Object { $_.Plane -eq 'teams' -and $_.Command -like 'Set-*' }).Count | Should -Be 0
  }

  It 'never weakens Stronger existing settings in ENTRA-08, INTUNE-02, M365-01, or M365-02' {
    $b = New-StatefulMockBackend
    $b.State.authorizationPolicy.allowInvitesFrom = 'none'
    $b.State.enrollmentConfigs[2].limit = 2
    $b.State.sharePointSettings.sharingCapability = 'disabled'
    $b.State.sharePointSettings.idleSessionSignOut = [pscustomobject]@{ isEnabled = $true; warnAfterInSeconds = 600; signOutAfterInSeconds = 900 }

    $preflight = Test-TenantHardeningPreflight -Domains @('entra', 'intune', 'm365') -Mode 'apply' -ExpectedTenantId $script:testTenantId -OutputDir (Join-Path $TestDrive 'str-out') -SnapshotPath (Join-Path $TestDrive 'str-snap') -MgContext (New-MockMgContext) -GraphInvoker $b.GraphInvoker
    $caps = Resolve-TenantLicenseCapabilities -GraphInvoker $b.GraphInvoker
    $base = Get-TenantHardeningBaseline
    $audit = Invoke-TenantHardeningAudit -Domains @('entra', 'intune', 'm365') -Posture 'standard' -Preflight $preflight -Capabilities $caps -Baselines $base -GraphInvoker $b.GraphInvoker

    ($audit.Controls | Where-Object controlId -eq 'M365-01').status | Should -Be 'Drift'
    ($audit.Controls | Where-Object controlId -eq 'M365-02').status | Should -Be 'Drift'

    $null = Invoke-TenantHardeningApply -Domains @('entra', 'intune', 'm365') -Posture 'standard' -IncludeDisruptiveChanges -ControlIds @('ENTRA-08', 'M365-01', 'M365-02') -ExecutionId 'exec-stronger' -Preflight $preflight -Capabilities $caps -Baselines $base -AuditResult $audit -GraphInvoker $b.GraphInvoker -Confirm:$false

    $b.State.authorizationPolicy.allowInvitesFrom | Should -Be 'none'
    $b.State.sharePointSettings.sharingCapability | Should -Be 'disabled'
    $b.State.sharePointSettings.idleSessionSignOut.warnAfterInSeconds | Should -Be 600
    $b.State.sharePointSettings.idleSessionSignOut.signOutAfterInSeconds | Should -Be 900

    # When all properties meet or exceed baseline, audit emits Stronger.
    $b2 = New-StatefulMockBackend -Compliant
    $b2.State.authorizationPolicy.allowInvitesFrom = 'none'
    $b2.State.enrollmentConfigs[2].limit = 2
    $b2.State.sharePointSettings.sharingCapability = 'disabled'
    $b2.State.sharePointSettings.idleSessionSignOut = [pscustomobject]@{ isEnabled = $true; warnAfterInSeconds = 600; signOutAfterInSeconds = 900 }
    $audit2 = Invoke-TenantHardeningAudit -Domains @('entra', 'intune', 'm365') -Posture 'standard' -Preflight $preflight -Capabilities $caps -Baselines $base -GraphInvoker $b2.GraphInvoker
    ($audit2.Controls | Where-Object controlId -eq 'ENTRA-08').status | Should -Be 'Stronger'
    ($audit2.Controls | Where-Object controlId -eq 'INTUNE-02').status | Should -Be 'Stronger'
    ($audit2.Controls | Where-Object controlId -eq 'M365-01').status | Should -Be 'Stronger'
    ($audit2.Controls | Where-Object controlId -eq 'M365-02').status | Should -Be 'Stronger'
  }
}

# =====================================================================
# 5. Fail-Closed Preflight Checks
# =====================================================================
Describe 'Fail-Closed Preflight and ENTRA-13 Break-Glass / Kerberos Gates' {
  It 'refuses unignored git paths and symlink/reparse points, allows gitignored out/, and warns on clouddrive' {
    { Resolve-TenantHardeningStatePath -Path (Join-Path $script:root 'scripts/security/not-ignored-out') } | Should -Throw '*inside unignored git repository path*'

    $ignoredOk = Resolve-TenantHardeningStatePath -Path (Join-Path $script:root 'out/test-safe-path')
    $ignoredOk.Path | Should -Match 'out[/\\]test-safe-path$'

    $realDir = Join-Path $TestDrive 'real-target'
    $linkPath = Join-Path $TestDrive 'link-target'
    New-Item -ItemType Directory -Path $realDir -Force | Out-Null
    $linkKind = if ($IsWindows) { 'Junction' } else { 'SymbolicLink' }
    New-Item -ItemType $linkKind -Path $linkPath -Target $realDir | Out-Null
    { Resolve-TenantHardeningStatePath -Path (Join-Path $linkPath 'sub') } | Should -Throw '*symlink or reparse point*'

    $cdPath = Join-Path $TestDrive 'clouddrive/hardening'
    $cdRes = Resolve-TenantHardeningStatePath -Path $cdPath -WarningAction SilentlyContinue
    ($cdRes.Warnings -join ' ') | Should -Match 'clouddrive'

    $csDefault = Resolve-TenantHardeningStatePath -IsCloudShell
    $csDefault.Path | Should -Match '\.avdlz-hardening$'
  }

  It 'refuses app-only Graph/Az identities and missing /v1.0/me OID' {
    $inv = { param($M, $U, $B) $null = $M, $U, $B; [pscustomobject]@{ id = $script:operatorOid } }
    { Test-TenantHardeningPreflight -Domains @('entra') -MgContext (New-MockMgContext -AuthType 'AppOnly') -GraphInvoker $inv } | Should -Throw '*App-only Microsoft Graph*'
    { Test-TenantHardeningPreflight -Domains @('entra', 'azure') -MgContext (New-MockMgContext) -AzContext (New-MockAzContext -AccountType 'ServicePrincipal') -GraphInvoker $inv } | Should -Throw '*service-principal*'
    { Test-TenantHardeningPreflight -Domains @('entra') -MgContext (New-MockMgContext) -GraphInvoker { param($M, $U, $B) $null = $M, $U, $B; $null } } | Should -Throw '*no user OID*'
  }

  It 'enforces cross-cloud, tenant parity, EXO IPPS rejection, Teams environment, and -ExpectedTenantId' {
    $b = New-StatefulMockBackend
    { Test-TenantHardeningPreflight -Cloud 'usgov' -Domains @('entra') -MgContext (New-MockMgContext -Environment 'Global') -GraphInvoker $b.GraphInvoker } | Should -Throw '*Cross-cloud mismatch*'
    { Test-TenantHardeningPreflight -Cloud 'usgov' -Domains @('entra', 'azure') -MgContext (New-MockMgContext -Environment 'USGov') -AzContext (New-MockAzContext -EnvironmentName 'AzureCloud') -GraphInvoker $b.GraphInvoker } | Should -Throw '*Cross-cloud mismatch*'
    { Test-TenantHardeningPreflight -Cloud 'commercial' -Domains @('entra', 'azure') -MgContext (New-MockMgContext) -AzContext (New-MockAzContext -TenantId $script:otherTenantId) -GraphInvoker $b.GraphInvoker } | Should -Throw '*Cross-tool tenant mismatch*'

    # -ExpectedTenantId mandatory for apply & rollback, and must match signed-in tenant.
    { Test-TenantHardeningPreflight -Domains @('entra') -Mode 'apply' -MgContext (New-MockMgContext) -GraphInvoker $b.GraphInvoker } | Should -Throw '*-ExpectedTenantId is required*'
    { Test-TenantHardeningPreflight -Domains @('entra') -Mode 'rollback' -MgContext (New-MockMgContext) -GraphInvoker $b.GraphInvoker } | Should -Throw '*-ExpectedTenantId is required*'
    { Test-TenantHardeningPreflight -Domains @('entra') -Mode 'apply' -ExpectedTenantId $script:otherTenantId -MgContext (New-MockMgContext) -GraphInvoker $b.GraphInvoker } | Should -Throw '*Tenant mismatch*'

    # EXO Connect-IPPSSession rejection & cloud mismatch.
    $ippsInv = { param($C, $P) $null = $C, $P; @([pscustomobject]@{ ExchangeEnvironmentName = 'O365Default'; ConnectionUri = 'https://ps.compliance.protection.outlook.com/powershell-liveid/'; TenantId = $script:testTenantId }) }
    { Test-TenantHardeningPreflight -Domains @('m365') -IncludeExoChecks -MgContext (New-MockMgContext) -GraphInvoker $b.GraphInvoker -ExoInvoker $ippsInv } | Should -Throw '*IPPS session*'

    $wrongExoEnv = { param($C, $P) $null = $C, $P; @([pscustomobject]@{ ExchangeEnvironmentName = 'O365Default'; ConnectionUri = 'https://outlook.office365.com/powershell-liveid/'; TenantId = $script:testTenantId }) }
    { Test-TenantHardeningPreflight -Cloud 'usgov' -Domains @('m365') -IncludeExoChecks -MgContext (New-MockMgContext -Environment 'USGov') -GraphInvoker $b.GraphInvoker -ExoInvoker $wrongExoEnv } | Should -Throw '*Cross-cloud mismatch*'

    # Teams Get-CsTenant cloud & tenant mismatch.
    $wrongTeams = { param($C, $P) $null = $C, $P; [pscustomobject]@{ TenantId = $script:testTenantId; TeamsEnvironmentName = 'TeamsGCCH' } }
    { Test-TenantHardeningPreflight -Cloud 'commercial' -Domains @('m365') -IncludeTeamsChecks -MgContext (New-MockMgContext) -GraphInvoker $b.GraphInvoker -TeamsInvoker $wrongTeams } | Should -Throw '*Cross-cloud mismatch*'
  }

  It 'enforces ENTRA-13 break-glass rules (cloud-only Member, distinct from /me, active GA, transitive group) and Kerberos appId vs SP object ID' {
    $b = New-StatefulMockBackend
    # Synced user + operator user should fail >= 2 check.
    $b.State.users['99990000-0000-4000-8000-000000000001'] = [pscustomobject]@{ id = '99990000-0000-4000-8000-000000000001'; accountEnabled = $true; userType = 'Member'; onPremisesSyncEnabled = $true }
    $b.State.directoryRoles[0].members += [pscustomobject]@{ id = $script:operatorOid; '@odata.type' = '#microsoft.graph.user' }

    { Test-Entra13ApplyPreflight -OperatorOid $script:operatorOid -BreakGlassUserIds @($script:bgUser1, $script:operatorOid, '99990000-0000-4000-8000-000000000001') -NoEntraKerberosShares -GraphInvoker $b.GraphInvoker } | Should -Throw '*>= 2 enabled, cloud-only Member*'

    # Missing Kerberos parameter fails; passing SP object ID instead of appId fails.
    { Test-Entra13ApplyPreflight -OperatorOid $script:operatorOid -BreakGlassUserIds @($script:bgUser1, $script:bgUser2) -GraphInvoker $b.GraphInvoker } | Should -Throw '*ExcludedAvdKerberosAppIds*'

    $spObjIdLocal = $script:kerberosSpObjId
    $appIdLocal = $script:kerberosAppId
    $innerGraph = $b.GraphInvoker
    $spFailInv = {
      param($M, $U, $B)
      if ($U -match [regex]::Escape("appId eq '$spObjIdLocal'")) { return [pscustomobject]@{ value = @() } }
      if ($U -match [regex]::Escape("id eq '$spObjIdLocal'")) { return [pscustomobject]@{ value = @([pscustomobject]@{ id = $spObjIdLocal; appId = $appIdLocal }) } }
      return (& $innerGraph $M $U $B)
    }.GetNewClosure()
    { Test-Entra13ApplyPreflight -OperatorOid $script:operatorOid -BreakGlassUserIds @($script:bgUser1, $script:bgUser2) -ExcludedAvdKerberosAppIds @($script:kerberosSpObjId) -GraphInvoker $spFailInv } | Should -Throw '*Service Principal object ID, not an application*'

    # Transitive group expansion passes when >= 2 valid cloud-only Member GAs exist inside group.
    $bgGroupLocal = $script:bgGroupId
    $bg1Local = $script:bgUser1
    $bg2Local = $script:bgUser2
    $grpInv = {
      param($M, $U, $B)
      if ($U -match "groups/$bgGroupLocal/transitiveMembers") {
        return [pscustomobject]@{
          value = @(
            [pscustomobject]@{ id = 'nested-grp'; '@odata.type' = '#microsoft.graph.group' },
            [pscustomobject]@{ id = $bg1Local; '@odata.type' = '#microsoft.graph.user'; accountEnabled = $true; userType = 'Member'; onPremisesSyncEnabled = $false },
            [pscustomobject]@{ id = $bg2Local; '@odata.type' = '#microsoft.graph.user'; accountEnabled = $true; userType = 'Member'; onPremisesSyncEnabled = $null }
          )
        }
      }
      return (& $innerGraph $M $U $B)
    }.GetNewClosure()
    $okPre = Test-Entra13ApplyPreflight -OperatorOid $script:operatorOid -BreakGlassGroupId $script:bgGroupId -ExcludedAvdKerberosAppIds @($script:kerberosAppId) -GraphInvoker $grpInv
    $okPre.ValidBreakGlassUserIds.Count | Should -Be 2
    $okPre.ValidatedKerberosAppIds | Should -Contain $script:kerberosAppId
  }

  It 'does NOT abort zero-arg audit when ENTRA-13 break-glass parameters are omitted' {
    $b = New-StatefulMockBackend
    $preflight = Test-TenantHardeningPreflight -Domains @('entra') -Mode 'audit' -OutputDir (Join-Path $TestDrive 'bg-warn-out') -SnapshotPath (Join-Path $TestDrive 'bg-warn-snap') -MgContext (New-MockMgContext) -GraphInvoker $b.GraphInvoker
    $caps = Resolve-TenantLicenseCapabilities -GraphInvoker $b.GraphInvoker
    $base = Get-TenantHardeningBaseline
    $audit = Invoke-TenantHardeningAudit -Domains @('entra') -ControlIds @('ENTRA-13') -Preflight $preflight -Capabilities $caps -Baselines $base -GraphInvoker $b.GraphInvoker
    $c13 = $audit.Controls | Where-Object controlId -eq 'ENTRA-13'
    $c13.status | Should -Be 'Drift'
    ($c13.warnings -join ' ') | Should -Match 'break-glass'
  }
}

# =====================================================================
# 6. Control-Specific Behavior, License Matrix & Cloud Parity
# =====================================================================
Describe 'Control-Specific Behavior Across Entra, Intune, M365, and Azure' {
  It 'performs single merged authorizationPolicy PATCH and preserves ENTRA-05 allowedToReadOtherUsers=false with warning' {
    $b = New-StatefulMockBackend
    $b.State.authorizationPolicy.defaultUserRolePermissions.allowedToReadOtherUsers = $false

    $preflight = Test-TenantHardeningPreflight -Domains @('entra') -Mode 'apply' -ExpectedTenantId $script:testTenantId -OutputDir (Join-Path $TestDrive 'e05-out') -SnapshotPath (Join-Path $TestDrive 'e05-snap') -MgContext (New-MockMgContext) -GraphInvoker $b.GraphInvoker
    $caps = Resolve-TenantLicenseCapabilities -GraphInvoker $b.GraphInvoker
    $base = Get-TenantHardeningBaseline
    $audit = Invoke-TenantHardeningAudit -Domains @('entra') -Preflight $preflight -Capabilities $caps -Baselines $base -AdminConsentReviewerGroupIds @($script:reviewerGroupId) -GraphInvoker $b.GraphInvoker

    $c05 = $audit.Controls | Where-Object controlId -eq 'ENTRA-05'
    $c05.status | Should -Be 'Stronger'
    ($c05.warnings -join ' ') | Should -Match 'preserving false'

    $null = Invoke-TenantHardeningApply -Domains @('entra') -IncludeDisruptiveChanges -ControlIds @('ENTRA-01', 'ENTRA-02', 'ENTRA-03', 'ENTRA-04', 'ENTRA-05', 'ENTRA-07', 'ENTRA-08', 'ENTRA-09', 'ENTRA-10', 'ENTRA-11', 'ENTRA-12', 'ENTRA-13') -ExecutionId 'exec-entra-all' -Preflight $preflight -Capabilities $caps -Baselines $base -AuditResult $audit -BreakGlassUserIds @($script:bgUser1, $script:bgUser2) -ExcludedAvdKerberosAppIds @($script:kerberosAppId) -AdminConsentReviewerGroupIds @($script:reviewerGroupId) -GraphInvoker $b.GraphInvoker -Confirm:$false

    # Exactly 1 merged PATCH to authorizationPolicy; allowedToReadOtherUsers stays false; customPreservedFlag preserved.
    $patches = @($b.Calls | Where-Object { $_.Plane -eq 'graph' -and $_.Method -eq 'PATCH' -and $_.Uri -eq '/v1.0/policies/authorizationPolicy' })
    $patches.Count | Should -Be 1
    $b.State.authorizationPolicy.defaultUserRolePermissions.allowedToReadOtherUsers | Should -BeFalse
    $b.State.authorizationPolicy.defaultUserRolePermissions.customPreservedFlag | Should -Be 'keep-me'
    $b.State.authorizationPolicy.guestUserRoleId | Should -Be '2af84b1e-32c8-42b7-82bc-daa82404023b'

    # ENTRA-10: PUT sends only documented writable v1.0 properties and transitiveMembers group query.
    $put10 = $b.Calls | Where-Object { $_.Plane -eq 'graph' -and $_.Method -eq 'PUT' -and $_.Uri -eq '/v1.0/policies/adminConsentRequestPolicy' } | Select-Object -First 1
    $put10 | Should -Not -BeNullOrEmpty
    $put10.Body.Contains('@odata.context') | Should -BeFalse
    $put10.Body.Contains('version') | Should -BeFalse
    $put10.Body['isEnabled'] | Should -BeTrue
    $put10.Body['reviewers'][0].query | Should -Be "/groups/$($script:reviewerGroupId)/transitiveMembers"
    $put10.Body['reviewers'][0].queryType | Should -Be 'MicrosoftGraph'
    $put10.Body['reviewers'][0].Contains('queryRoot') | Should -BeFalse

    # ENTRA-11: enables MicrosoftAuthenticator (non-all_users target), skips Fido2 (all_users) & TAP (empty), leaves Sms & premigration untouched.
    ($b.State.authMethodsPolicy.authenticationMethodConfigurations | Where-Object id -eq 'MicrosoftAuthenticator').state | Should -Be 'enabled'
    ($b.State.authMethodsPolicy.authenticationMethodConfigurations | Where-Object id -eq 'Fido2').state | Should -Be 'disabled'
    ($b.State.authMethodsPolicy.authenticationMethodConfigurations | Where-Object id -eq 'TemporaryAccessPass').state | Should -Be 'disabled'
    ($b.State.authMethodsPolicy.authenticationMethodConfigurations | Where-Object id -eq 'Sms').state | Should -Be 'enabled'
    $b.State.authMethodsPolicy.policyMigrationState | Should -Be 'premigration'

    # ENTRA-12: strictly DriftAuditOnly (never mutated).
    @($b.Calls | Where-Object { $_.Plane -eq 'graph' -and $_.Method -ne 'GET' -and $_.Uri -match 'identitySecurityDefaultsEnforcementPolicy' }).Count | Should -Be 0
    $b.State.securityDefaults.isEnabled | Should -BeTrue
  }

  It 'ENTRA-13 keeps policies enabledForReportingButNotEnforced, never demotes enabled CA, excludes Kerberos appId, and keeps Windows 365 in MFA' {
    $b = New-StatefulMockBackend
    # Pre-seed an already enabled Require MFA policy - apply must NEVER demote it.
    $b.State.caPolicies = @(
      [pscustomobject]@{
        id          = 'existing-mfa-enabled'
        displayName = '[avd-ops-hardening] Require MFA for All Users'
        state       = 'enabled'
      }
    )

    $preflight = Test-TenantHardeningPreflight -Domains @('entra') -Mode 'apply' -ExpectedTenantId $script:testTenantId -OutputDir (Join-Path $TestDrive 'ca-out') -SnapshotPath (Join-Path $TestDrive 'ca-snap') -MgContext (New-MockMgContext) -GraphInvoker $b.GraphInvoker
    $caps = Resolve-TenantLicenseCapabilities -GraphInvoker $b.GraphInvoker
    $base = Get-TenantHardeningBaseline
    $audit = Invoke-TenantHardeningAudit -Domains @('entra') -Posture 'itar-cui' -ControlIds @('ENTRA-13') -Preflight $preflight -Capabilities $caps -Baselines $base -BreakGlassUserIds @($script:bgUser1, $script:bgUser2) -ExcludedAvdKerberosAppIds @($script:kerberosAppId) -GraphInvoker $b.GraphInvoker

    $null = Invoke-TenantHardeningApply -Domains @('entra') -Posture 'itar-cui' -ControlIds @('ENTRA-13') -ExecutionId 'exec-ca' -Preflight $preflight -Capabilities $caps -Baselines $base -AuditResult $audit -BreakGlassUserIds @($script:bgUser1, $script:bgUser2) -ExcludedAvdKerberosAppIds @($script:kerberosAppId) -GraphInvoker $b.GraphInvoker -Confirm:$false

    # Existing enabled MFA policy was NOT patched/demoted.
    @($b.Calls | Where-Object { $_.Plane -eq 'graph' -and $_.Uri -match 'existing-mfa-enabled' -and $_.Method -eq 'PATCH' }).Count | Should -Be 0
    ($b.State.caPolicies | Where-Object id -eq 'existing-mfa-enabled').state | Should -Be 'enabled'

    # 4 remaining policies created strictly as enabledForReportingButNotEnforced.
    $createdCas = @($b.Calls | Where-Object { $_.Plane -eq 'graph' -and $_.Method -eq 'POST' -and $_.Uri -eq '/v1.0/identity/conditionalAccess/policies' })
    $createdCas.Count | Should -Be 4
    foreach ($cc in $createdCas) {
      $cc.Body.state | Should -Be 'enabledForReportingButNotEnforced'
    }
    $compDev = ($createdCas | Where-Object { $_.Body.displayName -like '*Require Compliant Device*' }).Body
    $compDev.conditions.applications.excludeApplications | Should -Contain '372140e0-b3b7-4226-8ef9-d57986796201'
    $compDev.conditions.applications.excludeApplications | Should -Contain $script:kerberosAppId
    $kmsiCa = ($createdCas | Where-Object { $_.Body.displayName -like '*Persistent Browser*' }).Body
    $kmsiCa.sessionControls.signInFrequency.value | Should -Be 4

    # Verify template on disk for Require MFA keeps Windows 365 included and excludes Directory Sync Accounts.
    $mfaTpl = ($base.CaTemplates | Where-Object { $_.Template.displayName -like '*Require MFA*' }).Template
    $mfaTpl.conditions.applications.includeApplications | Should -Contain 'All'
    $mfaTpl.conditions.applications.excludeApplications | Should -Not -Contain '0af06dc6-e4b5-4f28-818e-e78e62d137a5'
    $mfaTpl.conditions.users.excludeRoles | Should -Contain 'd29b2b05-8046-44ba-8758-1e26182fcf32'
  }

  It 'INTUNE-01 treats 403 on managedDevices as BlockedPermission (never 0 devices) and applies PATCH /v1.0/deviceManagement' {
    $b = New-StatefulMockBackend
    $innerGraph = $b.GraphInvoker
    $inv403 = {
      param($M, $U, $B)
      if ($U -match '/v1\.0/deviceManagement/managedDevices') { throw 'Response status code does not indicate success: 403 (Forbidden).' }
      return (& $innerGraph $M $U $B)
    }.GetNewClosure()
    $preflight = Test-TenantHardeningPreflight -Domains @('intune') -Mode 'apply' -ExpectedTenantId $script:testTenantId -OutputDir (Join-Path $TestDrive 'in1-out') -SnapshotPath (Join-Path $TestDrive 'in1-snap') -MgContext (New-MockMgContext) -GraphInvoker $inv403
    $caps = Resolve-TenantLicenseCapabilities -GraphInvoker $inv403
    $base = Get-TenantHardeningBaseline
    $audit403 = Invoke-TenantHardeningAudit -Domains @('intune') -ControlIds @('INTUNE-01') -Preflight $preflight -Capabilities $caps -Baselines $base -GraphInvoker $inv403
    ($audit403.Controls | Where-Object controlId -eq 'INTUNE-01').status | Should -Be 'BlockedPermission'

    # Now with managedDevices readable and 1 compliant device -> PATCH /v1.0/deviceManagement succeeds.
    $auditOk = Invoke-TenantHardeningAudit -Domains @('intune') -ControlIds @('INTUNE-01') -Preflight $preflight -Capabilities $caps -Baselines $base -GraphInvoker $b.GraphInvoker
    $null = Invoke-TenantHardeningApply -Domains @('intune') -IncludeDisruptiveChanges -ControlIds @('INTUNE-01') -ExecutionId 'exec-in1' -Preflight $preflight -Capabilities $caps -Baselines $base -AuditResult $auditOk -GraphInvoker $b.GraphInvoker -Confirm:$false
    $p1 = $b.Calls | Where-Object { $_.Plane -eq 'graph' -and $_.Method -eq 'PATCH' -and $_.Uri -eq '/v1.0/deviceManagement' } | Select-Object -First 1
    $p1 | Should -Not -BeNullOrEmpty
    $p1.Body.settings.secureByDefault | Should -BeTrue
  }

  It 'INTUNE-02 enforces 25-custom-policy cap and INTUNE-06 validates frequencyType, domainJoinType casing, and omits empty MMD profile' {
    $b = New-StatefulMockBackend
    for ($i = 2; $i -le 26; $i++) {
      $b.State.enrollmentConfigs += [pscustomobject]@{ id = "custom-$i"; '@odata.type' = '#microsoft.graph.deviceEnrollmentLimitConfiguration'; displayName = "Custom $i"; priority = $i; limit = 10 }
    }
    $preflight = Test-TenantHardeningPreflight -Domains @('intune') -Mode 'apply' -ExpectedTenantId $script:testTenantId -OutputDir (Join-Path $TestDrive 'in2-out') -SnapshotPath (Join-Path $TestDrive 'in2-snap') -MgContext (New-MockMgContext) -GraphInvoker $b.GraphInvoker
    $caps = Resolve-TenantLicenseCapabilities -GraphInvoker $b.GraphInvoker
    $base = Get-TenantHardeningBaseline
    $audit = Invoke-TenantHardeningAudit -Domains @('intune') -ControlIds @('INTUNE-02', 'INTUNE-06') -Preflight $preflight -Capabilities $caps -Baselines $base -GraphInvoker $b.GraphInvoker

    ($audit.Controls | Where-Object controlId -eq 'INTUNE-06').findings -join ' ' | Should -Match 'frequencyType'
    { Invoke-TenantHardeningApply -Domains @('intune') -IncludeDisruptiveChanges -ControlIds @('INTUNE-02') -ExecutionId 'exec-cap' -Preflight $preflight -Capabilities $caps -Baselines $base -AuditResult $audit -GraphInvoker $b.GraphInvoker -Confirm:$false } | Should -Throw '*25-custom-enrollment-policy cap*'

    $null = Invoke-TenantHardeningApply -Domains @('intune') -IncludeDisruptiveChanges -ControlIds @('INTUNE-06') -ExecutionId 'exec-w365' -Preflight $preflight -Capabilities $caps -Baselines $base -AuditResult $audit -GraphInvoker $b.GraphInvoker -Confirm:$false
    $ppPatch = $b.Calls | Where-Object { $_.Plane -eq 'graph' -and $_.Method -eq 'PATCH' -and $_.Uri -match 'provisioningPolicies/w365-pp-1' } | Select-Object -First 1
    $ppPatch.Body.domainJoinConfigurations[0].domainJoinType | Should -Be 'hybridAzureADJoin'
    $ppPatch.Body.Contains('microsoftManagedDesktop') | Should -BeFalse
    $usPatch = $b.Calls | Where-Object { $_.Plane -eq 'graph' -and $_.Method -eq 'PATCH' -and $_.Uri -match 'userSettings/w365-us-1' } | Select-Object -First 1
    $usPatch.Body.restorePointSetting.frequencyType | Should -Be 'fourHours'
  }

  It 'Resolve-TenantLicenseCapabilities handles Enabled/Warning/Suspended, SPB, CPC_*, 1-seat warning, 403 Unknown/BlockedPermission, and overrides' {
    $skuPagesInv = {
      param($M, $U, $B)
      $null = $M, $B
      if ($U -eq '/v1.0/subscribedSkus') {
        return [pscustomobject]@{
          value             = @(
            [pscustomobject]@{
              skuPartNumber = 'SPB'; capabilityStatus = 'Warning'; prepaidUnits = [pscustomobject]@{ enabled = 1; warning = 1 }
              servicePlans = @([pscustomobject]@{ servicePlanName = 'AAD_PREMIUM'; provisioningStatus = 'PendingInput' })
            },
            [pscustomobject]@{
              skuPartNumber = 'ENTERPRISEPACK'; capabilityStatus = 'Suspended'; prepaidUnits = [pscustomobject]@{ enabled = 50; warning = 0 }
              servicePlans = @([pscustomobject]@{ servicePlanName = 'THREAT_INTELLIGENCE'; provisioningStatus = 'Success' })
            }
          )
          '@odata.nextLink' = '/v1.0/subscribedSkus?page=2'
        }
      }
      return [pscustomobject]@{
        value = @(
          [pscustomobject]@{
            skuPartNumber = 'CPC_E_4C_16GB_128GB'; capabilityStatus = 'Enabled'; prepaidUnits = [pscustomobject]@{ enabled = 5; warning = 0 }
            servicePlans = @()
          }
        )
      }
    }
    $caps = Resolve-TenantLicenseCapabilities -GraphInvoker $skuPagesInv
    $caps.spb | Should -BeTrue
    $caps.entraP1 | Should -BeTrue
    $caps.intune | Should -BeTrue
    $caps.mdoP1 | Should -BeTrue
    $caps.m365AppsDesktop | Should -BeTrue
    $caps.mdoP2 | Should -BeFalse  # Suspended SKU ignored!
    $caps.win365 | Should -BeTrue
    ($caps.warnings -join ' ') | Should -Match 'Warning capabilityStatus'
    ($caps.warnings -join ' ') | Should -Match 'low/trial seat count'

    # 403 on subscribedSkus -> Unknown capability -> BlockedPermission on license-gated controls (never NotApplicable!).
    $b = New-StatefulMockBackend
    $innerGraph = $b.GraphInvoker
    $sku403Inv = {
      param($M, $U, $B)
      if ($U -match '/v1\.0/subscribedSkus') { throw '403 Forbidden' }
      return (& $innerGraph $M $U $B)
    }.GetNewClosure()
    $caps403 = Resolve-TenantLicenseCapabilities -GraphInvoker $sku403Inv
    $caps403.skuProbeStatus | Should -Be 'BlockedPermission'
    $caps403.entraP1 | Should -Be 'Unknown'
    $preflight = Test-TenantHardeningPreflight -Domains @('entra', 'intune') -MgContext (New-MockMgContext) -GraphInvoker $sku403Inv -OutputDir (Join-Path $TestDrive 'lic403-out') -SnapshotPath (Join-Path $TestDrive 'lic403-snap')
    $audit403 = Invoke-TenantHardeningAudit -Domains @('entra', 'intune') -ControlIds @('ENTRA-13', 'INTUNE-01') -Preflight $preflight -Capabilities $caps403 -Baselines (Get-TenantHardeningBaseline) -GraphInvoker $sku403Inv
    ($audit403.Controls | Where-Object controlId -eq 'ENTRA-13').status | Should -Be 'BlockedPermission'
    ($audit403.Controls | Where-Object controlId -eq 'INTUNE-01').status | Should -Be 'BlockedPermission'

    # Explicit overrides unlock evaluation despite 403 SKU probe.
    $capsOv = Resolve-TenantLicenseCapabilities -GraphInvoker $sku403Inv -EntraTier 'p2' -M365Tier 'mdo_p2' -SkipIntuneLicenseCheck -IncludeWin365
    $capsOv.skuProbeStatus | Should -Be 'Overridden'
    $capsOv.entraP2 | Should -BeTrue
    $capsOv.intune | Should -BeTrue
    $capsOv.win365 | Should -BeTrue
    $capsOv.mdoP2 | Should -BeTrue
  }

  It 'enforces US Gov parity (ENTRA-15 NotApplicable, AZURE-03 FedRAMP/NIST, TeamsGCCH, office365.us SPF, and M365-01/04/05/06/07 behaviors)' {
    $b = New-StatefulMockBackend -Cloud 'usgov'
    $b.State.sharePointSettings.excludedFileExtensionsForSyncApp = @('.zip')
    $b.State.exoOrgConfig.IsDehydrated = $true

    $preflight = Test-TenantHardeningPreflight -Cloud 'usgov' -Domains @('entra', 'm365', 'azure') -IncludeExoChecks -IncludeTeamsChecks -MgContext (New-MockMgContext -Environment 'USGov') -AzContext (New-MockAzContext -EnvironmentName 'AzureUSGovernment') -GraphInvoker $b.GraphInvoker -ExoInvoker $b.ExoInvoker -TeamsInvoker $b.TeamsInvoker -OutputDir (Join-Path $TestDrive 'gov-out') -SnapshotPath (Join-Path $TestDrive 'gov-snap')
    $caps = Resolve-TenantLicenseCapabilities -GraphInvoker $b.GraphInvoker
    $base = Get-TenantHardeningBaseline

    $audit = Invoke-TenantHardeningAudit -Cloud 'usgov' -Posture 'itar-cui' -Domains @('entra', 'm365', 'azure') -IncludeExoChecks -IncludeTeamsChecks -IncludeDnsChecks -Preflight $preflight -Capabilities $caps -Baselines $base -GraphInvoker $b.GraphInvoker -ArmInvoker $b.ArmInvoker -ExoInvoker $b.ExoInvoker -TeamsInvoker $b.TeamsInvoker -DnsInvoker $b.DnsInvoker

    ($audit.Controls | Where-Object controlId -eq 'ENTRA-15').status | Should -Be 'NotApplicable'
    ($audit.Controls | Where-Object controlId -eq 'M365-04').status | Should -Be 'BlockedPrerequisite'
    ($audit.Controls | Where-Object controlId -eq 'M365-07').status | Should -Be 'Drift'  # EXO Anti-Phish default drifted while Strict Preset skipped!
    ($audit.Controls | Where-Object controlId -eq 'M365-07').details | Should -Match 'spf\.protection\.office365\.us'
    ($audit.Controls | Where-Object controlId -eq 'AZURE-03').status | Should -Be 'Compliant'
    ($audit.Controls | Where-Object controlId -eq 'AZURE-04').status | Should -Be 'Compliant'

    # Apply M365-01, M365-04, M365-05, M365-06, M365-07 with dehydrated EXO org: Enable-OrganizationCustomization never called; Preset Security Policies never overwritten.
    $preflightApply = Test-TenantHardeningPreflight -Cloud 'usgov' -Domains @('m365') -Mode 'apply' -ExpectedTenantId $script:testTenantId -IncludeExoChecks -IncludeTeamsChecks -MgContext (New-MockMgContext -Environment 'USGov') -GraphInvoker $b.GraphInvoker -ExoInvoker $b.ExoInvoker -TeamsInvoker $b.TeamsInvoker -OutputDir (Join-Path $TestDrive 'gov-app-out') -SnapshotPath (Join-Path $TestDrive 'gov-app-snap')
    $resApply = Invoke-TenantHardeningApply -Cloud 'usgov' -Posture 'itar-cui' -Domains @('m365') -IncludeDisruptiveChanges -ExecutionId 'exec-gov-m365' -Preflight $preflightApply -Capabilities $caps -Baselines $base -AuditResult $audit -IncludeExoChecks -IncludeTeamsChecks -AllowedDomainGuidsForSyncApp @($script:syncAppDomainGuid) -GraphInvoker $b.GraphInvoker -ExoInvoker $b.ExoInvoker -TeamsInvoker $b.TeamsInvoker -Confirm:$false

    @($b.Calls | Where-Object { $_.Plane -eq 'exo' -and $_.Command -eq 'Enable-OrganizationCustomization' }).Count | Should -Be 0
    @($b.Calls | Where-Object { $_.Plane -eq 'exo' -and $_.Command -eq 'Set-AdminAuditLogConfig' }).Count | Should -Be 0
    $b.State.sharePointSettings.excludedFileExtensionsForSyncApp | Should -Contain 'zip'
    $b.State.sharePointSettings.excludedFileExtensionsForSyncApp | Should -Contain 'pst'
    $b.State.sharePointSettings.excludedFileExtensionsForSyncApp | Should -Contain 'ost'
    $b.State.sharePointSettings.excludedFileExtensionsForSyncApp | Should -Not -Contain '.zip'
    @($b.Calls | Where-Object { $_.Plane -eq 'exo' -and $_.Parameters -and $_.Parameters.Identity -like '*Preset Security Policy*' }).Count | Should -Be 0

    $snap = Get-Content -LiteralPath $resApply.SnapshotPath -Raw | ConvertFrom-Json -Depth 20
    $fedSnap = $snap.resources | Where-Object resourceType -eq 'teamsFederationConfiguration' | Select-Object -First 1
    $fedSnap.parameterBag.PSObject.Properties.Name | Should -Contain 'AllowAllKnownDomains'
    $fedSnap.parameterBag.PSObject.Properties.Name | Should -Contain 'AllowedDomains'
    $fedSnap.parameterBag.PSObject.Properties.Name | Should -Not -Contain 'AllowPublicUsers'
  }

  It 'covers AZURE-01..06 read-only edge cases: AZURE-05 exempt honey Key Vault and AZURE-06 403 vs offer NotApplicable' {
    $b = New-StatefulMockBackend
    $canaryKvId = "/subscriptions/$($script:testSubId)/resourceGroups/rg-canary/providers/Microsoft.KeyVault/vaults/kv-honey"
    $innerArm = $b.ArmInvoker
    $armEdgeInv = {
      param($Method, $Path, $Body)
      if ($Path -match 'vaults') {
        return [pscustomobject]@{
          value = @([pscustomobject]@{
              id = $canaryKvId; name = 'kv-honey'
              properties = [pscustomobject]@{ enableSoftDelete = $false; enablePurgeProtection = $false; enableRbacAuthorization = $false; networkAcls = [pscustomobject]@{ defaultAction = 'Allow' } }
            })
        }
      }
      if ($Path -match 'budgets') { throw 'Response status code does not indicate success: 403 (Forbidden).' }
      return (& $innerArm $Method $Path $Body)
    }.GetNewClosure()
    $preflight = Test-TenantHardeningPreflight -Domains @('azure') -MgContext (New-MockMgContext) -AzContext (New-MockAzContext) -GraphInvoker $b.GraphInvoker -OutputDir (Join-Path $TestDrive 'az-out') -SnapshotPath (Join-Path $TestDrive 'az-snap')
    $caps = Resolve-TenantLicenseCapabilities -GraphInvoker $b.GraphInvoker
    $base = Get-TenantHardeningBaseline

    $audit = Invoke-TenantHardeningAudit -Domains @('azure') -ControlIds @('AZURE-02', 'AZURE-05', 'AZURE-06') -Preflight $preflight -Capabilities $caps -Baselines $base -ExemptHoneyKeyVaultResourceIds @($canaryKvId) -GraphInvoker $b.GraphInvoker -ArmInvoker $armEdgeInv
    ($audit.Controls | Where-Object controlId -eq 'AZURE-02').warnings -join ' ' | Should -Match 'P2'
    ($audit.Controls | Where-Object controlId -eq 'AZURE-05').status | Should -Be 'Exempt'
    ($audit.Controls | Where-Object controlId -eq 'AZURE-06').status | Should -Be 'BlockedPermission'

    $armOfferInv = {
      param($Method, $Path, $Body)
      if ($Path -match 'budgets') { throw '400 BadRequest: Offer MS-AZR-0036P (Sponsorship) is not supported for Consumption budgets.' }
      return (& $innerArm $Method $Path $Body)
    }.GetNewClosure()
    $auditOffer = Invoke-TenantHardeningAudit -Domains @('azure') -ControlIds @('AZURE-06') -Preflight $preflight -Capabilities $caps -Baselines $base -GraphInvoker $b.GraphInvoker -ArmInvoker $armOfferInv
    ($auditOffer.Controls | Where-Object controlId -eq 'AZURE-06').status | Should -Be 'NotApplicable'
  }

  It 'handles cross-platform DNS mocking and BlockedDependency in M365-07' {
    $b = New-StatefulMockBackend
    $dnsRes = Invoke-TenantHardeningDns -Name 'fabricam-test.example' -RecordType 'TXT' -DnsInvoker {
      param($Name, $RecordType)
      $null = $Name, $RecordType
      return @('v=spf1 include:spf.protection.outlook.com -all')
    }
    $dnsRes | Should -Contain 'v=spf1 include:spf.protection.outlook.com -all'

    $preflight = Test-TenantHardeningPreflight -Domains @('m365') -MgContext (New-MockMgContext) -GraphInvoker $b.GraphInvoker -OutputDir (Join-Path $TestDrive 'dns-out') -SnapshotPath (Join-Path $TestDrive 'dns-snap')
    $caps = Resolve-TenantLicenseCapabilities -GraphInvoker $b.GraphInvoker
    $base = Get-TenantHardeningBaseline
    $dnsBlocked = { param($Name, $RecordType) $null = $Name, $RecordType; throw "BlockedDependency: 'dig' is required for DNS checks on Linux/Cloud Shell and was not found on PATH." }
    $audit = Invoke-TenantHardeningAudit -Domains @('m365') -ControlIds @('M365-07') -IncludeDnsChecks -Preflight $preflight -Capabilities $caps -Baselines $base -GraphInvoker $b.GraphInvoker -DnsInvoker $dnsBlocked
    ($audit.Controls | Where-Object controlId -eq 'M365-07').status | Should -Be 'BlockedDependency'
  }
}

# =====================================================================
# 7. Redaction, Sanitization & Report Export
# =====================================================================
Describe 'Redacted-by-Default Outputs, Sanitization, and Schema Validation' {
  It 'strips bidi/zero-width Unicode, escapes Markdown syntax, and escapes OData single quotes' {
    $dirty = "Evil`u{202E}`u{200B} [link](https://bad.example) | *bold* `code` <tag>"
    (Remove-HiddenBidiChars -Text $dirty) | Should -Not -Match '[\u200B-\u200F\u202A-\u202E\u2060-\u206F\uFEFF]'
    $safeMd = ConvertTo-SafeMarkdownText -Text $dirty
    $safeMd | Should -Not -Match '[\u200B-\u200F\u202A-\u202E]'
    $safeMd | Should -Match '\\\[link\\\]'
    $safeMd | Should -Match '\\\|'
    (Format-ODataStringLiteral -Value "O'Reilly") | Should -Be "O''Reilly"
  }

  It 'redacts tenant GUIDs, domains, IPs, emails, phones, and ExtraTerms while preserving PUBLIC_IDS and honoring -IncludeRawIdentifiers' {
    $sample = "Tenant $($script:testTenantId) sub $($script:testSubId) user alice@acme-private.example host 203.0.113.10 private 10.2.0.5 ipv6 2001:db8::10 phone +14255550199 role 62e90394-69f5-4237-9190-012177145e10 Bearer eyJabcdef123456.abcdefghij.sig SecretCA"
    $red = Format-TenantHardeningRedaction -Text $sample -ExtraTerms @('SecretCA')
    $red | Should -Not -Match $script:testTenantId
    $red | Should -Not -Match 'acme-private\.example'
    $red | Should -Not -Match '203\.0\.113\.10'
    $red | Should -Not -Match '2001:db8::10'
    $red | Should -Not -Match '4255550199'
    $red | Should -Not -Match 'SecretCA'
    $red | Should -Match '62e90394-69f5-4237-9190-012177145e10'
    $red | Should -Match '10\.2\.0\.5'
    $red | Should -Match '<token>'

    # -IncludeRawIdentifiers keeps tenant GUIDs/domains but still masks secrets/tokens.
    $rawOut = Format-TenantHardeningRedaction -Text $sample -IncludeRawIdentifiers
    $rawOut | Should -Match $script:testTenantId
    $rawOut | Should -Match 'acme-private\.example'
    $rawOut | Should -Not -Match 'eyJabcdef123456'
    $rawOut | Should -Match '<token>'
  }

  It 'exports scorecard.json (valid against report schema), scorecard.md, and manual-portal-checklist.md' {
    $b = New-StatefulMockBackend
    $outDir = Join-Path $TestDrive 'exp-out'
    $preflight = Test-TenantHardeningPreflight -Domains @('entra') -MgContext (New-MockMgContext) -GraphInvoker $b.GraphInvoker -OutputDir $outDir -SnapshotPath (Join-Path $TestDrive 'exp-snap')
    $caps = Resolve-TenantLicenseCapabilities -GraphInvoker $b.GraphInvoker
    $audit = Invoke-TenantHardeningAudit -Domains @('entra') -Preflight $preflight -Capabilities $caps -Baselines (Get-TenantHardeningBaseline) -GraphInvoker $b.GraphInvoker

    $art = Export-TenantHardeningArtifacts -OutputDir $outDir -ExecutionId 'exec-exp-1' -Mode 'audit' -Cloud 'commercial' -Posture 'standard' -Preflight $preflight -Capabilities $caps -Controls $audit.Controls -ExtraTerms $audit.ExtraTerms
    Test-Path $art.ScorecardJsonPath | Should -BeTrue
    Test-Path $art.ScorecardMarkdownPath | Should -BeTrue
    Test-Path $art.ManualChecklistPath | Should -BeTrue
    Assert-MatchesJsonSchema -JsonPath $art.ScorecardJsonPath -SchemaPath $script:reportSchemaPath

    $jsonRaw = Get-Content -LiteralPath $art.ScorecardJsonPath -Raw
    $jsonRaw | Should -Not -Match $script:testTenantId
    $jsonRaw | Should -Not -Match $script:operatorOid
    $mdRaw = Get-Content -LiteralPath $art.ScorecardMarkdownPath -Raw
    $mdRaw | Should -Not -Match $script:testTenantId
    $chkRaw = Get-Content -LiteralPath $art.ManualChecklistPath -Raw
    $chkRaw | Should -Match 'ENTRA-14'
  }
}

# =====================================================================
# 8. 3-Artifact Durability & Drift-Checked / Interrupted Rollback
# =====================================================================
Describe '3-Artifact Durability, Drift-Checked Rollback, and Interrupted-Run Recovery' {
  It 'writes valid snapshot/journal/receipt matching schema, rolls back with INTUNE-02 priority/assignment restoration, and refuses default* deletion' {
    $b = New-StatefulMockBackend
    $outDir = Join-Path $TestDrive 'rb-out'
    $snapDir = Join-Path $TestDrive 'rb-snap'
    $preflight = Test-TenantHardeningPreflight -Domains @('entra', 'intune', 'm365') -Mode 'apply' -ExpectedTenantId $script:testTenantId -IncludeExoChecks -IncludeTeamsChecks -MgContext (New-MockMgContext) -GraphInvoker $b.GraphInvoker -ExoInvoker $b.ExoInvoker -TeamsInvoker $b.TeamsInvoker -OutputDir $outDir -SnapshotPath $snapDir
    $caps = Resolve-TenantLicenseCapabilities -GraphInvoker $b.GraphInvoker
    $base = Get-TenantHardeningBaseline
    $audit = Invoke-TenantHardeningAudit -Domains @('entra', 'intune', 'm365') -IncludeExoChecks -IncludeTeamsChecks -Preflight $preflight -Capabilities $caps -Baselines $base -BreakGlassUserIds @($script:bgUser1, $script:bgUser2) -ExcludedAvdKerberosAppIds @($script:kerberosAppId) -AdminConsentReviewerGroupIds @($script:reviewerGroupId) -GraphInvoker $b.GraphInvoker -ExoInvoker $b.ExoInvoker -TeamsInvoker $b.TeamsInvoker

    $appRes = Invoke-TenantHardeningApply -Domains @('entra', 'intune', 'm365') -IncludeDisruptiveChanges -ExecutionId 'exec-rb-1' -Preflight $preflight -Capabilities $caps -Baselines $base -AuditResult $audit -IncludeExoChecks -IncludeTeamsChecks -BreakGlassUserIds @($script:bgUser1, $script:bgUser2) -ExcludedAvdKerberosAppIds @($script:kerberosAppId) -AdminConsentReviewerGroupIds @($script:reviewerGroupId) -AllowedDomainGuidsForSyncApp @($script:syncAppDomainGuid) -GraphInvoker $b.GraphInvoker -ExoInvoker $b.ExoInvoker -TeamsInvoker $b.TeamsInvoker -Confirm:$false

    Test-Path $appRes.SnapshotPath | Should -BeTrue
    Test-Path $appRes.JournalPath | Should -BeTrue
    Test-Path $appRes.ReceiptPath | Should -BeTrue

    Assert-MatchesJsonSchema -JsonPath $appRes.SnapshotPath -SchemaPath $script:snapshotSchemaPath
    Assert-MatchesJsonSchema -JsonPath $appRes.ReceiptPath -SchemaPath $script:snapshotSchemaPath
    $jLineFile = Join-Path $TestDrive 'journal-line.json'
    (Get-Content -LiteralPath $appRes.JournalPath | Select-Object -First 1) | Set-Content -LiteralPath $jLineFile -Encoding utf8
    Assert-MatchesJsonSchema -JsonPath $jLineFile -SchemaPath $script:snapshotSchemaPath

    # Bad SHA-256 fails closed.
    { Invoke-TenantHardeningRollback -SnapshotFile $appRes.SnapshotPath -ExpectedSnapshotSha256 ('0' * 64) -Preflight $preflight -GraphInvoker $b.GraphInvoker -ExoInvoker $b.ExoInvoker -TeamsInvoker $b.TeamsInvoker -Confirm:$false } | Should -Throw '*SHA-256 mismatch*'

    # Full rollback with valid SHA-256 succeeds, restores INTUNE-02 priority/assignments, refuses UnifiedAuditLogIngestionEnabled=$false, never touches default*.
    $rb = Invoke-TenantHardeningRollback -SnapshotFile $appRes.SnapshotPath -ExpectedSnapshotSha256 $appRes.SnapshotSha256 -Preflight $preflight -GraphInvoker $b.GraphInvoker -ExoInvoker $b.ExoInvoker -TeamsInvoker $b.TeamsInvoker -Confirm:$false
    $rb.Restored | Should -BeGreaterThan 0
    $rb.Deleted | Should -BeGreaterThan 0
    ($rb.Refused -join ' ') | Should -Match 'UnifiedAuditLogIngestionEnabled'
    @($b.Calls | Where-Object { $_.Plane -eq 'graph' -and $_.Uri -match 'setPriority' }).Count | Should -BeGreaterThan 0
    @($b.Calls | Where-Object { $_.Plane -eq 'graph' -and $_.Uri -match '/assign$' }).Count | Should -BeGreaterThan 0
    @($b.Calls | Where-Object { $_.Plane -eq 'graph' -and $_.Method -eq 'DELETE' -and $_.Uri -match 'default' }).Count | Should -Be 0
    $b.State.exoAuditConfig.UnifiedAuditLogIngestionEnabled | Should -BeTrue
  }

  It 'detects post-apply live drift against observedAfterHash and refuses re-enabling Security Defaults when enabled CA exists' {
    $b = New-StatefulMockBackend
    $outDir = Join-Path $TestDrive 'drift-out'
    $snapDir = Join-Path $TestDrive 'drift-snap'
    $preflight = Test-TenantHardeningPreflight -Domains @('entra') -Mode 'apply' -ExpectedTenantId $script:testTenantId -MgContext (New-MockMgContext) -GraphInvoker $b.GraphInvoker -OutputDir $outDir -SnapshotPath $snapDir
    $caps = Resolve-TenantLicenseCapabilities -GraphInvoker $b.GraphInvoker
    $base = Get-TenantHardeningBaseline
    $audit = Invoke-TenantHardeningAudit -Domains @('entra') -ControlIds @('ENTRA-10') -Preflight $preflight -Capabilities $caps -Baselines $base -AdminConsentReviewerGroupIds @($script:reviewerGroupId) -GraphInvoker $b.GraphInvoker
    $appRes = Invoke-TenantHardeningApply -Domains @('entra') -ControlIds @('ENTRA-10') -ExecutionId 'exec-drift' -Preflight $preflight -Capabilities $caps -Baselines $base -AuditResult $audit -AdminConsentReviewerGroupIds @($script:reviewerGroupId) -GraphInvoker $b.GraphInvoker -Confirm:$false

    # Simulate out-of-band edit after apply.
    $b.State.adminConsentPolicy.requestDurationInDays = 7
    { Invoke-TenantHardeningRollback -SnapshotFile $appRes.SnapshotPath -ExpectedSnapshotSha256 $appRes.SnapshotSha256 -Preflight $preflight -GraphInvoker $b.GraphInvoker -Confirm:$false } | Should -Throw '*Post-apply drift detected*'

    # Unsafe Security Defaults revert guard.
    $sdSnapDir = Join-Path $TestDrive 'sd-snap'
    New-Item -ItemType Directory -Path $sdSnapDir -Force | Out-Null
    $sdSnapPath = Join-Path $sdSnapDir 'pre-change-snapshot.json'
    $sdObj = [ordered]@{
      schema         = 'avd-ops-tenant-hardening-snapshot/v1'
      executionId    = 'exec-sd'
      createdUtc     = '2026-12-29T00:00:00.000Z'
      createdByOid   = $script:operatorOid
      tenantId       = $script:testTenantId
      cloud          = 'commercial'
      subscriptionId = $null
      posture        = 'standard'
      resources      = @(
        [ordered]@{
          controlId  = 'ENTRA-12'
          plane      = 'entra'
          resourceType = 'identitySecurityDefaultsEnforcementPolicy'
          resourceId = 'identitySecurityDefaultsEnforcementPolicy'
          endpoint   = '/v1.0/policies/identitySecurityDefaultsEnforcementPolicy'
          apiVersion = 'v1.0'
          state      = @{ isEnabled = $true }
        }
      )
    }
    $sdJson = $sdObj | ConvertTo-Json -Depth 10
    [System.IO.File]::WriteAllText($sdSnapPath, $sdJson, [System.Text.UTF8Encoding]::new($false))
    $b.State.caPolicies = @([pscustomobject]@{ id = 'enabled-ca-1'; displayName = 'Custom'; state = 'enabled' })

    $rbSd = Invoke-TenantHardeningRollback -SnapshotFile $sdSnapPath -Preflight $preflight -GraphInvoker $b.GraphInvoker -Confirm:$false
    ($rbSd.Refused -join ' ') | Should -Match 'Security Defaults'
  }

  It 'recovers and deletes created resources from snapshot + journal when apply-receipt.json is missing (interrupted run)' {
    $b = New-StatefulMockBackend
    $outDir = Join-Path $TestDrive 'int-out'
    $snapDir = Join-Path $TestDrive 'int-snap'
    $preflight = Test-TenantHardeningPreflight -Domains @('intune') -Mode 'apply' -ExpectedTenantId $script:testTenantId -MgContext (New-MockMgContext) -GraphInvoker $b.GraphInvoker -OutputDir $outDir -SnapshotPath $snapDir
    $caps = Resolve-TenantLicenseCapabilities -GraphInvoker $b.GraphInvoker
    $base = Get-TenantHardeningBaseline
    $audit = Invoke-TenantHardeningAudit -Domains @('intune') -ControlIds @('INTUNE-03', 'INTUNE-05') -Preflight $preflight -Capabilities $caps -Baselines $base -GraphInvoker $b.GraphInvoker
    $appRes = Invoke-TenantHardeningApply -Domains @('intune') -ControlIds @('INTUNE-03', 'INTUNE-05') -ExecutionId 'exec-interrupted' -Preflight $preflight -Capabilities $caps -Baselines $base -AuditResult $audit -GraphInvoker $b.GraphInvoker -Confirm:$false

    # Delete receipt to simulate crash before final receipt write.
    Remove-Item -LiteralPath $appRes.ReceiptPath -Force
    Test-Path $appRes.ReceiptPath | Should -BeFalse

    $rb = Invoke-TenantHardeningRollback -SnapshotFile $appRes.SnapshotPath -ExpectedSnapshotSha256 $appRes.SnapshotSha256 -Preflight $preflight -GraphInvoker $b.GraphInvoker -Confirm:$false
    $rb.Deleted | Should -BeGreaterThan 0
    $b.State.assignmentFilters.Count | Should -Be 0
    $b.State.compliancePolicies.Count | Should -Be 0
  }
}

# =====================================================================
# 9. Gate 2 Regression Guards
# =====================================================================
Describe 'Gate 2 Regression Guards' {
  It 'handles HTTP 204 ($null) PATCH/PUT returns via GET fallback and strips read-only Graph metadata on rollback' {
    $b = New-StatefulMockBackend
    $b.State.adminConsentPolicy | Add-Member -NotePropertyName 'createdDateTime' -NotePropertyValue '2026-01-01T00:00:00Z' -Force
    $b.State.adminConsentPolicy | Add-Member -NotePropertyName 'modifiedDateTime' -NotePropertyValue '2026-01-02T00:00:00Z' -Force
    $b.State.adminConsentPolicy | Add-Member -NotePropertyName 'templateId' -NotePropertyValue 'tpl-ro-1' -Force
    $innerGraph = $b.GraphInvoker
    $inv204 = {
      param($M, $U, $B)
      $res = & $innerGraph $M $U $B
      if ($M -in @('PATCH', 'PUT')) { return $null }
      return $res
    }.GetNewClosure()

    $preflight = Test-TenantHardeningPreflight -Domains @('entra', 'intune') -Mode 'apply' -ExpectedTenantId $script:testTenantId -MgContext (New-MockMgContext) -GraphInvoker $inv204 -OutputDir (Join-Path $TestDrive 'g2-204-out') -SnapshotPath (Join-Path $TestDrive 'g2-204-snap')
    $caps = Resolve-TenantLicenseCapabilities -GraphInvoker $inv204
    $base = Get-TenantHardeningBaseline
    $audit = Invoke-TenantHardeningAudit -Domains @('entra', 'intune') -ControlIds @('ENTRA-10', 'INTUNE-01') -Preflight $preflight -Capabilities $caps -Baselines $base -AdminConsentReviewerGroupIds @($script:reviewerGroupId) -GraphInvoker $inv204
    $appRes = Invoke-TenantHardeningApply -Domains @('entra', 'intune') -IncludeDisruptiveChanges -ControlIds @('ENTRA-10', 'INTUNE-01') -ExecutionId 'exec-204' -Preflight $preflight -Capabilities $caps -Baselines $base -AuditResult $audit -AdminConsentReviewerGroupIds @($script:reviewerGroupId) -GraphInvoker $inv204 -Confirm:$false

    $jEntries = @(Get-Content -LiteralPath $appRes.JournalPath | ForEach-Object { $_ | ConvertFrom-Json -Depth 10 })
    $succAc = $jEntries | Where-Object { $_.controlId -eq 'ENTRA-10' -and $_.status -eq 'succeeded' } | Select-Object -First 1
    $succAc.observedAfterHash | Should -Match '^[0-9a-f]{64}$'

    $rb = Invoke-TenantHardeningRollback -SnapshotFile $appRes.SnapshotPath -ExpectedSnapshotSha256 $appRes.SnapshotSha256 -Preflight $preflight -GraphInvoker $inv204 -Confirm:$false
    $rb.Restored | Should -Be 2

    $rbPut = $b.Calls | Where-Object { $_.Plane -eq 'graph' -and $_.Method -eq 'PUT' -and $_.Uri -eq '/v1.0/policies/adminConsentRequestPolicy' } | Select-Object -Last 1
    $rbPut.Body.Contains('createdDateTime') | Should -BeFalse
    $rbPut.Body.Contains('modifiedDateTime') | Should -BeFalse
    $rbPut.Body.Contains('@odata.context') | Should -BeFalse
    $rbPut.Body.Contains('templateId') | Should -BeFalse
    $rbPut.Body.Contains('version') | Should -BeFalse
  }

  It 'INTUNE-01 standalone fetches Conditional Access policies and blocks when an enabled compliantDevice CA exists' {
    $b = New-StatefulMockBackend
    $b.State.caPolicies = @(
      [pscustomobject]@{
        id            = 'ca-comp-enabled'
        displayName   = 'Existing Compliant Device'
        state         = 'enabled'
        grantControls = [pscustomobject]@{ builtInControls = @('compliantDevice') }
      }
    )
    $preflight = Test-TenantHardeningPreflight -Domains @('intune') -Mode 'apply' -ExpectedTenantId $script:testTenantId -MgContext (New-MockMgContext) -GraphInvoker $b.GraphInvoker -OutputDir (Join-Path $TestDrive 'g2-in1-out') -SnapshotPath (Join-Path $TestDrive 'g2-in1-snap')
    $caps = Resolve-TenantLicenseCapabilities -GraphInvoker $b.GraphInvoker
    $base = Get-TenantHardeningBaseline
    $audit = Invoke-TenantHardeningAudit -Domains @('intune') -ControlIds @('INTUNE-01') -Preflight $preflight -Capabilities $caps -Baselines $base -GraphInvoker $b.GraphInvoker

    { Invoke-TenantHardeningApply -Domains @('intune') -IncludeDisruptiveChanges -ControlIds @('INTUNE-01') -ExecutionId 'exec-in1-blk' -Preflight $preflight -Capabilities $caps -Baselines $base -AuditResult $audit -GraphInvoker $b.GraphInvoker -Confirm:$false } | Should -Throw '*enabled compliant-device CA*'
    @($b.Calls | Where-Object { $_.Plane -eq 'graph' -and $_.Uri -eq '/v1.0/identity/conditionalAccess/policies' }).Count | Should -BeGreaterThan 0

    $appOv = Invoke-TenantHardeningApply -Domains @('intune') -IncludeDisruptiveChanges -ControlIds @('INTUNE-01') -ExecutionId 'exec-in1-ov' -Preflight $preflight -Capabilities $caps -Baselines $base -AuditResult $audit -AllowUncoveredDevicesOverride -GraphInvoker $b.GraphInvoker -Confirm:$false
    $appOv.Succeeded | Should -Be 1
  }

  It 'preserves Stronger ENTRA-13 signInFrequency=1h and INTUNE-02 limit=1 during apply' {
    $b = New-StatefulMockBackend
    $b.State.caPolicies = @(
      [pscustomobject]@{
        id              = 'existing-kmsi-1h'
        displayName     = '[avd-ops-hardening] Disable Persistent Browser Session (KMSI)'
        state           = 'enabledForReportingButNotEnforced'
        sessionControls = [pscustomobject]@{
          signInFrequency   = [pscustomobject]@{ value = 1; type = 'hours'; isEnabled = $true }
          persistentBrowser = [pscustomobject]@{ mode = 'never'; isEnabled = $true }
        }
      }
    )
    $b.State.enrollmentConfigs += [pscustomobject]@{
      id            = 'existing-hardening-limit'
      '@odata.type' = '#microsoft.graph.deviceEnrollmentLimitConfiguration'
      displayName   = '[avd-ops-hardening] Device Enrollment Limit'
      priority      = 2
      limit         = 1
    }
    $preflight = Test-TenantHardeningPreflight -Domains @('entra', 'intune') -Mode 'apply' -ExpectedTenantId $script:testTenantId -MgContext (New-MockMgContext) -GraphInvoker $b.GraphInvoker -OutputDir (Join-Path $TestDrive 'g2-str-out') -SnapshotPath (Join-Path $TestDrive 'g2-str-snap')
    $caps = Resolve-TenantLicenseCapabilities -GraphInvoker $b.GraphInvoker
    $base = Get-TenantHardeningBaseline
    $audit = Invoke-TenantHardeningAudit -Domains @('entra', 'intune') -Posture 'standard' -ControlIds @('ENTRA-13', 'INTUNE-02') -Preflight $preflight -Capabilities $caps -Baselines $base -GraphInvoker $b.GraphInvoker

    $null = Invoke-TenantHardeningApply -Domains @('entra', 'intune') -Posture 'standard' -IncludeDisruptiveChanges -ControlIds @('ENTRA-13', 'INTUNE-02', 'INTUNE-03') -ExecutionId 'exec-g2-str' -Preflight $preflight -Capabilities $caps -Baselines $base -AuditResult $audit -BreakGlassUserIds @($script:bgUser1, $script:bgUser2) -NoEntraKerberosShares -GraphInvoker $b.GraphInvoker -Confirm:$false

    $kmsiPatch = $b.Calls | Where-Object { $_.Plane -eq 'graph' -and $_.Method -eq 'PATCH' -and $_.Uri -match 'existing-kmsi-1h' } | Select-Object -First 1
    $kmsiPatch | Should -Not -BeNullOrEmpty
    $kmsiPatch.Body.sessionControls.signInFrequency.value | Should -Be 1
    @($b.Calls | Where-Object { $_.Plane -eq 'graph' -and $_.Method -eq 'PATCH' -and $_.Uri -match 'existing-hardening-limit' }).Count | Should -Be 0
  }

  It 'refuses git repository root itself in Resolve-TenantHardeningStatePath and resists StrictMode on missing Graph/ARM properties' {
    { Resolve-TenantHardeningStatePath -Path $script:root } | Should -Throw '*inside unignored git repository path*'

    $sparseInv = {
      param($M, $U, $B)
      $null = $M, $B
      switch -Regex ($U) {
        '^/?v1\.0/me' { return [pscustomobject]@{ id = $script:operatorOid } }
        '^/?v1\.0/subscribedSkus' { return [pscustomobject]@{ value = @([pscustomobject]@{ skuPartNumber = 'SPB'; capabilityStatus = 'Enabled' }) } }
        '^/?v1\.0/policies/authorizationPolicy' { return [pscustomobject]@{ id = 'authorizationPolicy' } }
        '^/?v1\.0/policies/identitySecurityDefaultsEnforcementPolicy' { return [pscustomobject]@{} }
        default { return [pscustomobject]@{ value = @() } }
      }
    }
    $sparseArm = {
      param($M, $P, $B)
      $null = $M, $B
      if ($P -match 'roleAssignments|pricings|policyAssignments|diagnosticSettings|storageAccounts|vaults') {
        return [pscustomobject]@{ value = @([pscustomobject]@{ name = 'item-no-props' }) }
      }
      return [pscustomobject]@{ value = @() }
    }
    $preflight = Test-TenantHardeningPreflight -Domains @('entra', 'azure') -MgContext (New-MockMgContext) -AzContext (New-MockAzContext) -GraphInvoker $sparseInv -OutputDir (Join-Path $TestDrive 'g2-sparse-out') -SnapshotPath (Join-Path $TestDrive 'g2-sparse-snap')
    $caps = Resolve-TenantLicenseCapabilities -GraphInvoker $sparseInv
    $audit = Invoke-TenantHardeningAudit -Domains @('entra', 'azure') -ControlIds @('ENTRA-01', 'ENTRA-12', 'AZURE-01', 'AZURE-02', 'AZURE-03', 'AZURE-04', 'AZURE-05') -Preflight $preflight -Capabilities $caps -Baselines (Get-TenantHardeningBaseline) -GraphInvoker $sparseInv -ArmInvoker $sparseArm
    $audit.Controls.Count | Should -Be 7
  }

  It 'redacts .de/.local/.ai/.co.uk domains while sparing Policy.Read.All, scorecard.json, contoso.com and keeps distinct tenant/operator IDs' {
    $txt = 'Domains corp.de ad.internal.local startup.ai partner.co.uk vs Policy.Read.All scorecard.json contoso.com'
    $red = Format-TenantHardeningRedaction -Text $txt
    $red | Should -Not -Match 'corp\.de'
    $red | Should -Not -Match 'ad\.internal\.local'
    $red | Should -Not -Match 'startup\.ai'
    $red | Should -Not -Match 'partner\.co\.uk'
    $red | Should -Match 'Policy\.Read\.All'
    $red | Should -Match 'scorecard\.json'
    $red | Should -Match 'contoso\.com'

    $b = New-StatefulMockBackend
    $outDir = Join-Path $TestDrive 'g2-red-out'
    $preflight = Test-TenantHardeningPreflight -Domains @('entra') -MgContext (New-MockMgContext) -GraphInvoker $b.GraphInvoker -OutputDir $outDir -SnapshotPath (Join-Path $TestDrive 'g2-red-snap')
    $caps = Resolve-TenantLicenseCapabilities -GraphInvoker $b.GraphInvoker
    $audit = Invoke-TenantHardeningAudit -Domains @('entra') -ControlIds @('ENTRA-01') -Preflight $preflight -Capabilities $caps -Baselines (Get-TenantHardeningBaseline) -GraphInvoker $b.GraphInvoker
    $art = Export-TenantHardeningArtifacts -OutputDir $outDir -ExecutionId 'exec-g2-red' -Mode 'audit' -Cloud 'commercial' -Posture 'standard' -Preflight $preflight -Capabilities $caps -Controls $audit.Controls
    $art.Report.tenant.tenantId | Should -Be '<id-1>'
    $art.Report.tenant.operatorOid | Should -Be '<id-2>'
    $md = Get-Content -LiteralPath $art.ScorecardMarkdownPath -Raw
    $md | Should -Match '<id-1>'
    $md | Should -Match '<id-2>'
  }

  It 'keeps mixed-tier ENTRA-08 as Drift under Tier A -Apply without -IncludeDisruptiveChanges' {
    $b = New-StatefulMockBackend
    $preflight = Test-TenantHardeningPreflight -Domains @('entra') -Mode 'apply' -ExpectedTenantId $script:testTenantId -MgContext (New-MockMgContext) -GraphInvoker $b.GraphInvoker -OutputDir (Join-Path $TestDrive 'g2-e08-out') -SnapshotPath (Join-Path $TestDrive 'g2-e08-snap')
    $caps = Resolve-TenantLicenseCapabilities -GraphInvoker $b.GraphInvoker
    $base = Get-TenantHardeningBaseline
    $audit = Invoke-TenantHardeningAudit -Domains @('entra') -ControlIds @('ENTRA-08') -Preflight $preflight -Capabilities $caps -Baselines $base -GraphInvoker $b.GraphInvoker

    $null = Invoke-TenantHardeningApply -Domains @('entra') -ControlIds @('ENTRA-08') -ExecutionId 'exec-g2-e08' -Preflight $preflight -Capabilities $caps -Baselines $base -AuditResult $audit -GraphInvoker $b.GraphInvoker -Confirm:$false
    $b.State.authorizationPolicy.allowEmailVerifiedUsersToJoinOrganization | Should -BeFalse
    ($audit.Controls | Where-Object controlId -eq 'ENTRA-08').status | Should -Be 'Drift'
    ($audit.Controls | Where-Object controlId -eq 'ENTRA-08').details | Should -Match 'IncludeDisruptiveChanges'
  }

  It 'enforces M365-07 DKIM CNAME verification and INTUNE-02 AVD/Win365 host-group exemption check' {
    $b = New-StatefulMockBackend
    # Make Anti-Phish compliant so only DKIM is drifted.
    $b.State.exoAntiPhish[0].EnableSpoofIntelligence = $true
    $b.State.exoAntiPhish[0].HonorDmarcPolicy = $true
    $b.State.exoAntiPhish[0].EnableMailboxIntelligenceProtection = $true

    $preflight = Test-TenantHardeningPreflight -Domains @('m365') -Mode 'apply' -ExpectedTenantId $script:testTenantId -IncludeExoChecks -MgContext (New-MockMgContext) -GraphInvoker $b.GraphInvoker -ExoInvoker $b.ExoInvoker -OutputDir (Join-Path $TestDrive 'g2-dkim-out') -SnapshotPath (Join-Path $TestDrive 'g2-dkim-snap')
    $caps = Resolve-TenantLicenseCapabilities -GraphInvoker $b.GraphInvoker
    $base = Get-TenantHardeningBaseline

    $emptyDns = { param($N, $T) $null = $N, $T; return @() }
    $auditUnver = Invoke-TenantHardeningAudit -Domains @('m365') -ControlIds @('M365-07') -IncludeExoChecks -IncludeDnsChecks -Preflight $preflight -Capabilities $caps -Baselines $base -GraphInvoker $b.GraphInvoker -ExoInvoker $b.ExoInvoker -DnsInvoker $emptyDns
    $null = Invoke-TenantHardeningApply -Domains @('m365') -IncludeDisruptiveChanges -ControlIds @('M365-07') -ExecutionId 'exec-dkim-blk' -Preflight $preflight -Capabilities $caps -Baselines $base -AuditResult $auditUnver -IncludeExoChecks -GraphInvoker $b.GraphInvoker -ExoInvoker $b.ExoInvoker -DnsInvoker $emptyDns -WarningAction SilentlyContinue -Confirm:$false
    ($auditUnver.Controls | Where-Object controlId -eq 'M365-07').status | Should -Be 'BlockedPrerequisite'
    @($b.Calls | Where-Object { $_.Plane -eq 'exo' -and $_.Command -eq 'Set-DkimSigningConfig' }).Count | Should -Be 0

    $dkimCnameDns = {
      param($N, $T)
      $null = $T
      if ($N -like 'selector1._domainkey.*') { return @('selector1-fabricam._domainkey.contoso.onmicrosoft.com') }
      if ($N -like 'selector2._domainkey.*') { return @('selector2-fabricam._domainkey.contoso.onmicrosoft.com') }
      if ($N -like '_dmarc.*') { return @('v=DMARC1; p=reject') }
      return @('v=spf1 include:spf.protection.outlook.com -all')
    }
    $exoWithDkim = {
      param($C, $P)
      if ($C -eq 'Set-DkimSigningConfig') {
        $b.Calls.Add([pscustomobject]@{ Plane = 'exo'; Command = $C; Parameters = $P })
        $b.State.exoDkimConfigs[0].Enabled = $P.Enabled
        return $null
      }
      return (& ($b.ExoInvoker) $C $P)
    }.GetNewClosure()
    $auditVer = Invoke-TenantHardeningAudit -Domains @('m365') -ControlIds @('M365-07') -IncludeExoChecks -IncludeDnsChecks -Preflight $preflight -Capabilities $caps -Baselines $base -GraphInvoker $b.GraphInvoker -ExoInvoker $exoWithDkim -DnsInvoker $dkimCnameDns
    $null = Invoke-TenantHardeningApply -Domains @('m365') -IncludeDisruptiveChanges -ControlIds @('M365-07') -ExecutionId 'exec-dkim-ok' -Preflight $preflight -Capabilities $caps -Baselines $base -AuditResult $auditVer -IncludeExoChecks -GraphInvoker $b.GraphInvoker -ExoInvoker $exoWithDkim -DnsInvoker $dkimCnameDns -Confirm:$false
    ($auditVer.Controls | Where-Object controlId -eq 'M365-07').status | Should -Be 'Remediated'
    @($b.Calls | Where-Object { $_.Plane -eq 'exo' -and $_.Command -eq 'Set-DkimSigningConfig' }).Count | Should -Be 1

    # INTUNE-02 without AVD/Win365 filter or assignment exemption fails closed.
    $b.State.enrollmentConfigs = @(
      [pscustomobject]@{ id = 'defaultPlatformRestrictions'; '@odata.type' = '#microsoft.graph.deviceEnrollmentPlatformRestrictionsConfiguration'; displayName = 'All users and all devices'; priority = 0; windowsRestriction = [pscustomobject]@{ platformBlocked = $false; personalDeviceEnrollmentBlocked = $false }; windowsHomeSkuRestriction = [pscustomobject]@{ platformBlocked = $false } }
    )
    $preInt = Test-TenantHardeningPreflight -Domains @('intune') -Mode 'apply' -ExpectedTenantId $script:testTenantId -MgContext (New-MockMgContext) -GraphInvoker $b.GraphInvoker -OutputDir (Join-Path $TestDrive 'g2-in2-out') -SnapshotPath (Join-Path $TestDrive 'g2-in2-snap')
    $audInt = Invoke-TenantHardeningAudit -Domains @('intune') -ControlIds @('INTUNE-02') -Preflight $preInt -Capabilities $caps -Baselines $base -GraphInvoker $b.GraphInvoker
    { Invoke-TenantHardeningApply -Domains @('intune') -IncludeDisruptiveChanges -ControlIds @('INTUNE-02') -ExecutionId 'exec-in2-ex' -Preflight $preInt -Capabilities $caps -Baselines $base -AuditResult $audInt -GraphInvoker $b.GraphInvoker -Confirm:$false } | Should -Throw '*personalDeviceEnrollmentBlocked=true requires AVD/Windows 365 host-group exemption*'
  }

  Context 'CLI ShouldProcess and ConfirmImpact = High on Invoke-AvdTenantHardening.ps1' {
    BeforeAll {
      $tid = $script:testTenantId
      $sub = $script:testSubId
      Set-Item -Path function:global:Get-MgContext -Value ({
        [pscustomobject]@{ TenantId = $tid; Environment = 'Global'; AuthType = 'Delegated'; Account = 'operator@example.com' }
      }.GetNewClosure())
      Set-Item -Path function:global:Get-AzContext -Value ({
        [pscustomobject]@{
          Environment  = [pscustomobject]@{ Name = 'AzureCloud' }
          Tenant       = [pscustomobject]@{ Id = $tid }
          Subscription = [pscustomobject]@{ Id = $sub }
          Account      = [pscustomobject]@{ Type = 'User'; Id = 'operator@example.com' }
        }
      }.GetNewClosure())
    }
    AfterAll {
      Remove-Item function:global:Get-MgContext, function:global:Get-AzContext -ErrorAction SilentlyContinue
    }

    It 'declares ConfirmImpact=High and honors -WhatIf on -RollbackFromSnapshot without mutating' {
      $cmd = Get-Command $script:hardeningScript
      $cbAttr = $cmd.ScriptBlock.Attributes | Where-Object { $_ -is [System.Management.Automation.CmdletBindingAttribute] } | Select-Object -First 1
      $cbAttr.SupportsShouldProcess | Should -BeTrue
      $cbAttr.ConfirmImpact | Should -Be ([System.Management.Automation.ConfirmImpact]::High)

      $b = New-StatefulMockBackend
      $outDir = Join-Path $TestDrive 'g2-cli-out'
      $snapDir = Join-Path $TestDrive 'g2-cli-snap'
      $applyOut = & $script:hardeningScript -Domains @('entra') -ControlIds @('ENTRA-10') -Apply -ExpectedTenantId $script:testTenantId -AdminConsentReviewerGroupIds @($script:reviewerGroupId) -OutputDir $outDir -SnapshotPath $snapDir -Confirm:$false -GraphInvoker $b.GraphInvoker
      $preCalls = $b.Calls.Count

      $rbOut = & $script:hardeningScript -RollbackFromSnapshot $applyOut.ApplyResult.SnapshotPath -ExpectedSnapshotSha256 $applyOut.ApplyResult.SnapshotSha256 -ExpectedTenantId $script:testTenantId -OutputDir $outDir -SnapshotPath $snapDir -WhatIf -GraphInvoker $b.GraphInvoker
      $rbOut.Restored | Should -Be 0
      $rbOut.Deleted | Should -Be 0
      @($b.Calls | Select-Object -Skip $preCalls | Where-Object { $_.Method -ne 'GET' }).Count | Should -Be 0
    }
  }
}

# =====================================================================
# Real-Run Audit Bug Regressions
# =====================================================================
Describe 'Real-Run Audit Bug Regressions' {
  It 'filters non-matching Resolve-DnsName records safely under StrictMode (M365-07)' {
    InModuleScope AvdTenantHardening {
      $mixed = @(
        [pscustomobject]@{ Name = 'fabricam-test.example'; Type = 'SOA'; PrimaryServer = 'ns1.fabricam-test.example' },
        [pscustomobject]@{ Name = 'fabricam-test.example'; Type = 'TXT'; Strings = @('v=spf1 include:', 'spf.protection.outlook.com -all') },
        [pscustomobject]@{ Name = 'selector1._domainkey.fabricam-test.example'; Type = 'CNAME'; NameHost = 'selector1-fabricam._domainkey.contoso.onmicrosoft.com' },
        [pscustomobject]@{ Name = 'fabricam-test.example'; Type = 'MX'; NameExchange = 'fabricam-test.mail.protection.outlook.com' }
      )
      @(ConvertFrom-ResolveDnsNameRecord -Records $mixed -RecordType 'TXT') | Should -Be @('v=spf1 include:spf.protection.outlook.com -all')
      @(ConvertFrom-ResolveDnsNameRecord -Records $mixed -RecordType 'CNAME') | Should -Be @('selector1-fabricam._domainkey.contoso.onmicrosoft.com')
      @(ConvertFrom-ResolveDnsNameRecord -Records $mixed -RecordType 'MX') | Should -Be @('fabricam-test.mail.protection.outlook.com')
    }
  }

  It 'preserves dotted API/config properties and public mail hosts while redacting private domains (AZURE-05, M365-07)' {
    $txt = "KeyVault 'kv-demo' networkAcls.defaultAction=Allow; SPF target=spf.protection.outlook.com; GCC=spf.protection.office365.us; idleSessionSignOut.isEnabled=false; OrganizationConfig.IsDehydrated=true; corp.example.org; sub.private-tenant.net"
    $red = Format-TenantHardeningRedaction -Text $txt
    $red | Should -Match "networkAcls\.defaultAction=Allow"
    $red | Should -Match 'spf\.protection\.outlook\.com'
    $red | Should -Match 'spf\.protection\.office365\.us'
    $red | Should -Match 'idleSessionSignOut\.isEnabled=false'
    $red | Should -Match 'OrganizationConfig\.IsDehydrated=true'
    $red | Should -Not -Match 'corp\.example\.org'
    $red | Should -Not -Match 'private-tenant\.net'
  }

  It 'deduplicates Activity Log retention warnings per diagnostic setting (AZURE-04)' {
    $b = New-StatefulMockBackend
    $armDup = {
      param($M, $P, $B)
      $null = $M, $B
      if ($P -match 'diagnosticSettings') {
        $cats = @('Administrative', 'Security', 'ServiceHealth', 'Alert', 'Recommendation', 'Policy', 'Autoscale', 'ResourceHealth')
        $logs = @($cats | ForEach-Object {
            [pscustomobject]@{ category = $_; enabled = $true; retentionPolicy = [pscustomobject]@{ enabled = $false; days = 0 } }
          })
        return [pscustomobject]@{ value = @([pscustomobject]@{ name = 'avdlz-activity-log'; properties = [pscustomobject]@{ logs = $logs } }) }
      }
      return [pscustomobject]@{ value = @() }
    }
    $preflight = Test-TenantHardeningPreflight -Domains @('azure') -MgContext (New-MockMgContext) -AzContext (New-MockAzContext) -GraphInvoker $b.GraphInvoker -OutputDir (Join-Path $TestDrive 'az04-out') -SnapshotPath (Join-Path $TestDrive 'az04-snap')
    $caps = Resolve-TenantLicenseCapabilities -GraphInvoker $b.GraphInvoker
    $audit = Invoke-TenantHardeningAudit -Domains @('azure') -ControlIds @('AZURE-04') -Preflight $preflight -Capabilities $caps -Baselines (Get-TenantHardeningBaseline) -GraphInvoker $b.GraphInvoker -ArmInvoker $armDup
    $ctrl = $audit.Controls | Where-Object controlId -eq 'AZURE-04'
    $ctrl.status | Should -Be 'Compliant'
    @($ctrl.warnings).Count | Should -Be 1
  }

  It 'uses strict type checks in Get-ControlLicenseGateStatus Mode=all so M365-03 evaluates when licensed' {
    InModuleScope AvdTenantHardening {
      $allTrue = [pscustomobject]@{ intune = $true; m365AppsDesktop = $true; skuProbeStatus = 'Succeeded' }
      $oneUnknown = [pscustomobject]@{ intune = $true; m365AppsDesktop = 'Unknown'; skuProbeStatus = 'Succeeded' }
      $oneFalse = [pscustomobject]@{ intune = $true; m365AppsDesktop = $false; skuProbeStatus = 'Succeeded' }
      (Get-ControlLicenseGateStatus -Capabilities $allTrue -RequiredKeys @('intune', 'm365AppsDesktop') -Mode 'all') | Should -Be 'Licensed'
      (Get-ControlLicenseGateStatus -Capabilities $oneUnknown -RequiredKeys @('intune', 'm365AppsDesktop') -Mode 'all') | Should -Be 'Unknown'
      (Get-ControlLicenseGateStatus -Capabilities $oneFalse -RequiredKeys @('intune', 'm365AppsDesktop') -Mode 'all') | Should -Be 'NotApplicable'
    }

    $b = New-StatefulMockBackend
    $preflight = Test-TenantHardeningPreflight -Domains @('m365') -MgContext (New-MockMgContext) -GraphInvoker $b.GraphInvoker -OutputDir (Join-Path $TestDrive 'm36503-out') -SnapshotPath (Join-Path $TestDrive 'm36503-snap')
    $caps = Resolve-TenantLicenseCapabilities -GraphInvoker $b.GraphInvoker
    $base = Get-TenantHardeningBaseline

    $auditOk = Invoke-TenantHardeningAudit -Domains @('m365') -ControlIds @('M365-03') -Preflight $preflight -Capabilities $caps -Baselines $base -GraphInvoker $b.GraphInvoker
    ($auditOk.Controls | Where-Object controlId -eq 'M365-03').status | Should -Be 'Compliant'

    $inner = $b.GraphInvoker
    $driftInv = {
      param($M, $U, $B)
      if ($U -match 'microsoft365Apps/installationOptions') { return [pscustomobject]@{ updateChannel = 'Current' } }
      return (& $inner $M $U $B)
    }.GetNewClosure()
    $auditDrift = Invoke-TenantHardeningAudit -Domains @('m365') -ControlIds @('M365-03') -Preflight $preflight -Capabilities $caps -Baselines $base -GraphInvoker $driftInv
    ($auditDrift.Controls | Where-Object controlId -eq 'M365-03').status | Should -Be 'Drift'

    $blockedInv = {
      param($M, $U, $B)
      if ($U -match 'microsoft365Apps/installationOptions') { throw '403 Forbidden: Authorization_RequestDenied' }
      return (& $inner $M $U $B)
    }.GetNewClosure()
    $auditBlocked = Invoke-TenantHardeningAudit -Domains @('m365') -ControlIds @('M365-03') -Preflight $preflight -Capabilities $caps -Baselines $base -GraphInvoker $blockedInv
    $m36503Blocked = $auditBlocked.Controls | Where-Object controlId -eq 'M365-03'
    $m36503Blocked.status | Should -Be 'BlockedPermission'
    $m36503Blocked.remediation | Should -Match 'OrgSettings-Microsoft365Install\.Read\.All'

    $errInv = {
      param($M, $U, $B)
      if ($U -match 'microsoft365Apps/installationOptions') { throw '500 InternalServerError: Transient failure' }
      return (& $inner $M $U $B)
    }.GetNewClosure()
    $auditErr = Invoke-TenantHardeningAudit -Domains @('m365') -ControlIds @('M365-03') -Preflight $preflight -Capabilities $caps -Baselines $base -GraphInvoker $errInv
    ($auditErr.Controls | Where-Object controlId -eq 'M365-03').status | Should -Be 'Unknown'

    $usgovCalls = [System.Collections.Generic.List[string]]::new()
    $usgovInv = {
      param($M, $U, $B)
      $usgovCalls.Add($U)
      return (& $inner $M $U $B)
    }.GetNewClosure()
    $preflightGov = Test-TenantHardeningPreflight -Cloud 'usgov' -Domains @('m365') -MgContext (New-MockMgContext -Environment 'USGov') -GraphInvoker $usgovInv -OutputDir (Join-Path $TestDrive 'm36503-gov-out') -SnapshotPath (Join-Path $TestDrive 'm36503-gov-snap')
    $auditGov = Invoke-TenantHardeningAudit -Domains @('m365') -Cloud 'usgov' -ControlIds @('M365-03') -Preflight $preflightGov -Capabilities $caps -Baselines $base -GraphInvoker $usgovInv
    ($auditGov.Controls | Where-Object controlId -eq 'M365-03').status | Should -Be 'Compliant'
    ($auditGov.Controls | Where-Object controlId -eq 'M365-03').details | Should -Match 'Commercial-only'
    @($usgovCalls | Where-Object { $_ -match 'microsoft365Apps/installationOptions' }).Count | Should -Be 0
  }

  It 'redacts Azure Storage, Key Vault, and diagnostic setting names by default and preserves them with -IncludeRawIdentifiers' {
    $b = New-StatefulMockBackend
    $armRed = {
      param($M, $P, $B)
      $null = $M, $B
      if ($P -match 'diagnosticSettings') {
        return [pscustomobject]@{
          value = @(
            [pscustomobject]@{
              name       = 'diag-demo-activity'
              properties = [pscustomobject]@{
                logs = @(
                  [pscustomobject]@{ category = 'Administrative'; enabled = $true; retentionPolicy = [pscustomobject]@{ enabled = $false; days = 0 } }
                )
              }
            }
          )
        }
      }
      if ($P -match 'storageAccounts') {
        return [pscustomobject]@{
          value = @(
            [pscustomobject]@{
              name       = 'stdemostorage01'
              properties = [pscustomobject]@{ minimumTlsVersion = 'TLS1_0'; supportsHttpsTrafficOnly = $true; allowBlobPublicAccess = $false }
            }
          )
        }
      }
      if ($P -match 'KeyVault/vaults') {
        return [pscustomobject]@{
          value = @(
            [pscustomobject]@{
              id         = "/subscriptions/$($script:testSubId)/resourceGroups/rg-demo/providers/Microsoft.KeyVault/vaults/kv-demo-vault"
              name       = 'kv-demo-vault'
              properties = [pscustomobject]@{ enableSoftDelete = $true; enablePurgeProtection = $false; enableRbacAuthorization = $true; networkAcls = [pscustomobject]@{ defaultAction = 'Allow' } }
            }
          )
        }
      }
      return [pscustomobject]@{ value = @() }
    }
    $outRed = Join-Path $TestDrive 'az-red-out'
    $outRaw = Join-Path $TestDrive 'az-raw-out'
    $snapDir = Join-Path $TestDrive 'az-red-snap'
    $preflight = Test-TenantHardeningPreflight -Domains @('azure') -MgContext (New-MockMgContext) -AzContext (New-MockAzContext) -GraphInvoker $b.GraphInvoker -OutputDir $outRed -SnapshotPath $snapDir
    $caps = Resolve-TenantLicenseCapabilities -GraphInvoker $b.GraphInvoker
    $audit = Invoke-TenantHardeningAudit -Domains @('azure') -ControlIds @('AZURE-04', 'AZURE-05') -Preflight $preflight -Capabilities $caps -Baselines (Get-TenantHardeningBaseline) -GraphInvoker $b.GraphInvoker -ArmInvoker $armRed
    $artRed = Export-TenantHardeningArtifacts -OutputDir $outRed -ExecutionId 'exec-az-red' -Mode 'audit' -Cloud 'commercial' -Posture 'standard' -Preflight $preflight -Capabilities $caps -Controls $audit.Controls -ExtraTerms $audit.ExtraTerms
    $redJson = Get-Content -LiteralPath $artRed.ScorecardJsonPath -Raw
    $redJson | Should -Not -Match 'diag-demo-activity'
    $redJson | Should -Not -Match 'stdemostorage01'
    $redJson | Should -Not -Match 'kv-demo-vault'
    $redJson | Should -Match '<name-\d+>'

    $artRaw = Export-TenantHardeningArtifacts -OutputDir $outRaw -ExecutionId 'exec-az-raw' -Mode 'audit' -Cloud 'commercial' -Posture 'standard' -Preflight $preflight -Capabilities $caps -Controls $audit.Controls -ExtraTerms $audit.ExtraTerms -IncludeRawIdentifiers
    $rawJson = Get-Content -LiteralPath $artRaw.ScorecardJsonPath -Raw
    $rawJson | Should -Match 'diag-demo-activity'
    $rawJson | Should -Match 'stdemostorage01'
    $rawJson | Should -Match 'kv-demo-vault'
  }

  It 'preserves _domainkey selector labels and shares domain tokens during redaction (M365-07)' {
    $dkimLine = "DKIM selector CNAMEs (selector1._domainkey.fabrikam-test.example / selector2._domainkey.fabrikam-test.example) are not verified for 'fabrikam-test.example'."
    $red = Format-TenantHardeningRedaction -Text $dkimLine
    $red | Should -Be "DKIM selector CNAMEs (selector1._domainkey.<domain-1> / selector2._domainkey.<domain-1>) are not verified for '<domain-1>'."
  }

  It 'keeps prose hyphens and parentheses readable in ConvertTo-SafeMarkdownText while escaping injection syntax' {
    (ConvertTo-SafeMarkdownText -Text 'Restrict non-admin (default)') | Should -Be 'Restrict non-admin (default)'
    $listLine = ConvertTo-SafeMarkdownText -Text '- injected item' -AllowNewlines
    $listLine | Should -Be '\- injected item'
    $plusLine = ConvertTo-SafeMarkdownText -Text '+ injected item' -AllowNewlines
    $plusLine | Should -Be '\+ injected item'
    $multi = ConvertTo-SafeMarkdownText -Text "Line 1`n- item 2" -AllowNewlines
    $multi | Should -Match 'Line 1\n\\- item 2'
    $dirty = "Evil`u{202E} [link](https://bad.example) | <tag> ``code``"
    $safe = ConvertTo-SafeMarkdownText -Text $dirty
    $safe | Should -Not -Match '[\u202E]'
    $safe | Should -Match '\\\[link\\\]'
    $safe | Should -Match '\\\|'
    $safe | Should -Match '\\<tag\\>'
    $safe | Should -Match '\\`code\\`'
  }

  It 'surfaces apply failure warnings and details when a write operation throws (ENTRA-10)' {
    $b = New-StatefulMockBackend
    $inner = $b.GraphInvoker
    $failInv = {
      param($M, $U, $B)
      if ($M -eq 'PUT' -and $U -eq '/v1.0/policies/adminConsentRequestPolicy') {
        throw 'BadRequest: Invalid property in adminConsentRequestPolicy payload'
      }
      return (& $inner $M $U $B)
    }.GetNewClosure()

    $preflight = Test-TenantHardeningPreflight -Domains @('entra') -Mode 'apply' -ExpectedTenantId $script:testTenantId -MgContext (New-MockMgContext) -GraphInvoker $failInv -OutputDir (Join-Path $TestDrive 'e10fail-out') -SnapshotPath (Join-Path $TestDrive 'e10fail-snap')
    $caps = Resolve-TenantLicenseCapabilities -GraphInvoker $failInv
    $base = Get-TenantHardeningBaseline
    $audit = Invoke-TenantHardeningAudit -Domains @('entra') -ControlIds @('ENTRA-10') -Preflight $preflight -Capabilities $caps -Baselines $base -AdminConsentReviewerGroupIds @($script:reviewerGroupId) -GraphInvoker $failInv

    $applyWarns = @()
    $appRes = Invoke-TenantHardeningApply -Domains @('entra') -ControlIds @('ENTRA-10') -ExecutionId 'exec-e10-fail' -Preflight $preflight -Capabilities $caps -Baselines $base -AuditResult $audit -AdminConsentReviewerGroupIds @($script:reviewerGroupId) -GraphInvoker $failInv -WarningVariable applyWarns -WarningAction SilentlyContinue -Confirm:$false
    $appRes.Failed | Should -Be 1
    ($applyWarns -join ' ') | Should -Match 'Invalid property in adminConsentRequestPolicy payload'
    $ctrl = $audit.Controls | Where-Object controlId -eq 'ENTRA-10'
    $ctrl.status | Should -Be 'Failed'
    $ctrl.details | Should -Match 'Invalid property in adminConsentRequestPolicy payload'
    ($ctrl.findings -join ' ') | Should -Match 'Invalid property in adminConsentRequestPolicy payload'
  }

  It 'reconciles Entra allowInvitesFrom recalculation after guestUserRoleId PATCH in apply and rollback (ENTRA-07, ENTRA-08)' {
    $backend = New-StatefulMockBackend
    $inner = $backend.GraphInvoker
    $recalcInv = {
      param($M, $U, $B)
      if ($M -eq 'PATCH' -and $U -eq '/v1.0/policies/authorizationPolicy') {
        $null = & $inner $M $U $B
        if ($B -is [System.Collections.IDictionary] -and $B.Contains('guestUserRoleId') -and $B.Contains('allowInvitesFrom')) {
          $backend.State.authorizationPolicy.allowInvitesFrom = 'adminsGuestInvitersAndAllMembers'
        }
        return $null
      }
      return (& $inner $M $U $B)
    }.GetNewClosure()

    $preflight = Test-TenantHardeningPreflight -Domains @('entra') -Mode 'apply' -ExpectedTenantId $script:testTenantId -MgContext (New-MockMgContext) -GraphInvoker $recalcInv -OutputDir (Join-Path $TestDrive 'recalc-out') -SnapshotPath (Join-Path $TestDrive 'recalc-snap')
    $caps = Resolve-TenantLicenseCapabilities -GraphInvoker $recalcInv
    $base = Get-TenantHardeningBaseline
    $audit = Invoke-TenantHardeningAudit -Domains @('entra') -ControlIds @('ENTRA-07', 'ENTRA-08') -Preflight $preflight -Capabilities $caps -Baselines $base -GraphInvoker $recalcInv

    $appRes = Invoke-TenantHardeningApply -Domains @('entra') -IncludeDisruptiveChanges -ControlIds @('ENTRA-07', 'ENTRA-08') -ExecutionId 'exec-recalc' -Preflight $preflight -Capabilities $caps -Baselines $base -AuditResult $audit -GraphInvoker $recalcInv -Confirm:$false
    $appRes.Succeeded | Should -Be 1
    $appRes.Failed | Should -Be 0
    $backend.State.authorizationPolicy.guestUserRoleId | Should -Be '2af84b1e-32c8-42b7-82bc-daa82404023b'
    $backend.State.authorizationPolicy.allowInvitesFrom | Should -Be 'adminsAndGuestInviters'

    $applyPatches = @($backend.Calls | Where-Object { $_.Plane -eq 'graph' -and $_.Method -eq 'PATCH' -and $_.Uri -eq '/v1.0/policies/authorizationPolicy' })
    $applyPatches.Count | Should -Be 2
    $applyPatches[1].Body.Keys | Should -Be @('allowInvitesFrom')
    $applyPatches[1].Body['allowInvitesFrom'] | Should -Be 'adminsAndGuestInviters'

    $preRbCount = $backend.Calls.Count
    $rb = Invoke-TenantHardeningRollback -SnapshotFile $appRes.SnapshotPath -ExpectedSnapshotSha256 $appRes.SnapshotSha256 -Preflight $preflight -GraphInvoker $recalcInv -Confirm:$false
    $rb.Restored | Should -Be 1
    $backend.State.authorizationPolicy.guestUserRoleId | Should -Be 'a0b1b346-4d3e-4e8b-98f8-753987be4970'
    $backend.State.authorizationPolicy.allowInvitesFrom | Should -Be 'everyone'
    $rbPatches = @($backend.Calls | Select-Object -Skip $preRbCount | Where-Object { $_.Plane -eq 'graph' -and $_.Method -eq 'PATCH' -and $_.Uri -eq '/v1.0/policies/authorizationPolicy' })
    $rbPatches.Count | Should -Be 2
    $rbPatches[1].Body.Keys | Should -Be @('allowInvitesFrom')
    $rbPatches[1].Body['allowInvitesFrom'] | Should -Be 'everyone'
  }

  It 'probes adminConsentRequestPolicy on demand when ENTRA-09 runs standalone without ENTRA-10' {
    # Case A: adminConsentRequestPolicy is enabled -> Planned under -WhatIf, Remediated under -Apply.
    $b = New-StatefulMockBackend
    $b.State.adminConsentPolicy.isEnabled = $true
    $preflight = Test-TenantHardeningPreflight -Domains @('entra') -Mode 'apply' -ExpectedTenantId $script:testTenantId -MgContext (New-MockMgContext) -GraphInvoker $b.GraphInvoker -OutputDir (Join-Path $TestDrive 'e09-ok-out') -SnapshotPath (Join-Path $TestDrive 'e09-ok-snap')
    $caps = Resolve-TenantLicenseCapabilities -GraphInvoker $b.GraphInvoker
    $base = Get-TenantHardeningBaseline

    $auditWi = Invoke-TenantHardeningAudit -Domains @('entra') -ControlIds @('ENTRA-09') -Preflight $preflight -Capabilities $caps -Baselines $base -GraphInvoker $b.GraphInvoker
    $null = Invoke-TenantHardeningApply -Domains @('entra') -IncludeDisruptiveChanges -ControlIds @('ENTRA-09') -ExecutionId 'exec-e09-wi' -Preflight $preflight -Capabilities $caps -Baselines $base -AuditResult $auditWi -GraphInvoker $b.GraphInvoker -WhatIf
    ($auditWi.Controls | Where-Object controlId -eq 'ENTRA-09').status | Should -Be 'Planned'

    $auditApply = Invoke-TenantHardeningAudit -Domains @('entra') -ControlIds @('ENTRA-09') -Preflight $preflight -Capabilities $caps -Baselines $base -GraphInvoker $b.GraphInvoker
    $resApply = Invoke-TenantHardeningApply -Domains @('entra') -IncludeDisruptiveChanges -ControlIds @('ENTRA-09') -ExecutionId 'exec-e09-ok' -Preflight $preflight -Capabilities $caps -Baselines $base -AuditResult $auditApply -GraphInvoker $b.GraphInvoker -Confirm:$false
    $resApply.Succeeded | Should -Be 1
    ($auditApply.Controls | Where-Object controlId -eq 'ENTRA-09').status | Should -Be 'Remediated'
    @($b.State.authorizationPolicy.defaultUserRolePermissions.permissionGrantPoliciesAssigned).Count | Should -Be 0
    $b.State.authorizationPolicy.allowUserConsentForRiskyApps | Should -BeFalse

    # Case B: adminConsentRequestPolicy is disabled -> fails closed as BlockedPrerequisite with zero PATCHes.
    $b2 = New-StatefulMockBackend
    $b2.State.adminConsentPolicy.isEnabled = $false
    $preflight2 = Test-TenantHardeningPreflight -Domains @('entra') -Mode 'apply' -ExpectedTenantId $script:testTenantId -MgContext (New-MockMgContext) -GraphInvoker $b2.GraphInvoker -OutputDir (Join-Path $TestDrive 'e09-blk-out') -SnapshotPath (Join-Path $TestDrive 'e09-blk-snap')
    $auditBlk = Invoke-TenantHardeningAudit -Domains @('entra') -ControlIds @('ENTRA-09') -Preflight $preflight2 -Capabilities $caps -Baselines $base -GraphInvoker $b2.GraphInvoker
    $resBlk = Invoke-TenantHardeningApply -Domains @('entra') -IncludeDisruptiveChanges -ControlIds @('ENTRA-09') -ExecutionId 'exec-e09-blk' -Preflight $preflight2 -Capabilities $caps -Baselines $base -AuditResult $auditBlk -GraphInvoker $b2.GraphInvoker -Confirm:$false
    $resBlk.Succeeded | Should -Be 0
    ($auditBlk.Controls | Where-Object controlId -eq 'ENTRA-09').status | Should -Be 'BlockedPrerequisite'
    @($b2.Calls | Where-Object { $_.Plane -eq 'graph' -and $_.Method -eq 'PATCH' -and $_.Uri -eq '/v1.0/policies/authorizationPolicy' }).Count | Should -Be 0
  }

  It 'warns without false Drift when Graph omits isRequireAcceptingUserToMatchInvitedUserEnabled while still flagging explicit false (M365-01)' {
    $base = Get-TenantHardeningBaseline

    # Case A: property omitted on compliant SharePoint settings -> Compliant with warning, zero PATCHes.
    $b = New-StatefulMockBackend -Compliant
    $b.State.sharePointSettings.PSObject.Properties.Remove('isRequireAcceptingUserToMatchInvitedUserEnabled')
    $preflight = Test-TenantHardeningPreflight -Domains @('m365') -Mode 'apply' -ExpectedTenantId $script:testTenantId -MgContext (New-MockMgContext) -GraphInvoker $b.GraphInvoker -OutputDir (Join-Path $TestDrive 'm365-om-out') -SnapshotPath (Join-Path $TestDrive 'm365-om-snap')
    $caps = Resolve-TenantLicenseCapabilities -GraphInvoker $b.GraphInvoker
    $audit = Invoke-TenantHardeningAudit -Domains @('m365') -ControlIds @('M365-01') -Preflight $preflight -Capabilities $caps -Baselines $base -GraphInvoker $b.GraphInvoker
    $c = $audit.Controls | Where-Object controlId -eq 'M365-01'
    $c.status | Should -Be 'Compliant'
    @($c.findings).Count | Should -Be 0
    ($c.warnings -join ' ') | Should -Match 'isRequireAcceptingUserToMatchInvitedUserEnabled'
    ($c.warnings -join ' ') | Should -Match 'Entra B2B'
    $null = Invoke-TenantHardeningApply -Domains @('m365') -ControlIds @('M365-01') -ExecutionId 'exec-m365-om' -Preflight $preflight -Capabilities $caps -Baselines $base -AuditResult $audit -GraphInvoker $b.GraphInvoker -Confirm:$false
    @($b.Calls | Where-Object { $_.Plane -eq 'graph' -and $_.Method -eq 'PATCH' -and $_.Uri -eq '/v1.0/admin/sharepoint/settings' }).Count | Should -Be 0

    # Case B: property omitted while another M365-01 setting is drifted -> patches only drifted setting.
    $b2 = New-StatefulMockBackend -Compliant
    $b2.State.sharePointSettings.PSObject.Properties.Remove('isRequireAcceptingUserToMatchInvitedUserEnabled')
    $b2.State.sharePointSettings.excludedFileExtensionsForSyncApp = @('zip')
    $audit2 = Invoke-TenantHardeningAudit -Domains @('m365') -ControlIds @('M365-01') -Preflight $preflight -Capabilities $caps -Baselines $base -GraphInvoker $b2.GraphInvoker
    ($audit2.Controls | Where-Object controlId -eq 'M365-01').status | Should -Be 'Drift'
    $null = Invoke-TenantHardeningApply -Domains @('m365') -ControlIds @('M365-01') -ExecutionId 'exec-m365-om2' -Preflight $preflight -Capabilities $caps -Baselines $base -AuditResult $audit2 -GraphInvoker $b2.GraphInvoker -Confirm:$false
    $p2 = $b2.Calls | Where-Object { $_.Plane -eq 'graph' -and $_.Method -eq 'PATCH' -and $_.Uri -eq '/v1.0/admin/sharepoint/settings' } | Select-Object -First 1
    $p2 | Should -Not -BeNullOrEmpty
    $p2.Body.Contains('excludedFileExtensionsForSyncApp') | Should -BeTrue
    $p2.Body.Contains('isRequireAcceptingUserToMatchInvitedUserEnabled') | Should -BeFalse

    # Case C: explicit false -> Drift and Apply still PATCHes it to true.
    $b3 = New-StatefulMockBackend -Compliant
    $b3.State.sharePointSettings.isRequireAcceptingUserToMatchInvitedUserEnabled = $false
    $audit3 = Invoke-TenantHardeningAudit -Domains @('m365') -ControlIds @('M365-01') -Preflight $preflight -Capabilities $caps -Baselines $base -GraphInvoker $b3.GraphInvoker
    ($audit3.Controls | Where-Object controlId -eq 'M365-01').status | Should -Be 'Drift'
    $null = Invoke-TenantHardeningApply -Domains @('m365') -ControlIds @('M365-01') -ExecutionId 'exec-m365-f' -Preflight $preflight -Capabilities $caps -Baselines $base -AuditResult $audit3 -GraphInvoker $b3.GraphInvoker -Confirm:$false
    $p3 = $b3.Calls | Where-Object { $_.Plane -eq 'graph' -and $_.Method -eq 'PATCH' -and $_.Uri -eq '/v1.0/admin/sharepoint/settings' } | Select-Object -First 1
    $p3 | Should -Not -BeNullOrEmpty
    $p3.Body['isRequireAcceptingUserToMatchInvitedUserEnabled'] | Should -BeTrue
  }

  It 'posts per-platform INTUNE-02 restrictions, handles real-shape default singleton IDs, passes schema, and rolls back safely' {
    $b = New-StatefulMockBackend
    $prefix = '11111111-1111-1111-1111-111111111111'
    $b.State.assignmentFilters = @(
      [pscustomobject]@{ id = 'flt-avd-1'; displayName = '[avd-ops-hardening] AVD Isolated Single-Session Hosts' }
    )
    $b.State.enrollmentConfigs = @(
      [pscustomobject]@{
        id                                = "${prefix}_DefaultLimit"
        '@odata.type'                     = '#microsoft.graph.deviceEnrollmentLimitConfiguration'
        displayName                       = 'All users and all devices'
        priority                          = 0
        deviceEnrollmentConfigurationType = 'limit'
        limit                             = 15
      },
      [pscustomobject]@{
        id                                = "${prefix}_DefaultPlatformRestrictions"
        '@odata.type'                     = '#microsoft.graph.deviceEnrollmentPlatformRestrictionsConfiguration'
        displayName                       = 'All users and all devices'
        priority                          = 0
        deviceEnrollmentConfigurationType = 'platformRestrictions'
        windowsRestriction                = [pscustomobject]@{ platformBlocked = $false; personalDeviceEnrollmentBlocked = $false }
        windowsHomeSkuRestriction         = [pscustomobject]@{ platformBlocked = $false }
      },
      [pscustomobject]@{
        id                                = "${prefix}_WindowsRestore"
        '@odata.type'                     = '#microsoft.graph.windowsRestoreDeviceEnrollmentConfiguration'
        displayName                       = 'All users and all devices'
        priority                          = 0
        deviceEnrollmentConfigurationType = 'windowsRestore'
      },
      [pscustomobject]@{
        id                                = '22222222-2222-2222-2222-222222222222_Limit'
        '@odata.type'                     = '#microsoft.graph.deviceEnrollmentLimitConfiguration'
        displayName                       = '[avd-ops-hardening] Device Enrollment Limit'
        priority                          = 1
        deviceEnrollmentConfigurationType = 'limit'
        limit                             = 5
      }
    )
    # Add 19 more custom policies (total custom = 20, total entries incl. 3 real defaults = 23):
    # creating 5 per-platform policies must stay within the 25-custom-policy cap.
    for ($i = 2; $i -le 20; $i++) {
      $b.State.enrollmentConfigs += [pscustomobject]@{
        id                                = "custom-limit-$i"
        '@odata.type'                     = '#microsoft.graph.deviceEnrollmentLimitConfiguration'
        displayName                       = "Custom Limit $i"
        priority                          = $i
        deviceEnrollmentConfigurationType = 'limit'
        limit                             = 10
      }
    }

    $preflight = Test-TenantHardeningPreflight -Domains @('intune') -Mode 'apply' -ExpectedTenantId $script:testTenantId -MgContext (New-MockMgContext) -GraphInvoker $b.GraphInvoker -OutputDir (Join-Path $TestDrive 'in2-pp-out') -SnapshotPath (Join-Path $TestDrive 'in2-pp-snap')
    $caps = Resolve-TenantLicenseCapabilities -GraphInvoker $b.GraphInvoker
    $base = Get-TenantHardeningBaseline

    # Custom priority-1 limit=5 beats priority-0 <guid>_DefaultLimit (limit=15), so only platform drift is reported.
    $audit = Invoke-TenantHardeningAudit -Domains @('intune') -ControlIds @('INTUNE-02') -Preflight $preflight -Capabilities $caps -Baselines $base -GraphInvoker $b.GraphInvoker
    $c = $audit.Controls | Where-Object controlId -eq 'INTUNE-02'
    $c.status | Should -Be 'Drift'
    ($c.findings -join ' ') | Should -Not -Match 'Enrollment limit is 15'

    # Apply creates 5 per-platform singular configs (never plural) even when the limit policy already exists.
    $appRes = Invoke-TenantHardeningApply -Domains @('intune') -IncludeDisruptiveChanges -ControlIds @('INTUNE-02') -ExecutionId 'exec-in2-pp' -Preflight $preflight -Capabilities $caps -Baselines $base -AuditResult $audit -GraphInvoker $b.GraphInvoker -Confirm:$false
    $appRes.Succeeded | Should -Be 5
    $appRes.Failed | Should -Be 0
    $posts = @($b.Calls | Where-Object { $_.Plane -eq 'graph' -and $_.Method -eq 'POST' -and $_.Uri -eq '/beta/deviceManagement/deviceEnrollmentConfigurations' })
    $posts.Count | Should -Be 5
    @($posts | Where-Object { $_.Body.'@odata.type' -eq '#microsoft.graph.deviceEnrollmentPlatformRestrictionsConfiguration' }).Count | Should -Be 0
    @($posts | Where-Object { $_.Body.'@odata.type' -eq '#microsoft.graph.deviceEnrollmentPlatformRestrictionConfiguration' }).Count | Should -Be 5
    @($posts | ForEach-Object { $_.Body.platformType }) | Should -Be @('windows', 'ios', 'android', 'androidForWork', 'mac')

    # Snapshot, journal, and receipt all validate against the strict JSON schema.
    Assert-MatchesJsonSchema -JsonPath $appRes.SnapshotPath -SchemaPath $script:snapshotSchemaPath
    Assert-MatchesJsonSchema -JsonPath $appRes.ReceiptPath -SchemaPath $script:snapshotSchemaPath
    $jLineFile = Join-Path $TestDrive 'in2-pp-journal-line.json'
    (Get-Content -LiteralPath $appRes.JournalPath | Select-Object -First 1) | Set-Content -LiteralPath $jLineFile -Encoding utf8
    Assert-MatchesJsonSchema -JsonPath $jLineFile -SchemaPath $script:snapshotSchemaPath

    # Verify live Intune normalization persisted for each platform.
    $createdPlats = @($b.State.enrollmentConfigs | Where-Object { $_.'@odata.type' -eq '#microsoft.graph.deviceEnrollmentPlatformRestrictionConfiguration' })
    foreach ($blockedPt in @('ios', 'android', 'mac')) {
      $cfg = $createdPlats | Where-Object platformType -eq $blockedPt | Select-Object -First 1
      $cfg.platformRestriction.platformBlocked | Should -BeTrue
      $cfg.platformRestriction.personalDeviceEnrollmentBlocked | Should -BeFalse
    }
    foreach ($allowedPt in @('windows', 'androidForWork')) {
      $cfg = $createdPlats | Where-Object platformType -eq $allowedPt | Select-Object -First 1
      $cfg.platformRestriction.platformBlocked | Should -BeFalse
      $cfg.platformRestriction.personalDeviceEnrollmentBlocked | Should -BeTrue
    }

    # Re-audit returns Compliant with zero findings.
    $auditAfter = Invoke-TenantHardeningAudit -Domains @('intune') -ControlIds @('INTUNE-02') -Preflight $preflight -Capabilities $caps -Baselines $base -GraphInvoker $b.GraphInvoker
    $cAfter = $auditAfter.Controls | Where-Object controlId -eq 'INTUNE-02'
    $cAfter.status | Should -Be 'Compliant'
    @($cAfter.findings).Count | Should -Be 0

    # Idempotent re-apply emits zero additional POST/PATCH calls.
    $callsBeforeReapply = $b.Calls.Count
    $reapply = Invoke-TenantHardeningApply -Domains @('intune') -IncludeDisruptiveChanges -ControlIds @('INTUNE-02') -ExecutionId 'exec-in2-pp-2' -Preflight $preflight -Capabilities $caps -Baselines $base -AuditResult $auditAfter -GraphInvoker $b.GraphInvoker -Confirm:$false
    $reapply.Succeeded | Should -Be 0
    @($b.Calls | Select-Object -Skip $callsBeforeReapply | Where-Object { $_.Plane -eq 'graph' -and $_.Method -in @('POST', 'PATCH') }).Count | Should -Be 0

    # Rollback deletes all 5 created policies and never calls setPriority or DELETE on real-shape defaults.
    $rb = Invoke-TenantHardeningRollback -SnapshotFile $appRes.SnapshotPath -ExpectedSnapshotSha256 $appRes.SnapshotSha256 -Preflight $preflight -GraphInvoker $b.GraphInvoker -Confirm:$false
    $rb.Deleted | Should -Be 5
    @($b.Calls | Where-Object { $_.Plane -eq 'graph' -and $_.Uri -match 'setPriority' -and $_.Uri -match '(_Default|_WindowsRestore)' }).Count | Should -Be 0
    @($b.Calls | Where-Object { $_.Plane -eq 'graph' -and $_.Method -eq 'DELETE' -and $_.Uri -match '(_Default|_WindowsRestore)' }).Count | Should -Be 0
    @($b.Calls | Where-Object { $_.Plane -eq 'graph' -and $_.Uri -match '22222222-2222-2222-2222-222222222222_Limit/setPriority' }).Count | Should -Be 1
  }

  It 'keeps backward-compatible INTUNE-02 Compliant audit for hardened legacy defaultPlatformRestrictions' {
    $b = New-StatefulMockBackend -Compliant
    $b.State.enrollmentConfigs[2].limit = 5
    $preflight = Test-TenantHardeningPreflight -Domains @('intune') -Mode 'audit' -ExpectedTenantId $script:testTenantId -MgContext (New-MockMgContext) -GraphInvoker $b.GraphInvoker -OutputDir (Join-Path $TestDrive 'in2-leg-out') -SnapshotPath (Join-Path $TestDrive 'in2-leg-snap')
    $caps = Resolve-TenantLicenseCapabilities -GraphInvoker $b.GraphInvoker
    $base = Get-TenantHardeningBaseline
    $audit = Invoke-TenantHardeningAudit -Domains @('intune') -ControlIds @('INTUNE-02') -Preflight $preflight -Capabilities $caps -Baselines $base -GraphInvoker $b.GraphInvoker
    ($audit.Controls | Where-Object controlId -eq 'INTUNE-02').status | Should -Be 'Compliant'
  }

  It 'plans only drifted Teams resources in M365-05 without emitting redundant no-op mutations' {
    # Case 1: Federation-only drift (standard) plans only Set-CsTenantFederationConfiguration.
    $bFed = New-StatefulMockBackend -Compliant
    $bFed.State.teamsFederation.AllowTeamsConsumer = $true
    $bFed.State.teamsFederation.AllowTeamsConsumerInbound = $true
    $pfFed = Test-TenantHardeningPreflight -Domains @('m365') -Mode 'apply' -ExpectedTenantId $script:testTenantId -IncludeTeamsChecks -MgContext (New-MockMgContext) -GraphInvoker $bFed.GraphInvoker -TeamsInvoker $bFed.TeamsInvoker -OutputDir (Join-Path $TestDrive 'm365-05-fed-out') -SnapshotPath (Join-Path $TestDrive 'm365-05-fed-snap')
    $capsFed = Resolve-TenantLicenseCapabilities -GraphInvoker $bFed.GraphInvoker
    $baseFed = Get-TenantHardeningBaseline
    $auditFed = Invoke-TenantHardeningAudit -Domains @('m365') -ControlIds @('M365-05') -IncludeTeamsChecks -Posture 'standard' -Preflight $pfFed -Capabilities $capsFed -Baselines $baseFed -GraphInvoker $bFed.GraphInvoker -TeamsInvoker $bFed.TeamsInvoker
    ($auditFed.Controls | Where-Object controlId -eq 'M365-05').status | Should -Be 'Drift'
    $resFed = Invoke-TenantHardeningApply -Domains @('m365') -ControlIds @('M365-05') -IncludeTeamsChecks -IncludeDisruptiveChanges -Posture 'standard' -ExecutionId 'exec-m365-05-fed' -Preflight $pfFed -Capabilities $capsFed -Baselines $baseFed -AuditResult $auditFed -GraphInvoker $bFed.GraphInvoker -TeamsInvoker $bFed.TeamsInvoker -Confirm:$false
    $resFed.Succeeded | Should -Be 1
    $resFed.Failed | Should -Be 0
    @($resFed.Operations | ForEach-Object OperationId) | Should -Be @('m365-05-teams-fed')
    @($bFed.Calls | Where-Object { $_.Plane -eq 'teams' -and $_.Command -eq 'Set-CsTenantFederationConfiguration' }).Count | Should -Be 1
    @($bFed.Calls | Where-Object { $_.Plane -eq 'teams' -and $_.Command -eq 'Set-CsTeamsMeetingPolicy' }).Count | Should -Be 0
    $snapFed = Get-Content -LiteralPath $resFed.SnapshotPath -Raw | ConvertFrom-Json -Depth 20
    @($snapFed.resources | ForEach-Object resourceType) | Should -Contain 'teamsFederationConfiguration'
    @($snapFed.resources | ForEach-Object resourceType) | Should -Not -Contain 'teamsMeetingPolicy'

    # Case 2: Meeting-only drift (standard) plans only Set-CsTeamsMeetingPolicy.
    $bMtg = New-StatefulMockBackend -Compliant
    $bMtg.State.teamsMeetingPolicy.AllowExternalParticipantGiveRequestControl = $true
    $pfMtg = Test-TenantHardeningPreflight -Domains @('m365') -Mode 'apply' -ExpectedTenantId $script:testTenantId -IncludeTeamsChecks -MgContext (New-MockMgContext) -GraphInvoker $bMtg.GraphInvoker -TeamsInvoker $bMtg.TeamsInvoker -OutputDir (Join-Path $TestDrive 'm365-05-mtg-out') -SnapshotPath (Join-Path $TestDrive 'm365-05-mtg-snap')
    $capsMtg = Resolve-TenantLicenseCapabilities -GraphInvoker $bMtg.GraphInvoker
    $baseMtg = Get-TenantHardeningBaseline
    $auditMtg = Invoke-TenantHardeningAudit -Domains @('m365') -ControlIds @('M365-05') -IncludeTeamsChecks -Posture 'standard' -Preflight $pfMtg -Capabilities $capsMtg -Baselines $baseMtg -GraphInvoker $bMtg.GraphInvoker -TeamsInvoker $bMtg.TeamsInvoker
    ($auditMtg.Controls | Where-Object controlId -eq 'M365-05').status | Should -Be 'Drift'
    $resMtg = Invoke-TenantHardeningApply -Domains @('m365') -ControlIds @('M365-05') -IncludeTeamsChecks -IncludeDisruptiveChanges -Posture 'standard' -ExecutionId 'exec-m365-05-mtg' -Preflight $pfMtg -Capabilities $capsMtg -Baselines $baseMtg -AuditResult $auditMtg -GraphInvoker $bMtg.GraphInvoker -TeamsInvoker $bMtg.TeamsInvoker -Confirm:$false
    $resMtg.Succeeded | Should -Be 1
    $resMtg.Failed | Should -Be 0
    @($resMtg.Operations | ForEach-Object OperationId) | Should -Be @('m365-05-teams-mtg')
    @($bMtg.Calls | Where-Object { $_.Plane -eq 'teams' -and $_.Command -eq 'Set-CsTeamsMeetingPolicy' }).Count | Should -Be 1
    @($bMtg.Calls | Where-Object { $_.Plane -eq 'teams' -and $_.Command -eq 'Set-CsTenantFederationConfiguration' }).Count | Should -Be 0
    $snapMtg = Get-Content -LiteralPath $resMtg.SnapshotPath -Raw | ConvertFrom-Json -Depth 20
    @($snapMtg.resources | ForEach-Object resourceType) | Should -Contain 'teamsMeetingPolicy'
    @($snapMtg.resources | ForEach-Object resourceType) | Should -Not -Contain 'teamsFederationConfiguration'

    # Case 3: Meeting-only drift (itar-cui anonymous join) plans only Set-CsTeamsMeetingPolicy.
    $bItar = New-StatefulMockBackend -Compliant
    $bItar.State.teamsMeetingPolicy.AllowAnonymousUsersToJoinMeeting = $true
    $pfItar = Test-TenantHardeningPreflight -Domains @('m365') -Mode 'apply' -ExpectedTenantId $script:testTenantId -IncludeTeamsChecks -MgContext (New-MockMgContext) -GraphInvoker $bItar.GraphInvoker -TeamsInvoker $bItar.TeamsInvoker -OutputDir (Join-Path $TestDrive 'm365-05-itar-out') -SnapshotPath (Join-Path $TestDrive 'm365-05-itar-snap')
    $capsItar = Resolve-TenantLicenseCapabilities -GraphInvoker $bItar.GraphInvoker
    $baseItar = Get-TenantHardeningBaseline
    $auditItar = Invoke-TenantHardeningAudit -Domains @('m365') -ControlIds @('M365-05') -IncludeTeamsChecks -Posture 'itar-cui' -Preflight $pfItar -Capabilities $capsItar -Baselines $baseItar -GraphInvoker $bItar.GraphInvoker -TeamsInvoker $bItar.TeamsInvoker
    ($auditItar.Controls | Where-Object controlId -eq 'M365-05').status | Should -Be 'Drift'
    $resItar = Invoke-TenantHardeningApply -Domains @('m365') -ControlIds @('M365-05') -IncludeTeamsChecks -IncludeDisruptiveChanges -Posture 'itar-cui' -ExecutionId 'exec-m365-05-itar' -Preflight $pfItar -Capabilities $capsItar -Baselines $baseItar -AuditResult $auditItar -GraphInvoker $bItar.GraphInvoker -TeamsInvoker $bItar.TeamsInvoker -Confirm:$false
    $resItar.Succeeded | Should -Be 1
    $resItar.Failed | Should -Be 0
    @($resItar.Operations | ForEach-Object OperationId) | Should -Be @('m365-05-teams-mtg')
    @($bItar.Calls | Where-Object { $_.Plane -eq 'teams' -and $_.Command -eq 'Set-CsTenantFederationConfiguration' }).Count | Should -Be 0
    $bItar.State.teamsMeetingPolicy.AllowAnonymousUsersToJoinMeeting | Should -BeFalse
  }
}

# =====================================================================
# 10. Greenfield M365 Handoff UTCM Bridge (-HandoffPath)
# =====================================================================
Describe 'Greenfield M365 Handoff UTCM Bridge (-HandoffPath)' {
  BeforeAll {
    function script:New-TestGreenfieldHandoff {
      param(
        [string] $ExportMode = 'public-redacted',
        [string] $Cloud = 'commercial',
        [string] $SovereignProfile = 'none',
        [string] $Posture = 'standard',
        [string] $UtcmMode = 'monitorOnly',
        [string] $UtcmEvidenceMode = 'snapshot-compare',
        [bool] $SnapshotEnabled = $true,
        [string] $UpstreamTenantId = '<tenant-id>',
        [string] $BridgeTenantId = '<tenant-id>',
        [bool] $ExecutionEligible = $true
      )
      $redStatus = if ($ExportMode -eq 'local-attach') { 'local-unredacted' } else { 'public-redacted' }
      return [ordered]@{
        schema                    = 'm365-greenfield-handoff/v1'
        contractVersion           = 1
        exportMode                = $ExportMode
        cloud                     = $Cloud
        sovereignProfile          = $SovereignProfile
        posture                   = $Posture
        environment               = 'prod'
        redactionStatus           = $redStatus
        writtenCostEstimateDigest = 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855'
        billingDisclosures        = @(
          [ordered]@{
            id            = 'entra-p1-p2-utcm-licensing'
            area          = 'Entra ID P1/P2 (UTCM)'
            pricingStatus = 'unknown'
            note          = 'UTCM monitoring and snapshots require Entra ID P1 or P2 (not Entra Free).'
          }
        )
        teardownDisclosures       = @(
          [ordered]@{
            id     = 'utcm-monitor-quota-slot'
            item   = 'UTCM monitor quota slot'
            detail = 'Delete unused configurationMonitors to preserve the 30-monitor tenant quota.'
          }
        )
        upstreamContracts         = [ordered]@{
          cloudEnvironmentsSchema = 'avd-cloud-environments/v1'
          entraManifestSchema     = 'avd-ops-entra-manifest/v1'
          tenantId                = $UpstreamTenantId
        }
        utcm                      = [ordered]@{
          mode              = $UtcmMode
          apiVersion        = 'v1.0'
          authModel         = 'service-principal-monitoring'
          servicePrincipals = [ordered]@{
            tcmAppId               = '03b07b79-c5bc-4b5e-9bfa-13acf4a99998'
            m365AdminServicesAppId = '6b91db1b-f05b-405a-a0b2-e3f60b28d645'
          }
          monitor           = [ordered]@{
            displayName        = 'avdlz-prod'
            runFrequencyHours  = 6
            dailyResourceCount = $(if ($UtcmMode -eq 'disabled') { 0 } else { 4 })
            quotas             = [ordered]@{ maxMonitorsPerTenant = 30; maxDailyResourcesPerTenant = 800 }
            baseline           = [ordered]@{
              displayName       = 'avdlz-v1'
              description       = 'Read-only v1.0 baseline'
              parameters        = @()
              baselineResources = @(
                if ($UtcmMode -ne 'disabled') {
                  [ordered]@{
                    displayName    = 'Entra Auth'
                    resourceType   = 'microsoft.entra.authorizationpolicy'
                    capabilityTier = 'v1.0-monitor'
                    controlId      = 'ENTRA-01'
                    properties     = @([ordered]@{ name = 'defaultUserRolePermissions'; value = @([ordered]@{ name = 'allowedToCreateApps'; value = $false }) })
                  }
                }
              )
            }
          }
          snapshot          = [ordered]@{
            enabled           = $SnapshotEnabled
            monthlyQuotaLimit = 20000
            resources         = $(if ($SnapshotEnabled) { @('microsoft.entra.authorizationpolicy') } else { @() })
          }
        }
        nativeControlPlanes       = [ordered]@{
          entra         = [ordered]@{ baselinePath = 'planes/entra/baselines/tenant-hardening-baseline.json'; conditionalAccessDefaultState = 'enabledForReportingButNotEnforced'; breakGlassCountMin = 2 }
          intune        = [ordered]@{ baselinePath = 'planes/intune/baselines/tenant-hardening-baseline.json'; assignmentFilterProfiles = @('avd-multisession') }
          m365          = [ordered]@{ workplaceBaselinePath = 'planes/m365/baselines/vdi-workplace-baseline.json'; hardeningBaselinePath = 'planes/m365/baselines/tenant-hardening-baseline.json'; excludedSyncExtensions = @('pst', 'ost'); teamsVdiMode = 'WebRtc' }
          powerPlatform = [ordered]@{ dlpBaselinePath = 'planes/power-platform/dlp/avd-dlp-baseline.json'; enterprisePoliciesModule = 'Microsoft.PowerPlatform.EnterprisePolicies' }
        }
        externalByoHandoffs       = [ordered]@{
          microsoft365Dsc = [ordered]@{
            mode                = 'external-byo-stopgap'
            embeddedCode        = $false
            generatorIncluded   = $false
            applicableCases     = @('non-utcm-workloads-apply')
            telemetryOptOutCmdlet = 'Set-M365DSCTelemetryOption -Enabled $False'
            caveats             = @('WinPS 5.1 WMI LCM.', 'Opt out telemetry.', 'Check E5/MDO P2.')
          }
        }
        verificationBridge        = [ordered]@{
          script            = 'scripts/security/Invoke-AvdTenantHardening.ps1'
          defaultMode       = 'audit'
          posture           = $Posture
          cloud             = $Cloud
          executionEligible = $ExecutionEligible
          utcmEvidenceMode  = $UtcmEvidenceMode
          tenantId          = $BridgeTenantId
          controlMapping    = @(
            [ordered]@{ controlId = 'ENTRA-01'; nativeTier = 'TierB'; utcmMonitorSupport = 'v1.0'; fallbackPath = 'invoke-avd-tenant-hardening' }
          )
        }
      }
    }

    function script:Write-TestJsonFile {
      param(
        [Parameter(Mandatory)][string] $Path,
        [Parameter(Mandatory)] $Value
      )
      $dir = Split-Path -Parent $Path
      if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
      }
      $json = $Value | ConvertTo-Json -Depth 25
      [System.IO.File]::WriteAllText($Path, $json, [System.Text.UTF8Encoding]::new($false))
    }

    $tidCtx = $script:testTenantId
    $subCtx = $script:testSubId
    Set-Item -Path function:global:Get-MgContext -Value ({
      [pscustomobject]@{ TenantId = $tidCtx; Environment = 'Global'; AuthType = 'Delegated'; Account = 'operator@example.com' }
    }.GetNewClosure())
    Set-Item -Path function:global:Get-AzContext -Value ({
      [pscustomobject]@{
        Environment  = [pscustomobject]@{ Name = 'AzureCloud' }
        Tenant       = [pscustomobject]@{ Id = $tidCtx }
        Subscription = [pscustomobject]@{ Id = $subCtx }
        Account      = [pscustomobject]@{ Type = 'User'; Id = 'operator@example.com' }
      }
    }.GetNewClosure())
  }
  AfterAll {
    Remove-Item function:global:Get-MgContext, function:global:Get-AzContext -ErrorAction SilentlyContinue
  }

  It '1. bridges commercial UTCM monitors, drifts, and configurationSnapshotJobs into advisory warnings without schema changes or mutations' {
    $b = New-StatefulMockBackend -Compliant
    $b.State.authorizationPolicy.defaultUserRolePermissions.allowedToCreateApps = $true
    $inner = $b.GraphInvoker
    $utcmCalls = [System.Collections.Generic.List[object]]::new()
    $wrappedInv = {
      param($M, $U, $B)
      if ($U -match '03b07b79-c5bc-4b5e-9bfa-13acf4a99998') {
        $utcmCalls.Add([pscustomobject]@{ Method = $M; Uri = $U })
        return [pscustomobject]@{ value = @([pscustomobject]@{ id = 'sp-tcm-1'; appId = '03b07b79-c5bc-4b5e-9bfa-13acf4a99998' }) }
      }
      if ($U -match '^/?v1\.0/admin/configurationManagement/configurationMonitors') {
        $utcmCalls.Add([pscustomobject]@{ Method = $M; Uri = $U })
        return [pscustomobject]@{ value = @([pscustomobject]@{ id = 'mon-1'; displayName = 'avdlz-prod'; mode = 'monitorOnly' }) }
      }
      if ($U -match '^/?v1\.0/admin/configurationManagement/configurationDrifts') {
        $utcmCalls.Add([pscustomobject]@{ Method = $M; Uri = $U })
        return [pscustomobject]@{
          value = @(
            [pscustomobject]@{
              id                          = 'drift-1'
              resourceType                = 'microsoft.entra.authorizationpolicy'
              baselineResourceDisplayName = 'Entra Auth'
              status                      = 'active'
              driftedProperties           = @(
                [pscustomobject]@{ propertyName = 'defaultUserRolePermissions.allowedToCreateApps'; currentValue = $true; desiredValue = $false }
              )
            }
          )
        }
      }
      if ($U -match '^/?v1\.0/admin/configurationManagement/configurationSnapshotJobs') {
        $utcmCalls.Add([pscustomobject]@{ Method = $M; Uri = $U })
        return [pscustomobject]@{ value = @([pscustomobject]@{ id = 'job-1'; status = 'succeeded' }) }
      }
      if ($U -match 'configurationManagement/configurationSnapshots') {
        throw 'Must query configurationSnapshotJobs, not configurationSnapshots!'
      }
      return (& $inner $M $U $B)
    }.GetNewClosure()

    $handoffPath = Join-Path $TestDrive 'handoff-comm.json'
    Write-TestJsonFile -Path $handoffPath -Value (New-TestGreenfieldHandoff)

    $outDir = Join-Path $TestDrive 'utcm-comm-out'
    $snapDir = Join-Path $TestDrive 'utcm-comm-snap'
    $res = & $script:hardeningScript `
      -Domains @('entra') -ControlIds @('ENTRA-01') `
      -HandoffPath $handoffPath `
      -OutputDir $outDir -SnapshotPath $snapDir `
      -GraphInvoker $wrappedInv

    $entra01 = $res.Report.controls | Where-Object controlId -eq 'ENTRA-01'
    $entra01.status | Should -Be 'Drift'
    ($entra01.details -join ' ') | Should -Match 'UTCM advisory drift'
    ($entra01.warnings -join ' ') | Should -Match 'allowedToCreateApps'
    ($res.Capabilities.warnings -join ' ') | Should -Match 'UTCM advisory: Read 1 monitor\(s\), 1 drift\(s\), 1 snapshot job\(s\)'
    @($utcmCalls | Where-Object { $_.Uri -match 'configurationSnapshotJobs' }).Count | Should -Be 1
    @($b.Calls | Where-Object { $_.Method -ne 'GET' }).Count | Should -Be 0
    Assert-MatchesJsonSchema -JsonPath (Join-Path $outDir 'scorecard.json') -SchemaPath $script:reportSchemaPath
  }

  It '2. sanitizes bidi chars, Markdown injection, secrets, and tenant identifiers in UTCM drift strings before export' {
    $b = New-StatefulMockBackend -Compliant
    $inner = $b.GraphInvoker
    $dirtyDriftValue = "Evil`u{202E} [link](https://bad.example) client_secret=SuperSecret123 corp.private-tenant.example 11111111-1111-1111-1111-111111111111"
    $wrappedInv = {
      param($M, $U, $B)
      if ($U -match '03b07b79-c5bc-4b5e-9bfa-13acf4a99998') {
        return [pscustomobject]@{ value = @([pscustomobject]@{ id = 'sp-tcm-1'; appId = '03b07b79-c5bc-4b5e-9bfa-13acf4a99998' }) }
      }
      if ($U -match '^/?v1\.0/admin/configurationManagement/configurationMonitors') {
        return [pscustomobject]@{ value = @([pscustomobject]@{ id = 'mon-1' }) }
      }
      if ($U -match '^/?v1\.0/admin/configurationManagement/configurationDrifts') {
        return [pscustomobject]@{
          value = @(
            [pscustomobject]@{
              id                          = 'drift-inj'
              resourceType                = 'microsoft.entra.authorizationpolicy'
              baselineResourceDisplayName = "Auth`u{202E}Policy"
              status                      = 'active'
              driftedProperties           = @(
                [pscustomobject]@{ propertyName = 'testProp'; currentValue = $dirtyDriftValue; desiredValue = 'safe' }
              )
            }
          )
        }
      }
      return (& $inner $M $U $B)
    }.GetNewClosure()

    $handoffPath = Join-Path $TestDrive 'handoff-inj.json'
    Write-TestJsonFile -Path $handoffPath -Value (New-TestGreenfieldHandoff -UtcmEvidenceMode 'read-only-monitor-drift' -SnapshotEnabled $false)

    $outDir = Join-Path $TestDrive 'utcm-inj-out'
    $snapDir = Join-Path $TestDrive 'utcm-inj-snap'
    $res = & $script:hardeningScript `
      -Domains @('entra') -ControlIds @('ENTRA-01') `
      -HandoffPath $handoffPath `
      -OutputDir $outDir -SnapshotPath $snapDir `
      -GraphInvoker $wrappedInv

    $entra01 = $res.Report.controls | Where-Object controlId -eq 'ENTRA-01'
    $entra01.status | Should -Be 'Compliant'
    $jsonRaw = Get-Content -LiteralPath (Join-Path $outDir 'scorecard.json') -Raw
    $mdRaw = Get-Content -LiteralPath (Join-Path $outDir 'scorecard.md') -Raw
    foreach ($content in @($jsonRaw, $mdRaw)) {
      $content | Should -Not -Match '[\u202E]'
      $content | Should -Not -Match 'SuperSecret123'
      $content | Should -Not -Match 'corp\.private-tenant\.example'
      $content | Should -Not -Match 'bad\.example'
      $content | Should -Not -Match '11111111-1111-1111-1111-111111111111'
      $content | Should -Not -Match '(?<!\\)\[link\]'
    }
    $jsonRaw | Should -Match '<secret>'
    Assert-MatchesJsonSchema -JsonPath (Join-Path $outDir 'scorecard.json') -SchemaPath $script:reportSchemaPath
  }

  It '3. fails open with advisory warnings on missing TCM SPN and HTTP 403 on UTCM endpoints' {
    $handoffPath = Join-Path $TestDrive 'handoff-failopen.json'
    Write-TestJsonFile -Path $handoffPath -Value (New-TestGreenfieldHandoff)

    # Case A: TCM SPN missing (servicePrincipals returns empty).
    $bMissing = New-StatefulMockBackend -Compliant
    $innerMissing = $bMissing.GraphInvoker
    $invMissing = {
      param($M, $U, $B)
      if ($U -match '03b07b79-c5bc-4b5e-9bfa-13acf4a99998') { return [pscustomobject]@{ value = @() } }
      if ($U -match 'configurationManagement') { throw 'Must not call UTCM endpoints when TCM SPN is absent!' }
      return (& $innerMissing $M $U $B)
    }.GetNewClosure()
    $resMissing = & $script:hardeningScript `
      -Domains @('entra') -ControlIds @('ENTRA-01') `
      -HandoffPath $handoffPath `
      -OutputDir (Join-Path $TestDrive 'utcm-no-spn-out') -SnapshotPath (Join-Path $TestDrive 'utcm-no-spn-snap') `
      -GraphInvoker $invMissing
    ($resMissing.Report.controls | Where-Object controlId -eq 'ENTRA-01').status | Should -Be 'Compliant'
    ($resMissing.Capabilities.warnings -join ' ') | Should -Match '03b07b79-c5bc-4b5e-9bfa-13acf4a99998.*not provisioned'

    # Case B: HTTP 403 Forbidden on UTCM endpoints.
    $b403 = New-StatefulMockBackend -Compliant
    $inner403 = $b403.GraphInvoker
    $inv403 = {
      param($M, $U, $B)
      if ($U -match '03b07b79-c5bc-4b5e-9bfa-13acf4a99998') {
        return [pscustomobject]@{ value = @([pscustomobject]@{ id = 'sp-tcm-1'; appId = '03b07b79-c5bc-4b5e-9bfa-13acf4a99998' }) }
      }
      if ($U -match 'configurationManagement') {
        throw '403 Forbidden: Authorization_RequestDenied'
      }
      return (& $inner403 $M $U $B)
    }.GetNewClosure()
    $res403 = & $script:hardeningScript `
      -Domains @('entra') -ControlIds @('ENTRA-01') `
      -HandoffPath $handoffPath `
      -OutputDir (Join-Path $TestDrive 'utcm-403-out') -SnapshotPath (Join-Path $TestDrive 'utcm-403-snap') `
      -GraphInvoker $inv403
    ($res403.Report.controls | Where-Object controlId -eq 'ENTRA-01').status | Should -Be 'Compliant'
    ($res403.Capabilities.warnings -join ' ') | Should -Match '403 Forbidden'
  }

  It '4. skips UTCM endpoints cleanly with advisory warning when -EntraTier free' {
    $b = New-StatefulMockBackend -Compliant
    $inner = $b.GraphInvoker
    $inv = {
      param($M, $U, $B)
      if ($U -match 'configurationManagement|03b07b79-c5bc-4b5e-9bfa-13acf4a99998') {
        throw 'UTCM endpoints must not be queried on Entra Free!'
      }
      return (& $inner $M $U $B)
    }.GetNewClosure()

    $handoffPath = Join-Path $TestDrive 'handoff-free.json'
    Write-TestJsonFile -Path $handoffPath -Value (New-TestGreenfieldHandoff)

    $res = & $script:hardeningScript `
      -Domains @('entra') -ControlIds @('ENTRA-01') -EntraTier 'free' `
      -HandoffPath $handoffPath `
      -OutputDir (Join-Path $TestDrive 'utcm-free-out') -SnapshotPath (Join-Path $TestDrive 'utcm-free-snap') `
      -GraphInvoker $inv

    ($res.Report.controls | Where-Object controlId -eq 'ENTRA-01').status | Should -Be 'Compliant'
    ($res.Capabilities.warnings -join ' ') | Should -Match 'Entra ID P1/P2'
  }

  It '5. skips UTCM endpoints cleanly in usgov cloud' {
    $b = New-StatefulMockBackend -Compliant -Cloud 'usgov'
    $inner = $b.GraphInvoker
    $inv = {
      param($M, $U, $B)
      if ($U -match 'configurationManagement|03b07b79-c5bc-4b5e-9bfa-13acf4a99998') {
        throw 'UTCM endpoints must not be queried in usgov!'
      }
      return (& $inner $M $U $B)
    }.GetNewClosure()

    $handoffPath = Join-Path $TestDrive 'handoff-usgov.json'
    Write-TestJsonFile -Path $handoffPath -Value (New-TestGreenfieldHandoff -Cloud 'usgov' -SovereignProfile 'gcch-l4' -Posture 'itar-cui' -UtcmMode 'disabled' -UtcmEvidenceMode 'none' -SnapshotEnabled $false)

    $tidGov = $script:testTenantId
    Set-Item -Path function:global:Get-MgContext -Value ({
      [pscustomobject]@{ TenantId = $tidGov; Environment = 'USGov'; AuthType = 'Delegated'; Account = 'operator@example.com' }
    }.GetNewClosure())
    try {
      $res = & $script:hardeningScript `
        -Cloud 'usgov' -Posture 'itar-cui' -Domains @('entra') -ControlIds @('ENTRA-01') `
        -HandoffPath $handoffPath `
        -OutputDir (Join-Path $TestDrive 'utcm-gov-out') -SnapshotPath (Join-Path $TestDrive 'utcm-gov-snap') `
        -GraphInvoker $inv
      ($res.Report.controls | Where-Object controlId -eq 'ENTRA-01').status | Should -Be 'Compliant'
      ($res.Capabilities.warnings -join ' ') | Should -Match "Skipping UTCM probes.*cloud='usgov'"
    }
    finally {
      $tidReset = $script:testTenantId
      Set-Item -Path function:global:Get-MgContext -Value ({
        [pscustomobject]@{ TenantId = $tidReset; Environment = 'Global'; AuthType = 'Delegated'; Account = 'operator@example.com' }
      }.GetNewClosure())
    }
  }

  It '6. fails closed on -Apply and -Apply -WhatIf when handoff is public-redacted' {
    $b = New-StatefulMockBackend
    $handoffPath = Join-Path $TestDrive 'handoff-pub-apply.json'
    Write-TestJsonFile -Path $handoffPath -Value (New-TestGreenfieldHandoff)

    {
      & $script:hardeningScript `
        -Apply -ExpectedTenantId $script:testTenantId `
        -Domains @('entra') -ControlIds @('ENTRA-08') `
        -HandoffPath $handoffPath `
        -OutputDir (Join-Path $TestDrive 'utcm-pub-apply-out') -SnapshotPath (Join-Path $TestDrive 'utcm-pub-apply-snap') `
        -GraphInvoker $b.GraphInvoker -Confirm:$false
    } | Should -Throw "*public-redacted*"

    {
      & $script:hardeningScript `
        -Apply -WhatIf -ExpectedTenantId $script:testTenantId `
        -Domains @('entra') -ControlIds @('ENTRA-08') `
        -HandoffPath $handoffPath `
        -OutputDir (Join-Path $TestDrive 'utcm-pub-wi-out') -SnapshotPath (Join-Path $TestDrive 'utcm-pub-wi-snap') `
        -GraphInvoker $b.GraphInvoker
    } | Should -Throw "*public-redacted*"

    @($b.Calls | Where-Object { $_.Method -ne 'GET' }).Count | Should -Be 0
  }

  It '7. fails closed on tenant ID mismatch and all-zero tenantId' {
    $zeroGuid = '00000000-0000-0000-0000-000000000000'
    $laMismatchPath = Join-Path $TestDrive 'ext-mismatch-local-attach.json'
    Write-TestJsonFile -Path $laMismatchPath -Value (New-TestGreenfieldHandoff -ExportMode 'local-attach' -UpstreamTenantId '11111111-1111-1111-1111-111111111111' -BridgeTenantId '22222222-2222-2222-2222-222222222222')
    { Import-AvdGreenfieldHandoff -HandoffPath $laMismatchPath -GraphTenantId '11111111-1111-1111-1111-111111111111' } | Should -Throw '*tenant mismatch*'

    $laGoodPath = Join-Path $TestDrive 'ext-good-local-attach.json'
    Write-TestJsonFile -Path $laGoodPath -Value (New-TestGreenfieldHandoff -ExportMode 'local-attach' -UpstreamTenantId '11111111-1111-1111-1111-111111111111' -BridgeTenantId '11111111-1111-1111-1111-111111111111')
    { Import-AvdGreenfieldHandoff -HandoffPath $laGoodPath -GraphTenantId '22222222-2222-2222-2222-222222222222' } | Should -Throw '*signed-in Graph tenant*'
    { Import-AvdGreenfieldHandoff -HandoffPath $laGoodPath -GraphTenantId '11111111-1111-1111-1111-111111111111' -ExpectedTenantId '22222222-2222-2222-2222-222222222222' } | Should -Throw '*-ExpectedTenantId*'

    $laZeroPath = Join-Path $TestDrive 'ext-zero-local-attach.json'
    Write-TestJsonFile -Path $laZeroPath -Value (New-TestGreenfieldHandoff -ExportMode 'local-attach' -UpstreamTenantId $zeroGuid -BridgeTenantId $zeroGuid)
    { Import-AvdGreenfieldHandoff -HandoffPath $laZeroPath } | Should -Throw '*all-zero*'
    { Import-AvdGreenfieldHandoff -HandoffPath $laGoodPath -GraphTenantId $zeroGuid } | Should -Throw '*all-zero*'
    { Import-AvdGreenfieldHandoff -HandoffPath $laGoodPath -ExpectedTenantId $zeroGuid } | Should -Throw '*all-zero*'
  }

  It '8. fails closed on reparse-point path and unignored git tree for local-attach' {
    # Reparse-point check (NTFS Junction on Windows, SymbolicLink on POSIX).
    $realDir = Join-Path $TestDrive 'reparse-real'
    $linkDir = Join-Path $TestDrive 'reparse-link'
    New-Item -ItemType Directory -Path $realDir -Force | Out-Null
    $realFile = Join-Path $realDir 'ext-local-attach.json'
    Write-TestJsonFile -Path $realFile -Value (New-TestGreenfieldHandoff -ExportMode 'local-attach' -UpstreamTenantId '11111111-1111-1111-1111-111111111111' -BridgeTenantId '11111111-1111-1111-1111-111111111111')
    $linkType = if ($IsWindows) { 'Junction' } else { 'SymbolicLink' }
    New-Item -ItemType $linkType -Path $linkDir -Target $realDir | Out-Null
    $linkFile = Join-Path $linkDir 'ext-local-attach.json'
    { Import-AvdGreenfieldHandoff -HandoffPath $linkFile -GraphTenantId '11111111-1111-1111-1111-111111111111' } | Should -Throw '*symlink or reparse point*'

    # Unignored git tree check in an isolated temp git repo inside $TestDrive.
    $gitRepo = Join-Path $TestDrive 'temp-git-repo'
    New-Item -ItemType Directory -Path $gitRepo -Force | Out-Null
    $null = & git init $gitRepo 2>$null
    $global:LASTEXITCODE = 0
    $trackedHandoff = Join-Path $gitRepo 'tenant-local-attach.json'
    Write-TestJsonFile -Path $trackedHandoff -Value (New-TestGreenfieldHandoff -ExportMode 'local-attach' -UpstreamTenantId '11111111-1111-1111-1111-111111111111' -BridgeTenantId '11111111-1111-1111-1111-111111111111')
    { Import-AvdGreenfieldHandoff -HandoffPath $trackedHandoff -GraphTenantId '11111111-1111-1111-1111-111111111111' } | Should -Throw '*inside unignored git repository path*'

    # Once gitignored via *local-attach*.json, import succeeds cleanly.
    [System.IO.File]::WriteAllText((Join-Path $gitRepo '.gitignore'), "*local-attach*.json`n", [System.Text.UTF8Encoding]::new($false))
    $imported = Import-AvdGreenfieldHandoff -HandoffPath $trackedHandoff -GraphTenantId '11111111-1111-1111-1111-111111111111'
    $imported.exportMode | Should -Be 'local-attach'
  }

  It '9. redacts 11111111-1111-1111-1111-111111111111 to an id placeholder while preserving UTCM first-party App IDs in local-attach scorecard' {
    $redTenantId = '11111111-1111-1111-1111-111111111111'
    $b = New-StatefulMockBackend -Compliant
    $inner = $b.GraphInvoker
    $wrappedInv = {
      param($M, $U, $B)
      if ($U -match '03b07b79-c5bc-4b5e-9bfa-13acf4a99998') {
        return [pscustomobject]@{ value = @([pscustomobject]@{ id = 'sp-tcm-1'; appId = '03b07b79-c5bc-4b5e-9bfa-13acf4a99998' }) }
      }
      if ($U -match '^/?v1\.0/admin/configurationManagement/configurationMonitors') {
        return [pscustomobject]@{ value = @([pscustomobject]@{ id = 'mon-1' }) }
      }
      if ($U -match '^/?v1\.0/admin/configurationManagement/configurationDrifts') {
        return [pscustomobject]@{
          value = @(
            [pscustomobject]@{
              id                          = 'drift-ids'
              resourceType                = 'microsoft.entra.authorizationpolicy'
              baselineResourceDisplayName = 'UTCM App Check'
              status                      = 'active'
              driftedProperties           = @(
                [pscustomobject]@{
                  propertyName = 'utcmApps'
                  currentValue = 'tcm=03b07b79-c5bc-4b5e-9bfa-13acf4a99998 admin=6b91db1b-f05b-405a-a0b2-e3f60b28d645 tenant=11111111-1111-1111-1111-111111111111'
                  desiredValue = '03b07b79-c5bc-4b5e-9bfa-13acf4a99998'
                }
              )
            }
          )
        }
      }
      return (& $inner $M $U $B)
    }.GetNewClosure()

    $laPath = Join-Path $TestDrive 'ext-redaction-local-attach.json'
    Write-TestJsonFile -Path $laPath -Value (New-TestGreenfieldHandoff -ExportMode 'local-attach' -UpstreamTenantId $redTenantId -BridgeTenantId $redTenantId -UtcmEvidenceMode 'read-only-monitor-drift' -SnapshotEnabled $false)

    Set-Item -Path function:global:Get-MgContext -Value ({
      [pscustomobject]@{ TenantId = $redTenantId; Environment = 'Global'; AuthType = 'Delegated'; Account = 'operator@example.com' }
    }.GetNewClosure())
    try {
      $outDir = Join-Path $TestDrive 'utcm-la-red-out'
      $snapDir = Join-Path $TestDrive 'utcm-la-red-snap'
      $null = & $script:hardeningScript `
        -Domains @('entra') -ControlIds @('ENTRA-01') `
        -HandoffPath $laPath `
        -OutputDir $outDir -SnapshotPath $snapDir `
        -GraphInvoker $wrappedInv

      $jsonRaw = Get-Content -LiteralPath (Join-Path $outDir 'scorecard.json') -Raw
      $jsonRaw | Should -Not -Match '11111111-1111-1111-1111-111111111111'
      $jsonRaw | Should -Match '<id-\d+>'
      $jsonRaw | Should -Match '03b07b79-c5bc-4b5e-9bfa-13acf4a99998'
      $jsonRaw | Should -Match '6b91db1b-f05b-405a-a0b2-e3f60b28d645'
      Assert-MatchesJsonSchema -JsonPath (Join-Path $outDir 'scorecard.json') -SchemaPath $script:reportSchemaPath
    }
    finally {
      $tidReset = $script:testTenantId
      Set-Item -Path function:global:Get-MgContext -Value ({
        [pscustomobject]@{ TenantId = $tidReset; Environment = 'Global'; AuthType = 'Delegated'; Account = 'operator@example.com' }
      }.GetNewClosure())
    }
  }

  It '10. resolves relative -HandoffPath against PowerShell FileSystem location when Environment.CurrentDirectory differs' {
    $origEnvDir = [System.Environment]::CurrentDirectory
    Push-Location -LiteralPath $script:root
    try {
      [System.Environment]::CurrentDirectory = [System.IO.Path]::GetTempPath()
      $res = Import-AvdGreenfieldHandoff `
        -HandoffPath './contracts/examples/m365-greenfield-handoff.commercial.example.json' `
        -Cloud 'commercial' `
        -Posture 'standard' `
        -Mode 'audit'
      $res.schema | Should -Be 'm365-greenfield-handoff/v1'
    }
    finally {
      [System.Environment]::CurrentDirectory = $origEnvDir
      Pop-Location
    }
  }
}
