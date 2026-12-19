# Personal project, not for production, as is; not affiliated with the author's employer, Liquidware or Microsoft.
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
    [Parameter()][string]$RunManifestPath = './intune-run-manifest.json',
    [Parameter()][ValidateSet('commercial', 'usgov')][string]$Cloud = 'commercial',
    [Parameter()][ValidateSet('standard', 'itar-cui')][string]$ComplianceProfile = '',
    [Parameter()][switch]$DiscardLastCopy,
    [Parameter()][switch]$DryRun,
    [Parameter()][ValidateRange(1, 30)][int]$FilterDeleteMaxAttempts = 6,
    [Parameter()][ValidateRange(0, 60)][int]$FilterDeleteRetryDelaySeconds = 5,
    [Parameter()][scriptblock]$GraphInvoker
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$script:UseMgGraph = $false

function Resolve-AvdCloudEnvironment {
    param(
        [Parameter(Mandatory)][ValidateSet('commercial', 'usgov')][string]$CloudName
    )
    $contractPath = Join-Path $PSScriptRoot '../contracts/cloud-environments.json'
    if (-not (Test-Path -LiteralPath $contractPath)) {
        throw "Cloud environments contract (C26) not found at '$contractPath'."
    }
    $contract = Get-Content -LiteralPath $contractPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($null -ne $contract.PSObject.Properties['clouds'] -and $null -ne $contract.clouds.PSObject.Properties[$CloudName]) {
        return $contract.clouds.$CloudName
    }
    $matched = @($contract.environments | Where-Object { $_.id -eq $CloudName } | Select-Object -First 1)
    if ($matched.Count -eq 0 -or $null -eq $matched[0]) {
        throw "Cloud environment '$CloudName' not found in '$contractPath'."
    }
    return $matched[0]
}

function Assert-AvdCloudContextMatch {
    param(
        [Parameter(Mandatory)][object]$CloudEnv,
        [Parameter(Mandatory)][string]$TargetCloud,
        [Parameter()][bool]$SkipSessionCheck = $false
    )
    $getAzCtxCmd = Get-Item -LiteralPath 'Function:Get-AzContext' -ErrorAction SilentlyContinue
    if ($null -eq $getAzCtxCmd -and -not $SkipSessionCheck -and $null -ne (Get-Module -Name 'Az.Accounts')) {
        $getAzCtxCmd = Get-Command 'Get-AzContext' -ErrorAction SilentlyContinue
    }
    if ($null -ne $getAzCtxCmd) {
        $azCtx = & $getAzCtxCmd -ErrorAction SilentlyContinue
        if ($null -ne $azCtx -and $null -ne $azCtx.PSObject.Properties['Environment'] -and $null -ne $azCtx.Environment) {
            $activeAzEnv = [string]$azCtx.Environment.Name
            if (-not [string]::IsNullOrWhiteSpace($activeAzEnv) -and $activeAzEnv -ne [string]$CloudEnv.psEnvironmentName) {
                throw "Cloud boundary mismatch: active Az PowerShell environment is '$activeAzEnv', but target cloud '$TargetCloud' requires '$($CloudEnv.psEnvironmentName)'."
            }
        }
    }
    $getMgCtxCmd = Get-Item -LiteralPath 'Function:Get-MgContext' -ErrorAction SilentlyContinue
    if ($null -eq $getMgCtxCmd -and -not $SkipSessionCheck -and $null -ne (Get-Module -Name 'Microsoft.Graph.Authentication')) {
        $getMgCtxCmd = Get-Command 'Get-MgContext' -ErrorAction SilentlyContinue
    }
    if ($null -ne $getMgCtxCmd) {
        $mgCtx = & $getMgCtxCmd -ErrorAction SilentlyContinue
        if ($null -ne $mgCtx -and $null -ne $mgCtx.PSObject.Properties['Environment']) {
            $activeMgEnv = [string]$mgCtx.Environment
            if (-not [string]::IsNullOrWhiteSpace($activeMgEnv) -and $activeMgEnv -ne [string]$CloudEnv.entraEnvironment) {
                throw "Cloud boundary mismatch: active MgGraph environment is '$activeMgEnv', but target cloud '$TargetCloud' requires '$($CloudEnv.entraEnvironment)' (Connect-MgGraph -Environment $($CloudEnv.entraEnvironment))."
            }
        }
    }
    if (Test-Path -LiteralPath 'Alias:Invoke-GraphRequest') {
        Remove-Item -LiteralPath 'Alias:Invoke-GraphRequest' -Force -ErrorAction SilentlyContinue
    }
}

