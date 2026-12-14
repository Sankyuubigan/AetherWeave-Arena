# verify_functional.ps1 - functional regression pack for 3d_game (fleet verify_cmd).
# Runs the headless Godot regression tests that guard real user-visible bugs:
#   1. Generators/test_ui_fps_overlap.gd - FPS/PING overlay must not overlap the
#      CharacterSelect title or stay visible over the delete modal (t_0178).
#   2. Generators/test_ragdoll_skin.gd - skeletal ragdoll on a REAL skin must
#      not explode/fly apart on death; per-frame gates 0..2.5 s (t_0179).
#   3. Generators/test_ragdoll.gd - doll ragdoll gates (thresholds are the
#      protected oracle; never weakened by a fix branch).
# ASCII only: Windows PowerShell 5.1 reads BOM-less .ps1 as ANSI.
param(
    [string]$Root = (Split-Path -Parent $PSScriptRoot),
    [string]$GodotExe = 'D:\Programs\Godot\Godot_v4.8-beta3\Godot_v4.8-beta3_win64_console.exe'
)

$ErrorActionPreference = 'Stop'

function Fail([string]$Message) {
    Write-Host "[verify_functional] FAIL: $Message" -ForegroundColor Red
    exit 1
}

function Pass([string]$Message) {
    Write-Host "[verify_functional] PASS: $Message" -ForegroundColor Green
}

if (-not (Test-Path -LiteralPath $Root -PathType Container)) {
    Fail "project root not found: $Root"
}
$Root = (Resolve-Path -LiteralPath $Root).Path

if (-not (Test-Path -LiteralPath $GodotExe -PathType Leaf)) {
    Fail "godot console exe not found: $GodotExe"
}

$tests = @(
    'Generators/test_ui_fps_overlap.gd',
    'Generators/test_ragdoll_skin.gd',
    'Generators/test_ragdoll.gd'
)

foreach ($test in $tests) {
    $script = Join-Path $Root $test
    if (-not (Test-Path -LiteralPath $script -PathType Leaf)) {
        Fail "regression test missing: $test"
    }
    Write-Host "[verify_functional] running $test"
    # PS 5.1 turns native stderr lines into NativeCommandError under
    # $ErrorActionPreference=Stop; run via cmd so Godot warnings stay text
    # and only the real exit code decides.
    # Ответ 12 (A12): лог по PID — параллельные verify прогонов не затирают друг друга.
    $logFile = Join-Path $env:TEMP ("verify_functional_{0}.log" -f $PID)
    Push-Location $Root
    try {
        & cmd.exe /c "`"$GodotExe`" --headless --script `"res://$test`" > `"$logFile`" 2>&1"
        $code = $LASTEXITCODE
    } finally {
        Pop-Location
    }
    $tail = ((Get-Content -LiteralPath $logFile | Select-Object -Last 6) -join "`n")
    Write-Host $tail
    if ($code -ne 0) {
        Fail "$test exited $code"
    }
    Pass "$test green"
}

Pass "all functional regression tests green"
