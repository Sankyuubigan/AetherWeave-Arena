param([switch]$Arena)

$projectDir = "D:\Projects\3d_game"
$godotExe = "D:\Programs\Godot\Godot_v4.8-beta3\Godot_v4.8-beta3_win64_console.exe"
$logFile = "$projectDir\@test\last_logs.txt"

New-Item -ItemType Directory -Path "$projectDir\@test" -Force | Out-Null
Clear-Content $logFile -Force -ErrorAction SilentlyContinue | Out-Null

# Default: normal user entrypoint (project.godot run/main_scene = MainMenu).
# -Arena: debug shortcut straight into MainArena for quick combat tests.
$launchArgs = @("--path", $projectDir)
if ($Arena) { $launchArgs += "res://Scenes/MainArena.tscn" }

Write-Host "Launching game... Logs will appear in @test\last_logs.txt"

$proc = Start-Process -FilePath $godotExe `
    -ArgumentList $launchArgs `
    -NoNewWindow `
    -RedirectStandardOutput $logFile `
    -RedirectStandardError $logFile `
    -PassThru

$proc.WaitForExit()

Write-Host "Game closed. Logs saved to @test\last_logs.txt"
