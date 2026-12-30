#requires -Version 7.2
# Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.
<#
  Core module for the cross-plane Microsoft tenant and control-plane hardening sweep
  (Entra ID, Intune / Windows 365, Microsoft 365, and read-only Azure posture).
  Supports read-only audit mode (default), two-tier apply (-Apply / -IncludeDisruptiveChanges),
  3-artifact snapshot/journal/receipt durability, drift-checked rollback, and redacted-by-default
  scorecard export. All Graph, ARM, EXO, Teams, and DNS calls accept injectable invokers for
  offline testing.
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Well-known Microsoft / public GUIDs registered in scripts/ops/redact-core.cjs PUBLIC_IDS.
$script:PublicIds = @(
  '00000000-0000-0000-0000-000000000000',
  '00000003-0000-0000-c000-000000000000',
  '0000000a-0000-0000-c000-000000000000',
  '9cdead84-a844-4324-93f2-b2e6bb768d07',
  '14d82eec-204b-4c2f-b7e8-296a70dab67e',
  '62e90394-69f5-4237-9190-012177145e10',
  'e8611ab8-c189-46e8-94e1-60213ab1f814',
  'fdd7a751-b60b-444a-984c-02652fe8fa1c',
  'fe930be7-5e62-47db-91af-98c3a49a38b1',
  '2af84b1e-32c8-42b7-82bc-daa82404023b',
  '10dae51f-b6af-4016-8d66-8c2a99b929b3',
  'a0b1b346-4d3e-4e8b-98f8-753987be4970',
  '00000000-0000-0000-0000-000000000004',
  '8e3af657-a8ff-443c-a75c-2fe8c4bcb635',
  '18d7d88d-d35e-4fb5-a5c3-7773c20a72d9',
  '1f3afdf9-d0c9-4c3d-847f-89da613e70a8',
  'd5264498-16f4-418a-b659-fa7ef418175f',
  '179d1daa-458f-4e47-8086-2a68d0d6c38f',
  '270efc09-cd0d-444b-a71f-39af4910ec45',
  '0af06dc6-e4b5-4f28-818e-e78e62d137a5',
  '372140e0-b3b7-4226-8ef9-d57986796201',
  'd29b2b05-8046-44ba-8758-1e26182fcf32',
  '194ae4cb-b126-40b2-bd5b-6091b380977d',
  'b1be1c3e-b65d-4f19-8427-f6fa0d97feb9',
  '0526716b-113d-4c15-b2c8-68e3c22b9f80',
  'c4e39bd9-1100-46d3-8c65-fb160da0071f',
  '7be44c8a-adaf-4e2a-84d6-ab2649e08a13',
  '29232cdf-9323-42fd-ade2-1d097af3e4de',
  'f28a1f50-f6e7-4571-818b-6a12f2af6b6c',
  '3a2c62db-5318-420d-8d74-23affee5d9d5',
  '9b895d92-2cd3-44c7-9d02-a6ac2d5ea5c3',
  '158c047a-c907-4556-b7ef-446551a6b5f7',
  '8ac3fc64-6eca-42ea-9e69-59f4c7b60eb2',
  '69091246-20e8-4a56-aa4d-066075b2a7a8',
  '03b07b79-c5bc-4b5e-9bfa-13acf4a99998',
  '6b91db1b-f05b-405a-a0b2-e3f60b28d645'
)

$script:PublicDomains = @(
  'microsoft.com', 'windows.net', 'azure.com', 'azure.net', 'contoso.com', 'example.com',
  'github.com', 'github.io', 'cloud.microsoft', 'microsoftonline.com', 'azure.us',
  'usgovcloudapi.net', 'microsoftonline.us', 'microsoft.us', 'sharepoint.com',
  'sharepoint.us', 'dynamics.com', 'appsplatform.us', 'protection.outlook.com',
  'protection.office365.us', 'avd-ops.dev'
)

$script:HardeningStamp = '[avd-ops-hardening]'

# =====================================================================
# Sanitization, OData Escaping & Redaction
# =====================================================================

function Remove-HiddenBidiChars {
  <# Strips zero-width and bidirectional override Unicode characters (U+200B..U+200F, U+202A..U+202E, U+2066..U+2069, U+FEFF). #>
  [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Required public module function name.')]
  [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Pure string sanitization helper with no system state mutation.')]
  [CmdletBinding()]
  [OutputType([string])]
  param([AllowEmptyString()][AllowNull()][string] $Text = '')
  if ([string]::IsNullOrEmpty($Text)) { return '' }
  return [regex]::Replace($Text, '[\u200B-\u200F\u202A-\u202E\u2060-\u206F\uFEFF]', '')
}

function ConvertTo-SafeMarkdownText {
  <# Strips hidden/bidi Unicode characters and escapes Markdown control characters for untrusted tenant strings. #>
  [CmdletBinding()]
  [OutputType([string])]
  param(
    [AllowEmptyString()][AllowNull()][string] $Text = '',
    [switch] $AllowNewlines
  )
  $clean = Remove-HiddenBidiChars -Text $Text
  if ([string]::IsNullOrEmpty($clean)) { return '' }
  if (-not $AllowNewlines) {
    $clean = ($clean -replace "[\r\n]+", ' ').Trim()
  }
  $escaped = [regex]::Replace($clean, '([\\`*_\[\]#!|<>~])', '\$1')
  return ($escaped -replace '(?m)^(\s*)([-+])(\s)', '$1\$2$3')
}

function Format-ODataStringLiteral {
  <# Escapes single quotes in an OData string literal by doubling them. #>
  [CmdletBinding()]
  [OutputType([string])]
  param([Parameter(Mandatory)][AllowEmptyString()][string] $Value)
  return ($Value -replace "'", "''")
}

function Test-IsDefaultEnrollmentConfig {
  <# Returns $true for built-in Intune default enrollment singletons (legacy default*, <guid>_Default*, and <guid>_WindowsRestore). #>
  [CmdletBinding()]
  [OutputType([bool])]
  param(
    [AllowEmptyString()][string] $Id = '',
    [AllowEmptyString()][string] $ConfigurationType = ''
  )
  if ($Id -like 'default*' -or $Id -like '*_Default*' -or $Id -like '*_WindowsRestore') { return $true }
  if ($ConfigurationType -like 'default*' -or $ConfigurationType -eq 'windowsRestore') { return $true }
  return $false
}

function Format-TenantHardeningRedaction {
  <#
    Redacts secrets, GUIDs (except well-known Microsoft PUBLIC_IDS), domains, IPv4/IPv6 addresses,
    emails, phone numbers, home paths, and optional free-text display names. When -IncludeRawIdentifiers
    is passed, secrets are still masked while tenant identifiers remain intact.
  #>
  [CmdletBinding()]
  [OutputType([string])]
  param(
    [AllowEmptyString()][AllowNull()][string] $Text = '',
    [switch] $IncludeRawIdentifiers,
    [AllowEmptyCollection()][string[]] $ExtraTerms = @(),
    [hashtable] $RedactionState = $null
  )
  if ([string]::IsNullOrEmpty($Text)) { return '' }
  $out = Remove-HiddenBidiChars -Text $Text

  # Always mask secrets/tokens regardless of -IncludeRawIdentifiers.
  $out = [regex]::Replace($out, '\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]*', '<token>')
  $out = [regex]::Replace($out, '(?i)\b(Bearer\s+)(?!<)[A-Za-z0-9._~+/=-]{16,}', '${1}<token>')
  $out = [regex]::Replace($out, '(?i)([?&]sig=)(?!<)[^&\s"'']+', '${1}<secret>')
  $out = [regex]::Replace($out, '(?i)(AccountKey=)(?!<)[^;\s"'']+', '${1}<secret>')
  $out = [regex]::Replace($out, '(?i)((?:password|passwd|pwd|secret|client_secret|apikey|api_key)["'']?\s*[=:]\s*["'']?)(?!<)[^\s"'',;]+', '${1}<secret>')

  if ($IncludeRawIdentifiers) {
    return $out
  }

  $maps = if ($null -ne $RedactionState) { $RedactionState } else { @{} }
  $getToken = {
    param([string] $Kind, [string] $Val)
    if (-not $maps.ContainsKey($Kind)) { $maps[$Kind] = [ordered]@{} }
    $k = $Val.ToLowerInvariant()
    if (-not $maps[$Kind].Contains($k)) {
      $maps[$Kind][$k] = "<$Kind-$($maps[$Kind].Count + 1)>"
    }
    return $maps[$Kind][$k]
  }

  # Extra free-text terms (display names, custom identifiers).
  $sortedTerms = @($ExtraTerms | Where-Object { $_ -and $_.Trim().Length -ge 3 -and $_ -notmatch '^<[a-z0-9-]+>$' } |
      ForEach-Object { $_.Trim() } | Select-Object -Unique | Sort-Object Length -Descending)
  foreach ($term in $sortedTerms) {
    $escaped = [regex]::Escape($term)
    $pattern = if ($term.Length -lt 5) { "(?i)(^|[^A-Za-z0-9])($escaped)(?![A-Za-z0-9])" } else { "(?i)()($escaped)" }
    $out = [regex]::Replace($out, $pattern, {
        param($m)
        return $m.Groups[1].Value + (& $getToken 'name' $m.Groups[2].Value)
      })
  }

  # Emails / UPNs and collected private domains.
  $collectedDomains = [System.Collections.Generic.List[string]]::new()
  $out = [regex]::Replace($out, '[A-Za-z0-9._%+#-]+@((?:[A-Za-z0-9-]+\.)+[A-Za-z]{2,})\b', {
      param($m)
      $dom = $m.Groups[1].Value.ToLowerInvariant()
      if ($dom -notmatch 'onmicrosoft\.(?:com|us)$' -and $dom -notin $script:PublicDomains -and -not $collectedDomains.Contains($dom)) {
        $collectedDomains.Add($dom)
      }
      return (& $getToken 'email' $m.Value)
    })

  $out = [regex]::Replace($out, '(?i)\b([A-Za-z0-9-]+)(\.onmicrosoft\.(?:com|us))\b', {
      param($m)
      return (& $getToken 'tenant' $m.Groups[1].Value) + $m.Groups[2].Value
    })

  # Storage / Key Vault hostnames.
  $out = [regex]::Replace($out, '\b(?!privatelink\b)([a-z0-9]{3,24})(\.(?:file|blob|queue|table|dfs|web)\.core\.(?:windows|usgovcloudapi)\.net)\b', {
      param($m)
      return (& $getToken 'storage' $m.Groups[1].Value) + $m.Groups[2].Value
    })
  $out = [regex]::Replace($out, '\b(?!privatelink\b)([a-z0-9-]{3,24})(\.vault(?:core)?\.(?:azure|usgovcloudapi)\.net)\b', {
      param($m)
      return (& $getToken 'vault' $m.Groups[1].Value) + $m.Groups[2].Value
    })

  # Domains (both collected from emails and standalone host/domain strings not in public allowlist).
  foreach ($dom in @($collectedDomains | Sort-Object Length -Descending)) {
    $out = [regex]::Replace($out, "(?i)\b([A-Za-z0-9-]+\.)*$([regex]::Escape($dom))\b", {
        param($m)
        return (& $getToken 'domain' $m.Value)
      })
  }
  # Preserve DKIM selector labels (selectorN._domainkey.<domain>) while redacting private domains.
  $out = [regex]::Replace($out, '(?i)\b((?:selector\d+\.)?_domainkey\.)((?:[a-z0-9-]+\.)+[a-z]{2,24})\b', {
      param($m)
      $dom = $m.Groups[2].Value
      $lower = $dom.ToLowerInvariant()
      if ($lower -match '\.onmicrosoft\.(?:com|us)$' -or $lower -in $script:PublicDomains) {
        return $m.Value
      }
      return $m.Groups[1].Value + (& $getToken 'domain' $dom)
    })
  $out = [regex]::Replace($out, '(?i)(?<![A-Za-z0-9._-])(?!(?:[a-z0-9-]+\.)*(?:microsoft\.com|microsoft\.us|microsoftonline\.com|microsoftonline\.us|azure\.com|azure\.us|azure\.net|windows\.net|usgovcloudapi\.net|sharepoint\.com|sharepoint\.us|cloud\.microsoft|contoso\.com|example\.com|github\.com|github\.io|dynamics\.com|appsplatform\.us|protection\.outlook\.com|protection\.office365\.us|outlook\.com|office365\.us|avd-ops\.dev)\b)(?:[a-z0-9-]+\.)+[a-z]{2,24}\b', {
      param($m)
      $lower = $m.Value.ToLowerInvariant()
      if ($lower -match '\.onmicrosoft\.(?:com|us)$' -or
        $lower -match '^v\d+\.' -or
        $lower -match '^(?:microsoft\.graph|system\.|avd-ops\.|policy\.|directory\.|rolemanagement\.|devicemanagement|sharepointtenantsettings\.|cloudpc\.|domain\.|application\.|group\.|device\.|delegatedpermissiongrant\.|networkacls\.|idlesessionsignout\.|organizationconfig\.|restorepointsetting\.|defaultuserrolepermissions\.|retentionpolicy\.)' -or
        $lower -match '\.(?:all|read|write|json|jsonl|md|ps1|psm1|psd1|py|mjs|cjs|yml|yaml|txt|pst|ost|zip|exe|dll|csv|xml|log|bicep|bicepparam|enabled|isEnabled)$' -or
        $m.Value -cmatch '\.[a-z]+[A-Z]') {
        return $m.Value
      }
      return (& $getToken 'domain' $m.Value)
    })

  # GUIDs except PUBLIC_IDS.
  $out = [regex]::Replace($out, '(?i)\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b', {
      param($m)
      if ($m.Value.ToLowerInvariant() -in $script:PublicIds) { return $m.Value }
      return (& $getToken 'id' $m.Value)
    })

  # Public IPv4 addresses (preserve private RFC1918/loopback/link-local/CGNAT/168.63.129.16).
  $out = [regex]::Replace($out, '\b(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})\b', {
      param($m)
      $o = @([int]$m.Groups[1].Value, [int]$m.Groups[2].Value, [int]$m.Groups[3].Value, [int]$m.Groups[4].Value)
      if ($o | Where-Object { $_ -gt 255 }) { return $m.Value }
      $isPriv = ($o[0] -eq 10) -or ($o[0] -eq 127) -or ($o[0] -eq 0) -or
      ($o[0] -eq 172 -and $o[1] -ge 16 -and $o[1] -le 31) -or
      ($o[0] -eq 192 -and $o[1] -eq 168) -or
      ($o[0] -eq 169 -and $o[1] -eq 254) -or
      ($o[0] -eq 100 -and $o[1] -ge 64 -and $o[1] -le 127) -or
      ($m.Value -eq '168.63.129.16')
      if ($isPriv) { return $m.Value }
      return (& $getToken 'ip' $m.Value)
    })

  # IPv6 addresses (standard and ::-compressed, preserving ::1).
  $ipv6Pattern = '(?<![A-Za-z0-9:.])(?:(?:[0-9a-fA-F]{1,4}:){7}[0-9a-fA-F]{1,4}|(?:[0-9a-fA-F]{1,4}:){1,7}:|(?:[0-9a-fA-F]{1,4}:){1,6}:[0-9a-fA-F]{1,4}|(?:[0-9a-fA-F]{1,4}:){1,5}(?::[0-9a-fA-F]{1,4}){1,2}|(?:[0-9a-fA-F]{1,4}:){1,4}(?::[0-9a-fA-F]{1,4}){1,3}|(?:[0-9a-fA-F]{1,4}:){1,3}(?::[0-9a-fA-F]{1,4}){1,4}|(?:[0-9a-fA-F]{1,4}:){1,2}(?::[0-9a-fA-F]{1,4}){1,5}|[0-9a-fA-F]{1,4}:(?::[0-9a-fA-F]{1,4}){1,6}|:(?::[0-9a-fA-F]{1,4}){1,7}|::)(?![A-Za-z0-9:])'
  $out = [regex]::Replace($out, $ipv6Pattern, {
      param($m)
      if ($m.Value -eq '::1' -or $m.Value -match '^(?:https?|portal):') { return $m.Value }
      return (& $getToken 'ipv6' $m.Value)
    })

  # Phone numbers (E.164 or formatted +1 / international numbers).
  $out = [regex]::Replace($out, '(?<!\w)\+[1-9](?:[\s.-]?\d){6,14}\b', {
      param($m)
      return (& $getToken 'phone' $m.Value)
    })

  # User names in OS home paths.
  $out = [regex]::Replace($out, '(/home/)(?!<)([A-Za-z0-9._-]+)', {
      param($m)
      return $m.Groups[1].Value + (& $getToken 'user' $m.Groups[2].Value)
    })
  $out = [regex]::Replace($out, '([A-Za-z]:\\Users\\)(?!<)([^\\\s"'']+)', {
      param($m)
      return $m.Groups[1].Value + (& $getToken 'user' $m.Groups[2].Value)
    })

  return $out
}

function ConvertTo-RedactedValue {
  param(
    $Value,
    [switch] $IncludeRawIdentifiers,
    [string[]] $ExtraTerms = @(),
    [hashtable] $RedactionState = $null
  )
  if ($null -eq $Value) { return $null }
  if ($Value -is [string]) {
    return Format-TenantHardeningRedaction -Text $Value -IncludeRawIdentifiers:$IncludeRawIdentifiers -ExtraTerms $ExtraTerms -RedactionState $RedactionState
  }
  if ($Value -is [bool] -or $Value -is [int] -or $Value -is [long] -or $Value -is [double] -or $Value -is [decimal]) {
    return $Value
  }
  if ($Value -is [System.Collections.IDictionary]) {
    $res = [ordered]@{}
    foreach ($k in $Value.Keys) {
      $res[$k] = ConvertTo-RedactedValue -Value $Value[$k] -IncludeRawIdentifiers:$IncludeRawIdentifiers -ExtraTerms $ExtraTerms -RedactionState $RedactionState
    }
    return $res
  }
  if ($Value -is [System.Collections.IEnumerable]) {
    $arr = [System.Collections.Generic.List[object]]::new()
    foreach ($item in $Value) {
      $arr.Add((ConvertTo-RedactedValue -Value $item -IncludeRawIdentifiers:$IncludeRawIdentifiers -ExtraTerms $ExtraTerms -RedactionState $RedactionState))
    }
    return , $arr.ToArray()
  }
  if ($Value -is [psobject]) {
    $res = [ordered]@{}
    foreach ($p in $Value.PSObject.Properties) {
      $res[$p.Name] = ConvertTo-RedactedValue -Value $p.Value -IncludeRawIdentifiers:$IncludeRawIdentifiers -ExtraTerms $ExtraTerms -RedactionState $RedactionState
    }
    return $res
  }
  return $Value
}

# =====================================================================
# Safe State Path, Symlink/Git Fail-Closed & File Permissions
# =====================================================================

function Resolve-TenantHardeningFullPath {
  param([Parameter(Mandatory)][string] $Path)
  $base = (Get-Location -PSProvider FileSystem).ProviderPath
  return [System.IO.Path]::GetFullPath($Path, $base)
}

function Test-PathHasReparsePoint {
  param([Parameter(Mandatory)][string] $Path)
  $full = Resolve-TenantHardeningFullPath -Path $Path
  $parts = @()
  $cur = $full
  while ($cur) {
    $parts = @($cur) + $parts
    $parent = [System.IO.Path]::GetDirectoryName($cur)
    if ($parent -eq $cur) { break }
    $cur = $parent
  }
  foreach ($p in $parts) {
    if (Test-Path -LiteralPath $p) {
      $item = Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
      if ($item -and (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)) {
        return $true
      }
      if ($item -and $item.PSObject.Properties['LinkType'] -and $item.LinkType) {
        return $true
      }
    }
  }
  return $false
}

function Resolve-TenantHardeningStatePath {
  <#
    Resolves state/output directory paths outside unignored git working trees and refuses
    symlinks/reparse points. Emits an explicit warning when pointing into ~/clouddrive.
  #>
  [CmdletBinding()]
  param(
    [string] $Path = '',
    [switch] $IsCloudShell
  )
  $warnings = [System.Collections.Generic.List[string]]::new()
  if (-not $Path) {
    $inCloudShell = if ($PSBoundParameters.ContainsKey('IsCloudShell')) { [bool]$IsCloudShell } else { [bool](Get-Command Test-AvdCloudShell -ErrorAction SilentlyContinue) -and (Test-AvdCloudShell) }
    if ($inCloudShell) {
      $Path = Join-Path $HOME '.avdlz-hardening'
    }
    elseif ($IsWindows -and $env:LOCALAPPDATA) {
      $Path = Join-Path $env:LOCALAPPDATA 'avdlz-hardening'
    }
    else {
      $Path = Join-Path (Join-Path (Join-Path $HOME '.local') 'state') 'avdlz-hardening'
    }
  }

  $full = Resolve-TenantHardeningFullPath -Path $Path
  if (Test-PathHasReparsePoint -Path $full) {
    throw "Refusing unsafe state/output path '$full': path or parent directory traverses a symlink or reparse point."
  }

  if ($full -match '(?i)[/\\]clouddrive(?:[/\\]|$)') {
    $w = "Path '$full' resolves under ~/clouddrive (shared Azure Files mount). Unredacted snapshots or journals stored there are exposed to anyone with storage share access."
    $warnings.Add($w)
    Write-Warning $w
  }

  # Check if inside an unignored git worktree.
  $probe = $full
  while ($probe -and -not (Test-Path -LiteralPath $probe)) {
    $next = [System.IO.Path]::GetDirectoryName($probe)
    if ($next -eq $probe) { break }
    $probe = $next
  }
  if ($probe -and (Test-Path -LiteralPath $probe) -and (Get-Command git -ErrorAction SilentlyContinue)) {
    $top = (& git -C $probe rev-parse --show-toplevel 2>$null)
    if ($LASTEXITCODE -eq 0 -and $top) {
      $topFull = [System.IO.Path]::GetFullPath("$top".Trim())
      $rel = [System.IO.Path]::GetRelativePath($topFull, $full)
      $normRel = ($rel -replace '\\', '/')
      if (-not $normRel.StartsWith('..')) {
        $null = & git -C $topFull check-ignore -q -- $normRel 2>$null
        $ignored = ($LASTEXITCODE -eq 0)
        $global:LASTEXITCODE = 0
        if (-not $ignored) {
          throw "Refusing state/output path '$full': inside unignored git repository path '$topFull' ($normRel). Pass an external path or a gitignored directory."
        }
      }
    }
    $global:LASTEXITCODE = 0
  }

  return [pscustomobject]@{
    Path     = $full
    Warnings = @($warnings.ToArray())
  }
}

function Set-TenantHardeningRestrictedPermission {
  <# Applies 0700/0600 POSIX permissions or user-only Windows ACLs without non-portable static .NET types. #>
  [CmdletBinding(SupportsShouldProcess)]
  param(
    [Parameter(Mandatory)][string] $Path,
    [switch] $IsDirectory
  )
  if (-not (Test-Path -LiteralPath $Path)) { return }
  if (-not $PSCmdlet.ShouldProcess($Path, 'Restrict permissions to current user')) { return }
  if ($IsWindows) {
    $icacls = Get-Command 'icacls.exe' -ErrorAction SilentlyContinue
    if ($icacls) {
      $principal = if ($env:USERDOMAIN -and $env:USERNAME) { "$($env:USERDOMAIN)\$($env:USERNAME)" } else { $env:USERNAME }
      if ($principal) {
        $grant = if ($IsDirectory) { "${principal}:(OI)(CI)F" } else { "${principal}:F" }
        $null = & $icacls $Path /inheritance:r /grant:r $grant 2>$null
        $global:LASTEXITCODE = 0
      }
    }
  }
  else {
    $chmod = Get-Command 'chmod' -ErrorAction SilentlyContinue
    if ($chmod) {
      $mode = if ($IsDirectory) { '700' } else { '600' }
      $null = & $chmod $mode $Path 2>$null
      $global:LASTEXITCODE = 0
    }
  }
}

function Get-StringSha256Hex {
  param([Parameter(Mandatory)][AllowEmptyString()][string] $Text)
  $bytes = [System.Text.Encoding]::UTF8.GetBytes($Text)
  $sha = [System.Security.Cryptography.SHA256]::Create()
  try {
    $hash = $sha.ComputeHash($bytes)
    return ([System.BitConverter]::ToString($hash) -replace '-', '').ToLowerInvariant()
  }
  finally {
    $sha.Dispose()
  }
}

function Get-ObjectCanonicalSha256 {
  param($Value)
  if ($null -eq $Value) { return $null }
  $json = $Value | ConvertTo-Json -Compress -Depth 30
  return Get-StringSha256Hex -Text $json
}

# =====================================================================
# Baseline & Template Loaders
# =====================================================================

function Get-TenantHardeningBaseline {
  <# Loads declarative plane baselines and templates from ../../planes/. #>
  [CmdletBinding()]
  param(
    [string] $RepoRoot = (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
  )
  $loadJson = {
    param([string] $RelPath)
    $full = Join-Path $RepoRoot $RelPath
    if (-not (Test-Path -LiteralPath $full)) {
      throw "Required baseline file not found: '$full'."
    }
    return Get-Content -LiteralPath $full -Raw | ConvertFrom-Json -Depth 30
  }

  $entra = & $loadJson 'planes/entra/baselines/tenant-hardening-baseline.json'
  $intune = & $loadJson 'planes/intune/baselines/tenant-hardening-baseline.json'
  $m365 = & $loadJson 'planes/m365/baselines/tenant-hardening-baseline.json'
  $azure = & $loadJson 'planes/security/baselines/azure-posture-baseline.json'

  $caTemplates = @()
  foreach ($rel in @($entra.controls | Where-Object { $_.controlId -eq 'ENTRA-13' } | Select-Object -ExpandProperty conditionalAccessTemplates)) {
    $caTemplates += [pscustomobject]@{
      RelativePath = $rel
      Template     = (& $loadJson "planes/entra/$rel")
    }
  }

  $intuneProfiles = [ordered]@{
    enrollmentPlatformRestrictions = (& $loadJson 'planes/intune/profiles/enrollment/platform-restrictions.json')
    enrollmentDeviceLimit          = (& $loadJson 'planes/intune/profiles/enrollment/device-limit-restriction.json')
    compliance                     = (& $loadJson 'planes/intune/profiles/compliance/avd-session-host-compliance.json')
    filters                        = @()
    settingsCatalog                = @()
  }
  foreach ($fRef in @(($intune.controls | Where-Object { $_.controlId -eq 'INTUNE-03' }).profileRefs)) {
    $intuneProfiles.filters += [pscustomobject]@{ RelativePath = $fRef; Profile = (& $loadJson "planes/intune/$fRef") }
  }
  foreach ($sRef in @(($intune.controls | Where-Object { $_.controlId -eq 'INTUNE-04' }).profileRefs)) {
    $intuneProfiles.settingsCatalog += [pscustomobject]@{ RelativePath = $sRef; Profile = (& $loadJson "planes/intune/$sRef") }
  }

  return [pscustomobject]@{
    RepoRoot       = $RepoRoot
    Entra          = $entra
    Intune         = $intune
    M365           = $m365
    Azure          = $azure
    CaTemplates    = $caTemplates
    IntuneProfiles = $intuneProfiles
  }
}

# =====================================================================
# Audit-Mode Mutation Choke Point Invokers
# =====================================================================

function Invoke-TenantHardeningGraph {
  <#
    Microsoft Graph choke point. In audit or whatif mode, blocks PATCH, PUT, DELETE,
    and any POST except the allow-listed read-only /v1.0/directoryObjects/getByIds query.
  #>
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string] $Uri,
    [ValidateSet('GET', 'POST', 'PATCH', 'PUT', 'DELETE')][string] $Method = 'GET',
    [object] $Body = $null,
    [ValidateSet('audit', 'apply', 'whatif', 'rollback')][string] $Mode = 'audit',
    [scriptblock] $GraphInvoker = $null
  )
  if ($Mode -in @('audit', 'whatif')) {
    if ($Method -in @('PATCH', 'PUT', 'DELETE')) {
      throw "Audit-mode mutation blocked: Graph $Method '$Uri' is not permitted in $Mode mode."
    }
    if ($Method -eq 'POST' -and $Uri -notmatch '^/?v1\.0/directoryObjects/getByIds(?:\?|$)') {
      throw "Audit-mode mutation blocked: Graph POST '$Uri' is not allow-listed in $Mode mode."
    }
  }

  if ($GraphInvoker) {
    if ($Method -ne 'GET') {
      return (& $GraphInvoker $Method $Uri $Body)
    }
    $items = [System.Collections.Generic.List[object]]::new()
    $next = $Uri
    while ($next) {
      $resp = & $GraphInvoker 'GET' $next $null
      if ($null -eq $resp) { return $null }
      if ($resp -isnot [System.Array] -and $resp.PSObject -and $resp.PSObject.Properties['value']) {
        foreach ($v in @($resp.value)) { $items.Add($v) }
        $link = $resp.PSObject.Properties['@odata.nextLink']
        $next = if ($link -and $link.Value) { [string]$link.Value } else { $null }
      }
      else {
        return $resp
      }
    }
    return $items.ToArray()
  }

  if (Get-Command Invoke-AvdGraph -ErrorAction SilentlyContinue) {
    $normUri = $Uri.TrimStart('/')
    return Invoke-AvdGraph -Uri $normUri -Method $Method -Body $Body
  }
  throw 'No GraphInvoker provided and Invoke-AvdGraph is not loaded.'
}

function Invoke-TenantHardeningArm {
  <#
    ARM choke point. In audit or whatif mode, blocks PATCH, PUT, DELETE, and any POST
    except the allow-listed read-only PolicyInsights policyStates/latest/summarize query.
  #>
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string] $Path,
    [ValidateSet('GET', 'POST', 'PATCH', 'PUT', 'DELETE')][string] $Method = 'GET',
    [object] $Body = $null,
    [ValidateSet('audit', 'apply', 'whatif', 'rollback')][string] $Mode = 'audit',
    [scriptblock] $ArmInvoker = $null,
    [switch] $AllowNotFound
  )
  if ($Mode -in @('audit', 'whatif')) {
    if ($Method -in @('PATCH', 'PUT', 'DELETE')) {
      throw "Audit-mode mutation blocked: ARM $Method '$Path' is not permitted in $Mode mode."
    }
    if ($Method -eq 'POST' -and $Path -notmatch '/providers/Microsoft\.PolicyInsights/policyStates/latest/summarize(?:\?|$)') {
      throw "Audit-mode mutation blocked: ARM POST '$Path' is not allow-listed in $Mode mode."
    }
  }

  if ($ArmInvoker) {
    return (& $ArmInvoker $Method $Path $Body)
  }
  if (Get-Command Invoke-AvdArm -ErrorAction SilentlyContinue) {
    return Invoke-AvdArm -Path $Path -Method $Method -Body $Body -AllowNotFound:$AllowNotFound
  }
  throw 'No ArmInvoker provided and Invoke-AvdArm is not loaded.'
}

function Invoke-TenantHardeningExo {
  <# Exchange Online PowerShell choke point. In audit or whatif mode, allows only Get-* and Test-* cmdlets. #>
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string] $Command,
    [hashtable] $Parameters = @{},
    [ValidateSet('audit', 'apply', 'whatif', 'rollback')][string] $Mode = 'audit',
    [scriptblock] $ExoInvoker = $null
  )
  if ($Mode -in @('audit', 'whatif') -and $Command -notmatch '^(Get|Test)-') {
    throw "Audit-mode mutation blocked: Exchange Online cmdlet '$Command' is not permitted in $Mode mode."
  }
  if ($ExoInvoker) {
    return (& $ExoInvoker $Command $Parameters)
  }
  $cmd = Get-Command $Command -ErrorAction SilentlyContinue
  if (-not $cmd) {
    throw "BlockedDependency: ExchangeOnlineManagement cmdlet '$Command' is not installed or loaded."
  }
  return (& $cmd @Parameters)
}

function Invoke-TenantHardeningTeams {
  <# Microsoft Teams PowerShell choke point. In audit or whatif mode, allows only Get-* and Test-* cmdlets. #>
  [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Required public module function name.')]
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string] $Command,
    [hashtable] $Parameters = @{},
    [ValidateSet('audit', 'apply', 'whatif', 'rollback')][string] $Mode = 'audit',
    [scriptblock] $TeamsInvoker = $null
  )
  if ($Mode -in @('audit', 'whatif') -and $Command -notmatch '^(Get|Test)-') {
    throw "Audit-mode mutation blocked: MicrosoftTeams cmdlet '$Command' is not permitted in $Mode mode."
  }
  if ($TeamsInvoker) {
    return (& $TeamsInvoker $Command $Parameters)
  }
  $cmd = Get-Command $Command -ErrorAction SilentlyContinue
  if (-not $cmd) {
    throw "BlockedDependency: MicrosoftTeams cmdlet '$Command' is not installed or loaded."
  }
  return (& $cmd @Parameters)
}

function ConvertFrom-ResolveDnsNameRecord {
  <# Filters Resolve-DnsName output safely under StrictMode (skips SOA/authority/other non-matching record types). #>
  [CmdletBinding()]
  param(
    [object[]] $Records = @(),
    [ValidateSet('TXT', 'CNAME', 'MX')][string] $RecordType = 'TXT'
  )
  if ($RecordType -eq 'TXT') {
    return @($Records | Where-Object { $null -ne $_ -and $null -ne $_.PSObject.Properties['Strings'] -and (-not $_.PSObject.Properties['Type'] -or [string]$_.Type -eq 'TXT') } | ForEach-Object { ($_.Strings -join '') } | Where-Object { $_ })
  }
  if ($RecordType -eq 'CNAME') {
    return @($Records | Where-Object { $null -ne $_ -and $null -ne $_.PSObject.Properties['NameHost'] -and (-not $_.PSObject.Properties['Type'] -or [string]$_.Type -eq 'CNAME') } | ForEach-Object { $_.NameHost } | Where-Object { $_ })
  }
  return @($Records | Where-Object { $null -ne $_ -and $null -ne $_.PSObject.Properties['NameExchange'] -and (-not $_.PSObject.Properties['Type'] -or [string]$_.Type -eq 'MX') } | ForEach-Object { $_.NameExchange } | Where-Object { $_ })
}