function Initialize-IntuneGraphSession {
    param(
        [Parameter(Mandatory)][object]$CloudEnv,
        [Parameter()][bool]$IncludeWin365Scopes = $false
    )
    $requiredScopes = @(
        'Organization.Read.All',
        'DeviceManagementServiceConfig.ReadWrite.All',
        'DeviceManagementConfiguration.ReadWrite.All'
    )
    if ($IncludeWin365Scopes) {
        $requiredScopes += 'CloudPC.ReadWrite.All'
    }

    $invokeMgCmd = Get-Command -Name 'Invoke-MgGraphRequest' -ErrorAction SilentlyContinue
    if ($null -eq $invokeMgCmd) {
        $mod = Get-Module -ListAvailable -Name 'Microsoft.Graph.Authentication' | Select-Object -First 1
        if ($null -ne $mod) {
            Import-Module -Name 'Microsoft.Graph.Authentication' -ErrorAction Stop
            $invokeMgCmd = Get-Command -Name 'Invoke-MgGraphRequest' -ErrorAction SilentlyContinue
        }
    }
    if ($null -eq $invokeMgCmd) {
        return $false
    }

    $getMgCtxCmd = Get-Command -Name 'Get-MgContext' -ErrorAction SilentlyContinue
    $mgCtx = if ($null -ne $getMgCtxCmd) { & $getMgCtxCmd -ErrorAction SilentlyContinue } else { $null }

    $needsConnect = ($null -eq $mgCtx)
    if (-not $needsConnect) {
        $grantedScopes = @()
        if ($null -ne $mgCtx.PSObject.Properties['Scopes'] -and $null -ne $mgCtx.Scopes) {
            $grantedScopes = @($mgCtx.Scopes | ForEach-Object { ([string]$_).ToLowerInvariant() })
        }
        foreach ($scope in $requiredScopes) {
            if ($grantedScopes -notcontains $scope.ToLowerInvariant()) {
                $needsConnect = $true
                break
            }
        }
    }

    if ($needsConnect) {
        $connectMgCmd = Get-Command -Name 'Connect-MgGraph' -ErrorAction SilentlyContinue
        if ($null -eq $connectMgCmd) {
            return $false
        }
        & $connectMgCmd -Environment ([string]$CloudEnv.entraEnvironment) -Scopes $requiredScopes -NoWelcome | Out-Null
        $mgCtx = if ($null -ne $getMgCtxCmd) { & $getMgCtxCmd -ErrorAction SilentlyContinue } else { $null }
    }

    return [bool]($null -ne $mgCtx)
}

function Get-GraphErrorText {
    param(
        [Parameter(Mandatory)][System.Management.Automation.ErrorRecord]$ErrorRecord
    )
    $parts = @()
    if ($null -ne $ErrorRecord.Exception -and -not [string]::IsNullOrWhiteSpace([string]$ErrorRecord.Exception.Message)) {
        $parts += [string]$ErrorRecord.Exception.Message
    }
    if ($null -ne $ErrorRecord.ErrorDetails -and $null -ne $ErrorRecord.ErrorDetails.PSObject.Properties['Message'] -and -not [string]::IsNullOrWhiteSpace([string]$ErrorRecord.ErrorDetails.Message)) {
        $parts += [string]$ErrorRecord.ErrorDetails.Message
    }
    return ($parts -join ' ')
}

