#Requires -Version 7.0
# Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.
<#
.SYNOPSIS
    Parses and validates Azure Monitor Activity Log and Resource Log Blob paths and builds safe --prefix arguments.
.DESCRIPTION
    Implements both documented Azure Monitor storage path grammars:
      - Activity Log:   insights-activity-logs/resourceId=/SUBSCRIPTIONS/{sub}/y={YYYY}/m={MM}/d={DD}/h={HH}/m=00/PT1H.json
      - Resource Logs:  insights-logs-{category}/resourceId=/SUBSCRIPTIONS/{sub}/RESOURCEGROUPS/{rg}/PROVIDERS/{provider}/{type}/{name}/y={YYYY}/m={MM}/d={DD}/h={HH}/m=00/PT1H.json
    Parses paths into typed fields, validates calendar days per month, allowlists parsed
    values case-insensitively, and rejects traversal, wildcards, encoding, and leading hyphens.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$BlobPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Reject raw traversal, brace/glob wildcards, percent-encoding, backslashes, query/fragment delimiters, whitespace.
if ($BlobPath -match '(\.\.|\\|\{|\}|\*|\?|\[|\]|%|\s|#|&)') {
    throw "BlobPath contains disallowed characters or traversal sequence: '$BlobPath'"
}

$activityPattern = '^insights-activity-logs/resourceId=/SUBSCRIPTIONS/(?<sub>[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})/y=(?<y>[0-9]{4})/m=(?<mo>[0-9]{2})/d=(?<d>[0-9]{2})/h=(?<h>[0-9]{2})/m=00/PT1H\.json$'
$resourcePattern = '^insights-logs-(?<category>[A-Za-z0-9][A-Za-z0-9._-]{0,62})/resourceId=/SUBSCRIPTIONS/(?<sub>[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})/RESOURCEGROUPS/(?<rg>[A-Za-z0-9][A-Za-z0-9._()-]{0,88}[A-Za-z0-9_()-])/PROVIDERS/(?<provider>[A-Za-z0-9][A-Za-z0-9.]{1,62})/(?<segments>[A-Za-z0-9][A-Za-z0-9._/-]{0,200})/y=(?<y>[0-9]{4})/m=(?<mo>[0-9]{2})/d=(?<d>[0-9]{2})/h=(?<h>[0-9]{2})/m=00/PT1H\.json$'

$actMatch = [regex]::Match($BlobPath, $activityPattern, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
$resMatch = if (-not $actMatch.Success) { [regex]::Match($BlobPath, $resourcePattern, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase) } else { $null }

if (-not $actMatch.Success -and (-not $resMatch -or -not $resMatch.Success)) {
    throw "BlobPath does not match Azure Monitor PT1H.json grammar (insights-activity-logs or insights-logs-*): '$BlobPath'"
}

$match = if ($actMatch.Success) { $actMatch } else { $resMatch }
$year = [int]$match.Groups['y'].Value
$month = [int]$match.Groups['mo'].Value
$day = [int]$match.Groups['d'].Value
$hour = [int]$match.Groups['h'].Value

if ($year -lt 2020 -or $year -gt 2100) { throw "Parsed year out of range: $year" }
if ($month -lt 1 -or $month -gt 12) { throw "Parsed month out of range: $month" }
$maxDay = [datetime]::DaysInMonth($year, $month)
if ($day -lt 1 -or $day -gt $maxDay) { throw "Parsed day out of range for ${year}-${month}: $day (max $maxDay)" }
if ($hour -lt 0 -or $hour -gt 23) { throw "Parsed hour out of range: $hour" }

$prefix = ($BlobPath -replace '^[^/]+/', '') -replace '/PT1H\.json$', '/'
if ($prefix.StartsWith('-')) {
    throw "Parsed prefix cannot begin with '-': '$prefix'"
}

if ($actMatch.Success) {
    return [ordered]@{
        valid          = $true
        kind           = 'activity-log'
        container      = 'insights-activity-logs'
        category       = 'activity-log'
        subscriptionId = $match.Groups['sub'].Value.ToLowerInvariant()
        resourceGroup  = ''
        provider       = ''
        resourceType   = ''
        resourceName   = ''
        year           = $year
        month          = $month
        day            = $day
        hour           = $hour
        azPrefixArg    = "--prefix=$prefix"
    }
}

$segments = @($match.Groups['segments'].Value -split '/')
if ($segments.Count -lt 2 -or ($segments.Count % 2) -ne 0) {
    throw "Parsed resource segments must form alternating type/name pairs: '$($match.Groups['segments'].Value)'"
}
foreach ($seg in $segments) {
    if ($seg -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$') {
        throw "Disallowed resource segment token: '$seg'"
    }
}
$typeParts = for ($i = 0; $i -lt $segments.Count; $i += 2) { $segments[$i] }
$nameParts = for ($i = 1; $i -lt $segments.Count; $i += 2) { $segments[$i] }

$category = $match.Groups['category'].Value.ToLowerInvariant()
return [ordered]@{
    valid          = $true
    kind           = 'resource-log'
    container      = "insights-logs-$category"
    category       = $category
    subscriptionId = $match.Groups['sub'].Value.ToLowerInvariant()
    resourceGroup  = $match.Groups['rg'].Value
    provider       = $match.Groups['provider'].Value
    resourceType   = ($typeParts -join '/')
    resourceName   = ($nameParts -join '/')
    year           = $year
    month          = $month
    day            = $day
    hour           = $hour
    azPrefixArg    = "--prefix=$prefix"
}
