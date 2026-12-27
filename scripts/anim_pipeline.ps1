# anim_pipeline.ps1 - neuro-animation pipeline for 3d_game (SSOT docs/animation_generation.md, section 2).
# One clip, steps 1-7:
#   1. validate -Type against Generators/probe_hand_path.gd --list-types;
#   2. agent-tools anim status (engine preflight: exe, DLL, .gguf, work_dir);
#   3. agent-tools anim generate: seeds -> numeric gate -> atomic install of the
#      winner into Graphics/Animations/neuro_soma/<Name> (prompt.txt provenance);
#   4. with -Apply or -Verify: retarget_soma_anims.gd (requires <Name> in TASKS);
#   5. with -Verify: test_soma_invariants.gd, test_cast_anims.gd, MainArena smoke.
# Without -Apply/-Verify the remaining commands (with --path) are printed for manual run.
# Paths come from scripts/anim_pipeline.json; env GODOT_EXE / KIMODO_DIR /
# KIMODO_WORK_DIR / AGENT_TOOLS_EXE override the json.
# ASCII only: Windows PowerShell 5.1 reads BOM-less .ps1 as ANSI.
param(
    [string]$Name = '',
    [string]$Prompt = '',
    [string]$PromptFile = '',
    [string]$Type = '',
    [int]$Frames = 24,
    [int]$Steps = 50,
    [int]$Seeds = 3,
    [int]$SeedBase = 42,
    [int]$Jobs = 0,
    [int]$Timeout = 0,
    [int]$GateTimeout = 0,
    [switch]$Force,
    [switch]$Apply,
    [switch]$Verify
)

$ErrorActionPreference = 'Stop'

function Fail([string]$Message) {
    Write-Host "[anim_pipeline] FAIL: $Message" -ForegroundColor Red
    exit 1
}

function Info([string]$Message) {
    Write-Host "[anim_pipeline] $Message"
}

function Show-Tail([string]$Text, [int]$Lines = 25) {
    if ([string]::IsNullOrWhiteSpace($Text)) { return }
    $arr = @($Text -split "`r?`n" | Where-Object { $_.Trim() -ne '' })
    $start = [Math]::Max(0, $arr.Count - $Lines)
    for ($i = $start; $i -lt $arr.Count; $i++) {
        Write-Host "  $($arr[$i])"
    }
}

