# Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.

<#
.SYNOPSIS
    Provisions or removes synthetic in-session decoy canary lure files and OS-layer telemetry exclusions (ADR 0047 Gap D Tier 2 Shape 3).
.DESCRIPTION
    Creates read-only synthetic decoy files (avd-admin-notes.txt and vault-config.json) inside a
    validated local canary directory with zero real credentials, GUIDs, or IP addresses.
    Applies Windows Search exclusion (NotContentIndexed) on the directory and files, and optionally
    applies a Windows NTFS SACL (for Event ID 4663 read auditing), Microsoft Defender exclusion
    (Add-MpPreference / Remove-MpPreference), and local File System audit policy (auditpol.exe).
    Because Windows Event Log XPath 1.0 cannot match wildcarded or versioned paths such as Defender's
    Platform\<ver>\MsMpEng.exe, noisy system scanners must be excluded at the OS/policy layer.
    Compatible with both Windows PowerShell 5.1 and PowerShell 7+.
.PARAMETER CanaryDirectory
    Absolute local path holding the synthetic decoy files. Rejects empty paths, relative paths,
    traversal segments (..), bare drive roots, C:\Windows*, and C:\Users\*.
.PARAMETER HoneyKeyVaultName
    Synthetic Honey Key Vault name embedded inside the decoy files (3-24 alphanumeric/hyphen chars).
.PARAMETER DecoyEndpointUri
    Synthetic decoy HTTP/HTTPS status URI embedded inside the decoy files.
.PARAMETER ApplySacl
    Applies an NTFS FileSystemAuditRule (Everyone, ReadData, Success and Failure) to the canary directory.
.PARAMETER StrictSacl
    Throws instead of warning when -ApplySacl fails (for example, when running unelevated).
.PARAMETER ExcludeFromDefender
    Adds -CanaryDirectory to Defender exclusions (or removes it when -Remove is specified).
.PARAMETER ConfigureAuditPolicy
    Runs auditpol.exe to enable File System Success and Failure auditing.
.PARAMETER Remove
    Removes the synthetic decoy files, removes the canary directory if empty, and removes the
    Defender exclusion when -ExcludeFromDefender is also passed.
.EXAMPLE
    .\Set-AvdInSessionCanaryLure.ps1 -CanaryDirectory 'C:\ProgramData\AvdOpsCanary' -ApplySacl -ExcludeFromDefender -ConfigureAuditPolicy
.EXAMPLE
    .\Set-AvdInSessionCanaryLure.ps1 -CanaryDirectory 'C:\ProgramData\AvdOpsCanary' -ExcludeFromDefender -Remove
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseCompatibleCommands', '', Justification = 'Windows AVD session-host script; Defender and NTFS ACL cmdlets are Windows-only and guarded at runtime.')]
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [string]$CanaryDirectory = 'C:\ProgramData\AvdOpsCanary',

    [string]$HoneyKeyVaultName = 'kv-avd-canary-decoy',

    [string]$DecoyEndpointUri = 'https://canary-internal.contoso.invalid/avd-ops/status',

    [switch]$ApplySacl,

    [switch]$StrictSacl,

    [switch]$ExcludeFromDefender,

    [switch]$ConfigureAuditPolicy,

    [switch]$Remove
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$xpathQuery = 'Security!*[System[(EventID=4663)]]'
$warnings = New-Object 'System.Collections.Generic.List[string]'

