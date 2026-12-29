# Personal project, not for production, as is; not affiliated with the author's employer or Microsoft.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Describe 'Deploy-AvdIntune and Remove-AvdIntune MgGraph Auth & Win365 Preflight (lesson 0063)' {
    BeforeAll {
        $script:RepoRoot = Split-Path -Parent $PSScriptRoot
        $script:DeployScript = Join-Path $script:RepoRoot 'scripts/Deploy-AvdIntune.ps1'
        $script:RemoveScript = Join-Path $script:RepoRoot 'scripts/Remove-AvdIntune.ps1'

        $script:SampleEntra = [ordered]@{
            schema             = 'avd-ops-entra-manifest/v1'
            environment        = 'dev'
            cloud              = 'commercial'
            complianceProfile  = 'standard'
            prefix             = 'contoso'
            groups             = [ordered]@{
                avdUsersGroupId            = '00000000-0000-0000-0000-000000000010'
                avdAdminsGroupId           = '00000000-0000-0000-0000-000000000011'
                sessionHostsDynamicGroupId = '00000000-0000-0000-0000-000000000012'
                breakGlassExcludeGroupId   = '00000000-0000-0000-0000-000000000013'
                win365UsersGroupId         = '00000000-0000-0000-0000-000000000014'
            }
            conditionalAccess  = @()
            entraKerberosReady = $true
        }
    }

    It 'connects via Connect-MgGraph and routes live Deploy-AvdIntune calls through Invoke-MgGraphRequest without calling az' {
        $entraFile = Join-Path $TestDrive 'entra-live.json'
        $outFile = Join-Path $TestDrive 'intune-live.json'
        $runFile = Join-Path $TestDrive 'intune-run-live.json'
        ($script:SampleEntra | ConvertTo-Json -Depth 10) | Set-Content -LiteralPath $entraFile -Encoding UTF8

        $global:IntuneTestState = @{
            MgContext     = $null
            ConnectCalls  = [System.Collections.Generic.List[object]]::new()
            MgCalls       = [System.Collections.Generic.List[object]]::new()
            AzCalls       = 0
            IdCounter     = 100
        }

        function global:Get-MgContext {
            return $global:IntuneTestState.MgContext
        }
        function global:Connect-MgGraph {
            param([string]$Environment, [string[]]$Scopes, [switch]$NoWelcome)
            $global:IntuneTestState.ConnectCalls.Add([pscustomobject]@{
                Environment = $Environment
                Scopes      = @($Scopes)
                NoWelcome   = $NoWelcome.IsPresent
            })
            $global:IntuneTestState.MgContext = [pscustomobject]@{
                Environment = $Environment
                Scopes      = @($Scopes)
            }
        }
        function global:Invoke-MgGraphRequest {
            param(
                [string]$Method,
                [string]$Uri,
                [string]$Body = $null,
                [string]$ContentType = $null,
                [string]$OutputType = 'HashTable',
                [string]$ErrorAction = 'Stop'
            )
            $global:IntuneTestState.MgCalls.Add([pscustomobject]@{
                Method      = $Method
                Uri         = $Uri
                OutputType  = $OutputType
                ContentType = $ContentType
                Body        = $Body
            })
            if ($Method -eq 'GET' -and $Uri -like '*/subscribedSkus*') {
                return [pscustomobject]@{
                    value = @([pscustomobject]@{
                        skuPartNumber    = 'SPB'
                        capabilityStatus = 'Enabled'
                        servicePlans     = @([pscustomobject]@{
                            servicePlanName    = 'INTUNE_A'
                            provisioningStatus = 'Success'
                        })
                    })
                }
            }
            if ($Method -eq 'GET' -and $Uri -like '*/deviceEnrollmentConfigurations*') {
                return [pscustomobject]@{
                    value = @([pscustomobject]@{
                        id                 = '00000000-0000-0000-0000-000000000001'
                        displayName        = 'Default Restrictions'
                        windowsRestriction = [pscustomobject]@{ platformBlocked = $false }
                    })
                }
            }
            if ($Method -eq 'GET') {
                return [pscustomobject]@{ value = @() }
            }
            if ($Method -eq 'POST' -and $Uri -notlike '*/assign') {
                $global:IntuneTestState.IdCounter++
                return [pscustomobject]@{ id = "00000000-0000-0000-0000-000000000$($global:IntuneTestState.IdCounter)" }
            }
            return [pscustomobject]@{ status = 'ok' }
        }
        function global:az {
            $global:IntuneTestState.AzCalls++
            throw "az should not be called when MgGraph is active ($($args -join ' '))"
        }

        try {
            & $script:DeployScript `
                -EntraManifestPath $entraFile `
                -OutputPath $outFile `
                -RunManifestPath $runFile `
                -Cloud 'commercial' `
                -DeployAssignmentFilters `
                -Confirm:$false

            $global:IntuneTestState.ConnectCalls.Count | Should -Be 1
            $global:IntuneTestState.ConnectCalls[0].Environment | Should -Be 'Global'
            $global:IntuneTestState.ConnectCalls[0].Scopes | Should -Contain 'Organization.Read.All'
            $global:IntuneTestState.ConnectCalls[0].Scopes | Should -Contain 'DeviceManagementServiceConfig.ReadWrite.All'
            $global:IntuneTestState.ConnectCalls[0].Scopes | Should -Contain 'DeviceManagementConfiguration.ReadWrite.All'
            $global:IntuneTestState.ConnectCalls[0].Scopes | Should -Not -Contain 'CloudPC.ReadWrite.All'
            $global:IntuneTestState.AzCalls | Should -Be 0
            ($global:IntuneTestState.MgCalls.Count -gt 0) | Should -BeTrue
            @($global:IntuneTestState.MgCalls | Where-Object { $_.OutputType -ne 'PSObject' }).Count | Should -Be 0
            $compQueries = @($global:IntuneTestState.MgCalls | Where-Object { $_.Method -eq 'GET' -and $_.Uri -like '*/deviceCompliancePolicies?*' })
            ($compQueries.Count -gt 0) | Should -BeTrue
            foreach ($compQuery in $compQueries) {
                $compQuery.Uri | Should -Not -Match '\s'
            }
            (Test-Path -LiteralPath $runFile) | Should -BeTrue
        } finally {
            Remove-Variable -Name 'IntuneTestState' -Scope Global -ErrorAction SilentlyContinue
            Remove-Item -Path 'Function:\Get-MgContext', 'Function:\Connect-MgGraph', 'Function:\Invoke-MgGraphRequest', 'Function:\az' -Force -ErrorAction SilentlyContinue
        }
    }

    It 'fails fast in Windows 365 preflight on 403 accessDenied before any write or run manifest' {
        $entraFile = Join-Path $TestDrive 'entra-w365-403.json'
        $outFile = Join-Path $TestDrive 'intune-w365-403.json'
        $runFile = Join-Path $TestDrive 'intune-run-w365-403.json'
        ($script:SampleEntra | ConvertTo-Json -Depth 10) | Set-Content -LiteralPath $entraFile -Encoding UTF8

        $global:IntuneTestState = @{
            MgContext    = $null
            ConnectCalls = [System.Collections.Generic.List[object]]::new()
            WriteCalls   = 0
        }

        function global:Get-MgContext {
            return $global:IntuneTestState.MgContext
        }
        function global:Connect-MgGraph {
            param([string]$Environment, [string[]]$Scopes, [switch]$NoWelcome)
            $global:IntuneTestState.ConnectCalls.Add([pscustomobject]@{
                Environment = $Environment
                Scopes      = @($Scopes)
            })
            $global:IntuneTestState.MgContext = [pscustomobject]@{
                Environment = $Environment
                Scopes      = @($Scopes)
            }
        }
        function global:Invoke-MgGraphRequest {
            param(
                [string]$Method,
                [string]$Uri,
                [string]$Body = $null,
                [string]$ContentType = $null,
                [string]$OutputType = 'HashTable',
                [string]$ErrorAction = 'Stop'
            )
            if ($Method -in @('POST', 'PATCH', 'DELETE')) {
                $global:IntuneTestState.WriteCalls++
                throw "Unexpected write call before Win365 preflight failed: $Method $Uri"
            }
            if ($Method -eq 'GET' -and $Uri -like '*/subscribedSkus*') {
                return [pscustomobject]@{
                    value = @([pscustomobject]@{
                        skuPartNumber    = 'SPB'
                        capabilityStatus = 'Enabled'
                        servicePlans     = @([pscustomobject]@{
                            servicePlanName    = 'INTUNE_A'
                            provisioningStatus = 'Success'
                        })
                    })
                }
            }
            if ($Method -eq 'GET' -and $Uri -like '*/deviceEnrollmentConfigurations*') {
                return [pscustomobject]@{
                    value = @([pscustomobject]@{
                        id                 = '00000000-0000-0000-0000-000000000001'
                        displayName        = 'Default Restrictions'
                        windowsRestriction = [pscustomobject]@{ platformBlocked = $false }
                    })
                }
            }
            if ($Method -eq 'GET' -and $Uri -like '*/virtualEndpoint/onPremisesConnections*') {
                throw 'HTTP/2.0 403 Forbidden: {"error":{"code":"accessDenied","message":"Access is denied to the requested resource."}}'
            }
            return [pscustomobject]@{ value = @() }
        }

        try {
            {
                & $script:DeployScript `
                    -EntraManifestPath $entraFile `
                    -OutputPath $outFile `
                    -RunManifestPath $runFile `
                    -Cloud 'commercial' `
                    -IncludeWin365 `
                    -Confirm:$false
            } | Should -Throw '*Windows 365 preflight failed*CloudPC.ReadWrite.All*'

            $global:IntuneTestState.ConnectCalls.Count | Should -Be 1
            $global:IntuneTestState.ConnectCalls[0].Scopes | Should -Contain 'CloudPC.ReadWrite.All'
            $global:IntuneTestState.WriteCalls | Should -Be 0
            (Test-Path -LiteralPath $runFile) | Should -BeFalse
        } finally {
            Remove-Variable -Name 'IntuneTestState' -Scope Global -ErrorAction SilentlyContinue
            Remove-Item -Path 'Function:\Get-MgContext', 'Function:\Connect-MgGraph', 'Function:\Invoke-MgGraphRequest' -Force -ErrorAction SilentlyContinue
        }
    }

    It 'routes live Remove-AvdIntune deletes via Invoke-MgGraphRequest and scopes CloudPC only for cloudPc resources' {
        $intuneOnlyRun = Join-Path $TestDrive 'remove-intune-only.json'
        $win365Run = Join-Path $TestDrive 'remove-win365.json'

        $manifestBase = [ordered]@{
            schema            = 'avd-ops-intune-run-manifest/v1'
            stampPrefix       = '[avd-ops-contoso-dev]'
            environment       = 'dev'
            cloud             = 'commercial'
            complianceProfile = 'standard'
            prefix            = 'contoso'
        }
        $manifestBase['resources'] = @(
            [ordered]@{
                resourceType = 'configurationPolicy'
                id           = '00000000-0000-0000-0000-000000000501'
                displayName  = '[avd-ops-contoso-dev] AVD Baseline'
                created      = $true
            }
        )
        ($manifestBase | ConvertTo-Json -Depth 10) | Set-Content -LiteralPath $intuneOnlyRun -Encoding UTF8

        $manifestBase['resources'] = @(
            [ordered]@{
                resourceType = 'cloudPcProvisioningPolicy'
                id           = '00000000-0000-0000-0000-000000000601'
                displayName  = '[avd-ops-contoso-dev] Win365 Policy'
                created      = $true
            }
        )
        ($manifestBase | ConvertTo-Json -Depth 10) | Set-Content -LiteralPath $win365Run -Encoding UTF8

        $global:IntuneTestState = @{
            MgContext    = $null
            ConnectCalls = [System.Collections.Generic.List[object]]::new()
            DeleteCalls  = [System.Collections.Generic.List[object]]::new()
        }

        function global:Get-MgContext {
            return $global:IntuneTestState.MgContext
        }
        function global:Connect-MgGraph {
            param([string]$Environment, [string[]]$Scopes, [switch]$NoWelcome)
            $global:IntuneTestState.ConnectCalls.Add([pscustomobject]@{
                Environment = $Environment
                Scopes      = @($Scopes)
            })
            $global:IntuneTestState.MgContext = [pscustomobject]@{
                Environment = $Environment
                Scopes      = @($Scopes)
            }
        }
        function global:Invoke-MgGraphRequest {
            param(
                [string]$Method,
                [string]$Uri,
                [string]$OutputType = 'HashTable',
                [string]$ErrorAction = 'Stop'
            )
            $global:IntuneTestState.DeleteCalls.Add([pscustomobject]@{
                Method     = $Method
                Uri        = $Uri
                OutputType = $OutputType
            })
            return [pscustomobject]@{ status = 'deleted' }
        }

        try {
            $res1 = & $script:RemoveScript -RunManifestPath $intuneOnlyRun -DiscardLastCopy -Confirm:$false
            $res1.removedIds | Should -Be @('00000000-0000-0000-0000-000000000501')
            $global:IntuneTestState.ConnectCalls.Count | Should -Be 1
            $global:IntuneTestState.ConnectCalls[0].Scopes | Should -Not -Contain 'CloudPC.ReadWrite.All'

            $global:IntuneTestState.MgContext = $null
            $res2 = & $script:RemoveScript -RunManifestPath $win365Run -DiscardLastCopy -Confirm:$false
            $res2.removedIds | Should -Be @('00000000-0000-0000-0000-000000000601')
            $global:IntuneTestState.ConnectCalls.Count | Should -Be 2
            $global:IntuneTestState.ConnectCalls[1].Scopes | Should -Contain 'CloudPC.ReadWrite.All'
            @($global:IntuneTestState.DeleteCalls | Where-Object { $_.Method -ne 'DELETE' -or $_.OutputType -ne 'PSObject' }).Count | Should -Be 0
        } finally {
            Remove-Variable -Name 'IntuneTestState' -Scope Global -ErrorAction SilentlyContinue
            Remove-Item -Path 'Function:\Get-MgContext', 'Function:\Connect-MgGraph', 'Function:\Invoke-MgGraphRequest' -Force -ErrorAction SilentlyContinue
        }
    }

    It 'expands tilde-prefixed OutputPath and RunManifestPath before .NET WriteAllText (lesson 0065)' {
        $entraFile = Join-Path $TestDrive 'entra-tilde.json'
        ($script:SampleEntra | ConvertTo-Json -Depth 10) | Set-Content -LiteralPath $entraFile -Encoding UTF8

        $relDir = "avd-intune-tilde-test-$([guid]::NewGuid().ToString('N'))"
        $tildeOut = "~/$relDir/intune-manifest.json"
        $tildeRun = "~/$relDir/intune-run-manifest.json"
        $realDir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath("~/$relDir")
        try {
            & $script:DeployScript `
                -EntraManifestPath $entraFile `
                -OutputPath $tildeOut `
                -RunManifestPath $tildeRun `
                -DryRun

            (Test-Path -LiteralPath (Join-Path $realDir 'intune-manifest.json')) | Should -BeTrue
            (Test-Path -LiteralPath (Join-Path $realDir 'intune-run-manifest.json')) | Should -BeTrue
        } finally {
            if (Test-Path -LiteralPath $realDir) {
                Remove-Item -LiteralPath $realDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'deletes policy resources before assignmentFilter entries during teardown (Intune 5001)' {
        $runFile = Join-Path $TestDrive 'remove-order.json'
        $orderManifest = [ordered]@{
            schema            = 'avd-ops-intune-run-manifest/v1'
            stampPrefix       = '[avd-ops-contoso-dev]'
            environment       = 'dev'
            cloud             = 'commercial'
            complianceProfile = 'standard'
            prefix            = 'contoso'
            resources         = @(
                [ordered]@{
                    resourceType = 'assignmentFilter'
                    id           = '00000000-0000-0000-0000-000000000701'
                    displayName  = '[avd-ops-contoso-dev] Filter First'
                    created      = $true
                },
                [ordered]@{
                    resourceType = 'configurationPolicy'
                    id           = '00000000-0000-0000-0000-000000000702'
                    displayName  = '[avd-ops-contoso-dev] Config Policy'
                    created      = $true
                },
                [ordered]@{
                    resourceType = 'deviceCompliancePolicy'
                    id           = '00000000-0000-0000-0000-000000000703'
                    displayName  = '[avd-ops-contoso-dev] Compliance Policy'
                    created      = $true
                }
            )
        }
        ($orderManifest | ConvertTo-Json -Depth 10) | Set-Content -LiteralPath $runFile -Encoding UTF8

        $deleteOrder = [System.Collections.Generic.List[string]]::new()
        $invoker = {
            param($Method, $Uri, $Body)
            $deleteOrder.Add([string]$Uri)
            return [pscustomobject]@{ status = 'deleted' }
        }.GetNewClosure()

        $res = & $script:RemoveScript -RunManifestPath $runFile -DiscardLastCopy -GraphInvoker $invoker -Confirm:$false
        $res.removedIds | Should -Be @(
            '00000000-0000-0000-0000-000000000702',
            '00000000-0000-0000-0000-000000000703',
            '00000000-0000-0000-0000-000000000701'
        )
        $deleteOrder[0] | Should -Match 'configurationPolicies'
        $deleteOrder[1] | Should -Match 'deviceCompliancePolicies'
        $deleteOrder[2] | Should -Match 'assignmentFilters'
    }

    It 'retries assignmentFilter delete on Intune 5001 eventual consistency until it succeeds' {
        $runFile = Join-Path $TestDrive 'remove-retry-5001.json'
        $filterId = '00000000-0000-0000-0000-000000000801'
        $retryManifest = [ordered]@{
            schema            = 'avd-ops-intune-run-manifest/v1'
            stampPrefix       = '[avd-ops-contoso-dev]'
            environment       = 'dev'
            cloud             = 'commercial'
            complianceProfile = 'standard'
            prefix            = 'contoso'
            resources         = @(
                [ordered]@{
                    resourceType = 'assignmentFilter'
                    id           = $filterId
                    displayName  = '[avd-ops-contoso-dev] Filter Retry'
                    created      = $true
                }
            )
        }
        ($retryManifest | ConvertTo-Json -Depth 10) | Set-Content -LiteralPath $runFile -Encoding UTF8

        $state = @{ Attempts = 0 }
        $invoker = {
            param($Method, $Uri, $Body)
            $state.Attempts++
            if ($state.Attempts -lt 3) {
                throw 'HTTP/2.0 400 Bad Request: 5001:An assignment filter is associated with existing assignments.'
            }
            return [pscustomobject]@{ status = 'deleted' }
        }.GetNewClosure()

        $res = & $script:RemoveScript -RunManifestPath $runFile -DiscardLastCopy -GraphInvoker $invoker -FilterDeleteMaxAttempts 4 -FilterDeleteRetryDelaySeconds 0 -Confirm:$false
        $res.removedIds | Should -Be @($filterId)
        $state.Attempts | Should -Be 3
    }

    It 'treats 404 NotFound during Remove-AvdIntune delete as already removed (idempotent teardown)' {
        $runFile = Join-Path $TestDrive 'remove-404.json'
        $policyId = '00000000-0000-0000-0000-000000000901'
        $filterId = '00000000-0000-0000-0000-000000000902'
        $idempotentManifest = [ordered]@{
            schema            = 'avd-ops-intune-run-manifest/v1'
            stampPrefix       = '[avd-ops-contoso-dev]'
            environment       = 'dev'
            cloud             = 'commercial'
            complianceProfile = 'standard'
            prefix            = 'contoso'
            resources         = @(
                [ordered]@{
                    resourceType = 'configurationPolicy'
                    id           = $policyId
                    displayName  = '[avd-ops-contoso-dev] Policy Gone'
                    created      = $true
                },
                [ordered]@{
                    resourceType = 'assignmentFilter'
                    id           = $filterId
                    displayName  = '[avd-ops-contoso-dev] Filter Present'
                    created      = $true
                }
            )
        }
        ($idempotentManifest | ConvertTo-Json -Depth 10) | Set-Content -LiteralPath $runFile -Encoding UTF8

        $invoker = {
            param($Method, $Uri, $Body)
            if ([string]$Uri -like '*configurationPolicies*') {
                throw 'HTTP/2.0 404 Not Found: {"error":{"code":"ResourceNotFound"}}'
            }
            return [pscustomobject]@{ status = 'deleted' }
        }.GetNewClosure()

        $res = & $script:RemoveScript -RunManifestPath $runFile -DiscardLastCopy -GraphInvoker $invoker -Confirm:$false
        $res.skippedIds | Should -Contain $policyId
        $res.removedIds | Should -Contain $filterId
    }

    It 'rethrows Intune 5001 when assignmentFilter delete exhausts FilterDeleteMaxAttempts' {
        $runFile = Join-Path $TestDrive 'remove-exhaust-5001.json'
        $filterId = '00000000-0000-0000-0000-000000000999'
        $exhaustManifest = [ordered]@{
            schema            = 'avd-ops-intune-run-manifest/v1'
            stampPrefix       = '[avd-ops-contoso-dev]'
            environment       = 'dev'
            cloud             = 'commercial'
            complianceProfile = 'standard'
            prefix            = 'contoso'
            resources         = @(
                [ordered]@{
                    resourceType = 'assignmentFilter'
                    id           = $filterId
                    displayName  = '[avd-ops-contoso-dev] Filter Stuck'
                    created      = $true
                }
            )
        }
        ($exhaustManifest | ConvertTo-Json -Depth 10) | Set-Content -LiteralPath $runFile -Encoding UTF8

        $invoker = {
            param($Method, $Uri, $Body)
            throw '5001:An assignment filter is associated with existing assignments.'
        }.GetNewClosure()

        {
            & $script:RemoveScript -RunManifestPath $runFile -DiscardLastCopy -GraphInvoker $invoker -FilterDeleteMaxAttempts 2 -FilterDeleteRetryDelaySeconds 0 -Confirm:$false
        } | Should -Throw '*5001*'
    }

    It 'enforces TenantId pinning, passes -TenantId to Connect-MgGraph, and records tenantId only in intune-run-manifest.json' {
        $pinnedTenant = '00000000-0000-0000-0000-00000000aaaa'
        $wrongTenant = '00000000-0000-0000-0000-00000000bbbb'

        $entraWithTenant = [ordered]@{}
        foreach ($k in $script:SampleEntra.Keys) { $entraWithTenant[$k] = $script:SampleEntra[$k] }
        $entraWithTenant['tenantId'] = $pinnedTenant

        $entraFile = Join-Path $TestDrive 'entra-tenant.json'
        $outFile = Join-Path $TestDrive 'intune-tenant.json'
        $runFile = Join-Path $TestDrive 'intune-run-tenant.json'
        ($entraWithTenant | ConvertTo-Json -Depth 10) | Set-Content -LiteralPath $entraFile -Encoding UTF8

        # 1. Parameter -TenantId mismatch against entra-manifest.json fails closed
        {
            & $script:DeployScript `
                -EntraManifestPath $entraFile `
                -OutputPath $outFile `
                -RunManifestPath $runFile `
                -TenantId $wrongTenant `
                -DryRun
        } | Should -Throw '*Tenant boundary mismatch*'

        # 2. Active Get-MgContext TenantId mismatch fails closed
        function global:Get-MgContext {
            return [pscustomobject]@{
                Environment = 'Global'
                TenantId    = $wrongTenant
                Scopes      = @('Organization.Read.All', 'DeviceManagementServiceConfig.ReadWrite.All', 'DeviceManagementConfiguration.ReadWrite.All')
            }
        }
        try {
            {
                & $script:DeployScript `
                    -EntraManifestPath $entraFile `
                    -OutputPath $outFile `
                    -RunManifestPath $runFile `
                    -DryRun
            } | Should -Throw '*Tenant boundary mismatch*'
        } finally {
            Remove-Item -Path 'Function:\Get-MgContext' -Force -ErrorAction SilentlyContinue
        }

        # 3. Live Connect-MgGraph receives -TenantId and round-trips tenantId to intune-run-manifest.json only
        $global:IntuneTenantTestState = @{
            MgContext    = $null
            ConnectCalls = [System.Collections.Generic.List[object]]::new()
            DeleteCalls  = [System.Collections.Generic.List[string]]::new()
            IdCounter    = 200
        }
        function global:Get-MgContext {
            return $global:IntuneTenantTestState.MgContext
        }
        function global:Connect-MgGraph {
            param([string]$Environment, [string[]]$Scopes, [string]$TenantId, [switch]$NoWelcome)
            $global:IntuneTenantTestState.ConnectCalls.Add([pscustomobject]@{
                Environment = $Environment
                Scopes      = @($Scopes)
                TenantId    = $TenantId
            })
            $global:IntuneTenantTestState.MgContext = [pscustomobject]@{
                Environment = $Environment
                Scopes      = @($Scopes)
                TenantId    = $TenantId
            }
        }
        function global:Invoke-MgGraphRequest {
            param([string]$Method, [string]$Uri, [string]$Body = $null, [string]$ContentType = $null, [string]$OutputType = 'HashTable', [string]$ErrorAction = 'Stop')
            if ($Method -eq 'DELETE') {
                $global:IntuneTenantTestState.DeleteCalls.Add($Uri)
                return [pscustomobject]@{ status = 'deleted' }
            }
            if ($Method -eq 'GET' -and $Uri -like '*/subscribedSkus*') {
                return [pscustomobject]@{
                    value = @([pscustomobject]@{
                        skuPartNumber    = 'SPB'
                        capabilityStatus = 'Enabled'
                        servicePlans     = @([pscustomobject]@{ servicePlanName = 'INTUNE_A'; provisioningStatus = 'Success' })
                    })
                }
            }
            if ($Method -eq 'GET') { return [pscustomobject]@{ value = @() } }
            if ($Method -eq 'POST' -and $Uri -notlike '*/assign') {
                $global:IntuneTenantTestState.IdCounter++
                return [pscustomobject]@{ id = "00000000-0000-0000-0000-000000000$($global:IntuneTenantTestState.IdCounter)" }
            }
            return [pscustomobject]@{ status = 'ok' }
        }

        try {
            & $script:DeployScript `
                -EntraManifestPath $entraFile `
                -OutputPath $outFile `
                -RunManifestPath $runFile `
                -Cloud 'commercial' `
                -TenantId $pinnedTenant.ToUpperInvariant() `
                -Confirm:$false

            $global:IntuneTenantTestState.ConnectCalls.Count | Should -Be 1
            $global:IntuneTenantTestState.ConnectCalls[0].TenantId | Should -Be $pinnedTenant.ToUpperInvariant()

            $handoff = Get-Content -LiteralPath $outFile -Raw -Encoding UTF8 | ConvertFrom-Json
            ($null -eq $handoff.PSObject.Properties['tenantId']) | Should -BeTrue

            $run = Get-Content -LiteralPath $runFile -Raw -Encoding UTF8 | ConvertFrom-Json
            $run.tenantId | Should -Be $pinnedTenant.ToUpperInvariant()

            # 4. Remove-AvdIntune rejects mismatched -TenantId against run manifest
            {
                & $script:RemoveScript -RunManifestPath $runFile -TenantId $wrongTenant -DiscardLastCopy -DryRun -Confirm:$false
            } | Should -Throw '*Tenant boundary mismatch*'

            # 5. Remove-AvdIntune succeeds when -TenantId matches case-insensitively and MgContext matches
            $remRes = & $script:RemoveScript -RunManifestPath $runFile -TenantId $pinnedTenant -DiscardLastCopy -Confirm:$false
            ($remRes.removedIds.Count -gt 0) | Should -BeTrue
            ($global:IntuneTenantTestState.DeleteCalls.Count -gt 0) | Should -BeTrue
        } finally {
            Remove-Variable -Name 'IntuneTenantTestState' -Scope Global -ErrorAction SilentlyContinue
            Remove-Item -Path 'Function:\Get-MgContext', 'Function:\Connect-MgGraph', 'Function:\Invoke-MgGraphRequest' -Force -ErrorAction SilentlyContinue
        }
    }

    It 'fails closed in New-GroupAssignmentPayload and Deploy-AvdIntune when required assignment filters are missing' {
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:DeployScript, [ref]$null, [ref]$null)
        $fnAst = $ast.Find({
            param($n)
            $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'New-GroupAssignmentPayload'
        }, $true)
        ($null -ne $fnAst) | Should -BeTrue
        . ([scriptblock]::Create($fnAst.Extent.Text))

        $policyDefault = [pscustomobject]@{ name = 'Default Policy' }
        $policyMulti = [pscustomobject]@{ name = 'Multi Policy'; targetFilters = @('avd-multisession', 'win365-cloudpc') }
        $groupId = '00000000-0000-0000-0000-000000000012'

        # Unfiltered preserved when RequireResolvedFilters=$false and AssignmentFilterMap is empty
        $unfiltered = New-GroupAssignmentPayload -PolicyObject $policyDefault -TargetGroupId $groupId
        ($null -eq $unfiltered.assignments[0].target['deviceAndAppManagementAssignmentFilterId']) | Should -BeTrue

        # Fail closed when RequireResolvedFilters=$true and map is empty
        {
            New-GroupAssignmentPayload -PolicyObject $policyDefault -TargetGroupId $groupId -AssignmentFilterMap @{} -RequireResolvedFilters $true
        } | Should -Throw '*could not be resolved*'

        # Fail closed when one of multiple declared targetFilters is missing
        {
            New-GroupAssignmentPayload -PolicyObject $policyMulti -TargetGroupId $groupId -AssignmentFilterMap @{ 'avd-multisession' = '00000000-0000-0000-0000-00000000f001' } -RequireResolvedFilters $true
        } | Should -Throw "*'win365-cloudpc'*could not be resolved*"

        # Full Deploy-AvdIntune -DeployAssignmentFilters and -IncludeWin365 fail closed when filters/ directory is missing
        $profilesRoot = Join-Path $TestDrive 'profiles-no-filters'
        $srcProfiles = Join-Path $script:RepoRoot 'profiles'
        foreach ($sub in @('settings-catalog', 'compliance', 'custom-oma-uri', 'win365')) {
            Copy-Item -LiteralPath (Join-Path $srcProfiles $sub) -Destination (Join-Path $profilesRoot $sub) -Recurse -Force
        }
        $entraFile = Join-Path $TestDrive 'entra-nofilters.json'
        ($script:SampleEntra | ConvertTo-Json -Depth 10) | Set-Content -LiteralPath $entraFile -Encoding UTF8

        {
            & $script:DeployScript `
                -EntraManifestPath $entraFile `
                -ProfilesDirectory $profilesRoot `
                -OutputPath (Join-Path $TestDrive 'out-nf1.json') `
                -RunManifestPath (Join-Path $TestDrive 'run-nf1.json') `
                -DeployAssignmentFilters `
                -DryRun
        } | Should -Throw '*Assignment filter*could not be resolved*'

        {
            & $script:DeployScript `
                -EntraManifestPath $entraFile `
                -ProfilesDirectory $profilesRoot `
                -OutputPath (Join-Path $TestDrive 'out-nf2.json') `
                -RunManifestPath (Join-Path $TestDrive 'run-nf2.json') `
                -IncludeWin365 `
                -DryRun
        } | Should -Throw '*Assignment filter*could not be resolved*'
    }

    It 'rejects malformed or path-traversal resource IDs in Remove-AvdIntune before DELETE while preserving created/prefix guards' {
        $deleteCalls = [System.Collections.Generic.List[string]]::new()
        $invoker = {
            param($Method, $Uri, $Body)
            $deleteCalls.Add([string]$Uri)
            return [pscustomobject]@{ status = 'deleted' }
        }.GetNewClosure()

        # Non-created or non-matching prefix resources are still skipped without failing
        $skipRunFile = Join-Path $TestDrive 'remove-skip-nonowned.json'
        $skipManifest = [ordered]@{
            schema      = 'avd-ops-intune-run-manifest/v1'
            stampPrefix = '[avd-ops-contoso-dev]'
            environment = 'dev'
            cloud       = 'commercial'
            prefix      = 'contoso'
            resources   = @(
                [ordered]@{
                    resourceType = 'configurationPolicy'
                    id           = '../not-a-guid'
                    displayName  = '[avd-ops-contoso-dev] Preexisting'
                    created      = $false
                },
                [ordered]@{
                    resourceType = 'configurationPolicy'
                    id           = 'bad/id'
                    displayName  = '[other-prefix] Unrelated'
                    created      = $true
                }
            )
        }
        ($skipManifest | ConvertTo-Json -Depth 10) | Set-Content -LiteralPath $skipRunFile -Encoding UTF8
        $skipRes = & $script:RemoveScript -RunManifestPath $skipRunFile -DiscardLastCopy -GraphInvoker $invoker -Confirm:$false
        $skipRes.removedIds.Count | Should -Be 0
        $skipRes.skippedIds.Count | Should -Be 2
        $deleteCalls.Count | Should -Be 0

        # Owned (created=true, matching stampPrefix) malformed/traversal IDs fail closed before any DELETE call
        foreach ($badId in @('', '../escape', '00000000-0000-0000-0000-000000000001/extra', '00000000-0000-0000-0000-000000000001?x=1', "00000000-0000-0000-0000-000000000001`n")) {
            $badRunFile = Join-Path $TestDrive ("remove-bad-" + [guid]::NewGuid().ToString('N') + '.json')
            $badManifest = [ordered]@{
                schema      = 'avd-ops-intune-run-manifest/v1'
                stampPrefix = '[avd-ops-contoso-dev]'
                environment = 'dev'
                cloud       = 'commercial'
                prefix      = 'contoso'
                resources   = @(
                    [ordered]@{
                        resourceType = 'cloudPcProvisioningPolicy'
                        id           = $badId
                        displayName  = '[avd-ops-contoso-dev] Bad Win365 Policy'
                        created      = $true
                    }
                )
            }
            ($badManifest | ConvertTo-Json -Depth 10) | Set-Content -LiteralPath $badRunFile -Encoding UTF8

            {
                & $script:RemoveScript -RunManifestPath $badRunFile -DiscardLastCopy -GraphInvoker $invoker -Confirm:$false
            } | Should -Throw '*Unsafe or invalid resource id*'
            $deleteCalls.Count | Should -Be 0
        }
    }

    It 'fails closed without az rest fallback when UseMgGraph is false on Win365 paths' {
        $deployAst = [System.Management.Automation.Language.Parser]::ParseFile($script:DeployScript, [ref]$null, [ref]$null)
        $invokeGraphAst = $deployAst.Find({
            param($n)
            $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-GraphRequest'
        }, $true)
        $removeAst = [System.Management.Automation.Language.Parser]::ParseFile($script:RemoveScript, [ref]$null, [ref]$null)
        $invokeDeleteAst = $removeAst.Find({
            param($n)
            $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-GraphDeleteRequest'
        }, $true)
        . ([scriptblock]::Create($invokeGraphAst.Extent.Text))
        . ([scriptblock]::Create($invokeDeleteAst.Extent.Text))

        $global:AzFallbackCalls = 0
        function global:az {
            $global:AzFallbackCalls++
            throw 'az rest must never be called for Win365'
        }
        function global:Invoke-MgGraphRequest { }
        function global:Get-MgContext { return $null }
        function global:Connect-MgGraph { }

        try {
            {
                Invoke-GraphRequest -Method 'GET' -Uri 'https://graph.microsoft.com/v1.0/deviceManagement/virtualEndpoint/cloudPCs' -UseMgGraph $false
            } | Should -Throw '*az rest fallback is disabled*'
            $global:AzFallbackCalls | Should -Be 0

            {
                Invoke-GraphDeleteRequest -Uri 'https://graph.microsoft.com/v1.0/deviceManagement/virtualEndpoint/provisioningPolicies/00000000-0000-0000-0000-000000000001' -UseMgGraph $false
            } | Should -Throw '*az rest fallback is disabled*'
            $global:AzFallbackCalls | Should -Be 0

            $entraFile = Join-Path $TestDrive 'entra-no-mggraph.json'
            ($script:SampleEntra | ConvertTo-Json -Depth 10) | Set-Content -LiteralPath $entraFile -Encoding UTF8
            {
                & $script:DeployScript `
                    -EntraManifestPath $entraFile `
                    -OutputPath (Join-Path $TestDrive 'out-nomg.json') `
                    -RunManifestPath (Join-Path $TestDrive 'run-nomg.json') `
                    -IncludeWin365 `
                    -Confirm:$false
            } | Should -Throw '*az rest fallback is disabled*'
            $global:AzFallbackCalls | Should -Be 0

            $win365RunFile = Join-Path $TestDrive 'remove-win365-nomg.json'
            $win365Manifest = [ordered]@{
                schema      = 'avd-ops-intune-run-manifest/v1'
                stampPrefix = '[avd-ops-contoso-dev]'
                environment = 'dev'
                cloud       = 'commercial'
                prefix      = 'contoso'
                resources   = @(
                    [ordered]@{
                        resourceType = 'cloudPcProvisioningPolicy'
                        id           = '00000000-0000-0000-0000-000000000601'
                        displayName  = '[avd-ops-contoso-dev] Win365 Policy'
                        created      = $true
                    }
                )
            }
            ($win365Manifest | ConvertTo-Json -Depth 10) | Set-Content -LiteralPath $win365RunFile -Encoding UTF8
            {
                & $script:RemoveScript -RunManifestPath $win365RunFile -DiscardLastCopy -Confirm:$false
            } | Should -Throw '*az rest fallback is disabled*'
            $global:AzFallbackCalls | Should -Be 0
        } finally {
            Remove-Variable -Name 'AzFallbackCalls' -Scope Global -ErrorAction SilentlyContinue
            Remove-Item -Path 'Function:\az', 'Function:\Invoke-MgGraphRequest', 'Function:\Get-MgContext', 'Function:\Connect-MgGraph' -Force -ErrorAction SilentlyContinue
        }
    }

    It 'strips scheduledActionsForRule on compliance policy PATCH and emits Graph v1.0 Win365 payloads' {
        $entraFile = Join-Path $TestDrive 'entra-graph-v1.json'
        ($script:SampleEntra | ConvertTo-Json -Depth 10) | Set-Content -LiteralPath $entraFile -Encoding UTF8

        $captured = [System.Collections.Generic.List[object]]::new()
        $state = @{ IdCounter = 500 }
        $invoker = {
            param($Method, $Uri, $Body)
            $captured.Add([pscustomobject]@{
                Method = [string]$Method
                Uri    = [string]$Uri
                Body   = $Body
            })
            if ($Method -eq 'GET' -and $Uri -like '*/subscribedSkus*') {
                return [pscustomobject]@{
                    value = @([pscustomobject]@{
                        skuPartNumber    = 'SPB'
                        capabilityStatus = 'Enabled'
                        servicePlans     = @([pscustomobject]@{ servicePlanName = 'INTUNE_A'; provisioningStatus = 'Success' })
                    })
                }
            }
            if ($Method -eq 'GET' -and $Uri -like '*/deviceCompliancePolicies*') {
                return [pscustomobject]@{
                    value = @([pscustomobject]@{
                        id          = '00000000-0000-0000-0000-000000000777'
                        displayName = '[avd-ops-contoso-dev] AVD Session Host Compliance Policy'
                    })
                }
            }
            if ($Method -eq 'GET' -and $Uri -like '*/assignmentFilters*') {
                return [pscustomobject]@{ value = @() }
            }
            if ($Method -eq 'GET') {
                return [pscustomobject]@{ value = @() }
            }
            if ($Method -eq 'POST' -and $Uri -notlike '*/assign') {
                $state.IdCounter++
                return [pscustomobject]@{ id = "00000000-0000-0000-0000-000000000$($state.IdCounter)" }
            }
            return [pscustomobject]@{ status = 'ok' }
        }.GetNewClosure()

        & $script:DeployScript `
            -EntraManifestPath $entraFile `
            -OutputPath (Join-Path $TestDrive 'intune-v1-mhn.json') `
            -RunManifestPath (Join-Path $TestDrive 'intune-v1-mhn-run.json') `
            -DeployAssignmentFilters `
            -IncludeWin365 `
            -GraphInvoker $invoker `
            -Confirm:$false

        $compPatch = @($captured | Where-Object { $_.Method -eq 'PATCH' -and $_.Uri -like '*/deviceCompliancePolicies/00000000-0000-0000-0000-000000000777' })
        $compPatch.Count | Should -Be 1
        ($compPatch[0].Body.Contains('scheduledActionsForRule')) | Should -BeFalse

        $provPost = @($captured | Where-Object { $_.Method -eq 'POST' -and $_.Uri -like '*/virtualEndpoint/provisioningPolicies' })
        $provPost.Count | Should -Be 1
        $provPost[0].Body.domainJoinConfigurations[0].domainJoinType | Should -BeExactly 'azureADJoin'
        $provPost[0].Body.imageId | Should -BeExactly 'microsoftwindowsdesktop_windows-ent-cpc_win11-25h2-ent-cpc-m365'
        ($provPost[0].Body.Contains('microsoftManagedDesktop')) | Should -BeFalse

        $usPost = @($captured | Where-Object { $_.Method -eq 'POST' -and $_.Uri -like '*/virtualEndpoint/userSettings' })
        $usPost.Count | Should -Be 1
        $usPost[0].Body.restorePointSetting.frequencyType | Should -BeExactly 'fourHours'
        ($null -eq $usPost[0].Body.restorePointSetting.PSObject.Properties['frequencyInHours']) | Should -BeTrue

        # Also verify ANC override uses 'azureADJoin'
        $captured.Clear()
        & $script:DeployScript `
            -EntraManifestPath $entraFile `
            -OutputPath (Join-Path $TestDrive 'intune-v1-anc.json') `
            -RunManifestPath (Join-Path $TestDrive 'intune-v1-anc-run.json') `
            -DeployAssignmentFilters `
            -IncludeWin365 `
            -Win365AncId '00000000-0000-0000-0000-000000000123' `
            -GraphInvoker $invoker `
            -Confirm:$false

        $provAncPost = @($captured | Where-Object { $_.Method -eq 'POST' -and $_.Uri -like '*/virtualEndpoint/provisioningPolicies' })
        $provAncPost.Count | Should -Be 1
        $provAncPost[0].Body.domainJoinConfigurations[0].domainJoinType | Should -BeExactly 'azureADJoin'
    }

    It 'deploys Win365 Cloud PC compliance policy to cloudPcDynamicGroupId with win365-cloudpc filter and strips scheduledActionsForRule on PATCH' {
        $cloudPcGroupId = '00000000-0000-0000-0000-000000000099'
        $win365FilterId = '00000000-0000-0000-0000-00000000f365'
        $win365CompId = '00000000-0000-0000-0000-000000000888'

        $entraWithCpc = [ordered]@{}
        foreach ($k in $script:SampleEntra.Keys) { $entraWithCpc[$k] = $script:SampleEntra[$k] }
        $entraWithCpc.groups = [ordered]@{}
        foreach ($k in $script:SampleEntra.groups.Keys) { $entraWithCpc.groups[$k] = $script:SampleEntra.groups[$k] }
        $entraWithCpc.groups['cloudPcDynamicGroupId'] = $cloudPcGroupId

        $entraFile = Join-Path $TestDrive 'entra-w365-comp.json'
        ($entraWithCpc | ConvertTo-Json -Depth 10) | Set-Content -LiteralPath $entraFile -Encoding UTF8

        $captured = [System.Collections.Generic.List[object]]::new()
        $state = @{ IdCounter = 600 }
        $invoker = {
            param($Method, $Uri, $Body)
            $captured.Add([pscustomobject]@{
                Method = [string]$Method
                Uri    = [string]$Uri
                Body   = $Body
            })
            if ($Method -eq 'GET' -and $Uri -like '*/subscribedSkus*') {
                return [pscustomobject]@{
                    value = @([pscustomobject]@{
                        skuPartNumber    = 'SPB'
                        capabilityStatus = 'Enabled'
                        servicePlans     = @([pscustomobject]@{ servicePlanName = 'INTUNE_A'; provisioningStatus = 'Success' })
                    })
                }
            }
            if ($Method -eq 'GET' -and $Uri -like '*/assignmentFilters*') {
                return [pscustomobject]@{
                    value = @([pscustomobject]@{
                        id          = $win365FilterId
                        displayName = '[avd-ops-contoso-dev] Windows 365 Cloud PCs'
                    })
                }
            }
            if ($Method -eq 'GET' -and $Uri -like '*/deviceCompliancePolicies*' -and $Uri -like '*Windows%20365%20Cloud%20PC%20Compliance%20Policy*') {
                return [pscustomobject]@{
                    value = @([pscustomobject]@{
                        id          = $win365CompId
                        displayName = '[avd-ops-contoso-dev] Windows 365 Cloud PC Compliance Policy'
                    })
                }
            }
            if ($Method -eq 'GET') {
                return [pscustomobject]@{ value = @() }
            }
            if ($Method -eq 'POST' -and $Uri -notlike '*/assign') {
                $state.IdCounter++
                return [pscustomobject]@{ id = "00000000-0000-0000-0000-000000000$($state.IdCounter)" }
            }
            return [pscustomobject]@{ status = 'ok' }
        }.GetNewClosure()

        $runFile = Join-Path $TestDrive 'intune-w365-comp-run.json'
        & $script:DeployScript `
            -EntraManifestPath $entraFile `
            -OutputPath (Join-Path $TestDrive 'intune-w365-comp.json') `
            -RunManifestPath $runFile `
            -DeployAssignmentFilters `
            -IncludeWin365 `
            -GraphInvoker $invoker `
            -Confirm:$false

        $compPatch = @($captured | Where-Object { $_.Method -eq 'PATCH' -and $_.Uri -like "*/deviceCompliancePolicies/$win365CompId" })
        $compPatch.Count | Should -Be 1
        ($compPatch[0].Body.Contains('scheduledActionsForRule')) | Should -BeFalse
        $compPatch[0].Body.bitLockerEnabled | Should -BeFalse
        $compPatch[0].Body.storageRequireEncryption | Should -BeFalse
        $compPatch[0].Body.secureBootEnabled | Should -BeFalse

        $compAssign = @($captured | Where-Object { $_.Method -eq 'POST' -and $_.Uri -like "*/deviceCompliancePolicies/$win365CompId/assign" })
        $compAssign.Count | Should -Be 1
        $target = $compAssign[0].Body.assignments[0].target
        $target.groupId | Should -BeExactly $cloudPcGroupId
        $target.deviceAndAppManagementAssignmentFilterId | Should -BeExactly $win365FilterId
        $target.deviceAndAppManagementAssignmentFilterType | Should -BeExactly 'include'

        $runManifest = Get-Content -LiteralPath $runFile -Raw -Encoding UTF8 | ConvertFrom-Json
        $w365CompEntry = @($runManifest.resources | Where-Object { $_.sourceFile -eq 'compliance-policy.json' })
        $w365CompEntry.Count | Should -Be 1
        $w365CompEntry[0].assignedTo | Should -BeExactly $cloudPcGroupId
    }
}