# Run a native exe with a hard timeout; returns exit code + captured stdout/stderr.
function Invoke-Proc {
    param(
        [string]$Exe,
        [string]$Arguments,
        [int]$TimeoutSec,
        [string]$Label
    )
    $logOut = Join-Path $env:TEMP ("anim_pipeline_{0}_{1}.out.log" -f $PID, $Label)
    $logErr = Join-Path $env:TEMP ("anim_pipeline_{0}_{1}.err.log" -f $PID, $Label)
    Info "RUN ${Label}: $Exe $Arguments"
    $p = Start-Process -FilePath $Exe -ArgumentList $Arguments -NoNewWindow -PassThru `
        -RedirectStandardOutput $logOut -RedirectStandardError $logErr
    if (-not $p.WaitForExit($TimeoutSec * 1000)) {
        try { & taskkill.exe /PID $p.Id /T /F | Out-Null } catch {}
        Info "TIMEOUT ${Label} after ${TimeoutSec}s"
        return [pscustomobject]@{ Code = 124; Out = ''; Err = "timeout ${TimeoutSec}s" }
    }
    $p.WaitForExit()
    $outText = if (Test-Path -LiteralPath $logOut) { Get-Content -LiteralPath $logOut -Raw } else { '' }
    $errText = if (Test-Path -LiteralPath $logErr) { Get-Content -LiteralPath $logErr -Raw } else { '' }
    return [pscustomobject]@{ Code = $p.ExitCode; Out = $outText; Err = $errText }
}

function Assert-Ok($Result, [string]$Label) {
    if ($Result.Out) { Show-Tail $Result.Out 12 }
    if ($Result.Code -ne 0) {
        if ($Result.Err) {
            Write-Host "[anim_pipeline] stderr ($Label):" -ForegroundColor Yellow
            Show-Tail $Result.Err 25
        }
        Fail "$Label exited $($Result.Code)"
    }
    if ($Result.Err) { Show-Tail $Result.Err 6 }
}

# ---- config ----------------------------------------------------------------
$ConfigPath = Join-Path $PSScriptRoot 'anim_pipeline.json'
if (-not (Test-Path -LiteralPath $ConfigPath -PathType Leaf)) {
    Fail "config not found: $ConfigPath"
}
$Cfg = Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json

$GodotExe = if ($env:GODOT_EXE) { $env:GODOT_EXE } else { $Cfg.godot_exe }
$ProjectDir = $Cfg.project_dir
$AgentTools = if ($env:AGENT_TOOLS_EXE) { $env:AGENT_TOOLS_EXE } else { $Cfg.agent_tools_exe }
$KimodoDir = if ($env:KIMODO_DIR) { $env:KIMODO_DIR } else { $Cfg.kimodo_dir }
$WorkDir = if ($env:KIMODO_WORK_DIR) { $env:KIMODO_WORK_DIR } else { $Cfg.work_dir }

if (-not (Test-Path -LiteralPath $ProjectDir -PathType Container)) { Fail "project dir not found: $ProjectDir" }
if (-not (Test-Path -LiteralPath $GodotExe -PathType Leaf)) { Fail "godot exe not found: $GodotExe" }
if (-not (Test-Path -LiteralPath $AgentTools -PathType Leaf)) { Fail "agent-tools exe not found: $AgentTools (env AGENT_TOOLS_EXE)" }

$GateScript = $Cfg.gate_script
$RetargetScript = $Cfg.retarget_script
$InvariantsTest = $Cfg.invariants_test
$CastTest = $Cfg.cast_test
$SmokeScene = $Cfg.smoke_scene
$NeuroDir = Join-Path $ProjectDir $Cfg.neuro_soma_dir
$OutDir = Join-Path $NeuroDir $Name

$ListTypesSecs = [int]$Cfg.timeouts.list_types_secs
$GenerateSecs = [int]$Cfg.timeouts.generate_secs
$GateSecs = if ($GateTimeout -gt 0) { $GateTimeout } else { [int]$Cfg.timeouts.gate_secs }
$RetargetSecs = [int]$Cfg.timeouts.retarget_secs
$TestSecs = [int]$Cfg.timeouts.test_secs
$SmokeSecs = [int]$Cfg.timeouts.smoke_secs

# ---- input validation ------------------------------------------------------
if ($Name -notmatch '^[A-Za-z0-9_]+$') { Fail "-Name must be [A-Za-z0-9_]+ (clip dir under neuro_soma), got '$Name'" }
if (-not $Type) { Fail "-Type is required (see: probe_hand_path.gd --list-types)" }
if ($Prompt -and $PromptFile) { Fail "-Prompt and -PromptFile are mutually exclusive" }
if (-not $Prompt -and -not $PromptFile) { Fail 'needs -Prompt "..." or -PromptFile F' }
if ($PromptFile) {
    if (-not (Test-Path -LiteralPath $PromptFile -PathType Leaf)) { Fail "prompt file not found: $PromptFile" }
    $PromptFile = (Resolve-Path -LiteralPath $PromptFile).Path
}
if ($Frames -lt 2) { Fail "-Frames must be >= 2" }
if ($Steps -lt 1) { Fail "-Steps must be >= 1" }
if ($Seeds -lt 1) { Fail "-Seeds must be >= 1" }

# ---- 1. validate -Type against probe_hand_path.gd --list-types ------------
$listArgs = "--headless --path `"$ProjectDir`" -s res://$GateScript -- --list-types"
$listRes = Invoke-Proc -Exe $GodotExe -Arguments $listArgs -TimeoutSec $ListTypesSecs -Label 'list_types'
if ($listRes.Code -ne 0) {
    Show-Tail $listRes.Err 20
    Fail "probe --list-types exited $($listRes.Code)"
}
$validTypes = @($listRes.Out -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
if ($validTypes -notcontains $Type) {
    Fail "unknown -Type '$Type'; valid: $($validTypes -join ', ')"
}
Info "type '$Type' accepted"

# ---- 2. agent-tools anim status -------------------------------------------
$statusArgs = "anim status --kimodo `"$KimodoDir`" --work-dir `"$WorkDir`""
$statusRes = Invoke-Proc -Exe $AgentTools -Arguments $statusArgs -TimeoutSec $ListTypesSecs -Label 'anim_status'
Assert-Ok $statusRes 'anim_status'
Info 'engine preflight OK'

# ---- 3. agent-tools anim generate + gate + atomic install ------------------
$gateCmd = "`"$GodotExe`" --headless --path `"$ProjectDir`" -s res://$GateScript -- $Type `"{dir}`""
$genArgs = "anim generate --name $Name --frames $Frames --steps $Steps --seeds $Seeds --seed-base $SeedBase"
if ($PromptFile) {
    $genArgs += " --prompt-file `"$PromptFile`""
} else {
    $escapedPrompt = $Prompt -replace '"', '\"'
    $genArgs += " --prompt `"$escapedPrompt`""
}
if ($Jobs -gt 0) { $genArgs += " --jobs $Jobs" }
if ($Timeout -gt 0) { $genArgs += " --timeout $Timeout" }
$genArgs += " --kimodo `"$KimodoDir`" --work-dir `"$WorkDir`""
$genArgs += " --out-dir `"$OutDir`""
$genArgs += " --gate-cmd `"$gateCmd`" --gate-timeout $GateSecs"
if ($Force) { $genArgs += ' --force' }
$genRes = Invoke-Proc -Exe $AgentTools -Arguments $genArgs -TimeoutSec $GenerateSecs -Label 'anim_generate'
Assert-Ok $genRes 'anim_generate'
Info "winner installed: $OutDir"

# ---- 4. retarget / tests / smoke (only with -Apply or -Verify) -------------
$retargetPath = Join-Path $ProjectDir $RetargetScript
if (-not (Test-Path -LiteralPath $retargetPath -PathType Leaf)) { Fail "retarget script not found: $retargetPath" }
$retargetText = Get-Content -LiteralPath $retargetPath -Raw
$taskHit = $retargetText -match ('(?m)^\s*"[A-Za-z0-9_]+"\s*:\s*"' + [regex]::Escape($Name) + '"\s*,?\s*$')

if ($Apply -or $Verify) {
    if (-not $taskHit) {
        Fail "clip dir '$Name' is not referenced in TASKS of $RetargetScript - add `"<LibraryName>`": `"$Name`"` first"
    }
    $retargetArgs = "--headless --path `"$ProjectDir`" -s res://$RetargetScript"
    $retargetRes = Invoke-Proc -Exe $GodotExe -Arguments $retargetArgs -TimeoutSec $RetargetSecs -Label 'retarget'
    Assert-Ok $retargetRes 'retarget'
    Info 'retarget OK'
}

if ($Verify) {
    $invRes = Invoke-Proc -Exe $GodotExe -Arguments ("--headless --path `"$ProjectDir`" -s res://$InvariantsTest") -TimeoutSec $TestSecs -Label 'test_soma_invariants'
    Assert-Ok $invRes 'test_soma_invariants'
    Info 'test_soma_invariants OK'

    $castRes = Invoke-Proc -Exe $GodotExe -Arguments ("--headless --path `"$ProjectDir`" -s res://$CastTest") -TimeoutSec $TestSecs -Label 'test_cast_anims'
    Assert-Ok $castRes 'test_cast_anims'
    Info 'test_cast_anims OK'

    $smokeArgs = "--headless --path `"$ProjectDir`" res://$SmokeScene --quit-after 300"
    $smokeRes = Invoke-Proc -Exe $GodotExe -Arguments $smokeArgs -TimeoutSec $SmokeSecs -Label 'smoke'
    Assert-Ok $smokeRes 'smoke'
    Info 'smoke OK (0 fail expected; check log for SCRIPT ERROR)'
}

if (-not $Apply -and -not $Verify) {
    Write-Host ''
    Info 'NOT applied to the game library. Next steps (run manually):'
    if (-not $taskHit) {
        Write-Host "  # add a TASKS entry mapping <LibraryName> -> `"$Name`" in $RetargetScript"
    }
    Write-Host "  `"$GodotExe`" --headless --path `"$ProjectDir`" -s res://$RetargetScript"
    Write-Host "  `"$GodotExe`" --headless --path `"$ProjectDir`" -s res://$InvariantsTest"
    Write-Host "  `"$GodotExe`" --headless --path `"$ProjectDir`" -s res://$CastTest"
    Write-Host "  `"$GodotExe`" --headless --path `"$ProjectDir`" res://$SmokeScene --quit-after 300"
    Write-Host "  # or re-run with -Apply (retarget only) / -Verify (retarget + tests + smoke)"
}

Info 'DONE'
exit 0
