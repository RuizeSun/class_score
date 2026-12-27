<#
.SYNOPSIS
    Extract one version section from CHANGELOG.md as release notes.

.DESCRIPTION
    The section starts at a line matching `## <version>` (optional date suffix
    after a middle-dot separator) and ends at the next `## ` heading or end of
    file. The heading itself is not included in the output.

    Used by both the GitHub workflow (Create Tag and Release) and the Gitee
    mirror script so both Releases show the exact same UpdateLog as the app's
    in-app update guide.

    NOTE: keep this file ASCII-only. Windows PowerShell 5.1 decodes scripts
    without a BOM as ANSI(GBK) on Chinese Windows.

.PARAMETER Version
    Release version to extract, e.g. `1.8.0` (a leading `v` is accepted).

.PARAMETER ChangelogPath
    Path to CHANGELOG.md. Defaults to the repository root next to `scripts/`.

.PARAMETER OutFile
    Optional path to write the notes to (UTF-8 without BOM). The notes are
    also written to stdout.

.PARAMETER AllowMissing
    When set, a missing/empty section returns empty output instead of failing.
    Used by the Gitee mirror backfill for historical versions.
#>
param(
    [Parameter(Mandatory = $true)]
    [string]$Version,
    [string]$ChangelogPath = '',
    [string]$OutFile = '',
    [switch]$AllowMissing
)

$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrWhiteSpace($ChangelogPath)) {
    $ChangelogPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'CHANGELOG.md'
}

$version = $Version.Trim()
if ($version.StartsWith('v') -or $version.StartsWith('V')) { $version = $version.Substring(1) }

if (-not (Test-Path -LiteralPath $ChangelogPath -PathType Leaf)) {
    if ($AllowMissing) { return }
    throw "CHANGELOG.md not found: $ChangelogPath"
}

$lines = @(Get-Content -LiteralPath $ChangelogPath -Encoding UTF8)
$headerPattern = '^##\s+' + [regex]::Escape($version) + '(?:\s|$)'
$body = New-Object System.Collections.Generic.List[string]
$found = $false
foreach ($line in $lines) {
    $trimmed = $line.Trim()
    if (-not $found) {
        if ($trimmed -match $headerPattern) { $found = $true }
        continue
    }
    if ($trimmed -match '^##\s+') { break }
    $body.Add($line)
}

$text = ''
if ($found) {
    $text = (($body -join "`n").Trim())
}
if ([string]::IsNullOrWhiteSpace($text)) {
    if ($AllowMissing) { return }
    throw "CHANGELOG.md has no section for version $version. Add '## $version' with Feat/Fix entries before releasing."
}

if (-not [string]::IsNullOrWhiteSpace($OutFile)) {
    [System.IO.File]::WriteAllText($OutFile, $text + "`n", (New-Object System.Text.UTF8Encoding($false)))
}
Write-Output $text