# Validate CanaryDirectory strictly before touching the filesystem.
if ([string]::IsNullOrWhiteSpace($CanaryDirectory)) {
    throw 'CanaryDirectory must not be empty or whitespace.'
}
$trimmedDir = $CanaryDirectory.Trim()
if ($trimmedDir -match '[\r\n]') {
    throw 'CanaryDirectory must not contain newline characters.'
}
if ($trimmedDir -notmatch '^[a-zA-Z]:\\') {
    throw "CanaryDirectory must be an absolute Windows drive path: '$trimmedDir'."
}
$segments = $trimmedDir -split '[\\/]'
foreach ($seg in $segments) {
    if ($seg -eq '..' -or $seg -eq '.') {
        throw "CanaryDirectory must not contain relative or traversal segments ('.' or '..'): '$trimmedDir'."
    }
}
$normalizedDir = $trimmedDir.TrimEnd('\', '/')
if ($normalizedDir -match '^[a-zA-Z]:\z') {
    throw "CanaryDirectory must not be a bare drive root: '$trimmedDir'."
}
if ($normalizedDir -match '^([a-zA-Z]:)\\Windows(\\|$)') {
    throw "CanaryDirectory must not target the Windows directory: '$trimmedDir'."
}
if ($normalizedDir -match '^([a-zA-Z]:)\\Users(\\|$)') {
    throw "CanaryDirectory must not target user profile directories: '$trimmedDir'."
}
$resolvedDir = [System.IO.Path]::GetFullPath($normalizedDir)

# Validate embedded decoy identifiers with \z anchors (never trailing-newline-permissive $).
if ($HoneyKeyVaultName -notmatch '^[a-zA-Z0-9-]{3,24}\z') {
    throw "HoneyKeyVaultName must match ^[a-zA-Z0-9-]{3,24}\z: '$HoneyKeyVaultName'."
}
if ($DecoyEndpointUri -notmatch '^https?://[a-zA-Z0-9._:/-]+\z') {
    throw "DecoyEndpointUri must match ^https?://[a-zA-Z0-9._:/-]+\z: '$DecoyEndpointUri'."
}

$notesFile = Join-Path -Path $resolvedDir -ChildPath 'avd-admin-notes.txt'
$configFile = Join-Path -Path $resolvedDir -ChildPath 'vault-config.json'
$lureFiles = @($notesFile, $configFile)

$saclApplied = $false
$defenderExcluded = $false
$searchExcluded = $false
$auditPolicyConfigured = $false

if ($Remove) {
    if ($ExcludeFromDefender) {
        if (Get-Command -Name 'Remove-MpPreference' -ErrorAction SilentlyContinue) {
            if ($PSCmdlet.ShouldProcess($resolvedDir, 'Remove Microsoft Defender exclusion path')) {
                try {
                    Remove-MpPreference -ExclusionPath $resolvedDir -ErrorAction Stop
                }
                catch {
                    $warnings.Add("Failed to remove Defender exclusion for '$resolvedDir': $($_.Exception.Message)")
                }
            }
        }
        else {
            $warnings.Add('Remove-MpPreference cmdlet is unavailable; Defender exclusion was not removed.')
        }
    }

    if (Test-Path -LiteralPath $resolvedDir) {
        foreach ($file in $lureFiles) {
            if (Test-Path -LiteralPath $file -PathType Leaf) {
                if ($PSCmdlet.ShouldProcess($file, 'Remove synthetic canary lure file')) {
                    $item = Get-Item -LiteralPath $file -Force
                    $item.Attributes = [System.IO.FileAttributes]::Normal
                    Remove-Item -LiteralPath $file -Force
                }
            }
        }
        $remaining = @(Get-ChildItem -LiteralPath $resolvedDir -Force -ErrorAction SilentlyContinue)
        if ($remaining.Count -eq 0) {
            if ($PSCmdlet.ShouldProcess($resolvedDir, 'Remove empty canary directory')) {
                Remove-Item -LiteralPath $resolvedDir -Force
            }
        }
        else {
            $warnings.Add("Canary directory '$resolvedDir' is not empty ($($remaining.Count) unexpected item(s) remain); directory preserved.")
        }
    }

    return [ordered]@{
        status                = if ($WhatIfPreference) { 'whatif' } else { 'removed' }
        canaryDirectory       = $resolvedDir
        lureFiles             = @($lureFiles)
        saclApplied           = $false
        defenderExcluded      = $false
        searchExcluded        = $false
        auditPolicyConfigured = $false
        xpathQuery            = $xpathQuery
        warnings              = @($warnings)
    }
}

$utf8NoBom = New-Object -TypeName 'System.Text.UTF8Encoding' -ArgumentList @($false)

$notesContent = @"
AVD Operations Decoy Notes (Synthetic Canary Lure)
==================================================
This file is a synthetic canary marker for read-access telemetry (Event ID 4663).
It contains no real credentials, tenant identifiers, or production endpoints.

key_vault=$HoneyKeyVaultName
status_endpoint=$DecoyEndpointUri
auth_mode=managed-identity-only
"@

$configObject = [ordered]@{
    environment    = 'canary-decoy'
    keyVaultName   = $HoneyKeyVaultName
    statusEndpoint = $DecoyEndpointUri
    authMode       = 'managed-identity-only'
    note           = 'Synthetic canary lure for read-access telemetry (Event ID 4663). Contains no real secrets.'
}
$configContent = ($configObject | ConvertTo-Json -Depth 4)

if ($PSCmdlet.ShouldProcess($resolvedDir, 'Create canary directory and synthetic decoy lure files')) {
    if (-not (Test-Path -LiteralPath $resolvedDir -PathType Container)) {
        New-Item -ItemType Directory -Path $resolvedDir -Force | Out-Null
    }

    foreach ($entry in @(
            @{ Path = $notesFile; Content = $notesContent },
            @{ Path = $configFile; Content = $configContent }
        )) {
        if (Test-Path -LiteralPath $entry.Path -PathType Leaf) {
            $existing = Get-Item -LiteralPath $entry.Path -Force
            if (($existing.Attributes -band [System.IO.FileAttributes]::ReadOnly) -ne 0) {
                $existing.Attributes = $existing.Attributes -bxor [System.IO.FileAttributes]::ReadOnly
            }
        }
        [System.IO.File]::WriteAllText($entry.Path, $entry.Content, $utf8NoBom)
        $fi = Get-Item -LiteralPath $entry.Path -Force
        $fi.Attributes = ($fi.Attributes -bor [System.IO.FileAttributes]::ReadOnly -bor [System.IO.FileAttributes]::NotContentIndexed)
    }

    $di = Get-Item -LiteralPath $resolvedDir -Force
    $di.Attributes = ($di.Attributes -bor [System.IO.FileAttributes]::NotContentIndexed)
    $searchExcluded = $true
}

if ($ApplySacl) {
    if ($PSCmdlet.ShouldProcess($resolvedDir, 'Apply NTFS SACL for ReadData auditing (Event ID 4663)')) {
        try {
            $acl = Get-Acl -LiteralPath $resolvedDir -Audit -ErrorAction Stop
            $everyoneSid = New-Object -TypeName 'System.Security.Principal.SecurityIdentifier' -ArgumentList @('S-1-1-0')
            $auditRule = New-Object -TypeName 'System.Security.AccessControl.FileSystemAuditRule' -ArgumentList @(
                $everyoneSid,
                [System.Security.AccessControl.FileSystemRights]::ReadData,
                ([System.Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [System.Security.AccessControl.InheritanceFlags]::ObjectInherit),
                [System.Security.AccessControl.PropagationFlags]::None,
                ([System.Security.AccessControl.AuditFlags]::Success -bor [System.Security.AccessControl.AuditFlags]::Failure)
            )
            $acl.AddAuditRule($auditRule)
            Set-Acl -LiteralPath $resolvedDir -AclObject $acl -ErrorAction Stop
            $saclApplied = $true
        }
        catch {
            if ($StrictSacl) {
                throw "StrictSacl failed while applying NTFS SACL to '$resolvedDir': $($_.Exception.Message)"
            }
            $warnings.Add("Could not apply NTFS SACL to '$resolvedDir' (run elevated or pass -StrictSacl to fail): $($_.Exception.Message)")
        }
    }
}

if ($ExcludeFromDefender) {
    if (Get-Command -Name 'Add-MpPreference' -ErrorAction SilentlyContinue) {
        if ($PSCmdlet.ShouldProcess($resolvedDir, 'Add Microsoft Defender exclusion path')) {
            try {
                Add-MpPreference -ExclusionPath $resolvedDir -ErrorAction Stop
                $defenderExcluded = $true
            }
            catch {
                $warnings.Add("Failed to add Defender exclusion for '$resolvedDir': $($_.Exception.Message)")
            }
        }
    }
    else {
        $warnings.Add('Add-MpPreference cmdlet is unavailable; Defender exclusion was not applied.')
    }
}

if ($ConfigureAuditPolicy) {
    if (Get-Command -Name 'auditpol.exe' -ErrorAction SilentlyContinue) {
        if ($PSCmdlet.ShouldProcess('File System audit subcategory', 'Enable Success and Failure auditing')) {
            try {
                # Use invariant Windows audit subcategory GUID for File System so non-English hosts work.
                $null = & auditpol.exe /set /subcategory:"{0CCE921D-69AE-11D9-BED3-505054503030}" /success:enable /failure:enable 2>&1
                if ($LASTEXITCODE -eq 0) {
                    $auditPolicyConfigured = $true
                }
                else {
                    $warnings.Add("auditpol.exe exited with code $LASTEXITCODE; File System audit policy was not configured.")
                }
            }
            catch {
                $warnings.Add("Failed to run auditpol.exe: $($_.Exception.Message)")
            }
        }
    }
    else {
        $warnings.Add('auditpol.exe is unavailable; File System audit policy was not configured.')
    }
}

return [ordered]@{
    status                = if ($WhatIfPreference) { 'whatif' } else { 'configured' }
    canaryDirectory       = $resolvedDir
    lureFiles             = @($lureFiles)
    saclApplied           = [bool]$saclApplied
    defenderExcluded      = [bool]$defenderExcluded
    searchExcluded        = [bool]$searchExcluded
    auditPolicyConfigured = [bool]$auditPolicyConfigured
    xpathQuery            = $xpathQuery
    warnings              = @($warnings)
}
