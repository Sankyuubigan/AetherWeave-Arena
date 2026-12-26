# verify_entry.ps1 - project entry gate run by fleet-daemon before submit_for_check.
# Checks the DEFAULT user entrypoint, not a debug scene:
#   1. no project.binary override in the project root;
#   2. project.godot run/main_scene is MainMenu.tscn;
#   3. launch.ps1 default branch passes no explicit scene (only -Arena may);
#   4. Godot headless loads MainMenu.tscn from project.godot (the script class
#      cache .godot/global_script_class_cache.cfg is seeded first when absent);
#   5. exported ArenaGame.exe, if present, is not older than project.godot
#      (absent export is a warning: build/ is gitignored, never in worktrees);
#   6. every tracked .gd has its paired .gd.uid sidecar (and vice versa).
# ASCII only: Windows PowerShell 5.1 reads BOM-less .ps1 as ANSI.
param(
    [string]$Root = (Split-Path -Parent $PSScriptRoot),
    [string]$GodotExe = 'D:\Programs\Godot\Godot_v4.8-beta3\Godot_v4.8-beta3_win64_console.exe',
    [switch]$SkipGodot,
    [switch]$SkipExport
)

$ErrorActionPreference = 'Stop'

function Fail([string]$Message) {
    Write-Host "[verify_entry] FAIL: $Message" -ForegroundColor Red
    exit 1
}

function Pass([string]$Message) {
    Write-Host "[verify_entry] PASS: $Message" -ForegroundColor Green
}

if (-not (Test-Path -LiteralPath $Root -PathType Container)) {
    Fail "project root not found: $Root"
}
$Root = (Resolve-Path -LiteralPath $Root).Path

# 1. Godot loads project.binary INSTEAD of project.godot. Any copy is a bug.
$binaryOverride = Join-Path $Root 'project.binary'
if (Test-Path -LiteralPath $binaryOverride) {
    Fail "project.binary exists in project root and overrides project.godot: $binaryOverride"
}

# 2. The SSOT main scene must be the main menu.
$projectFile = Join-Path $Root 'project.godot'
if (-not (Test-Path -LiteralPath $projectFile -PathType Leaf)) {
    Fail "project.godot not found: $projectFile"
}
$projectText = Get-Content -LiteralPath $projectFile -Raw
if ($projectText -notmatch '(?m)^run/main_scene\s*=\s*"([^"]+)"') {
    Fail 'project.godot has no run/main_scene setting'
}
$mainScene = $Matches[1]
if ($mainScene -ne 'res://Scenes/MainMenu.tscn') {
    Fail "run/main_scene is '$mainScene', expected 'res://Scenes/MainMenu.tscn'"
}

# 3. The default launcher must not select a debug scene; only -Arena may.
$launchFile = Join-Path $Root 'launch.ps1'
if (-not (Test-Path -LiteralPath $launchFile -PathType Leaf)) {
    Fail "launch.ps1 not found: $launchFile"
}
$launchLines = @(Get-Content -LiteralPath $launchFile)
$sceneLines = @($launchLines | Where-Object { $_ -match '\.tscn' })
foreach ($line in $sceneLines) {
    if ($line -notmatch '\$Arena') {
        Fail "launch.ps1 contains an explicit scene outside the -Arena branch: $line"
    }
}
$pathLines = @($launchLines | Where-Object { $_ -match '\$launchArgs\s*=' })
if ($pathLines.Count -eq 0) {
    Fail 'launch.ps1 does not define $launchArgs'
}
foreach ($line in $pathLines) {
    if ($line -match '\.tscn') {
        Fail "launch.ps1 default args contain an explicit scene: $line"
    }
}