function Invoke-GraphDeleteRequest {
    param(
        [Parameter(Mandatory)][string]$Uri,
        [Parameter()][bool]$IsDryRun = $false,
        [Parameter()][scriptblock]$CustomInvoker = $null,
        [Parameter()][string]$GraphResource = '',
        [Parameter()][bool]$UseMgGraph = $script:UseMgGraph
    )
    if ($null -ne $CustomInvoker) {
        return (& $CustomInvoker 'DELETE' $Uri $null)
    }
    if ($IsDryRun) {
        return [pscustomobject]@{ status = 'deleted' }
    }
    if ($UseMgGraph) {
        return (Invoke-MgGraphRequest -Method 'DELETE' -Uri $Uri -OutputType 'PSObject' -ErrorAction 'Stop')
    }
    $azArgs = @('rest', '--method', 'DELETE', '--uri', $Uri)
    if (-not [string]::IsNullOrWhiteSpace($GraphResource)) {
        $azArgs += @('--resource', $GraphResource)
    }
    $rawOut = & az @azArgs
    if ($LASTEXITCODE -ne 0) {
        throw "az rest failed (DELETE $Uri) with exit code $LASTEXITCODE. Azure CLI tokens do not include Intune (DeviceManagement*) or Windows 365 (CloudPC*) Graph scopes; install Microsoft.Graph.Authentication and run Connect-MgGraph."
    }
    return $rawOut
}

if (-not $DiscardLastCopy.IsPresent) {
    throw 'Refusing to delete Intune policies or run-manifest state without -DiscardLastCopy. Verify a backup copy exists or pass -DiscardLastCopy explicitly.'
}

$RunManifestPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($RunManifestPath)
if (-not (Test-Path -LiteralPath $RunManifestPath)) {
    throw "Intune run manifest not found at '$RunManifestPath'."
}

$isDryRun = $DryRun.IsPresent -or ($env:AVD_OPS_DRY_RUN -eq '1')
$runManifest = Get-Content -LiteralPath $RunManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json

$manifestCloud = if ($null -ne $runManifest.PSObject.Properties['cloud'] -and -not [string]::IsNullOrWhiteSpace([string]$runManifest.cloud)) {
    ([string]$runManifest.cloud).Trim().ToLowerInvariant()
} else {
    ''
}
$resolvedCloud = if ($PSBoundParameters.ContainsKey('Cloud')) {
    $Cloud.Trim().ToLowerInvariant()
} elseif (-not [string]::IsNullOrWhiteSpace($manifestCloud)) {
    $manifestCloud
} else {
    $Cloud.Trim().ToLowerInvariant()
}
if (-not [string]::IsNullOrWhiteSpace($manifestCloud) -and $manifestCloud -ne $resolvedCloud) {
    throw "Cloud boundary mismatch: intune-run-manifest.json declares cloud='$manifestCloud', but Remove-AvdIntune.ps1 was invoked with -Cloud '$resolvedCloud'."
}

$cloudEnv = Resolve-AvdCloudEnvironment -CloudName $resolvedCloud
$graphBaseUri = ([string]$cloudEnv.graphEndpoint).TrimEnd('/')
Assert-AvdCloudContextMatch -CloudEnv $cloudEnv -TargetCloud $resolvedCloud -SkipSessionCheck ($isDryRun -or $null -ne $GraphInvoker)

if (-not $isDryRun -and $null -eq $GraphInvoker) {
    $hasWin365Resources = @($runManifest.resources | Where-Object { [string]$_.resourceType -like 'cloudPc*' }).Count -gt 0
    $script:UseMgGraph = Initialize-IntuneGraphSession -CloudEnv $cloudEnv -IncludeWin365Scopes $hasWin365Resources
}

$resolvedComplianceProfile = if ($PSBoundParameters.ContainsKey('ComplianceProfile') -and -not [string]::IsNullOrWhiteSpace($ComplianceProfile)) {
    $ComplianceProfile.Trim().ToLowerInvariant()
} elseif ($null -ne $runManifest.PSObject.Properties['complianceProfile'] -and -not [string]::IsNullOrWhiteSpace([string]$runManifest.complianceProfile)) {
    ([string]$runManifest.complianceProfile).Trim().ToLowerInvariant()
} elseif ($resolvedCloud -eq 'usgov') {
    'itar-cui'
} else {
    'standard'
}