function Invoke-TenantHardeningDns {
  <# Cross-platform read-only DNS lookup using Resolve-DnsName on Windows or dig on Linux/Cloud Shell. #>
  [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Required public module function name.')]
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string] $Name,
    [ValidateSet('TXT', 'CNAME', 'MX')][string] $RecordType = 'TXT',
    [scriptblock] $DnsInvoker = $null
  )
  if ($DnsInvoker) {
    return (& $DnsInvoker $Name $RecordType)
  }
  if ($IsWindows) {
    $cmd = Get-Command 'Resolve-DnsName' -ErrorAction SilentlyContinue
    if (-not $cmd) {
      throw 'BlockedDependency: Resolve-DnsName is not available on this Windows host.'
    }
    try {
      $records = @(& $cmd -Name $Name -Type $RecordType -ErrorAction Stop)
    }
    catch {
      if ($_.Exception.Message -match '(?i)DNS name does not exist|DNS_ERROR_RCODE_NAME_ERROR|No records found') {
        return @()
      }
      throw
    }
    return ConvertFrom-ResolveDnsNameRecord -Records $records -RecordType $RecordType
  }

  $dig = Get-Command 'dig' -ErrorAction SilentlyContinue
  if (-not $dig) {
    throw "BlockedDependency: 'dig' is required for DNS checks on Linux/Cloud Shell and was not found on PATH."
  }
  $raw = @(& $dig +short $RecordType $Name 2>$null)
  $global:LASTEXITCODE = 0
  return @($raw | ForEach-Object { ("$_".Trim() -replace '^"(.*)"$', '$1') } | Where-Object { $_ })
}

# =====================================================================
# License Detection
# =====================================================================

function Resolve-TenantLicenseCapabilities {
  <#
    Pages /v1.0/subscribedSkus and derives tenant license capabilities using exact
    servicePlanName matching, Enabled/Warning status checks, and SPB/CPC_* mapping.
    On 403 or failure, capability flags become 'Unknown' (never $false).
  #>
  [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Required public module function name.')]
  [CmdletBinding()]
  param(
    [ValidateSet('audit', 'apply', 'whatif', 'rollback')][string] $Mode = 'audit',
    [scriptblock] $GraphInvoker = $null,
    [ValidateSet('', 'free', 'p1', 'p2')][string] $EntraTier = '',
    [ValidateSet('', 'none', 'base', 'mdo_p1', 'mdo_p2')][string] $M365Tier = '',
    [switch] $SkipIntuneLicenseCheck,
    [switch] $IncludeWin365
  )
  $caps = [ordered]@{
    entraP1         = $false
    entraP2         = $false
    intune          = $false
    win365          = $false
    mdoP1           = $false
    mdoP2           = $false
    m365AppsDesktop = $false
    sharePoint      = $false
    teams           = $false
    auditPremium    = $false
    exchange        = $false
    spb             = $false
    skuProbeStatus  = 'Succeeded'
    warnings        = @()
  }
  $warnings = [System.Collections.Generic.List[string]]::new()

  $skus = $null
  try {
    $skus = @(Invoke-TenantHardeningGraph -Uri '/v1.0/subscribedSkus' -Method 'GET' -Mode $Mode -GraphInvoker $GraphInvoker)
  }
  catch {
    $msg = $_.Exception.Message
    $isPerm = ($msg -match '(?i)403|Forbidden|Authorization_RequestDenied|AccessDenied|insufficient privileges')
    $caps.skuProbeStatus = if ($isPerm) { 'BlockedPermission' } else { 'Failed' }
    foreach ($k in @('entraP1', 'entraP2', 'intune', 'win365', 'mdoP1', 'mdoP2', 'm365AppsDesktop', 'sharePoint', 'teams', 'auditPremium', 'exchange', 'spb')) {
      $caps[$k] = 'Unknown'
    }
    $warnings.Add("Unable to read /v1.0/subscribedSkus ($($caps.skuProbeStatus)): $msg")
  }

  if ($caps.skuProbeStatus -eq 'Succeeded') {
    foreach ($sku in @($skus | Where-Object { $null -ne $_ })) {
      $status = [string](Get-PropValue $sku 'capabilityStatus' '')
      if ($status -notin @('Enabled', 'Warning')) { continue }
      $pu = Get-PropValue $sku 'prepaidUnits' $null
      $enabledUnits = if ($pu -and $null -ne (Get-PropValue $pu 'enabled' $null)) { [int](Get-PropValue $pu 'enabled' 0) } else { 0 }
      $warningUnits = if ($pu -and $null -ne (Get-PropValue $pu 'warning' $null)) { [int](Get-PropValue $pu 'warning' 0) } else { 0 }
      if (($enabledUnits + $warningUnits) -le 0) { continue }

      $part = [string](Get-PropValue $sku 'skuPartNumber' '')
      if ($status -eq 'Warning') {
        $warnings.Add("SKU '$part' is in Warning capabilityStatus.")
      }
      if ($enabledUnits -le 1) {
        $warnings.Add("SKU '$part' has low/trial seat count ($enabledUnits enabled units); tenant-wide features may reflect partial licensing.")
      }

      if ($part -like 'CPC_*') {
        $caps.win365 = $true
      }
      if ($part -eq 'SPB') {
        $caps.spb = $true
        $caps.entraP1 = $true
        $caps.intune = $true
        $caps.mdoP1 = $true
        $caps.m365AppsDesktop = $true
        $caps.sharePoint = $true
        $caps.teams = $true
        $caps.exchange = $true
      }

      foreach ($plan in @(Get-PropValue $sku 'servicePlans' @() | Where-Object { $_ -and (Get-PropValue $_ 'provisioningStatus' '') -eq 'Success' })) {
        $pn = [string](Get-PropValue $plan 'servicePlanName' '')
        switch ($pn) {
          'AAD_PREMIUM' { $caps.entraP1 = $true }
          'AAD_PREMIUM_P2' { $caps.entraP1 = $true; $caps.entraP2 = $true }
          'INTUNE_A' { $caps.intune = $true }
          'INTUNE_EDU' { $caps.intune = $true }
          'ATP_ENTERPRISE' { $caps.mdoP1 = $true }
          'ATP_ENTERPRISE_GOV' { $caps.mdoP1 = $true }
          'THREAT_INTELLIGENCE' { $caps.mdoP1 = $true; $caps.mdoP2 = $true }
          'THREAT_INTELLIGENCE_GOV' { $caps.mdoP1 = $true; $caps.mdoP2 = $true }
          'OFFICESUBSCRIPTION' { $caps.m365AppsDesktop = $true }
          'O365_BUSINESS' { $caps.m365AppsDesktop = $true }
          'SHAREPOINTENTERPRISE' { $caps.sharePoint = $true }
          'SHAREPOINTWAC' { $caps.sharePoint = $true }
          'TEAMS1' { $caps.teams = $true }
          'MCOEV' { $caps.teams = $true }
          'TEAMS_AR_GCCHIGH' { $caps.teams = $true }
          'M365_ADVANCED_AUDITING' { $caps.auditPremium = $true }
          'EXCHANGE_S_ENTERPRISE' { $caps.exchange = $true }
          'EXCHANGE_S_STANDARD' { $caps.exchange = $true }
          'EXCHANGE_S_FOUNDATION' { $caps.exchange = $true }
          default {
            if ($pn -like 'CPC_*') { $caps.win365 = $true }
          }
        }
      }
    }
  }

  $overridden = $false
  if ($EntraTier) {
    $overridden = $true
    switch ($EntraTier) {
      'free' { $caps.entraP1 = $false; $caps.entraP2 = $false }
      'p1' { $caps.entraP1 = $true; $caps.entraP2 = $false }
      'p2' { $caps.entraP1 = $true; $caps.entraP2 = $true }
    }
  }
  if ($M365Tier) {
    $overridden = $true
    switch ($M365Tier) {
      'none' {
        $caps.mdoP1 = $false; $caps.mdoP2 = $false; $caps.sharePoint = $false
        $caps.teams = $false; $caps.m365AppsDesktop = $false; $caps.exchange = $false; $caps.auditPremium = $false
      }
      'base' {
        $caps.sharePoint = $true; $caps.teams = $true; $caps.exchange = $true
        $caps.m365AppsDesktop = $true; $caps.mdoP1 = $false; $caps.mdoP2 = $false
      }
      'mdo_p1' {
        $caps.sharePoint = $true; $caps.teams = $true; $caps.exchange = $true
        $caps.m365AppsDesktop = $true; $caps.mdoP1 = $true; $caps.mdoP2 = $false
      }
      'mdo_p2' {
        $caps.sharePoint = $true; $caps.teams = $true; $caps.exchange = $true
        $caps.m365AppsDesktop = $true; $caps.mdoP1 = $true; $caps.mdoP2 = $true; $caps.auditPremium = $true
      }
    }
  }
  if ($SkipIntuneLicenseCheck) {
    $overridden = $true
    $caps.intune = $true
  }
  if ($IncludeWin365) {
    $overridden = $true
    $caps.win365 = $true
  }
  if ($overridden -and $caps.skuProbeStatus -ne 'Succeeded') {
    $caps.skuProbeStatus = 'Overridden'
  }

  $caps.warnings = @($warnings.ToArray())
  return [pscustomobject]$caps
}

# =====================================================================
# Preflight & Apply-Time Break-Glass / Kerberos Verification
# =====================================================================

function Test-TenantHardeningPreflight {
  <#
    Enforces delegated-only user authentication, cross-cloud and tenant parity across
    Graph, ARM, EXO, and Teams, safe output/snapshot paths, and mandatory -ExpectedTenantId
    for -Apply and -RollbackFromSnapshot.
  #>
  [CmdletBinding()]
  param(
    [ValidateSet('commercial', 'usgov')][string] $Cloud = 'commercial',
    [string[]] $Domains = @('entra', 'intune', 'm365', 'azure'),
    [ValidateSet('audit', 'apply', 'whatif', 'rollback')][string] $Mode = 'audit',
    [string] $ExpectedTenantId = '',
    [string] $OutputDir = '',
    [string] $SnapshotPath = '',
    [switch] $IncludeExoChecks,
    [switch] $IncludeTeamsChecks,
    $MgContext = $null,
    $AzContext = $null,
    [scriptblock] $GraphInvoker = $null,
    [scriptblock] $ExoInvoker = $null,
    [scriptblock] $TeamsInvoker = $null,
    [switch] $IsCloudShell
  )
  $cloudCfg = Resolve-AvdCloudEnvironment -Cloud $Cloud
  $warnings = [System.Collections.Generic.List[string]]::new()

  if ($Mode -in @('apply', 'rollback') -and [string]::IsNullOrWhiteSpace($ExpectedTenantId)) {
    throw "-ExpectedTenantId is required when running in '$Mode' mode."
  }

  # Resolve live contexts when not injected.
  if ($null -eq $MgContext -and (Get-Command Get-MgContext -ErrorAction SilentlyContinue)) {
    $MgContext = Get-MgContext
  }
  if ($null -eq $AzContext -and ('azure' -in $Domains) -and (Get-Command Get-AzContext -ErrorAction SilentlyContinue)) {
    $AzContext = Get-AzContext
  }

  if ($null -eq $MgContext) {
    throw 'Not signed in to Microsoft Graph. Run Connect-MgGraph with delegated scopes before invoking tenant hardening.'
  }

  if ($AzContext -and (Get-Command Test-AvdAppIdentity -ErrorAction SilentlyContinue) -and (Test-AvdAppIdentity -Context $AzContext)) {
    throw 'App-only / service-principal Azure authentication is refused. Sign in as a delegated user.'
  }
  if ($MgContext.PSObject.Properties['AuthType'] -and $MgContext.AuthType -in @('AppOnly', 'ClientAssertion', 'ClientSecret', 'Certificate')) {
    throw "App-only Microsoft Graph authentication ('$($MgContext.AuthType)') is refused. Delegated user sign-in is required."
  }

  # Verify delegated user OID via /v1.0/me.
  $me = Invoke-TenantHardeningGraph -Uri '/v1.0/me?$select=id,userPrincipalName' -Method 'GET' -Mode 'audit' -GraphInvoker $GraphInvoker
  $meId = [string](Get-PropValue $me 'id' '')
  if (-not $me -or -not $meId) {
    throw 'Delegated user verification (/v1.0/me) returned no user OID; app-only tokens are refused.'
  }
  $operatorOid = $meId

  # Cross-cloud and tenant ID parity.
  $mgEnv = if ($MgContext.PSObject.Properties['Environment'] -and $MgContext.Environment) { [string]$MgContext.Environment } else { '' }
  $mgTid = if ($MgContext.PSObject.Properties['TenantId'] -and $MgContext.TenantId) { [string]$MgContext.TenantId } else { '' }
  if (-not $mgTid) {
    throw 'Microsoft Graph context does not contain a TenantId.'
  }
  if ($mgEnv -and $mgEnv -ne $cloudCfg.MgEnvironment) {
    throw "Cross-cloud mismatch: Microsoft Graph environment is '$mgEnv', expected '$($cloudCfg.MgEnvironment)' for -Cloud $($cloudCfg.Cloud)."
  }
  if ($ExpectedTenantId -and $mgTid.ToLowerInvariant() -ne $ExpectedTenantId.Trim().ToLowerInvariant()) {
    throw "Tenant mismatch: signed-in Graph tenant '$mgTid' does not match -ExpectedTenantId '$ExpectedTenantId'."
  }

  $subId = $null
  if ('azure' -in $Domains) {
    if ($null -eq $AzContext) {
      throw "Azure domain requested, but AzContext is null. Sign in with Connect-AzAccount -Environment $($cloudCfg.AzEnvironment)."
    }
    $azEnv = if ($AzContext.Environment -and $AzContext.Environment.Name) { [string]$AzContext.Environment.Name } else { '' }
    $azTid = if ($AzContext.Tenant -and $AzContext.Tenant.Id) { [string]$AzContext.Tenant.Id } else { '' }
    if ($azEnv -and $azEnv -ne $cloudCfg.AzEnvironment) {
      throw "Cross-cloud mismatch: Az environment is '$azEnv', expected '$($cloudCfg.AzEnvironment)' for -Cloud $($cloudCfg.Cloud)."
    }
    if ($azTid -and $azTid.ToLowerInvariant() -ne $mgTid.ToLowerInvariant()) {
      throw "Cross-tool tenant mismatch: Az tenant '$azTid' does not match Graph tenant '$mgTid'."
    }
    if ($AzContext.Subscription -and $AzContext.Subscription.Id) {
      $subId = [string]$AzContext.Subscription.Id
    }
  }

  # EXO connection check (reject Connect-IPPSSession / Purview and mismatched cloud).
  if ($IncludeExoChecks -and ('m365' -in $Domains)) {
    $exoConns = @(Invoke-TenantHardeningExo -Command 'Get-ConnectionInformation' -Mode 'audit' -ExoInvoker $ExoInvoker)
    if ($exoConns.Count -eq 0) {
      throw 'Exchange Online checks requested (-IncludeExoChecks), but Get-ConnectionInformation returned no active connections.'
    }
    $validExo = @($exoConns | Where-Object {
        $null -ne $_ -and
        -not (([string](Get-PropValue $_ 'ConnectionUri' '') -match '(?i)ps\.compliance\.protection|security\.protection|compliance') -or
          ([string](Get-PropValue $_ 'ExchangeEnvironmentName' '') -match '(?i)IPPS'))
      })
    if ($validExo.Count -eq 0) {
      throw 'Purview / IPPS session (Connect-IPPSSession) detected and rejected. Connect to Exchange Online using Connect-ExchangeOnline.'
    }
    $exoConn = $validExo[0]
    $exoEnv = [string](Get-PropValue $exoConn 'ExchangeEnvironmentName' '')
    $exoUri = [string](Get-PropValue $exoConn 'ConnectionUri' '')
    if ($exoEnv -and $exoEnv -ne $cloudCfg.M365.ExchangeEnvironmentName) {
      throw "Cross-cloud mismatch: EXO ExchangeEnvironmentName is '$exoEnv', expected '$($cloudCfg.M365.ExchangeEnvironmentName)'."
    }
    if ($cloudCfg.Cloud -eq 'usgov' -and $exoUri -and $exoUri -notmatch '(?i)office365\.us') {
      throw "Cross-cloud mismatch: EXO ConnectionUri '$exoUri' does not target US Gov (.office365.us)."
    }
    if ($cloudCfg.Cloud -eq 'commercial' -and $exoUri -match '(?i)office365\.us') {
      throw "Cross-cloud mismatch: EXO ConnectionUri '$exoUri' targets US Gov while -Cloud commercial was requested."
    }
    $exoTid = [string](Get-PropValue $exoConn 'TenantId' '')
    if ($exoTid -and $exoTid.ToLowerInvariant() -ne $mgTid.ToLowerInvariant()) {
      throw "Cross-tool tenant mismatch: EXO tenant '$exoTid' does not match Graph tenant '$mgTid'."
    }
  }

  # Teams connection check (verify tenant ID & commercial vs TeamsGCCH).
  if ($IncludeTeamsChecks -and ('m365' -in $Domains)) {
    $csTenant = Invoke-TenantHardeningTeams -Command 'Get-CsTenant' -Mode 'audit' -TeamsInvoker $TeamsInvoker
    if (-not $csTenant) {
      throw 'Teams checks requested (-IncludeTeamsChecks), but Get-CsTenant returned null.'
    }
    if ($csTenant.PSObject.Properties['TenantId'] -and $csTenant.TenantId -and ([string]$csTenant.TenantId).ToLowerInvariant() -ne $mgTid.ToLowerInvariant()) {
      throw "Cross-tool tenant mismatch: Teams tenant '$($csTenant.TenantId)' does not match Graph tenant '$mgTid'."
    }
    $teamsEnvProp = if ($csTenant.PSObject.Properties['TeamsEnvironmentName']) { [string]$csTenant.TeamsEnvironmentName } else { '' }
    if ($cloudCfg.Cloud -eq 'usgov' -and $teamsEnvProp -and $teamsEnvProp -ne 'TeamsGCCH') {
      throw "Cross-cloud mismatch: Teams environment is '$teamsEnvProp', expected 'TeamsGCCH' for -Cloud usgov."
    }
    if ($cloudCfg.Cloud -eq 'commercial' -and $teamsEnvProp -eq 'TeamsGCCH') {
      throw "Cross-cloud mismatch: Teams environment is 'TeamsGCCH' while -Cloud commercial was requested."
    }
  }

  $outResolved = Resolve-TenantHardeningStatePath -Path $OutputDir -IsCloudShell:$IsCloudShell
  $snapResolved = Resolve-TenantHardeningStatePath -Path $SnapshotPath -IsCloudShell:$IsCloudShell
  foreach ($w in @($outResolved.Warnings + $snapResolved.Warnings)) {
    if ($w) { $warnings.Add($w) }
  }

  return [pscustomobject]@{
    Passed         = $true
    Cloud          = $cloudCfg.Cloud
    CloudConfig    = $cloudCfg
    TenantId       = $mgTid
    SubscriptionId = $subId
    OperatorOid    = $operatorOid
    OutputDir      = $outResolved.Path
    SnapshotDir    = $snapResolved.Path
    Warnings       = @($warnings.ToArray())
  }
}

function Test-Entra13ApplyPreflight {
  <#
    Enforces ENTRA-13 apply-time safety gates:
    1) >= 2 enabled, cloud-only (onPremisesSyncEnabled -ne $true), Member break-glass accounts
       distinct from /v1.0/me.id with active permanent Global Administrator coverage.
    2) Validated Kerberos application (client) IDs (appId, not SP object ID) or -NoEntraKerberosShares.
  #>
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string] $OperatorOid,
    [string[]] $BreakGlassUserIds = @(),
    [string] $BreakGlassGroupId = '',
    [string[]] $ExcludedAvdKerberosAppIds = @(),
    [switch] $NoEntraKerberosShares,
    [scriptblock] $GraphInvoker = $null
  )
  $candidateMap = @{}
  foreach ($uid in @($BreakGlassUserIds | Where-Object { $_ })) {
    $g = [guid]::Empty
    if (-not [guid]::TryParse($uid, [ref]$g)) {
      throw "ENTRA-13 preflight failed: BreakGlassUserId '$uid' is not a valid GUID."
    }
    $u = Invoke-TenantHardeningGraph -Uri "/v1.0/users/$($g.ToString())`?`$select=id,accountEnabled,userType,onPremisesSyncEnabled" -Method 'GET' -Mode 'audit' -GraphInvoker $GraphInvoker
    if ($u -and $u.id) { $candidateMap[([string]$u.id).ToLowerInvariant()] = $u }
  }
  if ($BreakGlassGroupId) {
    $gg = [guid]::Empty
    if (-not [guid]::TryParse($BreakGlassGroupId, [ref]$gg)) {
      throw "ENTRA-13 preflight failed: BreakGlassGroupId '$BreakGlassGroupId' is not a valid GUID."
    }
    $members = @(Invoke-TenantHardeningGraph -Uri "/v1.0/groups/$($gg.ToString())/transitiveMembers?`$select=id,accountEnabled,userType,onPremisesSyncEnabled" -Method 'GET' -Mode 'audit' -GraphInvoker $GraphInvoker)
    foreach ($m in $members) {
      if ($m -and $m.id -and (-not $m.PSObject.Properties['@odata.type'] -or $m.'@odata.type' -eq '#microsoft.graph.user')) {
        $candidateMap[([string]$m.id).ToLowerInvariant()] = $m
      }
    }
  }

  # Fetch active permanent Global Administrators (roleTemplateId = 62e90394-69f5-4237-9190-012177145e10).
  $gaRoleTemplateId = '62e90394-69f5-4237-9190-012177145e10'
  $roles = @(Invoke-TenantHardeningGraph -Uri '/v1.0/directoryRoles' -Method 'GET' -Mode 'audit' -GraphInvoker $GraphInvoker)
  $gaRole = $roles | Where-Object { $null -ne $_ -and (Get-PropValue $_ 'roleTemplateId' '') -eq $gaRoleTemplateId } | Select-Object -First 1
  $gaMemberIds = @{}
  if ($gaRole) {
    $gaMembers = if ($gaRole.PSObject.Properties['members'] -and $gaRole.members) {
      @($gaRole.members)
    }
    else {
      @(Invoke-TenantHardeningGraph -Uri "/v1.0/directoryRoles/$($gaRole.id)/members?`$select=id" -Method 'GET' -Mode 'audit' -GraphInvoker $GraphInvoker)
    }
    foreach ($gm in $gaMembers) {
      if ($gm -and $gm.id) { $gaMemberIds[([string]$gm.id).ToLowerInvariant()] = $true }
    }
  }

  $opLower = $OperatorOid.ToLowerInvariant()
  $validBreakGlass = [System.Collections.Generic.List[string]]::new()
  foreach ($k in $candidateMap.Keys) {
    $u = $candidateMap[$k]
    if ($k -eq $opLower) { continue }
    if ((Get-PropValue $u 'accountEnabled' $false) -ne $true) { continue }
    if ((Get-PropValue $u 'userType' '') -ne 'Member') { continue }
    if ((Get-PropValue $u 'onPremisesSyncEnabled' $false) -eq $true) { continue }
    if (-not $gaMemberIds.ContainsKey($k)) { continue }
    $uidVal = [string](Get-PropValue $u 'id' '')
    if ($uidVal) { $validBreakGlass.Add($uidVal) }
  }

  if ($validBreakGlass.Count -lt 2) {
    throw "ENTRA-13 preflight failed: Require >= 2 enabled, cloud-only Member break-glass accounts distinct from operator '$OperatorOid' with active permanent Global Administrator role (found $($validBreakGlass.Count))."
  }

  # Validate Kerberos appId exclusion unless -NoEntraKerberosShares is specified.
  $validatedAppIds = [System.Collections.Generic.List[string]]::new()
  if (-not $NoEntraKerberosShares) {
    $cleanIds = @($ExcludedAvdKerberosAppIds | Where-Object { $_ -and $_.Trim() })
    if ($cleanIds.Count -eq 0) {
      throw 'ENTRA-13 preflight failed: Supply -ExcludedAvdKerberosAppIds (application appId GUIDs) or pass -NoEntraKerberosShares before applying Conditional Access policies.'
    }
    foreach ($appId in $cleanIds) {
      $ag = [guid]::Empty
      if (-not [guid]::TryParse($appId, [ref]$ag)) {
        throw "ENTRA-13 preflight failed: ExcludedAvdKerberosAppIds entry '$appId' is not a valid GUID."
      }
      $norm = $ag.ToString()
      $spCheck = @(Invoke-TenantHardeningGraph -Uri "/v1.0/servicePrincipals?`$filter=appId eq '$(Format-ODataStringLiteral $norm)'&`$select=id,appId" -Method 'GET' -Mode 'audit' -GraphInvoker $GraphInvoker)
      if ($spCheck.Count -eq 0) {
        $byObj = @(Invoke-TenantHardeningGraph -Uri "/v1.0/servicePrincipals?`$filter=id eq '$(Format-ODataStringLiteral $norm)'&`$select=id,appId" -Method 'GET' -Mode 'audit' -GraphInvoker $GraphInvoker)
        if ($byObj.Count -gt 0) {
          throw "ENTRA-13 preflight failed: '$norm' is a Service Principal object ID, not an application (client) appId."
        }
      }
      $validatedAppIds.Add($norm)
    }
  }

  return [pscustomobject]@{
    ValidBreakGlassUserIds = @($validBreakGlass.ToArray())
    ValidatedKerberosAppIds = @($validatedAppIds.ToArray())
  }
}

# =====================================================================
# Control Evaluation Helpers
# =====================================================================

function Get-ControlResultObject {
  param(
    [Parameter(Mandatory)][string] $ControlId,
    [Parameter(Mandatory)][string] $Domain,
    [Parameter(Mandatory)][string] $Title,
    [Parameter(Mandatory)][string] $Status,
    [Parameter(Mandatory)][string] $Tier,
    [Parameter(Mandatory)][string] $ApiVersion,
    [AllowEmptyCollection()][string[]] $RequiredScopes = @(),
    [string] $Details = '',
    [AllowEmptyCollection()][string[]] $Findings = @(),
    [string] $Remediation = $null,
    [AllowEmptyCollection()][string[]] $ManualSteps = @(),
    [AllowEmptyCollection()][string[]] $Warnings = @()
  )
  $obj = [ordered]@{
    controlId      = $ControlId
    domain         = $Domain
    title          = $Title
    status         = $Status
    tier           = $Tier
    apiVersion     = $ApiVersion
    requiredScopes = @($RequiredScopes | Where-Object { $null -ne $_ })
    details        = $Details
    findings       = @($Findings | Where-Object { $null -ne $_ })
    remediation    = $Remediation
    manualSteps    = @($ManualSteps | Where-Object { $null -ne $_ })
  }
  if ($null -ne $Warnings -and @($Warnings | Where-Object { $null -ne $_ }).Count -gt 0) {
    $obj.warnings = @($Warnings | Where-Object { $null -ne $_ })
  }
  return [pscustomobject]$obj
}

function Get-ControlLicenseGateStatus {
  param(
    [Parameter(Mandatory)] $Capabilities,
    [Parameter(Mandatory)][string[]] $RequiredKeys,
    [ValidateSet('any', 'all')][string] $Mode = 'any'
  )
  if ($RequiredKeys.Count -eq 0) { return 'Licensed' }
  $vals = @($RequiredKeys | ForEach-Object { $Capabilities.$_ })
  $hasTrue = @($vals | Where-Object { $_ -is [bool] -and $_ -eq $true }).Count -gt 0
  $hasFalse = @($vals | Where-Object { $_ -is [bool] -and $_ -eq $false }).Count -gt 0
  $hasUnknown = @($vals | Where-Object { $_ -is [string] -and $_ -eq 'Unknown' }).Count -gt 0
  if ($Mode -eq 'any') {
    if ($hasTrue) { return 'Licensed' }
    if ($hasUnknown) {
      return $(if ($Capabilities.skuProbeStatus -eq 'BlockedPermission') { 'BlockedPermission' } else { 'Unknown' })
    }
    return 'NotApplicable'
  }
  # 'all'
  if ($hasFalse) { return 'NotApplicable' }
  if ($hasUnknown) {
    return $(if ($Capabilities.skuProbeStatus -eq 'BlockedPermission') { 'BlockedPermission' } else { 'Unknown' })
  }
  return 'Licensed'
}

function Get-PropValue {
  param($Obj, [string] $Name, $Default = $null)
  if ($null -eq $Obj) { return $Default }
  if ($Obj -is [System.Collections.IDictionary]) {
    if ($Obj.Contains($Name)) { return $Obj[$Name] }
    return $Default
  }
  $p = $Obj.PSObject.Properties[$Name]
  if ($null -ne $p) { return $p.Value }
  return $Default
}

function Test-IsPresetSecurityPolicy {
  param($Policy)
  $rec = [string](Get-PropValue $Policy 'RecommendedPolicyType' '')
  if ($rec -in @('Standard', 'Strict')) { return $true }
  $managed = Get-PropValue $Policy 'ManagedByPreset' $false
  if ($managed -eq $true) { return $true }
  $name = [string](Get-PropValue $Policy 'Name' (Get-PropValue $Policy 'Identity' ''))
  if ($name -match '(?i)Standard Preset Security Policy|Strict Preset Security Policy') { return $true }
  return $false
}

function Get-SharePointSharingRank {
  param([string] $Value)
  switch ($Value) {
    'disabled' { return 4 }
    'existingExternalUserSharingOnly' { return 3 }
    'externalUserSharingOnly' { return 2 }
    'externalUserAndGuestSharing' { return 1 }
    default { return 0 }
  }
}

# =====================================================================
# Audit Engine
# =====================================================================

