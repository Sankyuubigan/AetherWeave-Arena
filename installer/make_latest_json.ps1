# Builds build\latest.json for the in-game update channel.
# SSOT of the format: about-updates-core (Tauri v2 latest.json), consumed by
# updater.exe --check. The release flow uploads this file + the setup exe to
# the GitHub release, so installed copies can find the update.
# ASCII-only on purpose: PowerShell 5.1 reads BOM-less .ps1 as ANSI.
param(
    [Parameter(Mandatory = $true)][string]$Version,
    [Parameter(Mandatory = $true)][string]$Url,
    [Parameter(Mandatory = $true)][string]$Out,
    [string]$NotesFile = '',
    [string]$SigFile = ''
)
$ErrorActionPreference = 'Stop'

$notes = ''
if ($NotesFile -ne '' -and (Test-Path $NotesFile)) {
    $notes = (Get-Content -Raw -Encoding UTF8 $NotesFile).Trim()
}
if ($notes -eq '') {
    $notes = 'Release ' + $Version
}

# minisign signature is optional: about-updates-core verifies the installer
# only when BOTH signature (here) and pubkey (host config) are set.
$sig = ''
if ($SigFile -ne '' -and (Test-Path $SigFile)) {
    $sig = [Convert]::ToBase64String([IO.File]::ReadAllBytes($SigFile))
}

$doc = [ordered]@{
    version  = $Version
    notes    = $notes
    pub_date = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    platforms = [ordered]@{
        'windows-x86_64' = [ordered]@{
            signature = $sig
            url       = $Url
        }
    }
}

$json = $doc | ConvertTo-Json -Depth 5
[IO.File]::WriteAllText($Out, $json, (New-Object System.Text.UTF8Encoding $false))
Write-Output ("latest.json: version=" + $Version + " -> " + $Out)
exit 0
