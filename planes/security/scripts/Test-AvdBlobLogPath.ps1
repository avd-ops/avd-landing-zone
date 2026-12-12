#Requires -Version 7.0
# Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.
<#
.SYNOPSIS
    Parses and validates Azure Monitor Resource Logs Blob paths and builds safe --prefix arguments.
.DESCRIPTION
    Implements the exact Azure Monitor Resource Logs storage path grammar:
      insights-logs-{category}/resourceId=/SUBSCRIPTIONS/{sub}/RESOURCEGROUPS/{rg}/PROVIDERS/{provider}/{type}/{name}/y={YYYY}/m={MM}/d={DD}/h={HH}/m=00/PT1H.json
    Parses the path into typed fields, allowlists parsed values case-insensitively,
    and rejects path traversal, brace/glob characters, URL encoding, and leading hyphens.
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

$pattern = '^insights-logs-(?<category>[A-Za-z0-9][A-Za-z0-9._-]{0,62})/resourceId=/SUBSCRIPTIONS/(?<sub>[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})/RESOURCEGROUPS/(?<rg>[A-Za-z0-9][A-Za-z0-9._()-]{0,88}[A-Za-z0-9_()-])/PROVIDERS/(?<provider>[A-Za-z0-9][A-Za-z0-9.]{1,62})/(?<type>[A-Za-z0-9][A-Za-z0-9/_-]{0,80})/(?<name>[A-Za-z0-9][A-Za-z0-9._-]{0,126})/y=(?<y>[0-9]{4})/m=(?<mo>[0-9]{2})/d=(?<d>[0-9]{2})/h=(?<h>[0-9]{2})/m=00/PT1H\.json$'

$match = [regex]::Match($BlobPath, $pattern, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
if (-not $match.Success) {
    throw "BlobPath does not match Azure Monitor Resource Logs PT1H.json grammar: '$BlobPath'"
}

$year = [int]$match.Groups['y'].Value
$month = [int]$match.Groups['mo'].Value
$day = [int]$match.Groups['d'].Value
$hour = [int]$match.Groups['h'].Value

if ($year -lt 2020 -or $year -gt 2100) { throw "Parsed year out of range: $year" }
if ($month -lt 1 -or $month -gt 12) { throw "Parsed month out of range: $month" }
if ($day -lt 1 -or $day -gt 31) { throw "Parsed day out of range: $day" }
if ($hour -lt 0 -or $hour -gt 23) { throw "Parsed hour out of range: $hour" }

$container = "insights-logs-$($match.Groups['category'].Value.ToLowerInvariant())"
$prefix = ($BlobPath -replace '^[^/]+/', '') -replace '/PT1H\.json$', '/'

if ($prefix.StartsWith('-')) {
    throw "Parsed prefix cannot begin with '-': '$prefix'"
}

return [ordered]@{
    valid          = $true
    container      = $container
    category       = $match.Groups['category'].Value.ToLowerInvariant()
    subscriptionId = $match.Groups['sub'].Value.ToLowerInvariant()
    resourceGroup  = $match.Groups['rg'].Value
    provider       = $match.Groups['provider'].Value
    resourceType   = $match.Groups['type'].Value
    resourceName   = $match.Groups['name'].Value
    year           = $year
    month          = $month
    day            = $day
    hour           = $hour
    azPrefixArg    = "--prefix=$prefix"
}