# 4. Headless default entry: no explicit scene, so Godot must load project.godot.
if (-not $SkipGodot) {
    if (-not (Test-Path -LiteralPath $GodotExe -PathType Leaf)) {
        Fail "Godot headless binary not found: $GodotExe"
    }

    # 4a. Godot resolves every `class_name` ONLY through .godot/global_script_class_cache.cfg.
    #     .godot/ is gitignored, so a fresh worktree has no cache and the headless load
    #     dies with: Parse Error: Could not find type "..." (t_0187). Seed the small
    #     cache files from the primary repo checkout (this script lives in
    #     <primary>/scripts, so its parent is the primary root). The large .godot/imported
    #     cache is NOT copied: the entry gate does not need it. If the primary cache is
    #     unreachable, regenerate the cache with a Godot import scan of this tree.
    $cacheFile = Join-Path $Root '.godot\global_script_class_cache.cfg'
    if (-not (Test-Path -LiteralPath $cacheFile -PathType Leaf)) {
        $primaryRoot = Split-Path -Parent $PSScriptRoot
        if ($primaryRoot) { $primaryRoot = [System.IO.Path]::GetFullPath($primaryRoot) }
        $primaryGodotDir = Join-Path $primaryRoot '.godot'
        $primaryCache = Join-Path $primaryGodotDir 'global_script_class_cache.cfg'
        $seedFiles = @('global_script_class_cache.cfg', 'uid_cache.bin', 'scene_groups_cache.cfg', 'extension_list.cfg', '.gdignore')
        if (($primaryRoot -ne $Root) -and (Test-Path -LiteralPath $primaryCache -PathType Leaf)) {
            $targetGodotDir = Join-Path $Root '.godot'
            if (-not (Test-Path -LiteralPath $targetGodotDir -PathType Container)) {
                New-Item -ItemType Directory -Path $targetGodotDir -Force | Out-Null
            }
            foreach ($seedName in $seedFiles) {
                $seedSrc = Join-Path $primaryGodotDir $seedName
                if (Test-Path -LiteralPath $seedSrc -PathType Leaf) {
                    Copy-Item -LiteralPath $seedSrc -Destination (Join-Path $targetGodotDir $seedName) -Force
                }
            }
            if (-not (Test-Path -LiteralPath $cacheFile -PathType Leaf)) {
                Fail "could not seed script class cache from primary repo: $primaryCache"
            }
            Write-Host "[verify_entry] seeded .godot script class cache from primary repo: $primaryRoot"
        } else {
            Write-Host "[verify_entry] primary .godot cache not available, running Godot import scan: $Root"
            $importLog = Join-Path $env:TEMP ("fleet_verify_entry_import_{0}.log" -f $PID)
            if (Test-Path -LiteralPath $importLog) { Remove-Item -LiteralPath $importLog -Force }
            $ErrorActionPreference = 'Continue'
            & $GodotExe --headless --import --path $Root *> $importLog
            $importExit = $LASTEXITCODE
            $ErrorActionPreference = 'Stop'
            if (-not (Test-Path -LiteralPath $cacheFile -PathType Leaf)) {
                $tail = if (Test-Path -LiteralPath $importLog) { (Get-Content -LiteralPath $importLog -Tail 20) -join "`n" } else { '' }
                Fail "Godot import scan did not produce a script class cache (exit $importExit). Tail:`n$tail"
            }
            Remove-Item -LiteralPath $importLog -Force -ErrorAction SilentlyContinue
        }
    }

    $log = Join-Path $env:TEMP ("fleet_verify_entry_{0}.log" -f $PID)
    if (Test-Path -LiteralPath $log) { Remove-Item -LiteralPath $log -Force }
    # Native stderr must not become a terminating error: the checks below own the verdict.
    $ErrorActionPreference = 'Continue'
    & $GodotExe --headless --path $Root --quit-after 120 --verbose *> $log
    $godotExit = $LASTEXITCODE
    $ErrorActionPreference = 'Stop'
    if ($godotExit -ne 0) {
        $tail = if (Test-Path -LiteralPath $log) { (Get-Content -LiteralPath $log -Tail 20) -join "`n" } else { '' }
        Fail "Godot headless exited with $godotExit. Tail:`n$tail"
    }
    $godotLog = if (Test-Path -LiteralPath $log) { Get-Content -LiteralPath $log -Raw } else { '' }
    if ($godotLog -notmatch 'res://Scenes/MainMenu\.tscn') {
        $tail = ($godotLog -split "`n" | Select-Object -Last 20) -join "`n"
        Fail "Godot default entry did not load MainMenu.tscn. Tail:`n$tail"
    }
    if ($godotLog -match 'SCRIPT ERROR|Parse Error') {
        Fail 'Godot log contains SCRIPT ERROR or Parse Error on the default entry'
    }
    Remove-Item -LiteralPath $log -Force -ErrorAction SilentlyContinue
}

# 5. The exported client must be rebuilt after the SSOT project file changed.
#    Absent export (normal in worktrees: build/ is gitignored) is a warning,
#    not a failure; freshness is enforced only when the exe exists (t_0177).
if (-not $SkipExport) {
    $exported = Join-Path $Root 'build\windows\ArenaGame.exe'
    if (-not (Test-Path -LiteralPath $exported -PathType Leaf)) {
        Write-Host "[verify_entry] WARNING: exported client not found, skipping freshness check: $exported" -ForegroundColor Yellow
        Pass "export check skipped (no exported ArenaGame.exe in this tree)"
    } else {
        $exeTime = (Get-Item -LiteralPath $exported).LastWriteTimeUtc
        $projectTime = (Get-Item -LiteralPath $projectFile).LastWriteTimeUtc
        if ($exeTime -lt $projectTime) {
            Fail "ArenaGame.exe is older than project.godot; rebuild the export"
        }
        Pass "exported ArenaGame.exe is not older than project.godot"
    }
}

# 6. Paired .gd.uid sidecars (answer 08, Q6): Godot writes X.gd.uid next
# to every X.gd; the pair MUST be committed together. An orphan .uid (or a
# .gd without its .uid) means a half-committed pair: git clean / a fresh
# checkout would make Godot mint NEW uids and break uid:// references.
$gitExe = (Get-Command git -ErrorAction SilentlyContinue).Source
if ($gitExe) {
    $trackedGd = @(& git -C $Root ls-files '*.gd')
    $trackedUid = @(& git -C $Root ls-files '*.gd.uid')
    $problems = New-Object System.Collections.Generic.List[string]
    foreach ($gd in $trackedGd) {
        if ($trackedUid -notcontains "$gd.uid") {
            $problems.Add("missing sidecar: $gd.uid (commit it together with $gd)")
        }
    }
    foreach ($uid in $trackedUid) {
        $gd = $uid.Substring(0, $uid.Length - 4)
        if ($trackedGd -notcontains $gd) {
            $problems.Add("orphan sidecar: $uid has no tracked $gd")
        }
    }
    # Untracked .uid sitting next to a tracked .gd is the same half-pair:
    # it would vanish on clean and resurrect with a different uid.
    $untrackedUid = @(& git -C $Root ls-files --others --exclude-standard '*.gd.uid')
    foreach ($uid in $untrackedUid) {
        $gd = $uid.Substring(0, $uid.Length - 4)
        if ($trackedGd -contains $gd) {
            $problems.Add("untracked sidecar: $uid (pair it with $gd in one commit)")
        }
    }
    if ($problems.Count -gt 0) {
        Fail ("unpaired .gd/.gd.uid sidecars:`n  " + ($problems -join "`n  "))
    }
    Pass "every tracked .gd has its paired .gd.uid sidecar."
}

Pass "default entry loads MainMenu; no project.binary; launcher has no default scene."
exit 0
