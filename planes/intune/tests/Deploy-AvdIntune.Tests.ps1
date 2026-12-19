# Personal project, not for production, as is; not affiliated with the author's employer, Liquidware or Microsoft.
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
}