$stampPrefix = if ($null -ne $runManifest.PSObject.Properties['stampPrefix'] -and -not [string]::IsNullOrWhiteSpace([string]$runManifest.stampPrefix)) {
    [string]$runManifest.stampPrefix
} else {
    $prefix = [string]$runManifest.prefix
    $envName = [string]$runManifest.environment
    "[avd-ops-$prefix-$envName]"
}

$removedIds = @()
$skippedIds = @()

# Delete policy/profile resources before assignment filters; Intune rejects deleting
# an assignment filter (5001) while any policy assignment still references it.
$orderedResources = @(
    @($runManifest.resources | Where-Object { [string]$_.resourceType -ne 'assignmentFilter' }) +
    @($runManifest.resources | Where-Object { [string]$_.resourceType -eq 'assignmentFilter' })
)
foreach ($res in $orderedResources) {
    $resId = [string]$res.id
    $displayName = [string]$res.displayName
    $resType = [string]$res.resourceType
    $wasCreated = ($res.created -eq $true)

    if (-not $wasCreated) {
        Write-Verbose "Skipping '$displayName' ($resId): created=false (pre-existing resource)."
        $skippedIds += $resId
        continue
    }

    if (-not $displayName.StartsWith($stampPrefix, [System.StringComparison]::Ordinal)) {
        Write-Verbose "Skipping '$displayName' ($resId): does not match stamp prefix '$stampPrefix'."
        $skippedIds += $resId
        continue
    }

    $deleteUri = switch ($resType) {
        'configurationPolicy' { "$graphBaseUri/beta/deviceManagement/configurationPolicies/$resId" }
        'deviceConfiguration' { "$graphBaseUri/v1.0/deviceManagement/deviceConfigurations/$resId" }
        'deviceCompliancePolicy' { "$graphBaseUri/beta/deviceManagement/deviceCompliancePolicies/$resId" }
        'assignmentFilter' { "$graphBaseUri/beta/deviceManagement/assignmentFilters/$resId" }
        'cloudPcProvisioningPolicy' { "$graphBaseUri/v1.0/deviceManagement/virtualEndpoint/provisioningPolicies/$resId" }
        'cloudPcUserSetting' { "$graphBaseUri/v1.0/deviceManagement/virtualEndpoint/userSettings/$resId" }
        default { throw "Unsupported resourceType '$resType' in run manifest." }
    }

    if ($PSCmdlet.ShouldProcess("$displayName ($resId)", "DELETE $deleteUri")) {
        $maxAttempts = if ($resType -eq 'assignmentFilter') { $FilterDeleteMaxAttempts } else { 1 }
        for ($attempt = 1; $attempt -le $maxAttempts; $attempt++) {
            try {
                $null = Invoke-GraphDeleteRequest -Uri $deleteUri -IsDryRun $isDryRun -CustomInvoker $GraphInvoker -GraphResource $graphBaseUri
                $removedIds += $resId
                break
            } catch {
                $errText = Get-GraphErrorText -ErrorRecord $_
                if ($errText -match '(?i)\b404\b|ResourceNotFound|Request_ResourceNotFound|NotFound') {
                    Write-Verbose "Skipping '$displayName' ($resId): already removed (404 NotFound)."
                    $skippedIds += $resId
                    break
                } elseif ($resType -eq 'assignmentFilter' -and $attempt -lt $maxAttempts -and $errText -match '(?i)\b5001\b|associated with existing assignments') {
                    $delaySeconds = $FilterDeleteRetryDelaySeconds * $attempt
                    Write-Verbose "Assignment filter '$displayName' ($resId) still linked in Intune (5001); retrying delete ($attempt/$maxAttempts) in ${delaySeconds}s ..."
                    if ($delaySeconds -gt 0) {
                        Start-Sleep -Seconds $delaySeconds
                    }
                    continue
                } else {
                    throw
                }
            }
        }
    }
}

[pscustomobject]@{
    stampPrefix       = $stampPrefix
    cloud             = $resolvedCloud
    complianceProfile = $resolvedComplianceProfile
    removedIds        = $removedIds
    skippedIds        = $skippedIds
}
