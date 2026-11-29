# Stamps the game version into installer.nsi before makensis.
# SSOT of the version is project.godot (application/config/version); the
# release bat extracts it and passes it here. Without this the installer
# version silently drifts from the game version.
# ASCII-only on purpose: PowerShell 5.1 reads BOM-less .ps1 as ANSI.
param(
    [Parameter(Mandatory = $true)][string]$Version
)
$ErrorActionPreference = 'Stop'

$nsi = Join-Path $PSScriptRoot 'installer.nsi'
if (-not (Test-Path $nsi)) {
    Write-Error "installer.nsi not found: $nsi"
    exit 1
}

$text = Get-Content -Raw -Encoding UTF8 $nsi

$newText = [regex]::Replace(
    $text,
    '(?m)^!define APP_VERSION ".*"$',
    '!define APP_VERSION "' + $Version + '"'
)
$newText = [regex]::Replace(
    $newText,
    '(?m)^VIProductVersion ".*"$',
    'VIProductVersion "' + $Version + '.0"'
)

if ($newText -notmatch [regex]::Escape('!define APP_VERSION "' + $Version + '"')) {
    Write-Error "stamp failed: APP_VERSION line not found in installer.nsi"
    exit 1
}

[IO.File]::WriteAllText($nsi, $newText, (New-Object System.Text.UTF8Encoding $false))
Write-Output ("stamped installer.nsi: APP_VERSION=" + $Version + " VIProductVersion=" + $Version + ".0")
exit 0