function Invoke-TenantHardeningAudit {
  <#
    Evaluates selected domains and controls in read-only audit mode against declarative plane baselines.
    Returns an ordered evaluation object containing control results, tenant state cache, and warnings.
  #>
  [CmdletBinding()]
  param(
    [ValidateSet('entra', 'intune', 'm365', 'azure')][string[]] $Domains = @('entra', 'intune', 'm365', 'azure'),
    [ValidateSet('standard', 'itar-cui')][string] $Posture = 'standard',
    [ValidateSet('commercial', 'usgov')][string] $Cloud = 'commercial',
    [string[]] $ControlIds = @(),
    [Parameter(Mandatory)] $Preflight,
    [Parameter(Mandatory)] $Capabilities,
    [Parameter(Mandatory)] $Baselines,
    [switch] $IncludeExoChecks,
    [switch] $IncludeTeamsChecks,
    [switch] $IncludeDnsChecks,
    [string[]] $BreakGlassUserIds = @(),
    [string] $BreakGlassGroupId = '',
    [string[]] $AdminConsentReviewerGroupIds = @(),
    [string[]] $ExcludedAvdKerberosAppIds = @(),
    [switch] $NoEntraKerberosShares,
    [string[]] $AllowedDomainGuidsForSyncApp = @(),
    [string[]] $ExemptHoneyKeyVaultResourceIds = @(),
    [switch] $AllowUncoveredDevicesOverride,
    [switch] $AllowDisableUserConsentWithoutWorkflow,
    [scriptblock] $GraphInvoker = $null,
    [scriptblock] $ArmInvoker = $null,
    [scriptblock] $ExoInvoker = $null,
    [scriptblock] $TeamsInvoker = $null,
    [scriptblock] $DnsInvoker = $null,
    [object] $Handoff = $null
  )
  $results = [System.Collections.Generic.List[object]]::new()
  $stateCache = @{
    authorizationPolicy      = $null
    adminConsentPolicy       = $null
    authMethodsPolicy        = $null
    securityDefaultsPolicy   = $null
    caPolicies               = $null
    directoryRoles           = $null
    intuneSettings           = $null
    managedDevices           = $null
    managedDevicesBlocked    = $false
    enrollmentConfigsV1      = $null
    enrollmentConfigsBeta    = $null
    assignmentFilters        = $null
    compliancePolicies       = $null
    win365Provisioning       = $null
    win365UserSettings       = $null
    sharePointSettings       = $null
    exoAuditConfig           = $null
    exoOrgConfig             = $null
    exoTransportConfig       = $null
    exoRemoteDomains         = $null
    exoOutboundSpam          = $null
    exoDkimConfigs           = $null
    exoAntiPhish             = $null
    verifiedDkimDomains      = @{}
    teamsFederation          = $null
    teamsMeetingPolicy       = $null
  }
  $extraTerms = [System.Collections.Generic.List[string]]::new()

  $wantControl = {
    param([string] $Id)
    if ($ControlIds.Count -eq 0) { return $true }
    return ($Id -in $ControlIds)
  }
  $null = $ControlIds
  $null = $GraphInvoker
  $null = $ArmInvoker
  $null = $AllowedDomainGuidsForSyncApp
  $null = $AllowUncoveredDevicesOverride
  $null = $AllowDisableUserConsentWithoutWorkflow

  $safeGraphGet = {
    param([string] $Uri)
    try {
      return [pscustomobject]@{ Ok = $true; Data = (Invoke-TenantHardeningGraph -Uri $Uri -Method 'GET' -Mode 'audit' -GraphInvoker $GraphInvoker); Blocked = $false; Error = '' }
    }
    catch {
      $msg = $_.Exception.Message
      $blocked = ($msg -match '(?i)403|Forbidden|Authorization_RequestDenied|AccessDenied|insufficient privileges')
      return [pscustomobject]@{ Ok = $false; Data = $null; Blocked = $blocked; Error = $msg }
    }
  }

  $safeArmCall = {
    param([string] $Method, [string] $Path, $Body = $null)
    try {
      return [pscustomobject]@{ Ok = $true; Data = (Invoke-TenantHardeningArm -Path $Path -Method $Method -Body $Body -Mode 'audit' -ArmInvoker $ArmInvoker); Blocked = $false; Error = '' }
    }
    catch {
      $msg = $_.Exception.Message
      $blocked = ($msg -match '(?i)403|Forbidden|AuthorizationFailed')
      return [pscustomobject]@{ Ok = $false; Data = $null; Blocked = $blocked; Error = $msg }
    }
  }

  # -------------------------------------------------------------------
  # ENTRA DOMAIN
  # -------------------------------------------------------------------
  if ('entra' -in $Domains) {
    $entraControls = @($Baselines.Entra.controls)
    $needAuthz = @(@('ENTRA-01', 'ENTRA-02', 'ENTRA-03', 'ENTRA-04', 'ENTRA-05', 'ENTRA-07', 'ENTRA-08', 'ENTRA-09') | Where-Object { & $wantControl $_ })
    $authzProbe = if ($needAuthz.Count -gt 0) { & $safeGraphGet '/v1.0/policies/authorizationPolicy' } else { $null }
    if ($authzProbe -and $authzProbe.Ok) { $stateCache.authorizationPolicy = $authzProbe.Data }

    foreach ($c in $entraControls) {
      $cid = [string]$c.controlId
      if (-not (& $wantControl $cid)) { continue }
      $scopes = @($c.delegatedScopes.read)

      switch ($cid) {
        { $_ -in @('ENTRA-01', 'ENTRA-02', 'ENTRA-03', 'ENTRA-04') } {
          if (-not $authzProbe.Ok) {
            $st = if ($authzProbe.Blocked) { 'BlockedPermission' } else { 'Unknown' }
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'entra' -Title $c.title -Status $st -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details $authzProbe.Error -Findings @($authzProbe.Error)))
            continue
          }
          $durp = Get-PropValue $authzProbe.Data 'defaultUserRolePermissions' $null
          $propLeaf = ($c.properties[0].name -split '\.')[-1]
          $actual = Get-PropValue $durp $propLeaf $null
          if ($actual -eq $false) {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'entra' -Title $c.title -Status 'Compliant' -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details "$propLeaf is false."))
          }
          else {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'entra' -Title $c.title -Status 'Drift' -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details "$propLeaf is '$actual' (expected false)." -Findings @("$propLeaf = $actual") -Remediation "Run with -Apply -IncludeDisruptiveChanges to set $propLeaf = false."))
          }
        }

        'ENTRA-05' {
          if (-not $authzProbe.Ok) {
            $st = if ($authzProbe.Blocked) { 'BlockedPermission' } else { 'Unknown' }
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'entra' -Title $c.title -Status $st -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details $authzProbe.Error -Findings @($authzProbe.Error)))
            continue
          }
          $durp = Get-PropValue $authzProbe.Data 'defaultUserRolePermissions' $null
          $actual = Get-PropValue $durp 'allowedToReadOtherUsers' $null
          if ($actual -eq $false) {
            $w = 'ENTRA-05: Tenant already sets allowedToReadOtherUsers = false (stricter than default true); preserving false and never mutating.'
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'entra' -Title $c.title -Status 'Stronger' -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details $w -Warnings @($w)))
          }
          else {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'entra' -Title $c.title -Status 'Compliant' -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details 'allowedToReadOtherUsers is true (default non-disruptive invariant).'))
          }
        }

        'ENTRA-06' {
          $roleProbe = & $safeGraphGet '/v1.0/directoryRoles'
          $findings = [System.Collections.Generic.List[string]]::new()
          if ($roleProbe.Ok) {
            $stateCache.directoryRoles = @($roleProbe.Data | Where-Object { $null -ne $_ })
            foreach ($rName in @('Agent ID Developer', 'Agent ID Administrator')) {
              $hit = @($stateCache.directoryRoles | Where-Object { (Get-PropValue $_ 'displayName' '') -eq $rName })
              if ($hit.Count -gt 0) {
                $findings.Add("Directory role '$rName' is activated in tenant.")
              }
            }
          }
          else {
            $findings.Add("Role audit unavailable: $($roleProbe.Error)")
          }
          $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'entra' -Title $c.title -Status 'ManualPortalOnly' -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details 'Verify Users can create agent blueprints = No in Entra admin center.' -Findings @($findings.ToArray()) -ManualSteps @('Entra admin center -> Enterprise applications / Agent ID -> Set "Users can create agent blueprints" to No and review Agent ID Developer / Agent ID Administrator assignments.')))
        }

        'ENTRA-07' {
          if (-not $authzProbe.Ok) {
            $st = if ($authzProbe.Blocked) { 'BlockedPermission' } else { 'Unknown' }
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'entra' -Title $c.title -Status $st -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details $authzProbe.Error -Findings @($authzProbe.Error)))
            continue
          }
          $restrictedGuestId = '2af84b1e-32c8-42b7-82bc-daa82404023b'
          $actual = [string](Get-PropValue $authzProbe.Data 'guestUserRoleId' '')
          if ($actual.ToLowerInvariant() -eq $restrictedGuestId) {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'entra' -Title $c.title -Status 'Compliant' -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details "guestUserRoleId is Restricted Guest ($restrictedGuestId)."))
          }
          else {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'entra' -Title $c.title -Status 'Drift' -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details "guestUserRoleId is '$actual' (expected Restricted Guest $restrictedGuestId)." -Findings @("guestUserRoleId = $actual") -Remediation 'Run with -Apply -IncludeDisruptiveChanges to restrict guest user role.'))
          }
        }

        'ENTRA-08' {
          if (-not $authzProbe.Ok) {
            $st = if ($authzProbe.Blocked) { 'BlockedPermission' } else { 'Unknown' }
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'entra' -Title $c.title -Status $st -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details $authzProbe.Error -Findings @($authzProbe.Error)))
            continue
          }
          $d = $authzProbe.Data
          $fList = [System.Collections.Generic.List[string]]::new()
          $allowEmailJoin = Get-PropValue $d 'allowEmailVerifiedUsersToJoinOrganization'
          $allowViral = Get-PropValue $d 'allowedToSignUpEmailBasedSubscriptions'
          $invites = [string](Get-PropValue $d 'allowInvitesFrom' '')
          $blockMsol = Get-PropValue $d 'blockMsolPowerShell'
          $expectedInvites = if ($Posture -eq 'itar-cui') { 'none' } else { 'adminsAndGuestInviters' }
          if ($allowEmailJoin -ne $false) { $fList.Add("allowEmailVerifiedUsersToJoinOrganization = $allowEmailJoin (TierA)") }
          if ($allowViral -ne $false) { $fList.Add("allowedToSignUpEmailBasedSubscriptions = $allowViral (TierA)") }
          $invitesStronger = ($Posture -eq 'standard' -and $invites -eq 'none')
          if (-not $invitesStronger -and $invites -ne $expectedInvites) { $fList.Add("allowInvitesFrom = '$invites' (expected '$expectedInvites', TierB)") }
          if ($blockMsol -ne $true) { $fList.Add("blockMsolPowerShell = $blockMsol (TierB)") }

          if ($fList.Count -eq 0) {
            $st = if ($invitesStronger) { 'Stronger' } else { 'Compliant' }
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'entra' -Title $c.title -Status $st -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details "Guest invite & viral flags hardened (allowInvitesFrom=$invites)."))
          }
          else {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'entra' -Title $c.title -Status 'Drift' -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details 'One or more guest invite or viral signup flags drifted.' -Findings @($fList.ToArray()) -Remediation 'Use -Apply for Tier A viral flags and -Apply -IncludeDisruptiveChanges for allowInvitesFrom/blockMsolPowerShell.'))
          }
        }

        'ENTRA-09' {
          if (-not $authzProbe.Ok) {
            $st = if ($authzProbe.Blocked) { 'BlockedPermission' } else { 'Unknown' }
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'entra' -Title $c.title -Status $st -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details $authzProbe.Error -Findings @($authzProbe.Error)))
            continue
          }
          $durp = Get-PropValue $authzProbe.Data 'defaultUserRolePermissions' $null
          $grants = @(Get-PropValue $durp 'permissionGrantPoliciesAssigned' @())
          $risky = Get-PropValue $authzProbe.Data 'allowUserConsentForRiskyApps'
          $fList = [System.Collections.Generic.List[string]]::new()
          if ($grants.Count -gt 0) { $fList.Add("permissionGrantPoliciesAssigned contains $($grants.Count) policy entries") }
          if ($risky -ne $false) { $fList.Add("allowUserConsentForRiskyApps = $risky") }
          if ($fList.Count -eq 0) {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'entra' -Title $c.title -Status 'Compliant' -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details 'User app consent and risky app consent are disabled.'))
          }
          else {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'entra' -Title $c.title -Status 'Drift' -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details 'User app consent is permitted.' -Findings @($fList.ToArray()) -Remediation 'Ensure ENTRA-10 admin consent workflow is enabled, then run -Apply -IncludeDisruptiveChanges.'))
          }
        }

        'ENTRA-10' {
          $p = & $safeGraphGet '/v1.0/policies/adminConsentRequestPolicy'
          if (-not $p.Ok) {
            $st = if ($p.Blocked) { 'BlockedPermission' } else { 'Unknown' }
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'entra' -Title $c.title -Status $st -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details $p.Error -Findings @($p.Error)))
            continue
          }
          $stateCache.adminConsentPolicy = $p.Data
          $rev = @(Get-PropValue $p.Data 'reviewers' @())
          $acEnabled = Get-PropValue $p.Data 'isEnabled' $false
          $acNotify = Get-PropValue $p.Data 'notifyReviewers' $false
          $acRemind = Get-PropValue $p.Data 'remindersEnabled' $false
          $ok = ($acEnabled -eq $true) -and ($acNotify -eq $true) -and ($acRemind -eq $true) -and ($rev.Count -gt 0)
          if ($ok) {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'entra' -Title $c.title -Status 'Compliant' -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details 'Admin consent request workflow is enabled with reviewers.'))
          }
          elseif ($AdminConsentReviewerGroupIds.Count -eq 0) {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'entra' -Title $c.title -Status 'BlockedPrerequisite' -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details 'Admin consent workflow is disabled/incomplete and -AdminConsentReviewerGroupIds was not provided.' -Findings @("isEnabled=$acEnabled", "reviewers=$($rev.Count)") -Remediation 'Pass -AdminConsentReviewerGroupIds <guid> with -Apply.'))
          }
          else {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'entra' -Title $c.title -Status 'Drift' -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details 'Admin consent workflow is not fully enabled.' -Findings @("isEnabled=$acEnabled", "reviewers=$($rev.Count)") -Remediation 'Run with -Apply -AdminConsentReviewerGroupIds to enable workflow.'))
          }
        }

        'ENTRA-11' {
          $p = & $safeGraphGet '/v1.0/policies/authenticationMethodsPolicy'
          if (-not $p.Ok) {
            $st = if ($p.Blocked) { 'BlockedPermission' } else { 'Unknown' }
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'entra' -Title $c.title -Status $st -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details $p.Error -Findings @($p.Error)))
            continue
          }
          $stateCache.authMethodsPolicy = $p.Data
          $mig = [string](Get-PropValue $p.Data 'policyMigrationState' '')
          $configs = @(Get-PropValue $p.Data 'authenticationMethodConfigurations' @())
          $fList = [System.Collections.Generic.List[string]]::new()
          if ($mig -ne 'migrationComplete') { $fList.Add("policyMigrationState = '$mig' (expected 'migrationComplete'; audit/manual checklist only)") }
          foreach ($strong in @('MicrosoftAuthenticator', 'Fido2', 'TemporaryAccessPass')) {
            $cfg = $configs | Where-Object { $null -ne $_ -and (Get-PropValue $_ 'id' '') -eq $strong } | Select-Object -First 1
            if (-not $cfg -or (Get-PropValue $cfg 'state' '') -ne 'enabled') {
              $fList.Add("Strong method '$strong' is not enabled.")
            }
          }
          foreach ($weak in @('Sms', 'Voice')) {
            $cfg = $configs | Where-Object { $null -ne $_ -and (Get-PropValue $_ 'id' '') -eq $weak } | Select-Object -First 1
            if ($cfg -and (Get-PropValue $cfg 'state' '') -eq 'enabled') {
              $fList.Add("Weak method '$weak' is still enabled (audit/manual checklist only).")
            }
          }
          if ($fList.Count -eq 0) {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'entra' -Title $c.title -Status 'Compliant' -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details 'Authentication methods migrated; strong methods enabled and SMS/Voice disabled.'))
          }
          else {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'entra' -Title $c.title -Status 'Drift' -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details 'Authentication methods policy has migration or method posture gaps.' -Findings @($fList.ToArray()) -ManualSteps @('Complete Authentication Methods migration to migrationComplete and phase out SMS/Voice in Entra admin center.')))
          }
        }

        'ENTRA-12' {
          $p = & $safeGraphGet '/v1.0/policies/identitySecurityDefaultsEnforcementPolicy'
          if (-not $p.Ok) {
            $st = if ($p.Blocked) { 'BlockedPermission' } else { 'Unknown' }
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'entra' -Title $c.title -Status $st -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details $p.Error -Findings @($p.Error)))
            continue
          }
          $stateCache.securityDefaultsPolicy = $p.Data
          if ((Get-PropValue $p.Data 'isEnabled' $false) -eq $true) {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'entra' -Title $c.title -Status 'Drift' -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details 'Security Defaults is enabled (audit-only; CA replacement requires manual cutover).' -Findings @('identitySecurityDefaultsEnforcementPolicy.isEnabled = true') -ManualSteps @('After validating and enforcing Conditional Access policies, disable Security Defaults manually in Entra Properties.')))
          }
          else {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'entra' -Title $c.title -Status 'Compliant' -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details 'Security Defaults is disabled (Conditional Access posture).'))
          }
        }

        'ENTRA-13' {
          $lic = Get-ControlLicenseGateStatus -Capabilities $Capabilities -RequiredKeys @('entraP1', 'entraP2', 'spb')
          if ($lic -ne 'Licensed') {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'entra' -Title $c.title -Status $lic -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details "Entra ID P1 license gate returned '$lic'."))
            continue
          }
          $p = & $safeGraphGet '/v1.0/identity/conditionalAccess/policies'
          if (-not $p.Ok) {
            $st = if ($p.Blocked) { 'BlockedPermission' } else { 'Unknown' }
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'entra' -Title $c.title -Status $st -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details $p.Error -Findings @($p.Error)))
            continue
          }
          $stateCache.caPolicies = @($p.Data | Where-Object { $null -ne $_ })
          foreach ($pol in $stateCache.caPolicies) {
            $polDn = [string](Get-PropValue $pol 'displayName' '')
            if ($polDn -and -not $polDn.StartsWith($script:HardeningStamp)) { $extraTerms.Add($polDn) }
          }
          $missing = [System.Collections.Generic.List[string]]::new()
          $enabledCount = 0
          foreach ($tpl in $Baselines.CaTemplates) {
            $dn = [string]$tpl.Template.displayName
            $match = $stateCache.caPolicies | Where-Object { (Get-PropValue $_ 'displayName' '') -eq $dn } | Select-Object -First 1
            $matchState = if ($match) { [string](Get-PropValue $match 'state' '') } else { '' }
            if (-not $match) {
              $missing.Add("Missing CA template '$dn'")
            }
            elseif ($matchState -eq 'enabled') {
              $enabledCount++
            }
            elseif ($matchState -ne 'enabledForReportingButNotEnforced') {
              $missing.Add("CA policy '$dn' is in state '$matchState'")
            }
          }
          $warnList = [System.Collections.Generic.List[string]]::new()
          if ($BreakGlassUserIds.Count -eq 0 -and -not $BreakGlassGroupId) {
            $warnList.Add('ENTRA-13 apply requires >= 2 cloud-only break-glass Global Administrators (-BreakGlassUserIds or -BreakGlassGroupId).')
          }
          if (-not $NoEntraKerberosShares -and $ExcludedAvdKerberosAppIds.Count -eq 0) {
            $warnList.Add('ENTRA-13 apply requires -ExcludedAvdKerberosAppIds or -NoEntraKerberosShares.')
          }
          if ($missing.Count -eq 0) {
            $st = if ($enabledCount -gt 0) { 'Stronger' } else { 'Compliant' }
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'entra' -Title $c.title -Status $st -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details "All 5 [avd-ops-hardening] Conditional Access policies present ($enabledCount enabled)." -Warnings @($warnList.ToArray())))
          }
          else {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'entra' -Title $c.title -Status 'Drift' -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details 'Conditional Access hardening baseline is incomplete.' -Findings @($missing.ToArray()) -Remediation 'Run with -Apply plus break-glass and Kerberos exclusions to deploy report-only policies.' -Warnings @($warnList.ToArray())))
          }
        }

        'ENTRA-14' {
          $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'entra' -Title $c.title -Status 'ManualPortalOnly' -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details 'ENTRA-13 reportOnly CA session controls do not supersede the portal KMSI setting.' -ManualSteps @('Entra admin center -> User settings -> Set "Show option to remain signed in" (KMSI) to No.')))
        }

        'ENTRA-15' {
          if ($Cloud -eq 'usgov') {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'entra' -Title $c.title -Status 'NotApplicable' -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details 'LinkedIn account connections are NotApplicable in US Government cloud.'))
          }
          else {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'entra' -Title $c.title -Status 'ManualPortalOnly' -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details 'Verify LinkedIn account connections is set to Off in Entra user settings.' -ManualSteps @('Entra admin center -> User settings -> Set "LinkedIn account connections" to No.')))
          }
        }

        'ENTRA-16' {
          $roleProbe = if ($null -ne $stateCache.directoryRoles) { [pscustomobject]@{ Ok = $true; Data = $stateCache.directoryRoles; Blocked = $false; Error = '' } } else { & $safeGraphGet '/v1.0/directoryRoles' }
          if (-not $roleProbe.Ok) {
            $st = if ($roleProbe.Blocked) { 'BlockedPermission' } else { 'Unknown' }
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'entra' -Title $c.title -Status $st -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details $roleProbe.Error -Findings @($roleProbe.Error)))
            continue
          }
          $gaRole = @($roleProbe.Data | Where-Object { $null -ne $_ }) | Where-Object { (Get-PropValue $_ 'roleTemplateId' '') -eq '62e90394-69f5-4237-9190-012177145e10' } | Select-Object -First 1
          $activeHumans = [System.Collections.Generic.HashSet[string]]::new()
          $nonHumanCount = 0
          $groupDerivedCount = 0
          if ($gaRole) {
            $gaMembers = if ($gaRole.PSObject.Properties['members'] -and $gaRole.members) { @($gaRole.members) } else {
              $mp = & $safeGraphGet "/v1.0/directoryRoles/$($gaRole.id)/members?`$select=id"
              if ($mp.Ok) { @($mp.Data) } else { @() }
            }
            foreach ($gm in $gaMembers) {
              $otype = [string](Get-PropValue $gm '@odata.type' '#microsoft.graph.user')
              if ($otype -eq '#microsoft.graph.group') { $groupDerivedCount++ }
              elseif ($otype -eq '#microsoft.graph.servicePrincipal') { $nonHumanCount++ }
              elseif ($gm.id) { $null = $activeHumans.Add([string]$gm.id) }
            }
          }
          $eligibleCount = 0
          $pimNote = 'PIM schedule check skipped (requires Entra ID P2 or Entra ID Governance).'
          if ($Capabilities.entraP2 -eq $true) {
            $eligProbe = & $safeGraphGet "/v1.0/roleManagement/directory/roleEligibilitySchedules?`$filter=roleDefinitionId eq '62e90394-69f5-4237-9190-012177145e10'"
            if ($eligProbe.Ok) {
              $eligibleCount = @($eligProbe.Data).Count
              $pimNote = "PIM eligible Global Admin schedules: $eligibleCount."
            }
          }
          $fList = [System.Collections.Generic.List[string]]::new()
          if ($activeHumans.Count -gt 5) { $fList.Add("Active human Global Administrators ($($activeHumans.Count)) exceeds max 5.") }
          if (($activeHumans.Count + $eligibleCount) -lt 2) { $fList.Add("Total Global Administrators ($($activeHumans.Count + $eligibleCount)) is below minimum 2.") }
          if ($nonHumanCount -gt 0) { $fList.Add("Detected $nonHumanCount nonhuman service principal Global Administrator assignment(s).") }
          if ($groupDerivedCount -gt 0) { $fList.Add("Detected $groupDerivedCount group-derived Global Administrator assignment(s).") }
          $detail = "Active human GAs: $($activeHumans.Count), Eligible: $eligibleCount, Group-derived: $groupDerivedCount, Nonhuman: $nonHumanCount. $pimNote"
          $st = if ($fList.Count -eq 0) { 'Compliant' } else { 'Drift' }
          $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'entra' -Title $c.title -Status $st -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details $detail -Findings @($fList.ToArray())))
        }
      }
    }
  }

  # -------------------------------------------------------------------
  # INTUNE & WINDOWS 365 DOMAIN
  # -------------------------------------------------------------------
  if ('intune' -in $Domains) {
    foreach ($c in @($Baselines.Intune.controls)) {
      $cid = [string]$c.controlId
      if (-not (& $wantControl $cid)) { continue }
      $scopes = @($c.delegatedScopes.read)

      $reqKeys = if ($cid -eq 'INTUNE-06') { @('win365') } else { @('intune', 'spb') }
      $lic = Get-ControlLicenseGateStatus -Capabilities $Capabilities -RequiredKeys $reqKeys
      if ($lic -ne 'Licensed') {
        $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'intune' -Title $c.title -Status $lic -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details "License gate returned '$lic'."))
        continue
      }

      switch ($cid) {
        'INTUNE-01' {
          $sProbe = & $safeGraphGet '/v1.0/deviceManagement/settings'
          if (-not $sProbe.Ok) {
            $st = if ($sProbe.Blocked) { 'BlockedPermission' } else { 'Unknown' }
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'intune' -Title $c.title -Status $st -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details $sProbe.Error -Findings @($sProbe.Error)))
            continue
          }
          $stateCache.intuneSettings = $sProbe.Data
          $dProbe = & $safeGraphGet '/v1.0/deviceManagement/managedDevices?$select=id,complianceState,lastSyncDateTime'
          if (-not $dProbe.Ok) {
            $stateCache.managedDevicesBlocked = $true
            $st = if ($dProbe.Blocked) { 'BlockedPermission' } else { 'Unknown' }
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'intune' -Title $c.title -Status $st -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details "Managed devices probe failed (403 is never treated as 0 devices): $($dProbe.Error)" -Findings @($dProbe.Error)))
            continue
          }
          $stateCache.managedDevices = @($dProbe.Data | Where-Object { $null -ne $_ })
          $sbd = Get-PropValue $sProbe.Data 'secureByDefault' $false
          $uncovered = @($stateCache.managedDevices | Where-Object { (Get-PropValue $_ 'complianceState' '') -notin @('compliant', 'inGracePeriod') }).Count
          $fList = [System.Collections.Generic.List[string]]::new()
          if ($sbd -ne $true) { $fList.Add("secureByDefault = $sbd (expected true).") }
          if ($uncovered -gt 0) { $fList.Add("$uncovered managed device(s) are not compliant or in grace period.") }
          if ($sbd -eq $true) {
            $intuneWarns = if ($uncovered -gt 0) { @("$uncovered uncovered devices observed.") } else { @() }
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'intune' -Title $c.title -Status 'Compliant' -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details 'Intune secureByDefault is true.' -Warnings $intuneWarns))
          }
          else {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'intune' -Title $c.title -Status 'Drift' -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details 'Intune secureByDefault is disabled.' -Findings @($fList.ToArray()) -Remediation 'Run with -Apply -IncludeDisruptiveChanges once all devices are covered (or pass -AllowUncoveredDevicesOverride).'))
          }
        }

        'INTUNE-02' {
          $v1Probe = & $safeGraphGet '/v1.0/deviceManagement/deviceEnrollmentConfigurations'
          $betaProbe = & $safeGraphGet '/beta/deviceManagement/deviceEnrollmentConfigurations'
          if (-not $v1Probe.Ok -or -not $betaProbe.Ok) {
            $err = if (-not $v1Probe.Ok) { $v1Probe } else { $betaProbe }
            $st = if ($err.Blocked) { 'BlockedPermission' } else { 'Unknown' }
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'intune' -Title $c.title -Status $st -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details $err.Error -Findings @($err.Error)))
            continue
          }
          $stateCache.enrollmentConfigsV1 = @($v1Probe.Data | Where-Object { $null -ne $_ })
          $stateCache.enrollmentConfigsBeta = @($betaProbe.Data | Where-Object { $null -ne $_ })
          $expectedLimit = if ($Posture -eq 'itar-cui') { 3 } else { 5 }
          $limitCandidates = @($stateCache.enrollmentConfigsV1 | Where-Object { (Get-PropValue $_ '@odata.type' '') -eq '#microsoft.graph.deviceEnrollmentLimitConfiguration' })
          $limitCfg = @($limitCandidates | Where-Object { -not (Test-IsDefaultEnrollmentConfig -Id (Get-PropValue $_ 'id' '') -ConfigurationType (Get-PropValue $_ 'deviceEnrollmentConfigurationType' '')) } | Sort-Object { [int](Get-PropValue $_ 'priority' 0) } | Select-Object -First 1)
          if ($limitCfg.Count -eq 0) {
            $limitCfg = @($limitCandidates | Sort-Object { [int](Get-PropValue $_ 'priority' 0) } | Select-Object -First 1)
          }
          $limitCfg = $limitCfg | Select-Object -First 1

          $singlePlatCandidates = @($stateCache.enrollmentConfigsBeta | Where-Object { (Get-PropValue $_ '@odata.type' '') -eq '#microsoft.graph.deviceEnrollmentPlatformRestrictionConfiguration' })
          $legacyPlatCandidates = @($stateCache.enrollmentConfigsBeta | Where-Object { (Get-PropValue $_ '@odata.type' '') -eq '#microsoft.graph.deviceEnrollmentPlatformRestrictionsConfiguration' })
          $platCfg = @($legacyPlatCandidates | Where-Object { -not (Test-IsDefaultEnrollmentConfig -Id (Get-PropValue $_ 'id' '') -ConfigurationType (Get-PropValue $_ 'deviceEnrollmentConfigurationType' '')) } | Sort-Object { [int](Get-PropValue $_ 'priority' 0) } | Select-Object -First 1)
          if ($platCfg.Count -eq 0) {
            $platCfg = @($legacyPlatCandidates | Sort-Object { [int](Get-PropValue $_ 'priority' 0) } | Select-Object -First 1)
          }
          $platCfg = $platCfg | Select-Object -First 1

          $fList = [System.Collections.Generic.List[string]]::new()
          $stronger = $false
          if (-not $limitCfg) {
            $fList.Add('No deviceEnrollmentLimitConfiguration found.')
          }
          elseif ([int](Get-PropValue $limitCfg 'limit' 99) -gt $expectedLimit) {
            $fList.Add("Enrollment limit is $($limitCfg.limit) (expected <= $expectedLimit).")
          }
          elseif ([int](Get-PropValue $limitCfg 'limit' 99) -lt $expectedLimit) {
            $stronger = $true
          }

          $baselinePlatPolicies = @(Get-PropValue $Baselines.IntuneProfiles.enrollmentPlatformRestrictions 'policies' @())
          $winSingle = @($singlePlatCandidates | Where-Object { (Get-PropValue $_ 'platformType' '') -eq 'windows' -and -not (Test-IsDefaultEnrollmentConfig -Id (Get-PropValue $_ 'id' '') -ConfigurationType (Get-PropValue $_ 'deviceEnrollmentConfigurationType' '')) } | Sort-Object { [int](Get-PropValue $_ 'priority' 0) } | Select-Object -First 1) | Select-Object -First 1
          if ($winSingle) {
            $winSingleRest = Get-PropValue $winSingle 'platformRestriction' $null
            $winPlatBlocked = (Get-PropValue $winSingleRest 'platformBlocked' $false) -eq $true
            $winPersonalBlocked = (Get-PropValue $winSingleRest 'personalDeviceEnrollmentBlocked' $false) -eq $true
            if (-not $winPlatBlocked -and -not $winPersonalBlocked) {
              $fList.Add("Per-platform enrollment restriction for 'windows' does not block personal device enrollment.")
            }
            foreach ($bp in $baselinePlatPolicies) {
              $pt = [string](Get-PropValue $bp 'platformType' '')
              if (-not $pt -or $pt -eq 'windows') { continue }
              $livePlat = @($singlePlatCandidates | Where-Object { (Get-PropValue $_ 'platformType' '') -eq $pt -and -not (Test-IsDefaultEnrollmentConfig -Id (Get-PropValue $_ 'id' '') -ConfigurationType (Get-PropValue $_ 'deviceEnrollmentConfigurationType' '')) } | Sort-Object { [int](Get-PropValue $_ 'priority' 0) } | Select-Object -First 1) | Select-Object -First 1
              if (-not $livePlat) {
                $livePlat = @($singlePlatCandidates | Where-Object { (Get-PropValue $_ 'platformType' '') -eq $pt } | Sort-Object { [int](Get-PropValue $_ 'priority' 0) } | Select-Object -First 1) | Select-Object -First 1
              }
              $wantRest = Get-PropValue $bp 'platformRestriction' $null
              $wantPlatBlocked = (Get-PropValue $wantRest 'platformBlocked' $false) -eq $true
              $wantPersonalBlocked = (Get-PropValue $wantRest 'personalDeviceEnrollmentBlocked' $false) -eq $true
              $liveRest = Get-PropValue $livePlat 'platformRestriction' $null
              $livePlatBlocked = (Get-PropValue $liveRest 'platformBlocked' $false) -eq $true
              $livePersonalBlocked = (Get-PropValue $liveRest 'personalDeviceEnrollmentBlocked' $false) -eq $true
              $okPlat = (-not $wantPlatBlocked) -or $livePlatBlocked
              $okPersonal = (-not $wantPersonalBlocked) -or $livePlatBlocked -or $livePersonalBlocked
              if (-not $livePlat -or -not $okPlat -or -not $okPersonal) {
                $fList.Add("Per-platform enrollment restriction for '$pt' is missing or does not enforce baseline.")
              }
            }
          }
          else {
            $winHomeRest = Get-PropValue $platCfg 'windowsHomeSkuRestriction' $null
            $winRest = Get-PropValue $platCfg 'windowsRestriction' $null
            if (-not $platCfg -or (Get-PropValue $winHomeRest 'platformBlocked' $false) -ne $true -or (Get-PropValue $winRest 'personalDeviceEnrollmentBlocked' $false) -ne $true) {
              $fList.Add('Windows Home SKU block or Windows personal enrollment restriction is not enforced.')
            }
          }
          if ($fList.Count -eq 0) {
            $st = if ($stronger) { 'Stronger' } else { 'Compliant' }
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'intune' -Title $c.title -Status $st -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details 'Enrollment limit and platform restrictions meet baseline.'))
          }
          else {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'intune' -Title $c.title -Status 'Drift' -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details 'Enrollment restrictions drifted from baseline.' -Findings @($fList.ToArray()) -Remediation 'Run with -Apply -IncludeDisruptiveChanges (snapshots priority order and assignments before updating).'))
          }
        }

        'INTUNE-03' {
          $fProbe = & $safeGraphGet '/beta/deviceManagement/assignmentFilters'
          if (-not $fProbe.Ok) {
            $st = if ($fProbe.Blocked) { 'BlockedPermission' } else { 'Unknown' }
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'intune' -Title $c.title -Status $st -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details $fProbe.Error -Findings @($fProbe.Error)))
            continue
          }
          $stateCache.assignmentFilters = @($fProbe.Data | Where-Object { $null -ne $_ })
          $missing = [System.Collections.Generic.List[string]]::new()
          foreach ($fp in $Baselines.IntuneProfiles.filters) {
            $dn = [string]$fp.Profile.displayName
            $hit = $stateCache.assignmentFilters | Where-Object { (Get-PropValue $_ 'displayName' '') -in @($dn, ($dn -replace '^\[avd-ops\]', $script:HardeningStamp)) } | Select-Object -First 1
            if (-not $hit) { $missing.Add("Missing assignment filter '$dn'") }
          }
          if ($missing.Count -eq 0) {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'intune' -Title $c.title -Status 'Compliant' -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details 'All VDI and Cloud PC assignment filters are present.'))
          }
          else {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'intune' -Title $c.title -Status 'Drift' -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details 'One or more assignment filters are missing.' -Findings @($missing.ToArray()) -Remediation 'Run with -Apply to create unassigned assignment filters.'))
          }
        }

        'INTUNE-04' {
          $cpProbe = & $safeGraphGet '/beta/deviceManagement/configurationPolicies'
          $inProbe = & $safeGraphGet '/beta/deviceManagement/intents'
          if (-not $cpProbe.Ok) {
            $st = if ($cpProbe.Blocked) { 'BlockedPermission' } else { 'Unknown' }
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'intune' -Title $c.title -Status $st -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details $cpProbe.Error -Findings @($cpProbe.Error)))
            continue
          }
          $pols = @($cpProbe.Data | Where-Object { $null -ne $_ })
          $intents = if ($inProbe.Ok) { @($inProbe.Data | Where-Object { $null -ne $_ }) } else { @() }
          foreach ($p in $pols) { $pn = Get-PropValue $p 'name' ''; if ($pn) { $extraTerms.Add([string]$pn) } }
          $missing = [System.Collections.Generic.List[string]]::new()
          foreach ($sc in $Baselines.IntuneProfiles.settingsCatalog) {
            $isItarOnly = ($sc.RelativePath -like '*itar-cui*')
            if ($isItarOnly -and $Posture -ne 'itar-cui') { continue }
            $nm = [string]$sc.Profile.name
            $hit = $pols | Where-Object { (Get-PropValue $_ 'name' '') -eq $nm -or ((Get-PropValue $_ 'templateReference' $null) -and (Get-PropValue $_.templateReference 'templateDisplayName' '') -eq $nm) } | Select-Object -First 1
            if (-not $hit) {
              $hitIntent = $intents | Where-Object { (Get-PropValue $_ 'displayName' '') -eq $nm } | Select-Object -First 1
              if (-not $hitIntent) { $missing.Add("Missing Settings Catalog baseline '$nm'") }
            }
          }
          if ($missing.Count -eq 0) {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'intune' -Title $c.title -Status 'Compliant' -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details "Settings Catalog baselines verified ($($pols.Count) policies, $($intents.Count) intents)."))
          }
          else {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'intune' -Title $c.title -Status 'Drift' -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details 'Settings Catalog baseline coverage gaps detected (audit-only).' -Findings @($missing.ToArray())))
          }
        }

        'INTUNE-05' {
          $compProbe = & $safeGraphGet '/v1.0/deviceManagement/deviceCompliancePolicies'
          if (-not $compProbe.Ok) {
            $st = if ($compProbe.Blocked) { 'BlockedPermission' } else { 'Unknown' }
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'intune' -Title $c.title -Status $st -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details $compProbe.Error -Findings @($compProbe.Error)))
            continue
          }
          $stateCache.compliancePolicies = @($compProbe.Data | Where-Object { $null -ne $_ })
          $baseName = [string]$Baselines.IntuneProfiles.compliance.displayName
          $stampedName = $baseName -replace '^\[avd-ops\]', $script:HardeningStamp
          $hit = $stateCache.compliancePolicies | Where-Object { (Get-PropValue $_ 'displayName' '') -in @($baseName, $stampedName) } | Select-Object -First 1
          if ($hit) {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'intune' -Title $c.title -Status 'Compliant' -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details "Compliance policy '$($hit.displayName)' is present."))
          }
          else {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'intune' -Title $c.title -Status 'Drift' -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details 'AVD session host compliance policy baseline is absent.' -Findings @("Missing compliance policy '$stampedName'") -Remediation 'Run with -Apply to create unassigned compliance policy.'))
          }
        }

        'INTUNE-06' {
          $ppProbe = & $safeGraphGet '/v1.0/deviceManagement/virtualEndpoint/provisioningPolicies'
          $usProbe = & $safeGraphGet '/v1.0/deviceManagement/virtualEndpoint/userSettings'
          $opProbe = & $safeGraphGet '/v1.0/deviceManagement/virtualEndpoint/onPremisesConnections'
          if (-not $ppProbe.Ok -or -not $usProbe.Ok) {
            $err = if (-not $ppProbe.Ok) { $ppProbe } else { $usProbe }
            $st = if ($err.Blocked) { 'BlockedPermission' } else { 'Unknown' }
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'intune' -Title $c.title -Status $st -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details $err.Error -Findings @($err.Error)))
            continue
          }
          $stateCache.win365Provisioning = @($ppProbe.Data | Where-Object { $null -ne $_ })
          $stateCache.win365UserSettings = @($usProbe.Data | Where-Object { $null -ne $_ })
          $fList = [System.Collections.Generic.List[string]]::new()
          foreach ($pp in $stateCache.win365Provisioning) {
            $ppId = [string](Get-PropValue $pp 'id' '')
            $ppSso = Get-PropValue $pp 'enableSingleSignOn' $false
            if ($ppSso -ne $true) { $fList.Add("Provisioning policy '$ppId' has enableSingleSignOn=$ppSso.") }
          }
          foreach ($us in $stateCache.win365UserSettings) {
            $usId = [string](Get-PropValue $us 'id' '')
            $usLocal = Get-PropValue $us 'localAdminEnabled' $true
            if ($usLocal -ne $false) { $fList.Add("User setting '$usId' has localAdminEnabled=$usLocal.") }
            $rps = Get-PropValue $us 'restorePointSetting' $null
            $freq = [string](Get-PropValue $rps 'frequencyType' '')
            if ($freq -notin @('default', 'fourHours', 'sixHours', 'twelveHours')) {
              $fList.Add("User setting '$usId' has invalid restorePointSetting.frequencyType '$freq'.")
            }
          }
          $onPremCount = if ($opProbe.Ok) { @($opProbe.Data).Count } else { 0 }
          if ($fList.Count -eq 0) {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'intune' -Title $c.title -Status 'Compliant' -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details "Checked $($stateCache.win365Provisioning.Count) provisioning policies, $($stateCache.win365UserSettings.Count) user settings, $onPremCount ANC(s)."))
          }
          else {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'intune' -Title $c.title -Status 'Drift' -Tier $c.tier -ApiVersion $c.apiVersion -RequiredScopes $scopes -Details 'Windows 365 posture drift detected.' -Findings @($fList.ToArray()) -Remediation 'Run with -Apply -IncludeDisruptiveChanges to patch Windows 365 settings.'))
          }
        }
      }
    }
  }

  # -------------------------------------------------------------------
  # MICROSOFT 365 DOMAIN
  # -------------------------------------------------------------------
  if ('m365' -in $Domains) {
    $needSp = @(@('M365-01', 'M365-02') | Where-Object { & $wantControl $_ })
    $spProbe = if ($needSp.Count -gt 0 -and (Get-ControlLicenseGateStatus -Capabilities $Capabilities -RequiredKeys @('sharePoint', 'spb')) -eq 'Licensed') {
      & $safeGraphGet '/v1.0/admin/sharepoint/settings'
    }
    else { $null }
    if ($spProbe -and $spProbe.Ok) { $stateCache.sharePointSettings = $spProbe.Data }

    foreach ($c in @($Baselines.M365.controls)) {
      $cid = [string]$c.controlId
      if (-not (& $wantControl $cid)) { continue }
      $scopes = @($c.delegatedScopesOrRoles.read)

      switch ($cid) {
        'M365-01' {
          $lic = Get-ControlLicenseGateStatus -Capabilities $Capabilities -RequiredKeys @('sharePoint', 'spb')
          if ($lic -ne 'Licensed') {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'm365' -Title $c.title -Status $lic -Tier $c.tier -ApiVersion 'v1.0' -RequiredScopes $scopes -Details "SharePoint license gate returned '$lic'."))
            continue
          }
          if (-not $spProbe.Ok) {
            $st = if ($spProbe.Blocked) { 'BlockedPermission' } else { 'Unknown' }
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'm365' -Title $c.title -Status $st -Tier $c.tier -ApiVersion 'v1.0' -RequiredScopes $scopes -Details $spProbe.Error -Findings @($spProbe.Error)))
            continue
          }
          $sp = $spProbe.Data
          $fList = [System.Collections.Generic.List[string]]::new()
          $warns = [System.Collections.Generic.List[string]]::new()
          $expSharing = if ($Posture -eq 'itar-cui') { 'disabled' } else { 'existingExternalUserSharingOnly' }
          $curSharing = [string](Get-PropValue $sp 'sharingCapability' '')
          $isStronger = (Get-SharePointSharingRank $curSharing) -gt (Get-SharePointSharingRank $expSharing)
          if ((Get-SharePointSharingRank $curSharing) -lt (Get-SharePointSharingRank $expSharing)) {
            $fList.Add("sharingCapability = '$curSharing' (expected '$expSharing' or stricter)")
          }
          $reqMatch = Get-PropValue $sp 'isRequireAcceptingUserToMatchInvitedUserEnabled' $null
          if ($null -eq $reqMatch) {
            $warns.Add("Microsoft Graph omitted 'isRequireAcceptingUserToMatchInvitedUserEnabled' from /v1.0/admin/sharepoint/settings (common when SharePoint Entra B2B integration supersedes legacy SharePoint OTP invite matching); verify guest invite behavior in Entra B2B / SharePoint admin center if required.")
          }
          elseif ($reqMatch -ne $true) {
            $fList.Add('isRequireAcceptingUserToMatchInvitedUserEnabled != true (TierA)')
          }
          $exts = @(Get-PropValue $sp 'excludedFileExtensionsForSyncApp' @() | ForEach-Object { ([string]$_).TrimStart('.').ToLowerInvariant() })
          if (('pst' -notin $exts) -or ('ost' -notin $exts)) { $fList.Add('excludedFileExtensionsForSyncApp missing pst/ost (TierA)') }
          if ((Get-PropValue $sp 'isResharingByExternalUsersEnabled') -ne $false) { $fList.Add('isResharingByExternalUsersEnabled != false (TierB)') }
          if ((Get-PropValue $sp 'isUnmanagedSyncAppForTenantRestricted') -ne $true) { $fList.Add('isUnmanagedSyncAppForTenantRestricted != true (TierB)') }
          if ((Get-PropValue $sp 'isFileActivityNotificationEnabled') -ne $true) { $fList.Add('isFileActivityNotificationEnabled != true (TierB)') }

          if ($fList.Count -eq 0) {
            $st = if ($isStronger) { 'Stronger' } else { 'Compliant' }
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'm365' -Title $c.title -Status $st -Tier $c.tier -ApiVersion 'v1.0' -RequiredScopes $scopes -Details "SharePoint sharing ($curSharing) and sync exclusions meet baseline." -Warnings @($warns.ToArray())))
          }
          else {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'm365' -Title $c.title -Status 'Drift' -Tier $c.tier -ApiVersion 'v1.0' -RequiredScopes $scopes -Details 'SharePoint sharing/sync settings drifted.' -Findings @($fList.ToArray()) -Warnings @($warns.ToArray()) -Remediation 'Use -Apply for Tier A flags and -Apply -IncludeDisruptiveChanges (with -AllowedDomainGuidsForSyncApp) for Tier B.'))
          }
        }

        'M365-02' {
          $lic = Get-ControlLicenseGateStatus -Capabilities $Capabilities -RequiredKeys @('sharePoint', 'spb')
          if ($lic -ne 'Licensed') {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'm365' -Title $c.title -Status $lic -Tier $c.tier -ApiVersion 'v1.0' -RequiredScopes $scopes -Details "SharePoint license gate returned '$lic'."))
            continue
          }
          if (-not $spProbe.Ok) {
            $st = if ($spProbe.Blocked) { 'BlockedPermission' } else { 'Unknown' }
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'm365' -Title $c.title -Status $st -Tier $c.tier -ApiVersion 'v1.0' -RequiredScopes $scopes -Details $spProbe.Error -Findings @($spProbe.Error)))
            continue
          }
          $sp = $spProbe.Data
          $fList = [System.Collections.Generic.List[string]]::new()
          $expWarn = if ($Posture -eq 'itar-cui') { 900 } else { 2700 }
          $expOut = if ($Posture -eq 'itar-cui') { 1200 } else { 3600 }
          if ((Get-PropValue $sp 'isLegacyAuthProtocolsEnabled') -ne $false) { $fList.Add('isLegacyAuthProtocolsEnabled != false') }
          $idle = Get-PropValue $sp 'idleSessionSignOut' $null
          $stronger = $false
          $idleEnabled = Get-PropValue $idle 'isEnabled' $false
          if (-not $idle -or $idleEnabled -ne $true) {
            $fList.Add('idleSessionSignOut.isEnabled != true')
          }
          else {
            $warnSec = [int](Get-PropValue $idle 'warnAfterInSeconds' 999999)
            $outSec = [int](Get-PropValue $idle 'signOutAfterInSeconds' 999999)
            if ($warnSec -gt $expWarn) { $fList.Add("idleSessionSignOut.warnAfterInSeconds=$warnSec (> $expWarn)") }
            elseif ($warnSec -lt $expWarn) { $stronger = $true }
            if ($outSec -gt $expOut) { $fList.Add("idleSessionSignOut.signOutAfterInSeconds=$outSec (> $expOut)") }
            elseif ($outSec -lt $expOut) { $stronger = $true }
          }
          if ($fList.Count -eq 0) {
            $st = if ($stronger) { 'Stronger' } else { 'Compliant' }
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'm365' -Title $c.title -Status $st -Tier $c.tier -ApiVersion 'v1.0' -RequiredScopes $scopes -Details 'SharePoint legacy auth disabled and idle sign-out enforced.'))
          }
          else {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'm365' -Title $c.title -Status 'Drift' -Tier $c.tier -ApiVersion 'v1.0' -RequiredScopes $scopes -Details 'SharePoint legacy auth or idle sign-out drifted.' -Findings @($fList.ToArray()) -Remediation 'Run with -Apply -IncludeDisruptiveChanges.'))
          }
        }

        'M365-03' {
          $lic = Get-ControlLicenseGateStatus -Capabilities $Capabilities -RequiredKeys @('intune', 'm365AppsDesktop') -Mode 'all'
          if ($lic -ne 'Licensed') {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'm365' -Title $c.title -Status $lic -Tier $c.tier -ApiVersion 'beta' -RequiredScopes $scopes -Details "Requires BOTH Intune and desktop M365 Apps ($lic)."))
            continue
          }
          $cpProbe = & $safeGraphGet '/beta/deviceManagement/configurationPolicies'
          if (-not $cpProbe.Ok -and $cpProbe.Blocked) {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'm365' -Title $c.title -Status 'BlockedPermission' -Tier $c.tier -ApiVersion 'beta' -RequiredScopes $scopes -Details $cpProbe.Error -Findings @($cpProbe.Error)))
            continue
          }
          $polCount = if ($cpProbe.Ok) { @($cpProbe.Data).Count } else { 0 }
          if ($Cloud -eq 'usgov') {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'm365' -Title $c.title -Status 'Compliant' -Tier $c.tier -ApiVersion 'beta' -RequiredScopes $scopes -Details "Audit-only M365 Apps check: Settings Catalog policies=$polCount. /beta/admin/microsoft365Apps/installationOptions is Commercial-only; verify updateChannel manually in US Gov."))
            continue
          }
          $m365Opt = & $safeGraphGet '/beta/admin/microsoft365Apps/installationOptions'
          if (-not $m365Opt.Ok) {
            if ($m365Opt.Blocked) {
              $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'm365' -Title $c.title -Status 'BlockedPermission' -Tier $c.tier -ApiVersion 'beta' -RequiredScopes $scopes -Details $m365Opt.Error -Findings @($m365Opt.Error) -Remediation 'Grant OrgSettings-Microsoft365Install.Read.All (re-run scripts/ops/Initialize-AvdGraphApp.ps1 -Target ro if using avd-opsbot-ro).'))
            }
            else {
              $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'm365' -Title $c.title -Status 'Unknown' -Tier $c.tier -ApiVersion 'beta' -RequiredScopes $scopes -Details $m365Opt.Error -Findings @($m365Opt.Error)))
            }
            continue
          }
          $channel = [string](Get-PropValue $m365Opt.Data 'updateChannel' 'Unknown')
          $fList = [System.Collections.Generic.List[string]]::new()
          if ($channel -ne 'MonthlyEnterprise' -and $channel -ne 'monthlyEnterprise') {
            $fList.Add("M365 Apps updateChannel is '$channel' (baseline expects MonthlyEnterprise).")
          }
          $st = if ($fList.Count -eq 0) { 'Compliant' } else { 'Drift' }
          $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'm365' -Title $c.title -Status $st -Tier $c.tier -ApiVersion 'beta' -RequiredScopes $scopes -Details "Audit-only M365 Apps check: updateChannel='$channel', Settings Catalog policies=$polCount." -Findings @($fList.ToArray())))
        }

        'M365-04' {
          $lic = Get-ControlLicenseGateStatus -Capabilities $Capabilities -RequiredKeys @('exchange', 'spb')
          if ($lic -ne 'Licensed') {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'm365' -Title $c.title -Status $lic -Tier $c.tier -ApiVersion 'exo' -RequiredScopes $scopes -Details "Exchange license gate returned '$lic'."))
            continue
          }
          if (-not $IncludeExoChecks) {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'm365' -Title $c.title -Status 'Skipped' -Tier $c.tier -ApiVersion 'exo' -RequiredScopes $scopes -Details 'Pass -IncludeExoChecks to evaluate Exchange Online audit and modern auth.'))
            continue
          }
          try {
            $auditCfg = Invoke-TenantHardeningExo -Command 'Get-AdminAuditLogConfig' -Mode 'audit' -ExoInvoker $ExoInvoker
            $orgCfg = Invoke-TenantHardeningExo -Command 'Get-OrganizationConfig' -Mode 'audit' -ExoInvoker $ExoInvoker
            $stateCache.exoAuditConfig = $auditCfg
            $stateCache.exoOrgConfig = $orgCfg
            $fList = [System.Collections.Generic.List[string]]::new()
            $warns = [System.Collections.Generic.List[string]]::new()
            $ual = Get-PropValue $auditCfg 'UnifiedAuditLogIngestionEnabled' $false
            $oauth = Get-PropValue $orgCfg 'OAuth2ClientProfileEnabled' $false
            $dehyd = Get-PropValue $orgCfg 'IsDehydrated' $false
            if ($ual -ne $true) { $fList.Add('UnifiedAuditLogIngestionEnabled != true (TierA)') }
            if ($oauth -ne $true) { $fList.Add('OAuth2ClientProfileEnabled != true (TierB)') }
            if ($dehyd -eq $true) { $warns.Add('OrganizationConfig.IsDehydrated is true; run Enable-OrganizationCustomization manually before enabling Unified Audit Log.') }
            if ($Capabilities.auditPremium -ne $true) { $warns.Add('M365_ADVANCED_AUDITING (Audit Premium) is not enabled; standard 90/180-day retention applies.') }
            $st = if ($fList.Count -eq 0) { 'Compliant' } elseif ($dehyd -eq $true -and $ual -ne $true) { 'BlockedPrerequisite' } else { 'Drift' }
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'm365' -Title $c.title -Status $st -Tier $c.tier -ApiVersion 'exo' -RequiredScopes $scopes -Details "UnifiedAudit=$ual, OAuth2=$oauth, IsDehydrated=$dehyd." -Findings @($fList.ToArray()) -Warnings @($warns.ToArray())))
          }
          catch {
            $st = if ($_.Exception.Message -match 'BlockedDependency') { 'BlockedDependency' } else { 'Unknown' }
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'm365' -Title $c.title -Status $st -Tier $c.tier -ApiVersion 'exo' -RequiredScopes $scopes -Details $_.Exception.Message -Findings @($_.Exception.Message)))
          }
        }

        'M365-05' {
          $lic = Get-ControlLicenseGateStatus -Capabilities $Capabilities -RequiredKeys @('teams', 'spb')
          if ($lic -ne 'Licensed') {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'm365' -Title $c.title -Status $lic -Tier $c.tier -ApiVersion 'teams' -RequiredScopes $scopes -Details "Teams license gate returned '$lic'."))
            continue
          }
          if (-not $IncludeTeamsChecks) {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'm365' -Title $c.title -Status 'Skipped' -Tier $c.tier -ApiVersion 'teams' -RequiredScopes $scopes -Details 'Pass -IncludeTeamsChecks to evaluate Microsoft Teams federation and meeting policies.'))
            continue
          }
          try {
            $fed = Invoke-TenantHardeningTeams -Command 'Get-CsTenantFederationConfiguration' -Mode 'audit' -TeamsInvoker $TeamsInvoker
            $mtg = Invoke-TenantHardeningTeams -Command 'Get-CsTeamsMeetingPolicy' -Parameters @{ Identity = 'Global' } -Mode 'audit' -TeamsInvoker $TeamsInvoker
            $stateCache.teamsFederation = $fed
            $stateCache.teamsMeetingPolicy = $mtg
            $fList = [System.Collections.Generic.List[string]]::new()
            $stronger = $false
            if ((Get-PropValue $fed 'AllowTeamsConsumer' $true) -ne $false) { $fList.Add('AllowTeamsConsumer != false') }
            if ((Get-PropValue $fed 'AllowTeamsConsumerInbound' $true) -ne $false) { $fList.Add('AllowTeamsConsumerInbound != false') }
            $extTrial = [string](Get-PropValue $fed 'ExternalAccessWithTrialTenants' '')
            if ($extTrial -ne 'Blocked') { $fList.Add("ExternalAccessWithTrialTenants = '$extTrial' (expected Blocked)") }
            $anonJoin = Get-PropValue $mtg 'AllowAnonymousUsersToJoinMeeting' $true
            if ($Posture -eq 'itar-cui' -and $anonJoin -ne $false) { $fList.Add('AllowAnonymousUsersToJoinMeeting != false (itar-cui)') }
            elseif ($Posture -eq 'standard' -and $anonJoin -eq $false) { $stronger = $true }
            if ((Get-PropValue $mtg 'AllowExternalParticipantGiveRequestControl' $true) -ne $false) { $fList.Add('AllowExternalParticipantGiveRequestControl != false') }
            if ($fList.Count -eq 0) {
              $st = if ($stronger) { 'Stronger' } else { 'Compliant' }
              $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'm365' -Title $c.title -Status $st -Tier $c.tier -ApiVersion 'teams' -RequiredScopes $scopes -Details 'Teams federation and meeting controls meet baseline.'))
            }
            else {
              $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'm365' -Title $c.title -Status 'Drift' -Tier $c.tier -ApiVersion 'teams' -RequiredScopes $scopes -Details 'Teams federation or meeting policy drifted.' -Findings @($fList.ToArray()) -Remediation 'Run with -Apply -IncludeDisruptiveChanges -IncludeTeamsChecks.'))
            }
          }
          catch {
            $st = if ($_.Exception.Message -match 'BlockedDependency') { 'BlockedDependency' } else { 'Unknown' }
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'm365' -Title $c.title -Status $st -Tier $c.tier -ApiVersion 'teams' -RequiredScopes $scopes -Details $_.Exception.Message -Findings @($_.Exception.Message)))
          }
        }

        'M365-06' {
          $lic = Get-ControlLicenseGateStatus -Capabilities $Capabilities -RequiredKeys @('exchange', 'spb')
          if ($lic -ne 'Licensed') {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'm365' -Title $c.title -Status $lic -Tier $c.tier -ApiVersion 'exo' -RequiredScopes $scopes -Details "Exchange license gate returned '$lic'."))
            continue
          }
          if (-not $IncludeExoChecks) {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'm365' -Title $c.title -Status 'Skipped' -Tier $c.tier -ApiVersion 'exo' -RequiredScopes $scopes -Details 'Pass -IncludeExoChecks to evaluate Exchange SMTP AUTH, RemoteDomain, and Outbound Spam controls.'))
            continue
          }
          try {
            $tr = Invoke-TenantHardeningExo -Command 'Get-TransportConfig' -Mode 'audit' -ExoInvoker $ExoInvoker
            $rds = @(Invoke-TenantHardeningExo -Command 'Get-RemoteDomain' -Mode 'audit' -ExoInvoker $ExoInvoker)
            $osps = @(Invoke-TenantHardeningExo -Command 'Get-HostedOutboundSpamFilterPolicy' -Mode 'audit' -ExoInvoker $ExoInvoker)
            $stateCache.exoTransportConfig = $tr
            $stateCache.exoRemoteDomains = $rds
            $stateCache.exoOutboundSpam = $osps
            $fList = [System.Collections.Generic.List[string]]::new()
            if ((Get-PropValue $tr 'SmtpClientAuthenticationDisabled' $false) -ne $true) { $fList.Add('SmtpClientAuthenticationDisabled != true') }
            foreach ($rd in @($rds | Where-Object { $null -ne $_ })) {
              if ((Get-PropValue $rd 'AutoForwardEnabled' $false) -eq $true) { $fList.Add("RemoteDomain '$(Get-PropValue $rd 'Name' '')' has AutoForwardEnabled = true") }
            }
            foreach ($osp in @($osps | Where-Object { $null -ne $_ })) {
              $afm = [string](Get-PropValue $osp 'AutoForwardingMode' '')
              if ((Test-IsPresetSecurityPolicy $osp) -and $afm -eq 'Off') { continue }
              if ($afm -ne 'Off') { $fList.Add("HostedOutboundSpamFilterPolicy '$(Get-PropValue $osp 'Name' '')' has AutoForwardingMode = '$afm'") }
            }
            if ($fList.Count -eq 0) {
              $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'm365' -Title $c.title -Status 'Compliant' -Tier $c.tier -ApiVersion 'exo' -RequiredScopes $scopes -Details 'SMTP AUTH disabled and external auto-forwarding blocked across all RemoteDomains and Outbound Spam policies.'))
            }
            else {
              $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'm365' -Title $c.title -Status 'Drift' -Tier $c.tier -ApiVersion 'exo' -RequiredScopes $scopes -Details 'Exchange transport or outbound forwarding drift detected.' -Findings @($fList.ToArray()) -Remediation 'Run with -Apply -IncludeDisruptiveChanges -IncludeExoChecks.'))
            }
          }
          catch {
            $st = if ($_.Exception.Message -match 'BlockedDependency') { 'BlockedDependency' } else { 'Unknown' }
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'm365' -Title $c.title -Status $st -Tier $c.tier -ApiVersion 'exo' -RequiredScopes $scopes -Details $_.Exception.Message -Findings @($_.Exception.Message)))
          }
        }

        'M365-07' {
          if (-not $IncludeDnsChecks -and -not $IncludeExoChecks) {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'm365' -Title $c.title -Status 'Skipped' -Tier $c.tier -ApiVersion 'mixed' -RequiredScopes $scopes -Details 'Pass -IncludeDnsChecks and/or -IncludeExoChecks to evaluate SPF/DKIM/DMARC and Anti-Phish.'))
            continue
          }
          $fList = [System.Collections.Generic.List[string]]::new()
          $warns = [System.Collections.Generic.List[string]]::new()
          $statusOverride = $null
          $spfInclude = $Preflight.CloudConfig.M365.SpfInclude

          if ($IncludeDnsChecks) {
            $domainsList = [System.Collections.Generic.List[string]]::new()
            $domProbe = & $safeGraphGet '/v1.0/domains?$select=id,isVerified'
            if ($domProbe.Ok) {
              foreach ($dm in @($domProbe.Data | Where-Object { $null -ne $_ -and (Get-PropValue $_ 'isVerified' $false) -eq $true })) {
                $dmId = [string](Get-PropValue $dm 'id' '')
                if ($dmId -and $dmId -notmatch '\.onmicrosoft\.(?:com|us)$') { $domainsList.Add($dmId) }
              }
            }
            else {
              $orgProbe = & $safeGraphGet '/v1.0/organization?$select=verifiedDomains'
              if ($orgProbe.Ok) {
                foreach ($o in @($orgProbe.Data | Where-Object { $null -ne $_ })) {
                  foreach ($vd in @(Get-PropValue $o 'verifiedDomains' @() | Where-Object { $null -ne $_ })) {
                    $vdName = [string](Get-PropValue $vd 'name' '')
                    if ($vdName -and $vdName -notmatch '\.onmicrosoft\.(?:com|us)$') { $domainsList.Add($vdName) }
                  }
                }
              }
            }
            if ($domainsList.Count -eq 0 -and $IncludeExoChecks) {
              try {
                foreach ($ad in @(Invoke-TenantHardeningExo -Command 'Get-AcceptedDomain' -Mode 'audit' -ExoInvoker $ExoInvoker | Where-Object { $null -ne $_ })) {
                  $adName = [string](Get-PropValue $ad 'DomainName' '')
                  if ($adName -and $adName -notmatch '\.onmicrosoft\.(?:com|us)$') { $domainsList.Add($adName) }
                }
              }
              catch { $warns.Add("Get-AcceptedDomain domain discovery fallback failed: $($_.Exception.Message)") }
            }
            foreach ($domName in @($domainsList | Select-Object -Unique)) {
              try {
                $spfTxt = @(Invoke-TenantHardeningDns -Name $domName -RecordType 'TXT' -DnsInvoker $DnsInvoker)
                if (-not ($spfTxt | Where-Object { $_ -match 'v=spf1' -and $_ -match [regex]::Escape($spfInclude) })) {
                  $fList.Add("Domain '$domName' missing SPF include:$spfInclude.")
                }
                $dmarcTxt = @(Invoke-TenantHardeningDns -Name "_dmarc.$domName" -RecordType 'TXT' -DnsInvoker $DnsInvoker)
                if (-not ($dmarcTxt | Where-Object { $_ -match 'v=DMARC1' -and $_ -match 'p=(quarantine|reject)' })) {
                  $fList.Add("Domain '$domName' missing DMARC p=quarantine or p=reject.")
                }
                $s1Cname = @(Invoke-TenantHardeningDns -Name "selector1._domainkey.$domName" -RecordType 'CNAME' -DnsInvoker $DnsInvoker)
                $s2Cname = @(Invoke-TenantHardeningDns -Name "selector2._domainkey.$domName" -RecordType 'CNAME' -DnsInvoker $DnsInvoker)
                $c1Ok = @($s1Cname | Where-Object { $_ -match '^[A-Za-z0-9._-]+\.[A-Za-z]{2,}\.?$' }).Count -gt 0
                $c2Ok = @($s2Cname | Where-Object { $_ -match '^[A-Za-z0-9._-]+\.[A-Za-z]{2,}\.?$' }).Count -gt 0
                $stateCache.verifiedDkimDomains[$domName.ToLowerInvariant()] = ($c1Ok -and $c2Ok)
                if (-not ($c1Ok -and $c2Ok)) {
                  $warns.Add("DKIM selector CNAMEs (selector1._domainkey.$domName / selector2._domainkey.$domName) are not verified for '$domName'.")
                }
              }
              catch {
                if ($_.Exception.Message -match 'BlockedDependency') { $statusOverride = 'BlockedDependency' }
                $fList.Add("DNS check failed for '$domName': $($_.Exception.Message)")
              }
            }
          }

          if ($IncludeExoChecks) {
            try {
              $dkims = @(Invoke-TenantHardeningExo -Command 'Get-DkimSigningConfig' -Mode 'audit' -ExoInvoker $ExoInvoker)
              $antiPhish = @(Invoke-TenantHardeningExo -Command 'Get-AntiPhishPolicy' -Mode 'audit' -ExoInvoker $ExoInvoker)
              $stateCache.exoDkimConfigs = $dkims
              $stateCache.exoAntiPhish = $antiPhish
              foreach ($dk in @($dkims | Where-Object { $null -ne $_ })) {
                $dkDom = [string](Get-PropValue $dk 'Domain' '')
                $dkEn = Get-PropValue $dk 'Enabled' $false
                if ($dkDom -and $dkDom -notmatch '\.onmicrosoft\.(?:com|us)$' -and $dkEn -ne $true) {
                  $fList.Add("DKIM signing is not enabled for '$dkDom'.")
                }
              }
              foreach ($ap in @($antiPhish | Where-Object { $null -ne $_ })) {
                $apName = [string](Get-PropValue $ap 'Name' '')
                if (Test-IsPresetSecurityPolicy $ap) {
                  $warns.Add("Anti-Phish policy '$apName' is managed by a Preset Security Policy; skipping override.")
                  continue
                }
                if ((Get-PropValue $ap 'EnableSpoofIntelligence' $false) -ne $true -or (Get-PropValue $ap 'HonorDmarcPolicy' $false) -ne $true) {
                  $fList.Add("Anti-Phish policy '$apName' missing EnableSpoofIntelligence or HonorDmarcPolicy.")
                }
                if ($Capabilities.mdoP1 -eq $true -or $Capabilities.mdoP2 -eq $true) {
                  if ((Get-PropValue $ap 'EnableMailboxIntelligenceProtection' $false) -ne $true) {
                    $fList.Add("MDO Anti-Phish policy '$apName' missing EnableMailboxIntelligenceProtection.")
                  }
                }
              }
            }
            catch {
              if ($_.Exception.Message -match 'BlockedDependency') { $statusOverride = 'BlockedDependency' }
              $fList.Add("EXO M365-07 check failed: $($_.Exception.Message)")
            }
          }

          $st = if ($statusOverride) { $statusOverride } elseif ($fList.Count -eq 0) { 'Compliant' } else { 'Drift' }
          $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'm365' -Title $c.title -Status $st -Tier $c.tier -ApiVersion 'mixed' -RequiredScopes $scopes -Details "Email authentication & Anti-Phish evaluation (SPF target=$spfInclude)." -Findings @($fList.ToArray()) -Warnings @($warns.ToArray())))
        }
      }
    }
  }

  # -------------------------------------------------------------------
  # AZURE NON-COMPETING POSTURE DOMAIN (100% DriftAuditOnly)
  # -------------------------------------------------------------------
  if ('azure' -in $Domains) {
    $subId = $Preflight.SubscriptionId
    $pinned = $Baselines.Azure.pinnedIds
    foreach ($c in @($Baselines.Azure.controls)) {
      $cid = [string]$c.controlId
      if (-not (& $wantControl $cid)) { continue }
      $rbac = @($c.requiredRbac)

      if (-not $subId) {
        $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'azure' -Title $c.title -Status 'Unknown' -Tier 'DriftAuditOnly' -ApiVersion 'arm' -RequiredScopes $rbac -Details 'No active Azure subscription ID in AzContext.'))
        continue
      }

      switch ($cid) {
        'AZURE-01' {
          $p = & $safeArmCall 'GET' "/subscriptions/$subId/providers/Microsoft.Authorization/roleAssignments?api-version=2022-04-01"
          if (-not $p.Ok) {
            $st = if ($p.Blocked) { 'BlockedPermission' } else { 'Unknown' }
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'azure' -Title $c.title -Status $st -Tier 'DriftAuditOnly' -ApiVersion '2022-04-01' -RequiredScopes $rbac -Details $p.Error -Findings @($p.Error)))
            continue
          }
          $maxDirect = if ($Posture -eq 'itar-cui') { 2 } else { 3 }
          $subScope = "/subscriptions/$subId"
          $ownerGuid = [string]$pinned.ownerRoleDefinitionId
          $uaaGuid = [string]$pinned.userAccessAdminRoleDefinitionId
          $directPriv = @((Get-PropValue $p.Data 'value' @()) | Where-Object {
              if ($null -eq $_) { return $false }
              $raProps = Get-PropValue $_ 'properties' $null
              if ($null -eq $raProps) { return $false }
              ((Get-PropValue $raProps 'scope' '') -eq $subScope) -and
              (((Get-PropValue $raProps 'roleDefinitionId' '') -like "*$ownerGuid") -or ((Get-PropValue $raProps 'roleDefinitionId' '') -like "*$uaaGuid"))
            })
          if ($directPriv.Count -gt $maxDirect) {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'azure' -Title $c.title -Status 'Drift' -Tier 'DriftAuditOnly' -ApiVersion '2022-04-01' -RequiredScopes $rbac -Details "Found $($directPriv.Count) direct subscription Owner/UAA assignments (max $maxDirect)." -Findings @("Direct Owner/UAA count = $($directPriv.Count)")))
          }
          else {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'azure' -Title $c.title -Status 'Compliant' -Tier 'DriftAuditOnly' -ApiVersion '2022-04-01' -RequiredScopes $rbac -Details "Found $($directPriv.Count) direct subscription Owner/UAA assignments (<= $maxDirect)."))
          }
        }

        'AZURE-02' {
          $p = & $safeArmCall 'GET' "/subscriptions/$subId/providers/Microsoft.Security/pricings?api-version=2024-01-01"
          if (-not $p.Ok) {
            $st = if ($p.Blocked) { 'BlockedPermission' } else { 'Unknown' }
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'azure' -Title $c.title -Status $st -Tier 'DriftAuditOnly' -ApiVersion '2024-01-01' -RequiredScopes $rbac -Details $p.Error -Findings @($p.Error)))
            continue
          }
          $plans = @(Get-PropValue $p.Data 'value' @() | Where-Object { $null -ne $_ })
          $freePlans = @($plans | Where-Object {
              $plProps = Get-PropValue $_ 'properties' $null
              if ($null -eq $plProps) { return $true }
              (Get-PropValue $plProps 'pricingTier' '') -ne 'Standard'
            } | ForEach-Object { [string](Get-PropValue $_ 'name' '') })
          $paidExtWarn = @()
          foreach ($pl in $plans) {
            $plProps = Get-PropValue $pl 'properties' $null
            if ($null -eq $plProps) { continue }
            $sp = [string](Get-PropValue $plProps 'subPlan' '')
            $exts = @(Get-PropValue $plProps 'extensions' @() | Where-Object { $null -ne $_ -and ((Get-PropValue $_ 'isEnabled' $false) -eq 'True' -or (Get-PropValue $_ 'isEnabled' $false) -eq $true) } | ForEach-Object { [string](Get-PropValue $_ 'name' '') })
            if ($sp -eq 'P2' -or ($exts -contains 'OnUploadMalwareScanning') -or ($exts -contains 'SensitiveDataDiscovery')) {
              $paidExtWarn += "Plan '$(Get-PropValue $pl 'name' '')' has cost-bearing tier/extension ($sp $($exts -join ','))."
            }
          }
          if ($freePlans.Count -gt 0) {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'azure' -Title $c.title -Status 'Drift' -Tier 'DriftAuditOnly' -ApiVersion '2024-01-01' -RequiredScopes $rbac -Details "Defender plans not on Standard: $($freePlans -join ', '). Note: P2, OnUploadMalwareScanning, and SensitiveDataDiscovery incur additional Azure billing." -Findings @($freePlans | ForEach-Object { "Defender plan '$_' is Free/off" }) -Warnings $paidExtWarn))
          }
          else {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'azure' -Title $c.title -Status 'Compliant' -Tier 'DriftAuditOnly' -ApiVersion '2024-01-01' -RequiredScopes $rbac -Details 'All evaluated Defender for Cloud plans are Standard.' -Warnings $paidExtWarn))
          }
        }

        'AZURE-03' {
          $paProbe = & $safeArmCall 'GET' "/subscriptions/$subId/providers/Microsoft.Authorization/policyAssignments?api-version=2023-04-01"
          $sumProbe = & $safeArmCall 'POST' "/subscriptions/$subId/providers/Microsoft.PolicyInsights/policyStates/latest/summarize?api-version=2019-10-01" @{}
          if (-not $paProbe.Ok) {
            $st = if ($paProbe.Blocked) { 'BlockedPermission' } else { 'Unknown' }
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'azure' -Title $c.title -Status $st -Tier 'DriftAuditOnly' -ApiVersion '2023-04-01' -RequiredScopes $rbac -Details $paProbe.Error -Findings @($paProbe.Error)))
            continue
          }
          $assignments = @(Get-PropValue $paProbe.Data 'value' @())
          $reqInits = @($pinned.mcsbInitiativeId)
          if ($Posture -eq 'itar-cui') {
            $reqInits += @($pinned.fedRampHighInitiativeId, $pinned.nist80053Rev5InitiativeId)
          }
          $missing = [System.Collections.Generic.List[string]]::new()
          foreach ($initId in $reqInits) {
            $hit = $assignments | Where-Object {
              if ($null -eq $_) { return $false }
              $paProps = Get-PropValue $_ 'properties' $null
              if ($null -eq $paProps) { return $false }
              ([string](Get-PropValue $paProps 'policyDefinitionId' '')) -like "*$initId*"
            } | Select-Object -First 1
            if (-not $hit) { $missing.Add("Missing regulatory initiative assignment '$initId'") }
          }
          $sumNote = if ($sumProbe.Ok) { 'PolicyInsights summary retrieved.' } else { "PolicyInsights summary unavailable: $($sumProbe.Error)" }
          $st = if ($missing.Count -eq 0) { 'Compliant' } else { 'Drift' }
          $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'azure' -Title $c.title -Status $st -Tier 'DriftAuditOnly' -ApiVersion '2023-04-01' -RequiredScopes $rbac -Details $sumNote -Findings @($missing.ToArray())))
        }

        'AZURE-04' {
          $p = & $safeArmCall 'GET' "/subscriptions/$subId/providers/Microsoft.Insights/diagnosticSettings?api-version=2021-05-01-preview"
          if (-not $p.Ok) {
            $st = if ($p.Blocked) { 'BlockedPermission' } else { 'Unknown' }
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'azure' -Title $c.title -Status $st -Tier 'DriftAuditOnly' -ApiVersion '2021-05-01-preview' -RequiredScopes $rbac -Details $p.Error -Findings @($p.Error)))
            continue
          }
          $settings = @(Get-PropValue $p.Data 'value' @())
          $minDays = if ($Posture -eq 'itar-cui') { 365 } else { 90 }
          $hasLogs = $false
          $retWarn = [System.Collections.Generic.List[string]]::new()
          foreach ($ds in @($settings | Where-Object { $null -ne $_ })) {
            $dsProps = Get-PropValue $ds 'properties' $null
            $dsName = [string](Get-PropValue $ds 'name' '')
            if ($dsName) { $extraTerms.Add($dsName) }
            foreach ($lg in @(Get-PropValue $dsProps 'logs' @() | Where-Object { $null -ne $_ })) {
              $lgEnabled = (Get-PropValue $lg 'enabled' $false) -eq $true
              $lgCat = Get-PropValue $lg 'category' $null
              $lgGroup = [string](Get-PropValue $lg 'categoryGroup' '')
              if ($lgEnabled -and ($lgCat -or ($lgGroup -in @('allLogs', 'audit')))) {
                $hasLogs = $true
                $ret = Get-PropValue $lg 'retentionPolicy' $null
                if (-not $ret -or -not (Get-PropValue $ret 'enabled' $false) -or [int](Get-PropValue $ret 'days' 0) -lt $minDays) {
                  $warnMsg = "Activity Log diagnostic setting '$dsName' retention is unverified or below $minDays days."
                  if (-not $retWarn.Contains($warnMsg)) {
                    $retWarn.Add($warnMsg)
                  }
                }
              }
            }
          }
          if ($hasLogs) {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'azure' -Title $c.title -Status 'Compliant' -Tier 'DriftAuditOnly' -ApiVersion '2021-05-01-preview' -RequiredScopes $rbac -Details "Activity Log diagnostic export active ($($settings.Count) setting(s))." -Warnings @($retWarn.ToArray())))
          }
          else {
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'azure' -Title $c.title -Status 'Drift' -Tier 'DriftAuditOnly' -ApiVersion '2021-05-01-preview' -RequiredScopes $rbac -Details 'No enabled Activity Log diagnostic setting covering category or categoryGroup (allLogs/audit) found.' -Findings @('Missing Activity Log diagnostic setting')))
          }
        }

        'AZURE-05' {
          $stProbe = & $safeArmCall 'GET' "/subscriptions/$subId/providers/Microsoft.Storage/storageAccounts?api-version=2023-05-01"
          $kvProbe = & $safeArmCall 'GET' "/subscriptions/$subId/providers/Microsoft.KeyVault/vaults?api-version=2023-07-01"
          if (-not $stProbe.Ok -or -not $kvProbe.Ok) {
            $err = if (-not $stProbe.Ok) { $stProbe } else { $kvProbe }
            $st = if ($err.Blocked) { 'BlockedPermission' } else { 'Unknown' }
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'azure' -Title $c.title -Status $st -Tier 'DriftAuditOnly' -ApiVersion '2023-05-01' -RequiredScopes $rbac -Details $err.Error -Findings @($err.Error)))
            continue
          }
          $fList = [System.Collections.Generic.List[string]]::new()
          $exemptCount = 0
          $exemptLower = @($ExemptHoneyKeyVaultResourceIds | Where-Object { $_ } | ForEach-Object { $_.Trim().ToLowerInvariant() })
          foreach ($sa in @(Get-PropValue $stProbe.Data 'value' @() | Where-Object { $null -ne $_ })) {
            $sp = Get-PropValue $sa 'properties' $null
            $saName = [string](Get-PropValue $sa 'name' '')
            if ($saName) { $extraTerms.Add($saName) }
            $tls = [string](Get-PropValue $sp 'minimumTlsVersion' '')
            $httpsOnly = Get-PropValue $sp 'supportsHttpsTrafficOnly' $false
            $pubBlob = Get-PropValue $sp 'allowBlobPublicAccess' $true
            if ($tls -ne 'TLS1_2') { $fList.Add("Storage '$saName' minimumTlsVersion=$tls") }
            if ($httpsOnly -ne $true) { $fList.Add("Storage '$saName' supportsHttpsTrafficOnly=$httpsOnly") }
            if ($pubBlob -ne $false) { $fList.Add("Storage '$saName' allowBlobPublicAccess=$pubBlob") }
          }
          foreach ($kv in @(Get-PropValue $kvProbe.Data 'value' @() | Where-Object { $null -ne $_ })) {
            if (([string](Get-PropValue $kv 'id' '')).ToLowerInvariant() -in $exemptLower) {
              $exemptCount++
              continue
            }
            $kp = Get-PropValue $kv 'properties' $null
            $kvName = [string](Get-PropValue $kv 'name' '')
            if ($kvName) { $extraTerms.Add($kvName) }
            $sd = Get-PropValue $kp 'enableSoftDelete' $false
            $pp = Get-PropValue $kp 'enablePurgeProtection' $false
            $rbacAuth = Get-PropValue $kp 'enableRbacAuthorization' $false
            $na = Get-PropValue $kp 'networkAcls' $null
            $defAct = if ($na) { [string](Get-PropValue $na 'defaultAction' 'Allow') } else { 'Allow' }
            if ($sd -ne $true) { $fList.Add("KeyVault '$kvName' enableSoftDelete=$sd") }
            if ($pp -ne $true) { $fList.Add("KeyVault '$kvName' enablePurgeProtection=$pp") }
            if ($rbacAuth -ne $true) { $fList.Add("KeyVault '$kvName' enableRbacAuthorization=$rbacAuth") }
            if ($defAct -ne 'Deny') { $fList.Add("KeyVault '$kvName' networkAcls.defaultAction=$defAct") }
          }
          $st = if ($fList.Count -gt 0) { 'Drift' } elseif ($exemptCount -gt 0) { 'Exempt' } else { 'Compliant' }
          $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'azure' -Title $c.title -Status $st -Tier 'DriftAuditOnly' -ApiVersion '2023-07-01' -RequiredScopes $rbac -Details "Audited Storage & Key Vault defaults (exempt canary vaults: $exemptCount)." -Findings @($fList.ToArray())))
        }

        'AZURE-06' {
          $bProbe = & $safeArmCall 'GET' "/subscriptions/$subId/providers/Microsoft.Consumption/budgets?api-version=2023-11-01"
          $lProbe = & $safeArmCall 'GET' "/subscriptions/$subId/providers/Microsoft.Authorization/locks?api-version=2020-05-01"
          if (-not $lProbe.Ok) {
            $st = if ($lProbe.Blocked) { 'BlockedPermission' } else { 'Unknown' }
            $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'azure' -Title $c.title -Status $st -Tier 'DriftAuditOnly' -ApiVersion '2023-11-01' -RequiredScopes $rbac -Details $lProbe.Error -Findings @($lProbe.Error)))
            continue
          }
          if (-not $bProbe.Ok) {
            if ($bProbe.Blocked) {
              $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'azure' -Title $c.title -Status 'BlockedPermission' -Tier 'DriftAuditOnly' -ApiVersion '2023-11-01' -RequiredScopes $rbac -Details "Consumption budgets returned 403 BlockedPermission: $($bProbe.Error)" -Findings @($bProbe.Error)))
              continue
            }
            elseif ($bProbe.Error -match '(?i)400|404|Offer|not supported|unsupported|EA|CSP|Sponsorship') {
              $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'azure' -Title $c.title -Status 'NotApplicable' -Tier 'DriftAuditOnly' -ApiVersion '2023-11-01' -RequiredScopes $rbac -Details "Consumption budgets unsupported for this billing offer: $($bProbe.Error)"))
              continue
            }
            else {
              $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'azure' -Title $c.title -Status 'Unknown' -Tier 'DriftAuditOnly' -ApiVersion '2023-11-01' -RequiredScopes $rbac -Details $bProbe.Error -Findings @($bProbe.Error)))
              continue
            }
          }
          $budgets = @(Get-PropValue $bProbe.Data 'value' @())
          $locks = @(Get-PropValue $lProbe.Data 'value' @())
          $fList = [System.Collections.Generic.List[string]]::new()
          if ($budgets.Count -eq 0) { $fList.Add('No subscription cost budgets configured.') }
          if ($locks.Count -eq 0) { $fList.Add('No subscription/resource management locks configured.') }
          $st = if ($fList.Count -eq 0) { 'Compliant' } else { 'Drift' }
          $results.Add((Get-ControlResultObject -ControlId $cid -Domain 'azure' -Title $c.title -Status $st -Tier 'DriftAuditOnly' -ApiVersion '2023-11-01' -RequiredScopes $rbac -Details "Budgets: $($budgets.Count), Locks: $($locks.Count)." -Findings @($fList.ToArray())))
        }
      }
    }
  }

  if ($null -ne $Handoff) {
    $utcmProbe = Invoke-TenantHardeningUtcmProbe -Handoff $Handoff -Capabilities $Capabilities -Cloud $Cloud -GraphInvoker $GraphInvoker
    $drifts = @(Get-PropValue $utcmProbe 'Drifts' @() | Where-Object { $null -ne $_ })
    if ($drifts.Count -gt 0) {
      # Build resourceType -> controlId mapping from handoff baselineResources[] plus static v1.0 fallback.
      $staticMap = @{
        'microsoft.entra.authorizationpolicy'                          = 'ENTRA-01'
        'microsoft.entra.authenticationmethodpolicyauthenticator'      = 'ENTRA-11'
        'microsoft.entra.authenticationmethodpolicytemporary'          = 'ENTRA-11'
        'microsoft.entra.authenticationmethodpolicysms'                = 'ENTRA-11'
        'microsoft.entra.authenticationmethodpolicyvoice'              = 'ENTRA-11'
        'microsoft.entra.authenticationmethodpolicyemail'              = 'ENTRA-11'
        'microsoft.entra.authenticationmethodpolicyfido2'              = 'ENTRA-11'
        'microsoft.entra.authenticationstrengthpolicy'                 = 'ENTRA-11'
        'microsoft.entra.securitydefaults'                             = 'ENTRA-12'
        'microsoft.entra.conditionalaccesspolicy'                      = 'ENTRA-13'
        'microsoft.intune.deviceenrollmentlimitconfiguration'          = 'INTUNE-02'
        'microsoft.intune.deviceenrollmentplatformrestrictionconfiguration' = 'INTUNE-02'
        'microsoft.intune.deviceandappmanagementassignmentfilter'      = 'INTUNE-03'
        'microsoft.intune.settingcatalogcustompolicywindows10'         = 'INTUNE-04'
        'microsoft.intune.devicecompliancepolicywindows10'             = 'INTUNE-05'
        'microsoft.exchange.organizationconfig'                        = 'M365-04'
        'microsoft.teams.federationconfiguration'                      = 'M365-05'
        'microsoft.teams.meetingpolicy'                                = 'M365-05'
        'microsoft.exchange.remotedomain'                              = 'M365-06'
        'microsoft.exchange.transportconfig'                           = 'M365-06'
        'microsoft.exchange.hostedoutboundspamfilterpolicy'            = 'M365-06'
        'microsoft.exchange.antiphishpolicy'                           = 'M365-07'
        'microsoft.exchange.dkimsigningconfig'                         = 'M365-07'
      }
      $handoffMap = @{}
      $utcmObj = Get-PropValue $Handoff 'utcm' $null
      $monObj = Get-PropValue $utcmObj 'monitor' $null
      $baseObj = Get-PropValue $monObj 'baseline' $null
      foreach ($br in @(Get-PropValue $baseObj 'baselineResources' @() | Where-Object { $null -ne $_ })) {
        $brRt = ([string](Get-PropValue $br 'resourceType' '')).Trim().ToLowerInvariant()
        $brCid = ([string](Get-PropValue $br 'controlId' '')).Trim()
        if ($brRt -and $brCid -and -not $handoffMap.ContainsKey($brRt)) {
          $handoffMap[$brRt] = $brCid
        }
      }

      $ctrlById = @{}
      foreach ($r in $results) {
        if ($null -ne $r) {
          $rcid = [string](Get-PropValue $r 'controlId' '')
          if ($rcid) { $ctrlById[$rcid] = $r }
        }
      }

      $formatDriftScalar = {
        param($Val)
        if ($null -eq $Val) { return '<null>' }
        if ($Val -is [string]) { return $Val }
        if ($Val -is [bool] -or $Val -is [ValueType]) { return "$Val" }
        return ($Val | ConvertTo-Json -Compress -Depth 5)
      }

      $sanitizeDriftStr = {
        param([string] $RawText)
        if ([string]::IsNullOrEmpty($RawText)) { return '' }
        # Strip bidi/hidden chars and mask secrets BEFORE ConvertTo-SafeMarkdownText so \_ escaping cannot bypass secret regexes.
        $noBidi = Remove-HiddenBidiChars -Text $RawText
        $masked = Format-TenantHardeningRedaction -Text $noBidi -IncludeRawIdentifiers
        return (ConvertTo-SafeMarkdownText -Text $masked)
      }

      foreach ($drift in $drifts) {
        $resTypeRaw = [string](Get-PropValue $drift 'resourceType' '')
        $resTypeKey = $resTypeRaw.Trim().ToLowerInvariant()
        $resNameRaw = [string](Get-PropValue $drift 'baselineResourceDisplayName' '')
        $driftStatusRaw = [string](Get-PropValue $drift 'status' 'active')
        $safeResType = & $sanitizeDriftStr $resTypeRaw
        $safeResName = & $sanitizeDriftStr $resNameRaw
        $safeDriftStatus = & $sanitizeDriftStr $driftStatusRaw

        $propEntries = @(Get-PropValue $drift 'driftedProperties' @() | Where-Object { $null -ne $_ })
        if ($propEntries.Count -eq 0 -and $null -ne (Get-PropValue $drift 'propertyName' $null)) {
          $propEntries = @([pscustomobject]@{
              propertyName = Get-PropValue $drift 'propertyName' ''
              currentValue = Get-PropValue $drift 'currentValue' $null
              desiredValue = Get-PropValue $drift 'desiredValue' $null
            })
        }

        $advisoryMessages = [System.Collections.Generic.List[string]]::new()
        $firstPropName = ''
        if ($propEntries.Count -gt 0) {
          foreach ($dp in $propEntries) {
            $pNameRaw = [string](Get-PropValue $dp 'propertyName' '')
            if (-not $firstPropName -and $pNameRaw) { $firstPropName = $pNameRaw }
            $curRaw = & $formatDriftScalar (Get-PropValue $dp 'currentValue' $null)
            $desRaw = & $formatDriftScalar (Get-PropValue $dp 'desiredValue' $null)
            $safeProp = & $sanitizeDriftStr $pNameRaw
            $safeCur = & $sanitizeDriftStr $curRaw
            $safeDes = & $sanitizeDriftStr $desRaw
            $advisoryMessages.Add("UTCM advisory drift ($safeResType / $safeResName): $safeProp current='$safeCur' desired='$safeDes' (status=$safeDriftStatus).")
          }
        }
        else {
          $advisoryMessages.Add("UTCM advisory drift ($safeResType / $safeResName): status=$safeDriftStatus.")
        }

        $targetCid = if ($handoffMap.ContainsKey($resTypeKey)) {
          $handoffMap[$resTypeKey]
        }
        elseif ($staticMap.ContainsKey($resTypeKey)) {
          $staticMap[$resTypeKey]
        }
        else {
          ''
        }
        if ($targetCid -eq 'ENTRA-01' -and $resTypeKey -eq 'microsoft.entra.authorizationpolicy' -and -not $handoffMap.ContainsKey($resTypeKey)) {
          if ($firstPropName -match 'allowedToCreateSecurityGroups') { $targetCid = 'ENTRA-02' }
          elseif ($firstPropName -match 'allowedToCreateTenants') { $targetCid = 'ENTRA-03' }
          elseif ($firstPropName -match 'allowedToReadBitlockerKeysForOwnedDevice') { $targetCid = 'ENTRA-04' }
          elseif ($firstPropName -match 'allowedToReadOtherUsers') { $targetCid = 'ENTRA-05' }
          elseif ($firstPropName -match 'guestUserRoleId') { $targetCid = 'ENTRA-07' }
          elseif ($firstPropName -match 'allowInvitesFrom|allowEmailVerifiedUsersToJoinOrganization|allowedToSignUpEmailBasedSubscriptions|blockMsolPowerShell') { $targetCid = 'ENTRA-08' }
          elseif ($firstPropName -match 'allowUserConsentForRiskyApps|permissionGrantPoliciesAssigned') { $targetCid = 'ENTRA-09' }
        }

        if ($targetCid -and $ctrlById.ContainsKey($targetCid)) {
          $ctrl = $ctrlById[$targetCid]
          $existingCtrlWarnings = if ($ctrl.PSObject.Properties['warnings'] -and $null -ne $ctrl.warnings) { @($ctrl.warnings) } else { @() }
          $ctrl | Add-Member -NotePropertyName 'warnings' -NotePropertyValue @($existingCtrlWarnings + @($advisoryMessages.ToArray())) -Force
          $curDetails = [string](Get-PropValue $ctrl 'details' '')
          $joinedAdv = $advisoryMessages -join ' '
          $ctrl.details = if ($curDetails) { "$curDetails $joinedAdv" } else { $joinedAdv }
        }
        else {
          $existingCapWarnings = @(Get-PropValue $Capabilities 'warnings' @() | Where-Object { $null -ne $_ })
          $updatedCapWarnings = @($existingCapWarnings + @($advisoryMessages.ToArray()))
          if ($Capabilities -is [System.Collections.IDictionary]) {
            $Capabilities['warnings'] = $updatedCapWarnings
          }
          else {
            $Capabilities | Add-Member -NotePropertyName 'warnings' -NotePropertyValue $updatedCapWarnings -Force
          }
        }
      }
    }
  }

  return [pscustomobject]@{
    Controls   = @($results.ToArray())
    StateCache = $stateCache
    ExtraTerms = @($extraTerms.ToArray() | Select-Object -Unique)
  }
}

# =====================================================================
# Apply Engine (Two-Tier + 3-Artifact Durability)
# =====================================================================

function Add-JournalLine {
  param(
    [Parameter(Mandatory)][string] $JournalPath,
    [Parameter(Mandatory)][hashtable] $Entry
  )
  $line = $Entry | ConvertTo-Json -Compress -Depth 20
  Add-Content -LiteralPath $JournalPath -Value $line -Encoding utf8 -ErrorAction Stop
  Set-TenantHardeningRestrictedPermission -Path $JournalPath -Confirm:$false
}

function Invoke-TenantHardeningApply {
  <#
    Applies approved Tier A (-Apply) and optional Tier B (-Apply -IncludeDisruptiveChanges)
    changes with immutable pre-change-snapshot.json, append-only apply-journal.jsonl,
    and apply-receipt.json. Never weakens Stronger settings and performs at most one merged
    PATCH /v1.0/policies/authorizationPolicy per run.
  #>
  [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
  param(
    [ValidateSet('entra', 'intune', 'm365', 'azure')][string[]] $Domains = @('entra', 'intune', 'm365', 'azure'),
    [ValidateSet('standard', 'itar-cui')][string] $Posture = 'standard',
    [ValidateSet('commercial', 'usgov')][string] $Cloud = 'commercial',
    [string[]] $ControlIds = @(),
    [switch] $IncludeDisruptiveChanges,
    [Parameter(Mandatory)][string] $ExecutionId,
    [Parameter(Mandatory)] $Preflight,
    [Parameter(Mandatory)] $Capabilities,
    [Parameter(Mandatory)] $Baselines,
    [Parameter(Mandatory)] $AuditResult,
    [switch] $IncludeExoChecks,
    [switch] $IncludeTeamsChecks,
    [string[]] $BreakGlassUserIds = @(),
    [string] $BreakGlassGroupId = '',
    [string[]] $AdminConsentReviewerGroupIds = @(),
    [string[]] $ExcludedAvdKerberosAppIds = @(),
    [switch] $NoEntraKerberosShares,
    [string[]] $AllowedDomainGuidsForSyncApp = @(),
    [switch] $AllowUncoveredDevicesOverride,
    [switch] $AllowDisableUserConsentWithoutWorkflow,
    [scriptblock] $GraphInvoker = $null,
    [scriptblock] $ExoInvoker = $null,
    [scriptblock] $TeamsInvoker = $null,
    [scriptblock] $DnsInvoker = $null
  )
  $tierBAllowed = [bool]$IncludeDisruptiveChanges
  $mode = if ($WhatIfPreference) { 'whatif' } else { 'apply' }
  $cache = $AuditResult.StateCache
  $auditMap = @{}
  foreach ($cr in $AuditResult.Controls) { $auditMap[$cr.controlId] = $cr }

  $wantControl = {
    param([string] $Id)
    if ($ControlIds.Count -eq 0) { return $true }
    return ($Id -in $ControlIds)
  }
  $null = $ControlIds
  $partialTierControls = @{}

  # Pre-flight validation for ENTRA-13 before planning/mutating if ENTRA-13 is in scope and drifted.
  $entra13Pre = $null
  if (('entra' -in $Domains) -and (& $wantControl 'ENTRA-13') -and $auditMap.ContainsKey('ENTRA-13') -and $auditMap['ENTRA-13'].status -eq 'Drift') {
    $entra13Pre = Test-Entra13ApplyPreflight -OperatorOid $Preflight.OperatorOid -BreakGlassUserIds $BreakGlassUserIds -BreakGlassGroupId $BreakGlassGroupId -ExcludedAvdKerberosAppIds $ExcludedAvdKerberosAppIds -NoEntraKerberosShares:$NoEntraKerberosShares -GraphInvoker $GraphInvoker
  }

  # Collect operations and pre-change snapshots.
  $ops = [System.Collections.Generic.List[object]]::new()
  $snapshotResources = [System.Collections.Generic.List[object]]::new()
  $updatedControls = @{}
  $failedMessages = @{}

  # 1. Single merged authorizationPolicy PATCH (ENTRA-01..04, ENTRA-07, ENTRA-08, ENTRA-09).
  $authzGroupIds = @(@('ENTRA-01', 'ENTRA-02', 'ENTRA-03', 'ENTRA-04', 'ENTRA-07', 'ENTRA-08', 'ENTRA-09') | Where-Object { (& $wantControl $_) -and $auditMap.ContainsKey($_) -and $auditMap[$_].status -eq 'Drift' })
  if ($authzGroupIds.Count -gt 0 -and $null -ne $cache.authorizationPolicy) {
    $az = $cache.authorizationPolicy
    $patchBody = [ordered]@{}
    $durpPatch = [ordered]@{}
    # Preserve existing defaultUserRolePermissions fields; never touch allowedToReadOtherUsers (ENTRA-05).
    if ($az.defaultUserRolePermissions) {
      foreach ($p in $az.defaultUserRolePermissions.PSObject.Properties) {
        $durpPatch[$p.Name] = $p.Value
      }
    }
    $durpChanged = $false
    $authzControlsIncluded = [System.Collections.Generic.List[string]]::new()

    if ($tierBAllowed) {
      foreach ($eid in @('ENTRA-01', 'ENTRA-02', 'ENTRA-03', 'ENTRA-04')) {
        if ($eid -in $authzGroupIds) {
          $leaf = switch ($eid) {
            'ENTRA-01' { 'allowedToCreateApps' }
            'ENTRA-02' { 'allowedToCreateSecurityGroups' }
            'ENTRA-03' { 'allowedToCreateTenants' }
            'ENTRA-04' { 'allowedToReadBitlockerKeysForOwnedDevice' }
          }
          if ($durpPatch[$leaf] -ne $false) {
            $durpPatch[$leaf] = $false
            $durpChanged = $true
            $authzControlsIncluded.Add($eid)
          }
        }
      }
      if ('ENTRA-07' -in $authzGroupIds) {
        $patchBody['guestUserRoleId'] = '2af84b1e-32c8-42b7-82bc-daa82404023b'
        $authzControlsIncluded.Add('ENTRA-07')
      }
    }
    if ('ENTRA-08' -in $authzGroupIds) {
      # Tier A properties:
      if ((Get-PropValue $az 'allowEmailVerifiedUsersToJoinOrganization') -ne $false) {
        $patchBody['allowEmailVerifiedUsersToJoinOrganization'] = $false
        $authzControlsIncluded.Add('ENTRA-08')
      }
      if ((Get-PropValue $az 'allowedToSignUpEmailBasedSubscriptions') -ne $false) {
        $patchBody['allowedToSignUpEmailBasedSubscriptions'] = $false
        if ('ENTRA-08' -notin $authzControlsIncluded) { $authzControlsIncluded.Add('ENTRA-08') }
      }
      $expInv = if ($Posture -eq 'itar-cui') { 'none' } else { 'adminsAndGuestInviters' }
      $curInv = [string](Get-PropValue $az 'allowInvitesFrom' '')
      $curMsol = Get-PropValue $az 'blockMsolPowerShell' $false
      # Tier B properties (never weaken allowInvitesFrom = 'none'):
      if ($tierBAllowed) {
        if ($curInv -ne 'none' -and $curInv -ne $expInv) {
          $patchBody['allowInvitesFrom'] = $expInv
          if ('ENTRA-08' -notin $authzControlsIncluded) { $authzControlsIncluded.Add('ENTRA-08') }
        }
        if ($curMsol -ne $true) {
          $patchBody['blockMsolPowerShell'] = $true
          if ('ENTRA-08' -notin $authzControlsIncluded) { $authzControlsIncluded.Add('ENTRA-08') }
        }
      }
      elseif (($curInv -ne 'none' -and $curInv -ne $expInv) -or ($curMsol -ne $true)) {
        $partialTierControls['ENTRA-08'] = 'Tier A viral signup flags applied; Tier B flags (allowInvitesFrom / blockMsolPowerShell) remain drifted (pass -IncludeDisruptiveChanges).'
      }
    }
    if ('ENTRA-09' -in $authzGroupIds -and $tierBAllowed) {
      if (-not $AllowDisableUserConsentWithoutWorkflow -and $null -eq $cache.adminConsentPolicy) {
        try {
          $cache.adminConsentPolicy = Invoke-TenantHardeningGraph -Uri '/v1.0/policies/adminConsentRequestPolicy' -Method 'GET' -Mode 'audit' -GraphInvoker $GraphInvoker
        }
        catch {
          $cache.adminConsentPolicy = $null
        }
      }
      $consentOk = $AllowDisableUserConsentWithoutWorkflow -or ($cache.adminConsentPolicy -and $cache.adminConsentPolicy.isEnabled -eq $true) -or (('ENTRA-10' -in @($auditMap.Keys)) -and (& $wantControl 'ENTRA-10') -and $AdminConsentReviewerGroupIds.Count -gt 0)
      if ($consentOk) {
        $durpPatch['permissionGrantPoliciesAssigned'] = @()
        $durpChanged = $true
        $patchBody['allowUserConsentForRiskyApps'] = $false
        $authzControlsIncluded.Add('ENTRA-09')
      }
      else {
        $updatedControls['ENTRA-09'] = 'BlockedPrerequisite'
      }
    }

    if ($durpChanged) {
      $patchBody['defaultUserRolePermissions'] = $durpPatch
    }

    if ($patchBody.Count -gt 0) {
      $snapshotResources.Add([ordered]@{
          controlId           = [string]$authzControlsIncluded[0]
          plane               = 'entra'
          resourceType        = 'authorizationPolicy'
          resourceId          = 'authorizationPolicy'
          endpoint            = '/v1.0/policies/authorizationPolicy'
          apiVersion          = 'v1.0'
          state               = $az
          parameterBag        = $null
          prioritySnapshot    = $null
          assignmentsSnapshot = $null
        })
      $ops.Add([pscustomobject]@{
          OperationId  = 'entra-authz-merged'
          ControlId    = [string]$authzControlsIncluded[0]
          ControlIds   = @($authzControlsIncluded.ToArray() | Select-Object -Unique)
          Plane        = 'entra'
          ResourceType = 'authorizationPolicy'
          ResourceId   = 'authorizationPolicy'
          Action       = 'PATCH'
          Endpoint     = '/v1.0/policies/authorizationPolicy'
          Payload      = $patchBody
          BeforeState  = $az
          Reversibility = 'reversible'
          IsCreate     = $false
        })
    }
  }

  # 2. ENTRA-10 (Tier A: GET -> merge -> PUT /v1.0/policies/adminConsentRequestPolicy).
  if ((& $wantControl 'ENTRA-10') -and $auditMap.ContainsKey('ENTRA-10') -and $auditMap['ENTRA-10'].status -eq 'Drift' -and $AdminConsentReviewerGroupIds.Count -gt 0 -and $null -ne $cache.adminConsentPolicy) {
    $curAc = $cache.adminConsentPolicy
    $putObj = [ordered]@{
      isEnabled             = $true
      notifyReviewers       = $true
      remindersEnabled      = $true
      requestDurationInDays = 30
      reviewers             = @($AdminConsentReviewerGroupIds | ForEach-Object {
          [ordered]@{ query = "/groups/$($_)/transitiveMembers"; queryType = 'MicrosoftGraph' }
        })
    }
    $snapshotResources.Add([ordered]@{
        controlId = 'ENTRA-10'; plane = 'entra'; resourceType = 'adminConsentRequestPolicy'; resourceId = 'adminConsentRequestPolicy'
        endpoint = '/v1.0/policies/adminConsentRequestPolicy'; apiVersion = 'v1.0'; state = $curAc
        parameterBag = $null; prioritySnapshot = $null; assignmentsSnapshot = $null
      })
    $ops.Add([pscustomobject]@{
        OperationId = 'entra-10-consent'; ControlId = 'ENTRA-10'; ControlIds = @('ENTRA-10'); Plane = 'entra'
        ResourceType = 'adminConsentRequestPolicy'; ResourceId = 'adminConsentRequestPolicy'
        Action = 'PUT'; Endpoint = '/v1.0/policies/adminConsentRequestPolicy'; Payload = $putObj
        BeforeState = $curAc; Reversibility = 'reversible'; IsCreate = $false
      })
  }

  # 3. ENTRA-11 (Tier A additive ONLY when existing non-all_users includeTargets exist).
  if ((& $wantControl 'ENTRA-11') -and $auditMap.ContainsKey('ENTRA-11') -and $auditMap['ENTRA-11'].status -eq 'Drift' -and $null -ne $cache.authMethodsPolicy) {
    $configs = @(Get-PropValue $cache.authMethodsPolicy 'authenticationMethodConfigurations' @())
    foreach ($strongId in @('MicrosoftAuthenticator', 'Fido2', 'TemporaryAccessPass')) {
      $cfg = $configs | Where-Object { $_.id -eq $strongId } | Select-Object -First 1
      if ($cfg -and $cfg.state -ne 'enabled') {
        $inc = @(Get-PropValue $cfg 'includeTargets' @())
        $hasScoped = ($inc.Count -gt 0) -and -not ($inc | Where-Object { $_.id -eq 'all_users' })
        if ($hasScoped) {
          $snapshotResources.Add([ordered]@{
              controlId = 'ENTRA-11'; plane = 'entra'; resourceType = 'authenticationMethodConfiguration'; resourceId = $strongId
              endpoint = "/v1.0/policies/authenticationMethodsPolicy/authenticationMethodConfigurations/$strongId"; apiVersion = 'v1.0'; state = $cfg
              parameterBag = $null; prioritySnapshot = $null; assignmentsSnapshot = $null
            })
          $ops.Add([pscustomobject]@{
              OperationId = "entra-11-$strongId"; ControlId = 'ENTRA-11'; ControlIds = @('ENTRA-11'); Plane = 'entra'
              ResourceType = 'authenticationMethodConfiguration'; ResourceId = $strongId
              Action = 'PATCH'; Endpoint = "/v1.0/policies/authenticationMethodsPolicy/authenticationMethodConfigurations/$strongId"
              Payload = @{ '@odata.type' = $cfg.'@odata.type'; state = 'enabled' }
              BeforeState = $cfg; Reversibility = 'reversible'; IsCreate = $false
            })
        }
      }
    }
  }

  # 4. ENTRA-13 (Tier A: 5 [avd-ops-hardening] CA policies in enabledForReportingButNotEnforced; NEVER demote enabled).
  if ((& $wantControl 'ENTRA-13') -and $auditMap.ContainsKey('ENTRA-13') -and $auditMap['ENTRA-13'].status -eq 'Drift' -and $entra13Pre) {
    foreach ($tplEntry in $Baselines.CaTemplates) {
      $tpl = $tplEntry.Template | ConvertTo-Json -Depth 20 | ConvertFrom-Json -Depth 20
      $dn = [string]$tpl.displayName
      $tpl.state = 'enabledForReportingButNotEnforced'
      $tpl.conditions.users.excludeUsers = @($entra13Pre.ValidBreakGlassUserIds)
      if ($BreakGlassGroupId) {
        $tpl.conditions.users.excludeGroups = @($BreakGlassGroupId)
      }
      elseif ($tpl.conditions.users.PSObject.Properties['excludeGroups']) {
        $tpl.conditions.users.excludeGroups = @()
      }
      $existing = @($cache.caPolicies | Where-Object { $null -ne $_ }) | Where-Object { (Get-PropValue $_ 'displayName' '') -eq $dn } | Select-Object -First 1
      if ($dn -like '*Persistent Browser*') {
        $targetFreq = if ($Posture -eq 'itar-cui') { 4 } else { 8 }
        if ($existing) {
          $exSc = Get-PropValue $existing 'sessionControls' $null
          $exSif = if ($exSc) { Get-PropValue $exSc 'signInFrequency' $null } else { $null }
          if ($exSif -and (Get-PropValue $exSif 'isEnabled' $false) -eq $true -and (Get-PropValue $exSif 'type' '') -eq 'hours') {
            $exVal = [int](Get-PropValue $exSif 'value' $targetFreq)
            if ($exVal -gt 0 -and $exVal -lt $targetFreq) { $targetFreq = $exVal }
          }
        }
        $tpl.sessionControls.signInFrequency.value = $targetFreq
      }
      if ($dn -like '*Require Compliant Device*' -and @($entra13Pre.ValidatedKerberosAppIds).Count -gt 0) {
        $mergedEx = @(@($tpl.conditions.applications.excludeApplications) + @($entra13Pre.ValidatedKerberosAppIds) | Select-Object -Unique)
        $tpl.conditions.applications.excludeApplications = $mergedEx
      }

      if ($existing) {
        if ($existing.state -eq 'enabled') {
          # NEVER demote an already enabled policy to reportOnly!
          continue
        }
        $snapshotResources.Add([ordered]@{
            controlId = 'ENTRA-13'; plane = 'entra'; resourceType = 'conditionalAccessPolicy'; resourceId = [string]$existing.id
            endpoint = "/v1.0/identity/conditionalAccess/policies/$($existing.id)"; apiVersion = 'v1.0'; state = $existing
            parameterBag = $null; prioritySnapshot = $null; assignmentsSnapshot = $null
          })
        $ops.Add([pscustomobject]@{
            OperationId = "entra-13-patch-$($existing.id)"; ControlId = 'ENTRA-13'; ControlIds = @('ENTRA-13'); Plane = 'entra'
            ResourceType = 'conditionalAccessPolicy'; ResourceId = [string]$existing.id
            Action = 'PATCH'; Endpoint = "/v1.0/identity/conditionalAccess/policies/$($existing.id)"
            Payload = $tpl; BeforeState = $existing; Reversibility = 'reversible'; IsCreate = $false
          })
      }
      else {
        $ops.Add([pscustomobject]@{
            OperationId = "entra-13-create-$($dn -replace '[^A-Za-z0-9]','')"; ControlId = 'ENTRA-13'; ControlIds = @('ENTRA-13'); Plane = 'entra'
            ResourceType = 'conditionalAccessPolicy'; ResourceId = $dn
            Action = 'POST'; Endpoint = '/v1.0/identity/conditionalAccess/policies'
            Payload = $tpl; BeforeState = $null; Reversibility = 'created'; IsCreate = $true; DisplayName = $dn
          })
      }
    }
  }

  # 5. INTUNE-01 (Tier B: PATCH /v1.0/deviceManagement { settings: { secureByDefault: true } }).
  if ((& $wantControl 'INTUNE-01') -and $auditMap.ContainsKey('INTUNE-01') -and $auditMap['INTUNE-01'].status -eq 'Drift' -and $tierBAllowed) {
    if ($cache.managedDevicesBlocked) {
      throw 'INTUNE-01 safety gate failed: DeviceManagementManagedDevices.Read.All failed (403); cannot confirm device coverage.'
    }
    if ($null -eq $cache.caPolicies) {
      try {
        $caProbe = @(Invoke-TenantHardeningGraph -Uri '/v1.0/identity/conditionalAccess/policies' -Method 'GET' -Mode 'audit' -GraphInvoker $GraphInvoker)
        $cache.caPolicies = @($caProbe | Where-Object { $null -ne $_ })
      }
      catch {
        if (-not $AllowUncoveredDevicesOverride) {
          throw "INTUNE-01 safety gate failed: unable to inspect Conditional Access compliant-device policies ($($_.Exception.Message)). Pass -AllowUncoveredDevicesOverride to proceed."
        }
        $cache.caPolicies = @()
      }
    }
    $uncovered = @($cache.managedDevices | Where-Object { $null -ne $_ -and (Get-PropValue $_ 'complianceState' '') -notin @('compliant', 'inGracePeriod') }).Count
    $enabledCompCa = @($cache.caPolicies | Where-Object { $null -ne $_ -and (Get-PropValue $_ 'state' '') -eq 'enabled' -and (Get-PropValue $_ 'grantControls' $null) -and ((Get-PropValue $_.grantControls 'builtInControls' @()) -contains 'compliantDevice') }).Count
    if (($uncovered -gt 0 -or $enabledCompCa -gt 0) -and -not $AllowUncoveredDevicesOverride) {
      throw "INTUNE-01 safety gate failed: found $uncovered uncovered device(s) and $enabledCompCa enabled compliant-device CA policy(ies). Pass -AllowUncoveredDevicesOverride to proceed."
    }
    $snapshotResources.Add([ordered]@{
        controlId = 'INTUNE-01'; plane = 'intune'; resourceType = 'deviceManagementSettings'; resourceId = 'deviceManagement'
        endpoint = '/v1.0/deviceManagement/settings'; apiVersion = 'v1.0'; state = $cache.intuneSettings
        parameterBag = $null; prioritySnapshot = $null; assignmentsSnapshot = $null
      })
    $ops.Add([pscustomobject]@{
        OperationId = 'intune-01-securebydefault'; ControlId = 'INTUNE-01'; ControlIds = @('INTUNE-01'); Plane = 'intune'
        ResourceType = 'deviceManagementSettings'; ResourceId = 'deviceManagement'
        Action = 'PATCH'; Endpoint = '/v1.0/deviceManagement'
        Payload = @{ settings = @{ secureByDefault = $true } }; BeforeState = $cache.intuneSettings; Reversibility = 'reversible'; IsCreate = $false
      })
  }

  # 6. INTUNE-02 (Tier B: enrollment limit + per-platform restrictions; 25-policy cap; priority & assignment snapshots).
  if ((& $wantControl 'INTUNE-02') -and $auditMap.ContainsKey('INTUNE-02') -and $auditMap['INTUNE-02'].status -eq 'Drift' -and $tierBAllowed -and $null -ne $cache.enrollmentConfigsBeta) {
    $customCount = @($cache.enrollmentConfigsBeta | Where-Object { $null -ne $_ -and -not (Test-IsDefaultEnrollmentConfig -Id (Get-PropValue $_ 'id' '') -ConfigurationType (Get-PropValue $_ 'deviceEnrollmentConfigurationType' '')) }).Count
    $prioSnap = @($cache.enrollmentConfigsBeta | Where-Object { $null -ne $_ } | ForEach-Object {
        [ordered]@{ id = [string](Get-PropValue $_ 'id' ''); displayName = [string](Get-PropValue $_ 'displayName' ''); priority = [int](Get-PropValue $_ 'priority' 0) }
      })
    $assignSnap = @($cache.enrollmentConfigsBeta | Where-Object { $null -ne $_ -and (Get-PropValue $_ 'assignments' $null) } | ForEach-Object {
        [ordered]@{ id = [string](Get-PropValue $_ 'id' ''); assignments = @($_.assignments) }
      })
    $prioritySnapshotRecorded = $false
    $expLimit = if ($Posture -eq 'itar-cui') { 3 } else { 5 }
    $existingLimit = $cache.enrollmentConfigsV1 | Where-Object { $null -ne $_ -and (Get-PropValue $_ 'displayName' '') -eq $Baselines.IntuneProfiles.enrollmentDeviceLimit.displayName } | Select-Object -First 1
    $limitBody = [ordered]@{
      '@odata.type' = '#microsoft.graph.deviceEnrollmentLimitConfiguration'
      displayName   = [string]$Baselines.IntuneProfiles.enrollmentDeviceLimit.displayName
      description   = [string]$Baselines.IntuneProfiles.enrollmentDeviceLimit.description
      limit         = $expLimit
    }
    if ($existingLimit) {
      $curLimitVal = [int](Get-PropValue $existingLimit 'limit' 99)
      if ($curLimitVal -gt $expLimit) {
        $snapshotResources.Add([ordered]@{
            controlId = 'INTUNE-02'; plane = 'intune'; resourceType = 'deviceEnrollmentLimitConfiguration'; resourceId = [string]$existingLimit.id
            endpoint = "/v1.0/deviceManagement/deviceEnrollmentConfigurations/$($existingLimit.id)"; apiVersion = 'v1.0'; state = $existingLimit
            parameterBag = $null; prioritySnapshot = $prioSnap; assignmentsSnapshot = $assignSnap
          })
        $ops.Add([pscustomobject]@{
            OperationId = 'intune-02-limit-patch'; ControlId = 'INTUNE-02'; ControlIds = @('INTUNE-02'); Plane = 'intune'
            ResourceType = 'deviceEnrollmentLimitConfiguration'; ResourceId = [string]$existingLimit.id
            Action = 'PATCH'; Endpoint = "/v1.0/deviceManagement/deviceEnrollmentConfigurations/$($existingLimit.id)"
            Payload = $limitBody; BeforeState = $existingLimit; Reversibility = 'reversible'; IsCreate = $false
          })
      }
    }
    else {
      if ($customCount -ge 25) {
        throw "INTUNE-02 safety gate failed: Intune 25-custom-enrollment-policy cap reached ($customCount)."
      }
      $snapshotResources.Add([ordered]@{
          controlId = 'INTUNE-02'; plane = 'intune'; resourceType = 'deviceEnrollmentConfigurationList'; resourceId = 'enrollmentPriorityBaseline'
          endpoint = '/beta/deviceManagement/deviceEnrollmentConfigurations'; apiVersion = 'beta'; state = @{ customCount = $customCount }
          parameterBag = $null; prioritySnapshot = $prioSnap; assignmentsSnapshot = $assignSnap
        })
      $prioritySnapshotRecorded = $true
      $ops.Add([pscustomobject]@{
          OperationId = 'intune-02-limit-create'; ControlId = 'INTUNE-02'; ControlIds = @('INTUNE-02'); Plane = 'intune'
          ResourceType = 'deviceEnrollmentLimitConfiguration'; ResourceId = $limitBody.displayName
          Action = 'POST'; Endpoint = '/v1.0/deviceManagement/deviceEnrollmentConfigurations'
          Payload = $limitBody; BeforeState = $null; Reversibility = 'created'; IsCreate = $true; DisplayName = $limitBody.displayName
        })
      $customCount++
    }

    $baselinePlatPolicies = @(Get-PropValue $Baselines.IntuneProfiles.enrollmentPlatformRestrictions 'policies' @())
    $blocksWinPersonal = @($baselinePlatPolicies | Where-Object { (Get-PropValue $_ 'platformType' '') -eq 'windows' -and (Get-PropValue (Get-PropValue $_ 'platformRestriction' $null) 'personalDeviceEnrollmentBlocked' $false) -eq $true }).Count -gt 0
    if ($blocksWinPersonal) {
      if ($null -eq $cache.assignmentFilters) {
        try {
          $fList = @(Invoke-TenantHardeningGraph -Uri '/beta/deviceManagement/assignmentFilters' -Method 'GET' -Mode 'audit' -GraphInvoker $GraphInvoker)
          $cache.assignmentFilters = @($fList | Where-Object { $null -ne $_ })
        }
        catch {
          $cache.assignmentFilters = @()
        }
      }
      $hasAvdFilter = @($cache.assignmentFilters | Where-Object { $null -ne $_ -and (Get-PropValue $_ 'displayName' '') -match '(?i)AVD|Windows 365' }).Count -gt 0
      $willCreateAvdFilter = ('intune' -in $Domains) -and (& $wantControl 'INTUNE-03')
      $hasExemptionAssign = $assignSnap.Count -gt 0
      if (-not ($hasAvdFilter -or $willCreateAvdFilter -or $hasExemptionAssign -or $AllowUncoveredDevicesOverride)) {
        throw 'INTUNE-02 safety gate failed: personalDeviceEnrollmentBlocked=true requires AVD/Windows 365 host-group exemption or assignment filter (or pass -AllowUncoveredDevicesOverride).'
      }
    }

    foreach ($pol in $baselinePlatPolicies) {
      $pt = [string](Get-PropValue $pol 'platformType' '')
      $polDisplayName = [string](Get-PropValue $pol 'displayName' '')
      $polDesc = [string](Get-PropValue $pol 'description' '')
      $wantRest = Get-PropValue $pol 'platformRestriction' $null
      $wantPlatBlocked = [bool](Get-PropValue $wantRest 'platformBlocked' $false)
      $wantPersonalBlocked = [bool](Get-PropValue $wantRest 'personalDeviceEnrollmentBlocked' $false)
      $existingPlat = $cache.enrollmentConfigsBeta | Where-Object {
        $null -ne $_ -and
        (Get-PropValue $_ '@odata.type' '') -eq '#microsoft.graph.deviceEnrollmentPlatformRestrictionConfiguration' -and
        (Get-PropValue $_ 'displayName' '') -eq $polDisplayName
      } | Select-Object -First 1
      if ($existingPlat) {
        $liveRest = Get-PropValue $existingPlat 'platformRestriction' $null
        $livePlatBlocked = [bool](Get-PropValue $liveRest 'platformBlocked' $false)
        $livePersonalBlocked = [bool](Get-PropValue $liveRest 'personalDeviceEnrollmentBlocked' $false)
        $needPlatBlock = $wantPlatBlocked -and -not $livePlatBlocked
        $needPersonalBlock = $wantPersonalBlocked -and -not ($livePlatBlocked -or $livePersonalBlocked)
        if ($needPlatBlock -or $needPersonalBlock) {
          $mergedPlatBlocked = ($wantPlatBlocked -or $livePlatBlocked)
          $mergedPersonalBlocked = if ($mergedPlatBlocked) { $false } else { ($wantPersonalBlocked -or $livePersonalBlocked) }
          $patchPayload = [ordered]@{
            '@odata.type'       = '#microsoft.graph.deviceEnrollmentPlatformRestrictionConfiguration'
            displayName         = $polDisplayName
            description         = $polDesc
            platformType        = $pt
            platformRestriction = [ordered]@{
              '@odata.type'                   = '#microsoft.graph.deviceEnrollmentPlatformRestriction'
              platformBlocked                 = $mergedPlatBlocked
              personalDeviceEnrollmentBlocked = $mergedPersonalBlocked
            }
          }
          $snapshotResources.Add([ordered]@{
              controlId = 'INTUNE-02'; plane = 'intune'; resourceType = 'deviceEnrollmentPlatformRestrictionConfiguration'; resourceId = [string]$existingPlat.id
              endpoint = "/beta/deviceManagement/deviceEnrollmentConfigurations/$($existingPlat.id)"; apiVersion = 'beta'; state = $existingPlat
              parameterBag = $null; prioritySnapshot = $prioSnap; assignmentsSnapshot = $assignSnap
            })
          $ops.Add([pscustomobject]@{
              OperationId = "intune-02-plat-$pt-patch"; ControlId = 'INTUNE-02'; ControlIds = @('INTUNE-02'); Plane = 'intune'
              ResourceType = 'deviceEnrollmentPlatformRestrictionConfiguration'; ResourceId = [string]$existingPlat.id
              Action = 'PATCH'; Endpoint = "/beta/deviceManagement/deviceEnrollmentConfigurations/$($existingPlat.id)"
              Payload = $patchPayload; BeforeState = $existingPlat; Reversibility = 'reversible'; IsCreate = $false
            })
        }
      }
      else {
        if ($customCount -ge 25) {
          throw "INTUNE-02 safety gate failed: Intune 25-custom-enrollment-policy cap reached ($customCount) before platform restriction creation."
        }
        if (-not $prioritySnapshotRecorded) {
          $snapshotResources.Add([ordered]@{
              controlId = 'INTUNE-02'; plane = 'intune'; resourceType = 'deviceEnrollmentConfigurationList'; resourceId = 'enrollmentPriorityBaseline'
              endpoint = '/beta/deviceManagement/deviceEnrollmentConfigurations'; apiVersion = 'beta'; state = @{ customCount = $customCount }
              parameterBag = $null; prioritySnapshot = $prioSnap; assignmentsSnapshot = $assignSnap
            })
          $prioritySnapshotRecorded = $true
        }
        $postPersonalBlocked = if ($wantPlatBlocked) { $false } else { $wantPersonalBlocked }
        $platPayload = [ordered]@{
          '@odata.type'       = '#microsoft.graph.deviceEnrollmentPlatformRestrictionConfiguration'
          displayName         = $polDisplayName
          description         = $polDesc
          platformType        = $pt
          platformRestriction = [ordered]@{
            '@odata.type'                   = '#microsoft.graph.deviceEnrollmentPlatformRestriction'
            platformBlocked                 = $wantPlatBlocked
            personalDeviceEnrollmentBlocked = $postPersonalBlocked
          }
        }
        $ops.Add([pscustomobject]@{
            OperationId = "intune-02-plat-$pt-create"; ControlId = 'INTUNE-02'; ControlIds = @('INTUNE-02'); Plane = 'intune'
            ResourceType = 'deviceEnrollmentPlatformRestrictionConfiguration'; ResourceId = $polDisplayName
            Action = 'POST'; Endpoint = '/beta/deviceManagement/deviceEnrollmentConfigurations'
            Payload = $platPayload; BeforeState = $null; Reversibility = 'created'; IsCreate = $true; DisplayName = $polDisplayName
          })
        $customCount++
      }
    }
  }

  # 7. INTUNE-03 (Tier A: unassigned assignment filters).
  if ((& $wantControl 'INTUNE-03') -and $auditMap.ContainsKey('INTUNE-03') -and $auditMap['INTUNE-03'].status -eq 'Drift' -and $null -ne $cache.assignmentFilters) {
    foreach ($fp in $Baselines.IntuneProfiles.filters) {
      $dn = [string]$fp.Profile.displayName -replace '^\[avd-ops\]', $script:HardeningStamp
      $hit = $cache.assignmentFilters | Where-Object { $null -ne $_ -and (Get-PropValue $_ 'displayName' '') -in @($dn, [string]$fp.Profile.displayName) } | Select-Object -First 1
      if (-not $hit) {
        $payload = [ordered]@{
          displayName = $dn; description = [string]$fp.Profile.description
          platform = [string]$fp.Profile.platform; rule = [string]$fp.Profile.rule
        }
        $ops.Add([pscustomobject]@{
            OperationId = "intune-03-filter-$($dn -replace '[^A-Za-z0-9]','')"; ControlId = 'INTUNE-03'; ControlIds = @('INTUNE-03'); Plane = 'intune'
            ResourceType = 'assignmentFilter'; ResourceId = $dn
            Action = 'POST'; Endpoint = '/beta/deviceManagement/assignmentFilters'
            Payload = $payload; BeforeState = $null; Reversibility = 'created'; IsCreate = $true; DisplayName = $dn
          })
      }
    }
  }

  # 8. INTUNE-05 (Tier A: unassigned compliance policy).
  if ((& $wantControl 'INTUNE-05') -and $auditMap.ContainsKey('INTUNE-05') -and $auditMap['INTUNE-05'].status -eq 'Drift' -and $null -ne $cache.compliancePolicies) {
    $compTpl = $Baselines.IntuneProfiles.compliance | ConvertTo-Json -Depth 20 | ConvertFrom-Json -Depth 20
    $compTpl.displayName = ([string]$compTpl.displayName -replace '^\[avd-ops\]', $script:HardeningStamp)
    $ops.Add([pscustomobject]@{
        OperationId = 'intune-05-compliance'; ControlId = 'INTUNE-05'; ControlIds = @('INTUNE-05'); Plane = 'intune'
        ResourceType = 'deviceCompliancePolicy'; ResourceId = [string]$compTpl.displayName
        Action = 'POST'; Endpoint = '/v1.0/deviceManagement/deviceCompliancePolicies'
        Payload = $compTpl; BeforeState = $null; Reversibility = 'created'; IsCreate = $true; DisplayName = [string]$compTpl.displayName
      })
  }

  # 9. INTUNE-06 (Tier B: Windows 365 provisioningPolicies + userSettings).
  if ((& $wantControl 'INTUNE-06') -and $auditMap.ContainsKey('INTUNE-06') -and $auditMap['INTUNE-06'].status -eq 'Drift' -and $tierBAllowed) {
    foreach ($pp in @($cache.win365Provisioning)) {
      if ($pp.enableSingleSignOn -ne $true) {
        $patchPp = [ordered]@{ enableSingleSignOn = $true }
        if ($pp.PSObject.Properties['domainJoinConfigurations'] -and $pp.domainJoinConfigurations) {
          $patchPp['domainJoinConfigurations'] = @($pp.domainJoinConfigurations)
        }
        if ($pp.PSObject.Properties['microsoftManagedDesktop'] -and $pp.microsoftManagedDesktop -and -not [string]::IsNullOrWhiteSpace([string]$pp.microsoftManagedDesktop.profile)) {
          $patchPp['microsoftManagedDesktop'] = $pp.microsoftManagedDesktop
        }
        $snapshotResources.Add([ordered]@{
            controlId = 'INTUNE-06'; plane = 'intune'; resourceType = 'cloudPcProvisioningPolicy'; resourceId = [string]$pp.id
            endpoint = "/v1.0/deviceManagement/virtualEndpoint/provisioningPolicies/$($pp.id)"; apiVersion = 'v1.0'; state = $pp
            parameterBag = $null; prioritySnapshot = $null; assignmentsSnapshot = $null
          })
        $ops.Add([pscustomobject]@{
            OperationId = "intune-06-pp-$($pp.id)"; ControlId = 'INTUNE-06'; ControlIds = @('INTUNE-06'); Plane = 'intune'
            ResourceType = 'cloudPcProvisioningPolicy'; ResourceId = [string]$pp.id
            Action = 'PATCH'; Endpoint = "/v1.0/deviceManagement/virtualEndpoint/provisioningPolicies/$($pp.id)"
            Payload = $patchPp; BeforeState = $pp; Reversibility = 'reversible'; IsCreate = $false
          })
      }
    }
    foreach ($us in @($cache.win365UserSettings)) {
      $freq = [string](Get-PropValue $us.restorePointSetting 'frequencyType' 'fourHours')
      if ($freq -notin @('default', 'fourHours', 'sixHours', 'twelveHours')) { $freq = 'fourHours' }
      if ($us.localAdminEnabled -ne $false -or $freq -ne [string](Get-PropValue $us.restorePointSetting 'frequencyType' '')) {
        $patchUs = [ordered]@{
          localAdminEnabled   = $false
          restorePointSetting = [ordered]@{ frequencyType = $freq }
        }
        $snapshotResources.Add([ordered]@{
            controlId = 'INTUNE-06'; plane = 'intune'; resourceType = 'cloudPcUserSetting'; resourceId = [string]$us.id
            endpoint = "/v1.0/deviceManagement/virtualEndpoint/userSettings/$($us.id)"; apiVersion = 'v1.0'; state = $us
            parameterBag = $null; prioritySnapshot = $null; assignmentsSnapshot = $null
          })
        $ops.Add([pscustomobject]@{
            OperationId = "intune-06-us-$($us.id)"; ControlId = 'INTUNE-06'; ControlIds = @('INTUNE-06'); Plane = 'intune'
            ResourceType = 'cloudPcUserSetting'; ResourceId = [string]$us.id
            Action = 'PATCH'; Endpoint = "/v1.0/deviceManagement/virtualEndpoint/userSettings/$($us.id)"
            Payload = $patchUs; BeforeState = $us; Reversibility = 'reversible'; IsCreate = $false
          })
      }
    }
  }

  # 10. M365-01 & M365-02 (SharePoint settings merged PATCH).
  $m365SpIds = @(@('M365-01', 'M365-02') | Where-Object { (& $wantControl $_) -and $auditMap.ContainsKey($_) -and $auditMap[$_].status -eq 'Drift' })
  if ($m365SpIds.Count -gt 0 -and $null -ne $cache.sharePointSettings) {
    $sp = $cache.sharePointSettings
    $spPatch = [ordered]@{}
    $spIncluded = [System.Collections.Generic.List[string]]::new()
    if ('M365-01' -in $m365SpIds) {
      $reqMatch = Get-PropValue $sp 'isRequireAcceptingUserToMatchInvitedUserEnabled' $null
      if ($null -ne $reqMatch -and $reqMatch -ne $true) {
        $spPatch['isRequireAcceptingUserToMatchInvitedUserEnabled'] = $true
        $spIncluded.Add('M365-01')
      }
      $curExts = @(Get-PropValue $sp 'excludedFileExtensionsForSyncApp' @() | ForEach-Object { ([string]$_).TrimStart('.').ToLowerInvariant() } | Where-Object { $_ })
      $unionExts = @($curExts + @('pst', 'ost') | Select-Object -Unique)
      if (('pst' -notin $curExts) -or ('ost' -notin $curExts)) {
        $spPatch['excludedFileExtensionsForSyncApp'] = $unionExts
        if ('M365-01' -notin $spIncluded) { $spIncluded.Add('M365-01') }
      }
      if ($tierBAllowed) {
        $expSharing = if ($Posture -eq 'itar-cui') { 'disabled' } else { 'existingExternalUserSharingOnly' }
        $curSharing = [string](Get-PropValue $sp 'sharingCapability' '')
        if ((Get-SharePointSharingRank $curSharing) -lt (Get-SharePointSharingRank $expSharing)) {
          $spPatch['sharingCapability'] = $expSharing
          if ('M365-01' -notin $spIncluded) { $spIncluded.Add('M365-01') }
        }
        if ((Get-PropValue $sp 'isResharingByExternalUsersEnabled') -ne $false) {
          $spPatch['isResharingByExternalUsersEnabled'] = $false
          if ('M365-01' -notin $spIncluded) { $spIncluded.Add('M365-01') }
        }
        if ((Get-PropValue $sp 'isFileActivityNotificationEnabled') -ne $true) {
          $spPatch['isFileActivityNotificationEnabled'] = $true
          if ('M365-01' -notin $spIncluded) { $spIncluded.Add('M365-01') }
        }
        if ((Get-PropValue $sp 'isUnmanagedSyncAppForTenantRestricted') -ne $true -and $AllowedDomainGuidsForSyncApp.Count -gt 0) {
          $spPatch['isUnmanagedSyncAppForTenantRestricted'] = $true
          $spPatch['allowedDomainGuidsForSyncApp'] = @($AllowedDomainGuidsForSyncApp)
          if ('M365-01' -notin $spIncluded) { $spIncluded.Add('M365-01') }
        }
      }
      else {
        $expSharing = if ($Posture -eq 'itar-cui') { 'disabled' } else { 'existingExternalUserSharingOnly' }
        $curSharing = [string](Get-PropValue $sp 'sharingCapability' '')
        if ((Get-SharePointSharingRank $curSharing) -lt (Get-SharePointSharingRank $expSharing) -or (Get-PropValue $sp 'isResharingByExternalUsersEnabled') -ne $false -or (Get-PropValue $sp 'isFileActivityNotificationEnabled') -ne $true) {
          $partialTierControls['M365-01'] = 'Tier A SharePoint flags applied; Tier B flags (sharingCapability / resharing / fileActivityNotification) remain drifted (pass -IncludeDisruptiveChanges).'
        }
      }
    }
    if ('M365-02' -in $m365SpIds -and $tierBAllowed) {
      if ((Get-PropValue $sp 'isLegacyAuthProtocolsEnabled') -ne $false) {
        $spPatch['isLegacyAuthProtocolsEnabled'] = $false
        $spIncluded.Add('M365-02')
      }
      $expWarn = if ($Posture -eq 'itar-cui') { 900 } else { 2700 }
      $expOut = if ($Posture -eq 'itar-cui') { 1200 } else { 3600 }
      $curIdle = Get-PropValue $sp 'idleSessionSignOut' $null
      $useWarn = if ($curIdle -and $curIdle.isEnabled -eq $true -and [int]$curIdle.warnAfterInSeconds -lt $expWarn) { [int]$curIdle.warnAfterInSeconds } else { $expWarn }
      $useOut = if ($curIdle -and $curIdle.isEnabled -eq $true -and [int]$curIdle.signOutAfterInSeconds -lt $expOut) { [int]$curIdle.signOutAfterInSeconds } else { $expOut }
      if (-not $curIdle -or $curIdle.isEnabled -ne $true -or [int]$curIdle.warnAfterInSeconds -gt $expWarn -or [int]$curIdle.signOutAfterInSeconds -gt $expOut) {
        $spPatch['idleSessionSignOut'] = [ordered]@{ isEnabled = $true; warnAfterInSeconds = $useWarn; signOutAfterInSeconds = $useOut }
        if ('M365-02' -notin $spIncluded) { $spIncluded.Add('M365-02') }
      }
    }
    if ($spPatch.Count -gt 0) {
      $snapshotResources.Add([ordered]@{
          controlId = [string]$spIncluded[0]; plane = 'm365'; resourceType = 'sharepointSettings'; resourceId = 'sharepointSettings'
          endpoint = '/v1.0/admin/sharepoint/settings'; apiVersion = 'v1.0'; state = $sp
          parameterBag = $null; prioritySnapshot = $null; assignmentsSnapshot = $null
        })
      $ops.Add([pscustomobject]@{
          OperationId = 'm365-sharepoint-merged'; ControlId = [string]$spIncluded[0]; ControlIds = @($spIncluded.ToArray() | Select-Object -Unique); Plane = 'm365'
          ResourceType = 'sharepointSettings'; ResourceId = 'sharepointSettings'
          Action = 'PATCH'; Endpoint = '/v1.0/admin/sharepoint/settings'; Payload = $spPatch
          BeforeState = $sp; Reversibility = 'reversible'; IsCreate = $false
        })
    }
  }

  # 11. M365-04 (EXO Audit + Modern Auth).
  if ($IncludeExoChecks -and (& $wantControl 'M365-04') -and $auditMap.ContainsKey('M365-04') -and $auditMap['M365-04'].status -eq 'Drift' -and $null -ne $cache.exoAuditConfig) {
    if ($cache.exoAuditConfig.UnifiedAuditLogIngestionEnabled -ne $true -and $cache.exoOrgConfig.IsDehydrated -ne $true) {
      $snapshotResources.Add([ordered]@{
          controlId = 'M365-04'; plane = 'm365'; resourceType = 'exoAdminAuditLogConfig'; resourceId = 'AdminAuditLogConfig'
          endpoint = 'Set-AdminAuditLogConfig'; apiVersion = 'exo'; state = $cache.exoAuditConfig
          parameterBag = @{ UnifiedAuditLogIngestionEnabled = $cache.exoAuditConfig.UnifiedAuditLogIngestionEnabled }
          prioritySnapshot = $null; assignmentsSnapshot = $null
        })
      $ops.Add([pscustomobject]@{
          OperationId = 'm365-04-audit'; ControlId = 'M365-04'; ControlIds = @('M365-04'); Plane = 'm365'
          ResourceType = 'exoAdminAuditLogConfig'; ResourceId = 'AdminAuditLogConfig'; Action = 'Set-AdminAuditLogConfig'; Endpoint = 'Set-AdminAuditLogConfig'
          Payload = @{ UnifiedAuditLogIngestionEnabled = $true }; BeforeState = $cache.exoAuditConfig; Reversibility = 'irreversible'; IsCreate = $false
        })
    }
    if ($tierBAllowed -and $cache.exoOrgConfig.OAuth2ClientProfileEnabled -ne $true) {
      $snapshotResources.Add([ordered]@{
          controlId = 'M365-04'; plane = 'm365'; resourceType = 'exoOrganizationConfig'; resourceId = 'OrganizationConfig'
          endpoint = 'Set-OrganizationConfig'; apiVersion = 'exo'; state = $cache.exoOrgConfig
          parameterBag = @{ OAuth2ClientProfileEnabled = $cache.exoOrgConfig.OAuth2ClientProfileEnabled }
          prioritySnapshot = $null; assignmentsSnapshot = $null
        })
      $ops.Add([pscustomobject]@{
          OperationId = 'm365-04-oauth2'; ControlId = 'M365-04'; ControlIds = @('M365-04'); Plane = 'm365'
          ResourceType = 'exoOrganizationConfig'; ResourceId = 'OrganizationConfig'; Action = 'Set-OrganizationConfig'; Endpoint = 'Set-OrganizationConfig'
          Payload = @{ OAuth2ClientProfileEnabled = $true }; BeforeState = $cache.exoOrgConfig; Reversibility = 'reversible'; IsCreate = $false
        })
    }
    elseif (-not $tierBAllowed -and (Get-PropValue $cache.exoOrgConfig 'OAuth2ClientProfileEnabled' $false) -ne $true) {
      $partialTierControls['M365-04'] = 'Tier A UnifiedAuditLogIngestionEnabled applied; Tier B OAuth2ClientProfileEnabled remains drifted (pass -IncludeDisruptiveChanges).'
    }
  }

  # 12. M365-05 (Teams federation + meeting policy; snapshot AllowAllKnownDomains + AllowedDomains together; never AllowPublicUsers).
  if ($IncludeTeamsChecks -and $tierBAllowed -and (& $wantControl 'M365-05') -and $auditMap.ContainsKey('M365-05') -and $auditMap['M365-05'].status -eq 'Drift') {
    $fed = $cache.teamsFederation
    $fedDrifted = $null -ne $fed -and (
      (Get-PropValue $fed 'AllowTeamsConsumer' $true) -ne $false -or
      (Get-PropValue $fed 'AllowTeamsConsumerInbound' $true) -ne $false -or
      ([string](Get-PropValue $fed 'ExternalAccessWithTrialTenants' '')) -ne 'Blocked'
    )
    if ($fedDrifted) {
      $fedBag = [ordered]@{
        AllowTeamsConsumer             = $fed.AllowTeamsConsumer
        AllowTeamsConsumerInbound      = $fed.AllowTeamsConsumerInbound
        ExternalAccessWithTrialTenants = $fed.ExternalAccessWithTrialTenants
        AllowAllKnownDomains           = (Get-PropValue $fed 'AllowAllKnownDomains' $null)
        AllowedDomains                 = (Get-PropValue $fed 'AllowedDomains' $null)
      }
      $snapshotResources.Add([ordered]@{
          controlId = 'M365-05'; plane = 'm365'; resourceType = 'teamsFederationConfiguration'; resourceId = 'Global'
          endpoint = 'Set-CsTenantFederationConfiguration'; apiVersion = 'teams'; state = $fed
          parameterBag = $fedBag; prioritySnapshot = $null; assignmentsSnapshot = $null
        })
      $fedParams = @{
        AllowTeamsConsumer             = $false
        AllowTeamsConsumerInbound      = $false
        ExternalAccessWithTrialTenants = 'Blocked'
      }
      if ($fed.PSObject.Properties['AllowedDomainsAsAList'] -and $fed.AllowedDomainsAsAList) {
        $fedParams['AllowedDomainsAsAList'] = $fed.AllowedDomainsAsAList
      }
      $ops.Add([pscustomobject]@{
          OperationId = 'm365-05-teams-fed'; ControlId = 'M365-05'; ControlIds = @('M365-05'); Plane = 'm365'
          ResourceType = 'teamsFederationConfiguration'; ResourceId = 'Global'; Action = 'Set-CsTenantFederationConfiguration'; Endpoint = 'Set-CsTenantFederationConfiguration'
          Payload = $fedParams; BeforeState = $fed; Reversibility = 'reversible'; IsCreate = $false
        })
    }

    $mtg = $cache.teamsMeetingPolicy
    $mtgDrifted = $null -ne $mtg -and (
      (Get-PropValue $mtg 'AllowExternalParticipantGiveRequestControl' $true) -ne $false -or
      ($Posture -eq 'itar-cui' -and (Get-PropValue $mtg 'AllowAnonymousUsersToJoinMeeting' $true) -ne $false)
    )
    if ($mtgDrifted) {
      $mtgBag = [ordered]@{
        AllowAnonymousUsersToJoinMeeting           = $mtg.AllowAnonymousUsersToJoinMeeting
        AllowExternalParticipantGiveRequestControl = $mtg.AllowExternalParticipantGiveRequestControl
      }
      $mtgParams = @{ Identity = 'Global'; AllowExternalParticipantGiveRequestControl = $false }
      if ($Posture -eq 'itar-cui') { $mtgParams['AllowAnonymousUsersToJoinMeeting'] = $false }
      $snapshotResources.Add([ordered]@{
          controlId = 'M365-05'; plane = 'm365'; resourceType = 'teamsMeetingPolicy'; resourceId = 'Global'
          endpoint = 'Set-CsTeamsMeetingPolicy'; apiVersion = 'teams'; state = $mtg
          parameterBag = $mtgBag; prioritySnapshot = $null; assignmentsSnapshot = $null
        })
      $ops.Add([pscustomobject]@{
          OperationId = 'm365-05-teams-mtg'; ControlId = 'M365-05'; ControlIds = @('M365-05'); Plane = 'm365'
          ResourceType = 'teamsMeetingPolicy'; ResourceId = 'Global'; Action = 'Set-CsTeamsMeetingPolicy'; Endpoint = 'Set-CsTeamsMeetingPolicy'
          Payload = $mtgParams; BeforeState = $mtg; Reversibility = 'reversible'; IsCreate = $false
        })
    }
  }

  # 13. M365-06 (EXO SMTP AUTH, RemoteDomains, Outbound Spam).
  if ($IncludeExoChecks -and $tierBAllowed -and (& $wantControl 'M365-06') -and $auditMap.ContainsKey('M365-06') -and $auditMap['M365-06'].status -eq 'Drift') {
    if ($cache.exoTransportConfig -and $cache.exoTransportConfig.SmtpClientAuthenticationDisabled -ne $true) {
      $snapshotResources.Add([ordered]@{
          controlId = 'M365-06'; plane = 'm365'; resourceType = 'exoTransportConfig'; resourceId = 'TransportConfig'
          endpoint = 'Set-TransportConfig'; apiVersion = 'exo'; state = $cache.exoTransportConfig
          parameterBag = @{ SmtpClientAuthenticationDisabled = $cache.exoTransportConfig.SmtpClientAuthenticationDisabled }
          prioritySnapshot = $null; assignmentsSnapshot = $null
        })
      $ops.Add([pscustomobject]@{
          OperationId = 'm365-06-smtp'; ControlId = 'M365-06'; ControlIds = @('M365-06'); Plane = 'm365'
          ResourceType = 'exoTransportConfig'; ResourceId = 'TransportConfig'; Action = 'Set-TransportConfig'; Endpoint = 'Set-TransportConfig'
          Payload = @{ SmtpClientAuthenticationDisabled = $true }; BeforeState = $cache.exoTransportConfig; Reversibility = 'reversible'; IsCreate = $false
        })
    }
    foreach ($rd in @($cache.exoRemoteDomains | Where-Object { $_.AutoForwardEnabled -eq $true })) {
      $snapshotResources.Add([ordered]@{
          controlId = 'M365-06'; plane = 'm365'; resourceType = 'exoRemoteDomain'; resourceId = [string]$rd.Name
          endpoint = 'Set-RemoteDomain'; apiVersion = 'exo'; state = $rd
          parameterBag = @{ Identity = [string]$rd.Name; AutoForwardEnabled = $rd.AutoForwardEnabled }
          prioritySnapshot = $null; assignmentsSnapshot = $null
        })
      $ops.Add([pscustomobject]@{
          OperationId = "m365-06-rd-$($rd.Name)"; ControlId = 'M365-06'; ControlIds = @('M365-06'); Plane = 'm365'
          ResourceType = 'exoRemoteDomain'; ResourceId = [string]$rd.Name; Action = 'Set-RemoteDomain'; Endpoint = 'Set-RemoteDomain'
          Payload = @{ Identity = [string]$rd.Name; AutoForwardEnabled = $false }; BeforeState = $rd; Reversibility = 'reversible'; IsCreate = $false
        })
    }
    foreach ($osp in @($cache.exoOutboundSpam | Where-Object { -not (Test-IsPresetSecurityPolicy $_) -and [string]$_.AutoForwardingMode -ne 'Off' })) {
      $snapshotResources.Add([ordered]@{
          controlId = 'M365-06'; plane = 'm365'; resourceType = 'exoHostedOutboundSpamFilterPolicy'; resourceId = [string]$osp.Name
          endpoint = 'Set-HostedOutboundSpamFilterPolicy'; apiVersion = 'exo'; state = $osp
          parameterBag = @{ Identity = [string]$osp.Name; AutoForwardingMode = $osp.AutoForwardingMode }
          prioritySnapshot = $null; assignmentsSnapshot = $null
        })
      $ops.Add([pscustomobject]@{
          OperationId = "m365-06-osp-$($osp.Name)"; ControlId = 'M365-06'; ControlIds = @('M365-06'); Plane = 'm365'
          ResourceType = 'exoHostedOutboundSpamFilterPolicy'; ResourceId = [string]$osp.Name; Action = 'Set-HostedOutboundSpamFilterPolicy'; Endpoint = 'Set-HostedOutboundSpamFilterPolicy'
          Payload = @{ Identity = [string]$osp.Name; AutoForwardingMode = 'Off' }; BeforeState = $osp; Reversibility = 'reversible'; IsCreate = $false
        })
    }
  }

  # 14. M365-07 (EXO DKIM enablement after CNAME verification + Anti-Phish respecting Preset Security Policies).
  if ($IncludeExoChecks -and $tierBAllowed -and (& $wantControl 'M365-07') -and $auditMap.ContainsKey('M365-07') -and $auditMap['M365-07'].status -eq 'Drift') {
    $m36507Added = $false
    $dkimBlocked = $false
    foreach ($dk in @($cache.exoDkimConfigs | Where-Object { $null -ne $_ })) {
      $dkDom = [string](Get-PropValue $dk 'Domain' '')
      $dkEn = Get-PropValue $dk 'Enabled' $false
      if ($dkDom -and $dkDom -notmatch '\.onmicrosoft\.(?:com|us)$' -and $dkEn -ne $true) {
        $domKey = $dkDom.ToLowerInvariant()
        $cnameVerified = $false
        if ($cache.verifiedDkimDomains -and $cache.verifiedDkimDomains.ContainsKey($domKey)) {
          $cnameVerified = [bool]$cache.verifiedDkimDomains[$domKey]
        }
        else {
          try {
            $s1 = @(Invoke-TenantHardeningDns -Name "selector1._domainkey.$dkDom" -RecordType 'CNAME' -DnsInvoker $DnsInvoker)
            $s2 = @(Invoke-TenantHardeningDns -Name "selector2._domainkey.$dkDom" -RecordType 'CNAME' -DnsInvoker $DnsInvoker)
            $c1 = @($s1 | Where-Object { $_ -match '^[A-Za-z0-9._-]+\.[A-Za-z]{2,}\.?$' }).Count -gt 0
            $c2 = @($s2 | Where-Object { $_ -match '^[A-Za-z0-9._-]+\.[A-Za-z]{2,}\.?$' }).Count -gt 0
            $cnameVerified = ($c1 -and $c2)
          }
          catch {
            $cnameVerified = $false
          }
        }
        if ($cnameVerified) {
          $snapshotResources.Add([ordered]@{
              controlId = 'M365-07'; plane = 'm365'; resourceType = 'exoDkimSigningConfig'; resourceId = $dkDom
              endpoint = 'Set-DkimSigningConfig'; apiVersion = 'exo'; state = $dk
              parameterBag = @{ Identity = $dkDom; Enabled = $dkEn }
              prioritySnapshot = $null; assignmentsSnapshot = $null
            })
          $ops.Add([pscustomobject]@{
              OperationId = "m365-07-dkim-$dkDom"; ControlId = 'M365-07'; ControlIds = @('M365-07'); Plane = 'm365'
              ResourceType = 'exoDkimSigningConfig'; ResourceId = $dkDom; Action = 'Set-DkimSigningConfig'; Endpoint = 'Set-DkimSigningConfig'
              Payload = @{ Identity = $dkDom; Enabled = $true }; BeforeState = $dk; Reversibility = 'reversible'; IsCreate = $false
            })
          $m36507Added = $true
        }
        else {
          Write-Warning "Skipping DKIM enablement for '$dkDom': selector1/selector2._domainkey.$dkDom CNAMEs could not be verified."
          $dkimBlocked = $true
        }
      }
    }
    foreach ($ap in @($cache.exoAntiPhish | Where-Object { $null -ne $_ -and -not (Test-IsPresetSecurityPolicy $_) })) {
      $apName = [string](Get-PropValue $ap 'Name' '')
      $apSpoof = Get-PropValue $ap 'EnableSpoofIntelligence' $false
      $apDmarc = Get-PropValue $ap 'HonorDmarcPolicy' $false
      $apMib = Get-PropValue $ap 'EnableMailboxIntelligenceProtection' $false
      $needMdo = ($Capabilities.mdoP1 -eq $true -or $Capabilities.mdoP2 -eq $true) -and ($apMib -ne $true)
      if ($apSpoof -ne $true -or $apDmarc -ne $true -or $needMdo) {
        $apBag = @{ Identity = $apName; EnableSpoofIntelligence = $apSpoof; HonorDmarcPolicy = $apDmarc }
        $apPayload = @{ Identity = $apName; EnableSpoofIntelligence = $true; HonorDmarcPolicy = $true }
        if ($needMdo) {
          $apBag['EnableMailboxIntelligenceProtection'] = $apMib
          $apPayload['EnableMailboxIntelligenceProtection'] = $true
        }
        $snapshotResources.Add([ordered]@{
            controlId = 'M365-07'; plane = 'm365'; resourceType = 'exoAntiPhishPolicy'; resourceId = $apName
            endpoint = 'Set-AntiPhishPolicy'; apiVersion = 'exo'; state = $ap
            parameterBag = $apBag
            prioritySnapshot = $null; assignmentsSnapshot = $null
          })
        $ops.Add([pscustomobject]@{
            OperationId = "m365-07-ap-$apName"; ControlId = 'M365-07'; ControlIds = @('M365-07'); Plane = 'm365'
            ResourceType = 'exoAntiPhishPolicy'; ResourceId = $apName; Action = 'Set-AntiPhishPolicy'; Endpoint = 'Set-AntiPhishPolicy'
            Payload = $apPayload
            BeforeState = $ap; Reversibility = 'reversible'; IsCreate = $false
          })
        $m36507Added = $true
      }
    }
    if ($dkimBlocked -and -not $m36507Added) {
      $updatedControls['M365-07'] = 'BlockedPrerequisite'
    }
    elseif ($dkimBlocked) {
      $partialTierControls['M365-07'] = 'Anti-Phish applied; DKIM enablement skipped until selector1/selector2._domainkey CNAMEs resolve.'
    }
  }

  # WhatIf mode: do not write files or mutate tenant; mark planned controls.
  if ($mode -eq 'whatif') {
    $plannedControls = [System.Collections.Generic.HashSet[string]]::new()
    foreach ($op in $ops) {
      $opEndpoint = [string](Get-PropValue $op 'Endpoint' $op.Action)
      if ($PSCmdlet.ShouldProcess("$($op.Plane):$($op.ResourceId)", "$($op.Action) $opEndpoint")) {
        foreach ($cid in $op.ControlIds) { $null = $plannedControls.Add($cid) }
      }
      else {
        foreach ($cid in $op.ControlIds) { $null = $plannedControls.Add($cid) }
      }
    }
    foreach ($cr in $AuditResult.Controls) {
      if ($updatedControls.ContainsKey($cr.controlId)) {
        $cr.status = $updatedControls[$cr.controlId]
      }
      elseif ($plannedControls.Contains($cr.controlId)) {
        $cr.status = 'Planned'
      }
    }
    return [pscustomobject]@{
      SnapshotPath   = $null
      SnapshotSha256 = $null
      JournalPath    = $null
      ReceiptPath    = $null
      Operations     = @($ops.ToArray())
      Succeeded      = 0
      Failed         = 0
      Skipped        = $ops.Count
    }
  }

  # Execute apply with 3-artifact durability.
  $runDir = Join-Path $Preflight.SnapshotDir $ExecutionId
  if (-not (Test-Path -LiteralPath $runDir)) {
    $null = New-Item -ItemType Directory -Path $runDir -Force -ErrorAction Stop
  }
  Set-TenantHardeningRestrictedPermission -Path $runDir -IsDirectory -Confirm:$false

  $snapshotPath = Join-Path $runDir 'pre-change-snapshot.json'
  $journalPath = Join-Path $runDir 'apply-journal.jsonl'
  $receiptPath = Join-Path $runDir 'apply-receipt.json'

  $snapshotObj = [ordered]@{
    schema         = 'avd-ops-tenant-hardening-snapshot/v1'
    executionId    = $ExecutionId
    createdUtc     = [datetime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
    createdByOid   = $Preflight.OperatorOid
    tenantId       = $Preflight.TenantId
    cloud          = $Cloud
    subscriptionId = $Preflight.SubscriptionId
    posture        = $Posture
    resources      = @($snapshotResources.ToArray())
  }
  $snapshotJson = $snapshotObj | ConvertTo-Json -Depth 30
  [System.IO.File]::WriteAllText($snapshotPath, $snapshotJson, [System.Text.UTF8Encoding]::new($false))
  Set-TenantHardeningRestrictedPermission -Path $snapshotPath -Confirm:$false
  $snapshotSha256 = Get-StringSha256Hex -Text $snapshotJson
  Write-Host "Pre-change snapshot written: $snapshotPath" -ForegroundColor Cyan
  Write-Host "Snapshot SHA-256: $snapshotSha256" -ForegroundColor Yellow

  $createdResources = [System.Collections.Generic.List[object]]::new()
  $succeeded = 0
  $failed = 0
  $skipped = 0
  $remediatedIds = [System.Collections.Generic.HashSet[string]]::new()

  foreach ($op in $ops) {
    $beforeHash = Get-ObjectCanonicalSha256 -Value $op.BeforeState
    if (-not $PSCmdlet.ShouldProcess("$($op.Plane):$($op.ResourceId)", "$($op.Action)")) {
      Add-JournalLine -JournalPath $journalPath -Entry ([ordered]@{
          schema = 'avd-ops-tenant-hardening-journal-entry/v1'; executionId = $ExecutionId; controlId = $op.ControlId
          operationId = $op.OperationId; plane = $op.Plane; resourceId = $op.ResourceId; action = $op.Action
          beforeHash = $beforeHash; observedAfterHash = $null; createdResourceId = $null
          status = 'skipped'; timestampUtc = [datetime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ'); reversibility = $op.Reversibility
        })
      $skipped++
      continue
    }

    Add-JournalLine -JournalPath $journalPath -Entry ([ordered]@{
        schema = 'avd-ops-tenant-hardening-journal-entry/v1'; executionId = $ExecutionId; controlId = $op.ControlId
        operationId = $op.OperationId; plane = $op.Plane; resourceId = $op.ResourceId; action = $op.Action
        beforeHash = $beforeHash; observedAfterHash = $null; createdResourceId = $null
        status = 'planned'; timestampUtc = [datetime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ'); reversibility = $op.Reversibility
      })

    try {
      $resp = $null
      if ($op.Action -in @('PATCH', 'PUT', 'POST')) {
        $resp = Invoke-TenantHardeningGraph -Uri $op.Endpoint -Method $op.Action -Body $op.Payload -Mode 'apply' -GraphInvoker $GraphInvoker
      }
      elseif ($op.Plane -eq 'm365' -and $op.Action -like 'Set-Cs*') {
        $resp = Invoke-TenantHardeningTeams -Command $op.Action -Parameters $op.Payload -Mode 'apply' -TeamsInvoker $TeamsInvoker
      }
      else {
        $resp = Invoke-TenantHardeningExo -Command $op.Action -Parameters $op.Payload -Mode 'apply' -ExoInvoker $ExoInvoker
      }

      $createdId = if ($op.IsCreate -and $resp -and $resp.PSObject.Properties['id'] -and $resp.id) { [string]$resp.id } else { $null }
      $afterValue = $resp
      if ($null -eq $afterValue -and $op.Action -in @('PATCH', 'PUT') -and ($op.Endpoint -like '/v1.0/*' -or $op.Endpoint -like '/beta/*')) {
        $getUri = if ($op.Endpoint -eq '/v1.0/deviceManagement') { '/v1.0/deviceManagement/settings' } else { $op.Endpoint }
        try {
          $afterValue = Invoke-TenantHardeningGraph -Uri $getUri -Method 'GET' -Mode 'audit' -GraphInvoker $GraphInvoker
        }
        catch {
          $afterValue = $null
        }
      }
      if ($op.OperationId -eq 'entra-authz-merged' -and ($op.Payload -is [System.Collections.IDictionary]) -and $op.Payload.Contains('guestUserRoleId') -and $op.Payload.Contains('allowInvitesFrom') -and $null -ne $afterValue) {
        $expectedInvites = [string]$op.Payload['allowInvitesFrom']
        $actualInvites = [string](Get-PropValue $afterValue 'allowInvitesFrom' '')
        if ($actualInvites -ne $expectedInvites) {
          $followResp = Invoke-TenantHardeningGraph -Uri $op.Endpoint -Method 'PATCH' -Body ([ordered]@{ allowInvitesFrom = $expectedInvites }) -Mode 'apply' -GraphInvoker $GraphInvoker
          $afterValue = $followResp
          if ($null -eq $afterValue) {
            try {
              $afterValue = Invoke-TenantHardeningGraph -Uri $op.Endpoint -Method 'GET' -Mode 'audit' -GraphInvoker $GraphInvoker
            }
            catch {
              $afterValue = $null
            }
          }
          if ($null -ne $afterValue -and [string](Get-PropValue $afterValue 'allowInvitesFrom' '') -ne $expectedInvites) {
            Write-Warning "Operation '$($op.OperationId)': allowInvitesFrom remained '$(Get-PropValue $afterValue 'allowInvitesFrom' '')' after follow-up PATCH (expected '$expectedInvites')."
          }
        }
      }
      if ($null -eq $afterValue -and $op.Action -notin @('PATCH', 'PUT')) {
        $afterValue = $op.Payload
      }
      $afterHash = if ($null -ne $afterValue) { Get-ObjectCanonicalSha256 -Value $afterValue } else { $null }
      Add-JournalLine -JournalPath $journalPath -Entry ([ordered]@{
          schema = 'avd-ops-tenant-hardening-journal-entry/v1'; executionId = $ExecutionId; controlId = $op.ControlId
          operationId = $op.OperationId; plane = $op.Plane; resourceId = $op.ResourceId; action = $op.Action
          beforeHash = $beforeHash; observedAfterHash = $afterHash; createdResourceId = $createdId
          status = 'succeeded'; timestampUtc = [datetime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ'); reversibility = $op.Reversibility
        })
      if ($op.IsCreate -and $createdId) {
        $createdResources.Add([ordered]@{
            controlId = $op.ControlId; plane = $op.Plane; resourceType = $op.ResourceType
            id = $createdId; displayName = [string]$op.DisplayName; stamp = $script:HardeningStamp
          })
      }
      foreach ($cid in $op.ControlIds) { $null = $remediatedIds.Add($cid) }
      $succeeded++
    }
    catch {
      $errDetail = if ($_.ErrorDetails -and $_.ErrorDetails.Message) { "$($_.Exception.Message) ($($_.ErrorDetails.Message))" } else { $_.Exception.Message }
      Write-Warning "Operation '$($op.OperationId)' ($($op.ControlId)) failed: $errDetail"
      Add-JournalLine -JournalPath $journalPath -Entry ([ordered]@{
          schema = 'avd-ops-tenant-hardening-journal-entry/v1'; executionId = $ExecutionId; controlId = $op.ControlId
          operationId = $op.OperationId; plane = $op.Plane; resourceId = $op.ResourceId; action = $op.Action
          beforeHash = $beforeHash; observedAfterHash = $null; createdResourceId = $null
          status = 'failed'; timestampUtc = [datetime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ'); reversibility = $op.Reversibility
        })
      $failed++
      foreach ($cid in $op.ControlIds) {
        $updatedControls[$cid] = 'Failed'
        $failedMessages[$cid] = $errDetail
      }
    }
  }

  foreach ($cr in $AuditResult.Controls) {
    if ($updatedControls.ContainsKey($cr.controlId)) {
      $cr.status = $updatedControls[$cr.controlId]
      if ($failedMessages.ContainsKey($cr.controlId)) {
        $failNote = "Apply failed: $($failedMessages[$cr.controlId])"
        $cr.details = "$($cr.details) $failNote"
        $cr.findings = @($cr.findings) + @($failNote)
      }
    }
    elseif ($remediatedIds.Contains($cr.controlId)) {
      if ($partialTierControls.ContainsKey($cr.controlId)) {
        $cr.status = 'Drift'
        $pNote = [string]$partialTierControls[$cr.controlId]
        $cr.details = "$($cr.details) $pNote"
        $cr.findings = @($cr.findings) + @($pNote)
      }
      else {
        $cr.status = 'Remediated'
      }
    }
  }

  $journalSha = if (Test-Path -LiteralPath $journalPath) {
    Get-StringSha256Hex -Text ([System.IO.File]::ReadAllText($journalPath, [System.Text.UTF8Encoding]::new($false)))
  }
  else {
    Get-StringSha256Hex -Text ''
  }

  $receiptObj = [ordered]@{
    schema           = 'avd-ops-tenant-hardening-receipt/v1'
    executionId      = $ExecutionId
    completedUtc     = [datetime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
    tenantId         = $Preflight.TenantId
    cloud            = $Cloud
    snapshotSha256   = $snapshotSha256
    journalSha256    = $journalSha
    createdResources = @($createdResources.ToArray())
    summary          = [ordered]@{
      succeeded = $succeeded
      failed    = $failed
      skipped   = $skipped
    }
  }
  $receiptJson = $receiptObj | ConvertTo-Json -Depth 30
  [System.IO.File]::WriteAllText($receiptPath, $receiptJson, [System.Text.UTF8Encoding]::new($false))
  Set-TenantHardeningRestrictedPermission -Path $receiptPath -Confirm:$false

  return [pscustomobject]@{
    SnapshotPath   = $snapshotPath
    SnapshotSha256 = $snapshotSha256
    JournalPath    = $journalPath
    ReceiptPath    = $receiptPath
    Operations     = @($ops.ToArray())
    Succeeded      = $succeeded
    Failed         = $failed
    Skipped        = $skipped
  }
}

# =====================================================================
# Rollback Engine (Drift-Checked + Interrupted-Run Recovery)
# =====================================================================

function Get-WritableRollbackBody {
  param(
    [Parameter(Mandatory)] $State,
    [Parameter(Mandatory)][string] $ResourceType
  )
  $readOnly = @('id', 'createdDateTime', 'modifiedDateTime', 'lastModifiedDateTime', 'version', 'priority', 'deviceEnrollmentConfigurationType', '@odata.context', 'templateId')
  $keepOdataType = ($ResourceType -in @('authenticationMethodConfiguration', 'deviceEnrollmentLimitConfiguration', 'deviceEnrollmentPlatformRestrictionConfiguration', 'deviceEnrollmentPlatformRestrictionsConfiguration'))
  $body = [ordered]@{}
  if ($null -eq $State) { return $body }
  foreach ($p in $State.PSObject.Properties) {
    $name = [string]$p.Name
    if ($name -in $readOnly) { continue }
    if ($name -eq '@odata.type' -and -not $keepOdataType) { continue }
    if ($ResourceType -eq 'cloudPcProvisioningPolicy') {
      $allowed = @('displayName', 'description', 'provisioningType', 'imageId', 'imageDisplayName', 'imageType', 'enableSingleSignOn', 'domainJoinConfigurations', 'microsoftManagedDesktop', 'windowsSetting', 'autopatch')
      if ($name -notin $allowed) { continue }
      if ($name -eq 'microsoftManagedDesktop' -and $null -ne $p.Value) {
        $mmdProfile = Get-PropValue $p.Value 'profile' $null
        if ([string]::IsNullOrWhiteSpace([string]$mmdProfile)) { continue }
      }
    }
    elseif ($ResourceType -eq 'cloudPcUserSetting') {
      $allowed = @('displayName', 'selfServiceEnabled', 'localAdminEnabled', 'restorePointSetting', 'crossRegionDisasterRecoverySetting')
      if ($name -notin $allowed) { continue }
    }
    elseif ($ResourceType -eq 'conditionalAccessPolicy') {
      $allowed = @('displayName', 'state', 'conditions', 'grantControls', 'sessionControls')
      if ($name -notin $allowed) { continue }
    }
    elseif ($ResourceType -eq 'adminConsentRequestPolicy') {
      $allowed = @('isEnabled', 'notifyReviewers', 'remindersEnabled', 'requestDurationInDays', 'reviewers')
      if ($name -notin $allowed) { continue }
    }
    $body[$name] = $p.Value
  }
  return $body
}

function Invoke-TenantHardeningRollback {
  <#
    Rolls back mutations recorded in pre-change-snapshot.json, apply-journal.jsonl,
    and optional apply-receipt.json (supporting interrupted-run recovery when receipt is missing).
    Verifies -ExpectedSnapshotSha256, tenant/cloud binding, post-apply live drift against
    observedAfterHash, refuses unsafe reverts, and never deletes default* Intune singletons.
  #>
  [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
  param(
    [Parameter(Mandatory)][string] $SnapshotFile,
    [string] $ExpectedSnapshotSha256 = '',
    [Parameter(Mandatory)] $Preflight,
    [scriptblock] $GraphInvoker = $null,
    [scriptblock] $ExoInvoker = $null,
    [scriptblock] $TeamsInvoker = $null
  )
  if (-not (Test-Path -LiteralPath $SnapshotFile)) {
    throw "Snapshot file not found: '$SnapshotFile'."
  }
  if (Test-PathHasReparsePoint -Path $SnapshotFile) {
    throw "Refusing symlink/reparse point snapshot file '$SnapshotFile'."
  }

  $rawSnap = [System.IO.File]::ReadAllText($SnapshotFile, [System.Text.UTF8Encoding]::new($false))
  $actualSha = Get-StringSha256Hex -Text $rawSnap
  if ($ExpectedSnapshotSha256 -and $actualSha -ne $ExpectedSnapshotSha256.Trim().ToLowerInvariant()) {
    throw "Snapshot SHA-256 mismatch: expected '$ExpectedSnapshotSha256', actual '$actualSha'."
  }

  $snap = $rawSnap | ConvertFrom-Json -Depth 30
  if ($snap.tenantId.ToLowerInvariant() -ne $Preflight.TenantId.ToLowerInvariant()) {
    throw "Snapshot tenant '$($snap.tenantId)' does not match signed-in tenant '$($Preflight.TenantId)'."
  }
  if ($snap.cloud -ne $Preflight.Cloud) {
    throw "Snapshot cloud '$($snap.cloud)' does not match -Cloud '$($Preflight.Cloud)'."
  }

  $snapDir = Split-Path -Parent $SnapshotFile
  $journalPath = Join-Path $snapDir 'apply-journal.jsonl'
  $receiptPath = Join-Path $snapDir 'apply-receipt.json'

  $journalEntries = @()
  if (Test-Path -LiteralPath $journalPath) {
    $journalEntries = @(Get-Content -LiteralPath $journalPath | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json -Depth 20 })
  }
  $receipt = if (Test-Path -LiteralPath $receiptPath) {
    Get-Content -LiteralPath $receiptPath -Raw | ConvertFrom-Json -Depth 30
  }
  else { $null }

  $restored = 0
  $deleted = 0
  $refused = [System.Collections.Generic.List[string]]::new()

  # Check post-apply drift on modified resources using latest succeeded journal observedAfterHash.
  $latestByResource = @{}
  foreach ($je in $journalEntries) {
    if ($je.status -eq 'succeeded') {
      $latestByResource["$($je.plane):$($je.resourceId)"] = $je
    }
  }

  foreach ($res in @($snap.resources)) {
    # Unsafe revert guard 1: never turn UnifiedAuditLogIngestionEnabled back off.
    if ($res.resourceType -eq 'exoAdminAuditLogConfig' -and $res.parameterBag -and (Get-PropValue $res.parameterBag 'UnifiedAuditLogIngestionEnabled' $null) -eq $false) {
      $refused.Add('Refused unsafe revert: UnifiedAuditLogIngestionEnabled cannot be rolled back to false.')
      continue
    }
    # Unsafe revert guard 2: never re-enable Security Defaults if enabled CA policies exist.
    if ($res.resourceType -eq 'identitySecurityDefaultsEnforcementPolicy' -and $res.state -and (Get-PropValue $res.state 'isEnabled' $false) -eq $true) {
      $caList = @(Invoke-TenantHardeningGraph -Uri '/v1.0/identity/conditionalAccess/policies' -Method 'GET' -Mode 'audit' -GraphInvoker $GraphInvoker)
      if (@($caList | Where-Object { $null -ne $_ -and (Get-PropValue $_ 'state' '') -eq 'enabled' }).Count -gt 0) {
        $refused.Add('Refused unsafe revert: cannot re-enable Security Defaults while enabled Conditional Access policies exist.')
        continue
      }
    }

    # Post-apply drift detection for Graph resources when observedAfterHash was recorded.
    $jKey = "$($res.plane):$($res.resourceId)"
    if ($res.plane -in @('entra', 'intune', 'm365') -and ($res.endpoint -like '/v1.0/*' -or $res.endpoint -like '/beta/*') -and $latestByResource.ContainsKey($jKey)) {
      $je = $latestByResource[$jKey]
      if ($je.observedAfterHash) {
        $live = Invoke-TenantHardeningGraph -Uri $res.endpoint -Method 'GET' -Mode 'audit' -GraphInvoker $GraphInvoker
        $liveHash = Get-ObjectCanonicalSha256 -Value $live
        if ($liveHash -and $liveHash -ne $je.observedAfterHash) {
          throw "Post-apply drift detected on '$($res.resourceId)' ($($res.endpoint)): live hash '$liveHash' differs from journal observedAfterHash '$($je.observedAfterHash)'. Aborting rollback."
        }
      }
    }

    if (-not $PSCmdlet.ShouldProcess("$($res.plane):$($res.resourceId)", 'Restore pre-change state')) { continue }

    switch ($res.resourceType) {
      'authorizationPolicy' {
        $body = [ordered]@{}
        foreach ($propName in @('allowEmailVerifiedUsersToJoinOrganization', 'allowedToSignUpEmailBasedSubscriptions', 'allowInvitesFrom', 'blockMsolPowerShell', 'guestUserRoleId', 'allowUserConsentForRiskyApps', 'defaultUserRolePermissions')) {
          if ($null -ne $res.state -and $res.state.PSObject.Properties[$propName]) {
            $body[$propName] = $res.state.$propName
          }
        }
        $rbResp = Invoke-TenantHardeningGraph -Uri $res.endpoint -Method 'PATCH' -Body $body -Mode 'rollback' -GraphInvoker $GraphInvoker
        if ($body.Contains('guestUserRoleId') -and $body.Contains('allowInvitesFrom')) {
          $rbAfter = $rbResp
          if ($null -eq $rbAfter) {
            try {
              $rbAfter = Invoke-TenantHardeningGraph -Uri $res.endpoint -Method 'GET' -Mode 'audit' -GraphInvoker $GraphInvoker
            }
            catch {
              $rbAfter = $null
            }
          }
          if ($null -ne $rbAfter -and [string](Get-PropValue $rbAfter 'allowInvitesFrom' '') -ne [string]$body['allowInvitesFrom']) {
            $null = Invoke-TenantHardeningGraph -Uri $res.endpoint -Method 'PATCH' -Body ([ordered]@{ allowInvitesFrom = $body['allowInvitesFrom'] }) -Mode 'rollback' -GraphInvoker $GraphInvoker
          }
        }
        $restored++
      }
      'adminConsentRequestPolicy' {
        $acBody = Get-WritableRollbackBody -State $res.state -ResourceType 'adminConsentRequestPolicy'
        $null = Invoke-TenantHardeningGraph -Uri $res.endpoint -Method 'PUT' -Body $acBody -Mode 'rollback' -GraphInvoker $GraphInvoker
        $restored++
      }
      'deviceManagementSettings' {
        $sbd = Get-PropValue $res.state 'secureByDefault' $false
        $null = Invoke-TenantHardeningGraph -Uri '/v1.0/deviceManagement' -Method 'PATCH' -Body @{ settings = @{ secureByDefault = $sbd } } -Mode 'rollback' -GraphInvoker $GraphInvoker
        $restored++
      }
      { $_ -in @('deviceEnrollmentLimitConfiguration', 'deviceEnrollmentPlatformRestrictionConfiguration', 'deviceEnrollmentPlatformRestrictionsConfiguration', 'deviceEnrollmentConfigurationList') } {
        if ($res.resourceType -ne 'deviceEnrollmentConfigurationList') {
          $deBody = Get-WritableRollbackBody -State $res.state -ResourceType $res.resourceType
          $null = Invoke-TenantHardeningGraph -Uri $res.endpoint -Method 'PATCH' -Body $deBody -Mode 'rollback' -GraphInvoker $GraphInvoker
          $restored++
        }
        foreach ($ps in @($res.prioritySnapshot)) {
          $psId = [string](Get-PropValue $ps 'id' '')
          if ($psId -and -not (Test-IsDefaultEnrollmentConfig -Id $psId)) {
            $null = Invoke-TenantHardeningGraph -Uri "/beta/deviceManagement/deviceEnrollmentConfigurations/$psId/setPriority" -Method 'POST' -Body @{ priority = [int](Get-PropValue $ps 'priority' 0) } -Mode 'rollback' -GraphInvoker $GraphInvoker
          }
        }
        foreach ($as in @($res.assignmentsSnapshot)) {
          $asId = [string](Get-PropValue $as 'id' '')
          if ($asId) {
            $null = Invoke-TenantHardeningGraph -Uri "/beta/deviceManagement/deviceEnrollmentConfigurations/$asId/assign" -Method 'POST' -Body @{ enrollmentConfigurationAssignments = @(Get-PropValue $as 'assignments' @()) } -Mode 'rollback' -GraphInvoker $GraphInvoker
          }
        }
      }
      { $_ -in @('sharepointSettings', 'cloudPcProvisioningPolicy', 'cloudPcUserSetting', 'authenticationMethodConfiguration', 'conditionalAccessPolicy') } {
        $wb = Get-WritableRollbackBody -State $res.state -ResourceType $res.resourceType
        $null = Invoke-TenantHardeningGraph -Uri $res.endpoint -Method 'PATCH' -Body $wb -Mode 'rollback' -GraphInvoker $GraphInvoker
        $restored++
      }
      { $_ -in @('teamsFederationConfiguration', 'teamsMeetingPolicy') } {
        $bag = @{}
        foreach ($p in $res.parameterBag.PSObject.Properties) {
          if ($p.Name -eq 'AllowPublicUsers') { continue }
          if ($null -ne $p.Value) { $bag[$p.Name] = $p.Value }
        }
        $null = Invoke-TenantHardeningTeams -Command $res.endpoint -Parameters $bag -Mode 'rollback' -TeamsInvoker $TeamsInvoker
        $restored++
      }
      { $_ -like 'exo*' } {
        $bag = @{}
        foreach ($p in $res.parameterBag.PSObject.Properties) {
          if ($p.Name -eq 'UnifiedAuditLogIngestionEnabled' -and $p.Value -eq $false) { continue }
          if ($null -ne $p.Value) { $bag[$p.Name] = $p.Value }
        }
        if ($bag.Count -gt 0) {
          $null = Invoke-TenantHardeningExo -Command $res.endpoint -Parameters $bag -Mode 'rollback' -ExoInvoker $ExoInvoker
          $restored++
        }
      }
    }
  }

  # Collect created resources from receipt AND journal (for interrupted-run recovery).
  $toDelete = [System.Collections.Generic.List[object]]::new()
  $seenDel = @{}
  if ($receipt -and $receipt.createdResources) {
    foreach ($cr in @($receipt.createdResources)) {
      if ($cr.id -and -not $seenDel.ContainsKey($cr.id)) {
        $seenDel[$cr.id] = $true
        $toDelete.Add($cr)
      }
    }
  }
  foreach ($je in $journalEntries) {
    if ($je.status -eq 'succeeded' -and $je.reversibility -eq 'created' -and $je.createdResourceId -and -not $seenDel.ContainsKey($je.createdResourceId)) {
      $seenDel[$je.createdResourceId] = $true
      $toDelete.Add([pscustomobject]@{
          controlId = $je.controlId; plane = $je.plane; id = $je.createdResourceId; displayName = $je.resourceId; stamp = $script:HardeningStamp
        })
    }
  }

  foreach ($item in $toDelete) {
    if (Test-IsDefaultEnrollmentConfig -Id ([string]$item.id)) {
      $refused.Add("Refused deleting Intune singleton '$($item.id)'.")
      continue
    }
    if ($item.displayName -and -not ([string]$item.displayName).StartsWith($script:HardeningStamp)) {
      $refused.Add("Refused deleting unstamped resource '$($item.id)' ('$($item.displayName)').")
      continue
    }
    $delUri = switch ($item.controlId) {
      'ENTRA-13' { "/v1.0/identity/conditionalAccess/policies/$($item.id)" }
      'INTUNE-02' { "/beta/deviceManagement/deviceEnrollmentConfigurations/$($item.id)" }
      'INTUNE-03' { "/beta/deviceManagement/assignmentFilters/$($item.id)" }
      'INTUNE-05' { "/v1.0/deviceManagement/deviceCompliancePolicies/$($item.id)" }
      default { $null }
    }
    if ($delUri -and $PSCmdlet.ShouldProcess($delUri, 'Delete created hardening resource')) {
      $null = Invoke-TenantHardeningGraph -Uri $delUri -Method 'DELETE' -Mode 'rollback' -GraphInvoker $GraphInvoker
      $deleted++
    }
  }

  return [pscustomobject]@{
    SnapshotSha256 = $actualSha
    Restored       = $restored
    Deleted        = $deleted
    Refused        = @($refused.ToArray())
  }
}

# =====================================================================
# Report & Checklist Export (Redacted by Default)
# =====================================================================

function Export-TenantHardeningArtifacts {
  <#
    Emits scorecard.json (matching contracts/schemas/tenant-hardening-report.schema.json),
    scorecard.md, and manual-portal-checklist.md into OutputDir. Redacted by default unless
    -IncludeRawIdentifiers is set.
  #>
  [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Required public module function name.')]
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string] $OutputDir,
    [Parameter(Mandatory)][string] $ExecutionId,
    [Parameter(Mandatory)][ValidateSet('audit', 'apply', 'whatif', 'rollback')][string] $Mode,
    [Parameter(Mandatory)][ValidateSet('commercial', 'usgov')][string] $Cloud,
    [Parameter(Mandatory)][ValidateSet('standard', 'itar-cui')][string] $Posture,
    [Parameter(Mandatory)] $Preflight,
    [Parameter(Mandatory)] $Capabilities,
    [Parameter(Mandatory)][AllowEmptyCollection()][object[]] $Controls,
    [string[]] $ExtraTerms = @(),
    [switch] $IncludeRawIdentifiers
  )
  if (-not (Test-Path -LiteralPath $OutputDir)) {
    $null = New-Item -ItemType Directory -Path $OutputDir -Force -ErrorAction Stop
  }
  Set-TenantHardeningRestrictedPermission -Path $OutputDir -IsDirectory -Confirm:$false

  $redactedFlag = (-not [bool]$IncludeRawIdentifiers)

  # Build status summary counts.
  $byStatus = [ordered]@{}
  foreach ($cr in $Controls) {
    $st = [string]$cr.status
    if (-not $byStatus.Contains($st)) { $byStatus[$st] = 0 }
    $byStatus[$st] = $byStatus[$st] + 1
  }

  $rawReport = [ordered]@{
    schema       = 'avd-ops-tenant-hardening-report/v1'
    generatedUtc = [datetime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
    executionId  = $ExecutionId
    mode         = $Mode
    cloud        = $Cloud
    posture      = $Posture
    redacted     = $redactedFlag
    tenant       = [ordered]@{
      tenantId       = $Preflight.TenantId
      subscriptionId = $Preflight.SubscriptionId
      operatorOid    = $Preflight.OperatorOid
    }
    capabilities = $Capabilities
    summary      = [ordered]@{
      total    = @($Controls).Count
      byStatus = $byStatus
    }
    controls     = @($Controls)
  }

  $redactionState = @{}
  $finalReport = ConvertTo-RedactedValue -Value $rawReport -IncludeRawIdentifiers:$IncludeRawIdentifiers -ExtraTerms $ExtraTerms -RedactionState $redactionState

  $jsonPath = Join-Path $OutputDir 'scorecard.json'
  $mdPath = Join-Path $OutputDir 'scorecard.md'
  $checklistPath = Join-Path $OutputDir 'manual-portal-checklist.md'

  $jsonText = $finalReport | ConvertTo-Json -Depth 30
  [System.IO.File]::WriteAllText($jsonPath, $jsonText, [System.Text.UTF8Encoding]::new($false))
  Set-TenantHardeningRestrictedPermission -Path $jsonPath -Confirm:$false

  # scorecard.md
  $mdLines = [System.Collections.Generic.List[string]]::new()
  $mdLines.Add('# Cross-Plane Tenant Hardening Scorecard')
  $mdLines.Add('')
  $mdLines.Add("- Execution ID: ``$($finalReport.executionId)``")
  $mdLines.Add("- Mode: ``$($finalReport.mode)`` | Cloud: ``$($finalReport.cloud)`` | Posture: ``$($finalReport.posture)`` | Redacted: ``$($finalReport.redacted)``")
  $mdLines.Add("- Tenant: ``$($finalReport.tenant.tenantId)`` | Operator: ``$($finalReport.tenant.operatorOid)``")
  $mdLines.Add('')
  $mdLines.Add('| Control | Domain | Tier | Status | Details |')
  $mdLines.Add('|---|---|---|---|---|')
  foreach ($cr in $finalReport.controls) {
    $titleSafe = ConvertTo-SafeMarkdownText -Text $cr.title
    $detSafe = ConvertTo-SafeMarkdownText -Text $cr.details
    $mdLines.Add("| $($cr.controlId) | $($cr.domain) | $($cr.tier) | **$($cr.status)** | ${titleSafe}: $detSafe |")
  }
  [System.IO.File]::WriteAllText($mdPath, ($mdLines -join "`n") + "`n", [System.Text.UTF8Encoding]::new($false))
  Set-TenantHardeningRestrictedPermission -Path $mdPath -Confirm:$false

  # manual-portal-checklist.md
  $chkLines = [System.Collections.Generic.List[string]]::new()
  $chkLines.Add('# Manual Portal & Verification Checklist')
  $chkLines.Add('')
  foreach ($cr in $finalReport.controls) {
    if ($cr.manualSteps -and @($cr.manualSteps).Count -gt 0) {
      $chkLines.Add("## $($cr.controlId): $(ConvertTo-SafeMarkdownText -Text $cr.title)")
      foreach ($ms in $cr.manualSteps) {
        $chkLines.Add("- [ ] $(ConvertTo-SafeMarkdownText -Text $ms)")
      }
      $chkLines.Add('')
    }
  }
  if ($chkLines.Count -eq 2) {
    $chkLines.Add('- No manual portal follow-up items generated for this scope.')
  }
  [System.IO.File]::WriteAllText($checklistPath, ($chkLines -join "`n") + "`n", [System.Text.UTF8Encoding]::new($false))
  Set-TenantHardeningRestrictedPermission -Path $checklistPath -Confirm:$false

  return [pscustomobject]@{
    ScorecardJsonPath       = $jsonPath
    ScorecardMarkdownPath   = $mdPath
    ManualChecklistPath     = $checklistPath
    Report                  = $finalReport
  }
}

# =====================================================================
# Greenfield M365 Handoff Bridge (Read-Only UTCM Advisory)
# =====================================================================

function Import-AvdGreenfieldHandoff {
  <#
    Reads and validates an optional m365-greenfield-handoff/v1 JSON file.
    Enforces reparse-point, unignored-git-tree (for local-attach), ADR 0078 digest,
    D1 read-only UTCM, D2 sovereign parity, and tenant binding guards.
  #>
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string] $HandoffPath,
    [ValidateSet('commercial', 'usgov')][string] $Cloud = 'commercial',
    [ValidateSet('standard', 'itar-cui')][string] $Posture = 'standard',
    [ValidateSet('audit', 'apply', 'whatif', 'rollback')][string] $Mode = 'audit',
    [string] $ExpectedTenantId = '',
    [string] $GraphTenantId = ''
  )
  if ([string]::IsNullOrWhiteSpace($HandoffPath)) {
    throw 'HandoffPath cannot be empty.'
  }

  $zeroGuid = [guid]::Empty.ToString()
  if (-not [string]::IsNullOrWhiteSpace($GraphTenantId) -and $GraphTenantId.Trim().ToLowerInvariant() -eq $zeroGuid) {
    throw "Refusing all-zero GraphTenantId '$zeroGuid' with greenfield handoff."
  }
  if (-not [string]::IsNullOrWhiteSpace($ExpectedTenantId) -and $ExpectedTenantId.Trim().ToLowerInvariant() -eq $zeroGuid) {
    throw "Refusing all-zero -ExpectedTenantId '$zeroGuid' with greenfield handoff."
  }

  $full = Resolve-TenantHardeningFullPath -Path $HandoffPath
  if (Test-PathHasReparsePoint -Path $full) {
    throw "Refusing unsafe handoff path '$full': path or parent directory traverses a symlink or reparse point."
  }
  if (-not (Test-Path -LiteralPath $full -PathType Leaf)) {
    throw "Greenfield handoff file not found: '$full'."
  }

  $raw = [System.IO.File]::ReadAllText($full, [System.Text.UTF8Encoding]::new($false))
  $h = $raw | ConvertFrom-Json -Depth 30
  if ($null -eq $h) {
    throw "Greenfield handoff file '$full' parsed to null."
  }

  $schema = [string](Get-PropValue $h 'schema' '')
  if ($schema -ne 'm365-greenfield-handoff/v1') {
    throw "Unsupported handoff schema '$schema' (expected 'm365-greenfield-handoff/v1')."
  }
  $contractVersion = Get-PropValue $h 'contractVersion' $null
  if ($null -eq $contractVersion -or [int]$contractVersion -ne 1) {
    throw "Unsupported handoff contractVersion '$contractVersion' (expected 1)."
  }

  $exportMode = [string](Get-PropValue $h 'exportMode' '')
  if ($exportMode -notin @('local-attach', 'public-redacted')) {
    throw "Invalid handoff exportMode '$exportMode'."
  }
  $hCloud = [string](Get-PropValue $h 'cloud' '')
  if ($hCloud -notin @('commercial', 'usgov')) {
    throw "Invalid handoff cloud '$hCloud'."
  }
  $sovereignProfile = [string](Get-PropValue $h 'sovereignProfile' '')
  if ($sovereignProfile -notin @('none', 'gcch-l4', 'dod-l5', 'ussec', 'usnat')) {
    throw "Invalid handoff sovereignProfile '$sovereignProfile'."
  }
  $hPosture = [string](Get-PropValue $h 'posture' '')
  if ($hPosture -notin @('standard', 'itar-cui')) {
    throw "Invalid handoff posture '$hPosture'."
  }
  $redactionStatus = [string](Get-PropValue $h 'redactionStatus' '')
  if ($redactionStatus -notin @('local-unredacted', 'public-redacted')) {
    throw "Invalid handoff redactionStatus '$redactionStatus'."
  }

  $billingDisclosures = @(Get-PropValue $h 'billingDisclosures' @() | Where-Object { $null -ne $_ })
  $teardownDisclosures = @(Get-PropValue $h 'teardownDisclosures' @() | Where-Object { $null -ne $_ })
  if ($billingDisclosures.Count -lt 1 -or $teardownDisclosures.Count -lt 1) {
    throw 'Handoff must include non-empty billingDisclosures[] and teardownDisclosures[] (ADR 0078).'
  }

  # D1 read-only UTCM checks.
  if ($null -ne $h.PSObject.Properties['applyOnce'] -or $null -ne $h.PSObject.Properties['remediate']) {
    throw "Handoff violates D1 read-only UTCM constraint: 'applyOnce'/'remediate' is prohibited in v1."
  }
  $utcm = Get-PropValue $h 'utcm' $null
  if ($null -eq $utcm) {
    throw "Handoff is missing required 'utcm' object."
  }
  if ($null -ne $utcm.PSObject.Properties['applyOnce'] -or $null -ne $utcm.PSObject.Properties['remediate']) {
    throw "Handoff violates D1 read-only UTCM constraint: 'applyOnce'/'remediate' is prohibited in v1."
  }
  $utcmJson = $utcm | ConvertTo-Json -Compress -Depth 20
  if ($utcmJson -match '(?i)\b(applyOnce|remediate)\b') {
    throw "Handoff violates D1 read-only UTCM constraint: prohibited 'applyOnce' or 'remediate' token found inside utcm."
  }

  $utcmMode = [string](Get-PropValue $utcm 'mode' '')
  if ($utcmMode -notin @('monitorOnly', 'disabled')) {
    throw "Invalid handoff utcm.mode '$utcmMode' (v1 permits only 'monitorOnly' or 'disabled')."
  }
  $utcmApiVersion = [string](Get-PropValue $utcm 'apiVersion' '')
  if ($utcmApiVersion -notin @('v1.0', 'beta')) {
    throw "Invalid handoff utcm.apiVersion '$utcmApiVersion'."
  }
  $utcmAuthModel = [string](Get-PropValue $utcm 'authModel' '')
  if ($utcmAuthModel -ne 'service-principal-monitoring') {
    throw "Invalid handoff utcm.authModel '$utcmAuthModel' (expected 'service-principal-monitoring')."
  }

  $utcmMonitor = Get-PropValue $utcm 'monitor' $null
  $utcmSnapshot = Get-PropValue $utcm 'snapshot' $null
  $utcmTemplate = Get-PropValue $utcmMonitor 'template' $null
  if ($null -ne $utcmTemplate -and $utcmApiVersion -ne 'beta') {
    throw "Handoff utcm.monitor.template requires utcm.apiVersion = 'beta' (got '$utcmApiVersion')."
  }

  $vb = Get-PropValue $h 'verificationBridge' $null
  if ($null -eq $vb) {
    throw "Handoff is missing required 'verificationBridge' object."
  }
  $vbScript = [string](Get-PropValue $vb 'script' '')
  if ($vbScript -ne 'scripts/security/Invoke-AvdTenantHardening.ps1') {
    throw "Invalid handoff verificationBridge.script '$vbScript'."
  }
  $vbCloud = [string](Get-PropValue $vb 'cloud' '')
  $vbPosture = [string](Get-PropValue $vb 'posture' '')
  $vbExecEligible = Get-PropValue $vb 'executionEligible' $false
  $vbEvidenceMode = [string](Get-PropValue $vb 'utcmEvidenceMode' '')
  if ($vbEvidenceMode -notin @('none', 'read-only-monitor-drift', 'snapshot-compare')) {
    throw "Invalid handoff verificationBridge.utcmEvidenceMode '$vbEvidenceMode'."
  }

  # Cross-field parity checks.
  if ($hCloud -ne $Cloud -or $vbCloud -ne $Cloud) {
    throw "Handoff cloud mismatch: handoff cloud='$hCloud', verificationBridge.cloud='$vbCloud', requested -Cloud '$Cloud'."
  }
  if ($hPosture -ne $Posture -or $vbPosture -ne $Posture) {
    throw "Handoff posture mismatch: handoff posture='$hPosture', verificationBridge.posture='$vbPosture', requested -Posture '$Posture'."
  }
  if ($Cloud -eq 'commercial' -and $sovereignProfile -ne 'none') {
    throw "Handoff sovereignProfile '$sovereignProfile' is invalid for commercial cloud (expected 'none')."
  }
  if ($Cloud -eq 'usgov') {
    if ($sovereignProfile -notin @('gcch-l4', 'dod-l5', 'ussec', 'usnat')) {
      throw "Handoff sovereignProfile '$sovereignProfile' is invalid for usgov cloud."
    }
    if ($utcmMode -ne 'disabled') {
      throw "Handoff in usgov cloud must set utcm.mode = 'disabled' (got '$utcmMode')."
    }
    if ($vbEvidenceMode -ne 'none') {
      throw "Handoff in usgov cloud must set verificationBridge.utcmEvidenceMode = 'none' (got '$vbEvidenceMode')."
    }
  }
  if ($vbExecEligible -ne $true) {
    throw "Handoff verificationBridge.executionEligible is '$vbExecEligible'; refusing execution."
  }

  $snapEnabled = (Get-PropValue $utcmSnapshot 'enabled' $false) -eq $true
  if ($vbEvidenceMode -eq 'snapshot-compare' -and (-not $snapEnabled -or $utcmMode -eq 'disabled')) {
    throw "Handoff verificationBridge.utcmEvidenceMode = 'snapshot-compare' requires utcm.snapshot.enabled = true and utcm.mode != 'disabled'."
  }
  if ($utcmMode -eq 'disabled' -and ($snapEnabled -or $vbEvidenceMode -ne 'none')) {
    throw "Handoff utcm.mode = 'disabled' requires utcm.snapshot.enabled = false and verificationBridge.utcmEvidenceMode = 'none'."
  }

  # ADR 0078 cost estimate digest check for metered plane toggles.
  $nativePlanes = Get-PropValue $h 'nativeControlPlanes' $null
  $nativeIntune = Get-PropValue $nativePlanes 'intune' $null
  $nativePp = Get-PropValue $nativePlanes 'powerPlatform' $null
  $includeWin365 = (Get-PropValue $nativeIntune 'includeWin365' $false) -eq $true
  $subnetInjEnabled = (Get-PropValue $nativePp 'subnetInjectionEnabled' $false) -eq $true
  $costDigest = [string](Get-PropValue $h 'writtenCostEstimateDigest' '')
  if (($includeWin365 -or $subnetInjEnabled) -and ($costDigest -cnotmatch '^[a-f0-9]{64}$')) {
    throw 'Handoff enables metered includeWin365 or subnetInjectionEnabled without a valid 64-char SHA-256 writtenCostEstimateDigest (ADR 0078).'
  }

  $upstream = Get-PropValue $h 'upstreamContracts' $null
  $upTenantId = [string](Get-PropValue $upstream 'tenantId' '')
  $vbTenantId = [string](Get-PropValue $vb 'tenantId' '')

  if ($exportMode -eq 'public-redacted') {
    if ($redactionStatus -ne 'public-redacted') {
      throw "Handoff exportMode 'public-redacted' requires redactionStatus 'public-redacted' (got '$redactionStatus')."
    }
    if ($upTenantId.Trim().ToLowerInvariant() -eq $zeroGuid -or $vbTenantId.Trim().ToLowerInvariant() -eq $zeroGuid) {
      throw "Refusing all-zero tenantId '$zeroGuid' in greenfield handoff."
    }
    if ($Mode -in @('apply', 'whatif')) {
      throw "Refusing -Apply with a 'public-redacted' handoff file. Supply an external gitignored 'local-attach' handoff bound to tenant '$GraphTenantId'."
    }
  }
  else {
    if ($exportMode -ne 'local-attach' -or $redactionStatus -ne 'local-unredacted') {
      throw "Handoff local-attach mode requires exportMode = 'local-attach' and redactionStatus = 'local-unredacted'."
    }

    # Unignored-tree guard matching Resolve-TenantHardeningStatePath.
    $parentDir = [System.IO.Path]::GetDirectoryName($full)
    if ($parentDir -and (Test-Path -LiteralPath $parentDir) -and (Get-Command git -ErrorAction SilentlyContinue)) {
      $top = (& git -C $parentDir rev-parse --show-toplevel 2>$null)
      if ($LASTEXITCODE -eq 0 -and $top) {
        $topFull = [System.IO.Path]::GetFullPath("$top".Trim())
        $rel = [System.IO.Path]::GetRelativePath($topFull, $full)
        $normRel = ($rel -replace '\\', '/')
        if (-not $normRel.StartsWith('..')) {
          $null = & git -C $topFull check-ignore -q -- $normRel 2>$null
          $ignored = ($LASTEXITCODE -eq 0)
          $global:LASTEXITCODE = 0
          if (-not $ignored) {
            throw "Refusing local-attach handoff path '$full': inside unignored git repository path '$topFull' ($normRel). Pass an external path or a gitignored '*local-attach*.json' file."
          }
        }
      }
      $global:LASTEXITCODE = 0
    }

    $guidPattern = '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
    $upParsed = [guid]::Empty
    $vbParsed = [guid]::Empty
    if (($upTenantId.Trim() -notmatch $guidPattern) -or -not [guid]::TryParse($upTenantId.Trim(), [ref]$upParsed)) {
      throw "Handoff local-attach requires a valid GUID in upstreamContracts.tenantId (got '$upTenantId')."
    }
    if (($vbTenantId.Trim() -notmatch $guidPattern) -or -not [guid]::TryParse($vbTenantId.Trim(), [ref]$vbParsed)) {
      throw "Handoff local-attach requires a valid GUID in verificationBridge.tenantId (got '$vbTenantId')."
    }

    $upNorm = $upParsed.ToString('D').ToLowerInvariant()
    $vbNorm = $vbParsed.ToString('D').ToLowerInvariant()
    if ($upNorm -eq $zeroGuid -or $vbNorm -eq $zeroGuid) {
      throw "Refusing all-zero tenantId '$zeroGuid' in local-attach handoff."
    }
    if ($upNorm -ne $vbNorm) {
      throw "Handoff tenant mismatch: upstreamContracts.tenantId '$upNorm' does not match verificationBridge.tenantId '$vbNorm'."
    }
    if (-not [string]::IsNullOrWhiteSpace($GraphTenantId) -and $vbNorm -ne $GraphTenantId.Trim().ToLowerInvariant()) {
      throw "Handoff tenant mismatch: verificationBridge.tenantId '$vbNorm' does not match signed-in Graph tenant '$GraphTenantId'."
    }
    if (-not [string]::IsNullOrWhiteSpace($ExpectedTenantId) -and $vbNorm -ne $ExpectedTenantId.Trim().ToLowerInvariant()) {
      throw "Handoff tenant mismatch: verificationBridge.tenantId '$vbNorm' does not match -ExpectedTenantId '$ExpectedTenantId'."
    }
  }

  return $h
}

function Invoke-TenantHardeningUtcmProbe {
  <#
    Strictly read-only Microsoft Graph UTCM advisory probe.
    Gates on commercial cloud, monitorOnly mode, Entra P1/P2 licensing, and TCM SPN presence;
    fails open with advisory warnings in $Capabilities.warnings on 403 or missing SPN.
  #>
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)] $Handoff,
    [Parameter(Mandatory)] $Capabilities,
    [ValidateSet('commercial', 'usgov')][string] $Cloud = 'commercial',
    [scriptblock] $GraphInvoker = $null
  )
  $addCapWarning = {
    param([string] $Message)
    $existing = @(Get-PropValue $Capabilities 'warnings' @() | Where-Object { $null -ne $_ })
    $updated = @($existing + $Message)
    if ($Capabilities -is [System.Collections.IDictionary]) {
      $Capabilities['warnings'] = $updated
    }
    else {
      $Capabilities | Add-Member -NotePropertyName 'warnings' -NotePropertyValue $updated -Force
    }
  }

  $emptyResult = [pscustomobject]@{
    Probed       = $false
    Skipped      = $true
    Monitors     = @()
    Drifts       = @()
    SnapshotJobs = @()
  }

  $exportMode = [string](Get-PropValue $Handoff 'exportMode' '')
  if ($exportMode -eq 'public-redacted') {
    & $addCapWarning "UTCM advisory: Loaded unpinned 'public-redacted' handoff in strictly read-only mode (for tenant-bound runs supply an external gitignored 'local-attach' handoff)."
  }

  $sov = [string](Get-PropValue $Handoff 'sovereignProfile' 'none')
  $utcm = Get-PropValue $Handoff 'utcm' $null
  $utcmMode = [string](Get-PropValue $utcm 'mode' 'disabled')
  $vb = Get-PropValue $Handoff 'verificationBridge' $null
  $evMode = [string](Get-PropValue $vb 'utcmEvidenceMode' 'none')

  if ($Cloud -eq 'usgov' -or $sov -ne 'none' -or $utcmMode -eq 'disabled' -or $evMode -eq 'none') {
    & $addCapWarning "UTCM advisory: Skipping UTCM probes (cloud='$Cloud', sovereignProfile='$sov', utcm.mode='$utcmMode', utcmEvidenceMode='$evMode')."
    return $emptyResult
  }

  $entraP1 = Get-PropValue $Capabilities 'entraP1' $false
  $entraP2 = Get-PropValue $Capabilities 'entraP2' $false
  if ($entraP1 -ne $true -and $entraP2 -ne $true) {
    & $addCapWarning "UTCM advisory: Skipping UTCM probes because Entra ID P1/P2 license capability is not confirmed (entraP1=$entraP1, entraP2=$entraP2)."
    return $emptyResult
  }

  $tcmAppId = '03b07b79-c5bc-4b5e-9bfa-13acf4a99998'
  try {
    $spResp = @(Invoke-TenantHardeningGraph -Uri "/v1.0/servicePrincipals?`$filter=appId eq '$tcmAppId'&`$select=id,appId" -Method 'GET' -Mode 'audit' -GraphInvoker $GraphInvoker | Where-Object {
        $null -ne $_ -and ([string](Get-PropValue $_ 'appId' '')).Trim().ToLowerInvariant() -eq $tcmAppId
      })
    if ($spResp.Count -eq 0) {
      & $addCapWarning "UTCM advisory: Tenant Configuration Management service principal ($tcmAppId) is not provisioned in this tenant; skipping UTCM probes."
      return $emptyResult
    }
  }
  catch {
    & $addCapWarning "UTCM advisory: Unable to verify TCM service principal ($tcmAppId) (failing open): $($_.Exception.Message)"
  }

  $monitors = @()
  try {
    $monitors = @(Invoke-TenantHardeningGraph -Uri '/v1.0/admin/configurationManagement/configurationMonitors' -Method 'GET' -Mode 'audit' -GraphInvoker $GraphInvoker | Where-Object { $null -ne $_ })
  }
  catch {
    & $addCapWarning "UTCM advisory: Unable to read configurationMonitors (failing open): $($_.Exception.Message)"
    return [pscustomobject]@{
      Probed       = $true
      Skipped      = $false
      Monitors     = @()
      Drifts       = @()
      SnapshotJobs = @()
    }
  }

  $drifts = @()
  try {
    $drifts = @(Invoke-TenantHardeningGraph -Uri '/v1.0/admin/configurationManagement/configurationDrifts' -Method 'GET' -Mode 'audit' -GraphInvoker $GraphInvoker | Where-Object { $null -ne $_ })
  }
  catch {
    & $addCapWarning "UTCM advisory: Unable to read configurationDrifts (failing open): $($_.Exception.Message)"
  }

  $snapshotJobs = @()
  $snapCfg = Get-PropValue $utcm 'snapshot' $null
  $snapEnabled = (Get-PropValue $snapCfg 'enabled' $false) -eq $true
  if ($evMode -eq 'snapshot-compare' -and $snapEnabled) {
    try {
      $snapshotJobs = @(Invoke-TenantHardeningGraph -Uri '/v1.0/admin/configurationManagement/configurationSnapshotJobs' -Method 'GET' -Mode 'audit' -GraphInvoker $GraphInvoker | Where-Object { $null -ne $_ })
    }
    catch {
      & $addCapWarning "UTCM advisory: Unable to read configurationSnapshotJobs (failing open): $($_.Exception.Message)"
    }
  }

  & $addCapWarning "UTCM advisory: Read $($monitors.Count) monitor(s), $($drifts.Count) drift(s), $($snapshotJobs.Count) snapshot job(s) in read-only mode."
  return [pscustomobject]@{
    Probed       = $true
    Skipped      = $false
    Monitors     = $monitors
    Drifts       = $drifts
    SnapshotJobs = $snapshotJobs
  }
}

Export-ModuleMember -Function @(
  'Resolve-TenantLicenseCapabilities',
  'Test-TenantHardeningPreflight',
  'Test-Entra13ApplyPreflight',
  'Resolve-TenantHardeningStatePath',
  'Get-TenantHardeningBaseline',
  'Invoke-TenantHardeningGraph',
  'Invoke-TenantHardeningArm',
  'Invoke-TenantHardeningExo',
  'Invoke-TenantHardeningTeams',
  'Invoke-TenantHardeningDns',
  'Invoke-TenantHardeningAudit',
  'Invoke-TenantHardeningApply',
  'Invoke-TenantHardeningRollback',
  'Format-TenantHardeningRedaction',
  'ConvertTo-SafeMarkdownText',
  'Remove-HiddenBidiChars',
  'Format-ODataStringLiteral',
  'Export-TenantHardeningArtifacts',
  'Import-AvdGreenfieldHandoff',
  'Invoke-TenantHardeningUtcmProbe'
)
