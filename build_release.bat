@echo off
setlocal enabledelayedexpansion
cd /d "%~dp0"

echo ============================================================
echo   BUILD RELEASE - 3D ARENA GAME
echo ============================================================
echo.

set "GODOT=D:\Programs\Godot\Godot_v4.8-beta3\Godot_v4.8-beta3_win64_console.exe"
set "OUT_EXE=build\windows\ArenaGame.exe"
set "OUT_ZIP=build\ArenaGame_for_friend.zip"
set "OUT_SETUP=build\ArenaGame_Setup.exe"

if not exist "%GODOT%" (
    echo [ERROR] Godot not found: %GODOT%
    echo Fix the engine path in this bat file.
    pause
    exit /b 1
)

echo [0/3] Closing running game (locks the exe)...
taskkill /f /im ArenaGame.exe >nul 2>&1
rem Godot keeps a half-written exe as ArenaGame.tmp; a locked one breaks export.
if exist "%OUT_EXE%.tmp" del /q "%OUT_EXE%.tmp" >nul 2>&1
if exist "%OUT_EXE%" (
    del /q "%OUT_EXE%" >nul 2>&1
    if exist "%OUT_EXE%" (
        echo [ERROR] Cannot delete %OUT_EXE% - it is locked by another program.
        echo         Close the game / antivirus scan and rerun.
        pause
        exit /b 1
    )
)

echo.
echo [1/4] Exporting Windows Client...
if not exist "build\windows" mkdir "build\windows"
"%GODOT%" --headless --path "%CD%" --export-release "Windows Client" "%OUT_EXE%"
if errorlevel 1 (
    echo [ERROR] Export failed.
    pause
    exit /b 1
)
if not exist "%OUT_EXE%" (
    echo [ERROR] exe was not produced.
    pause
    exit /b 1
)
for %%F in ("%OUT_EXE%") do echo       OK: %%~nxF  (%%~zF bytes)
rem Steam dev appid (480): Steamworks reads steam_appid.txt next to the exe.
rem Without it the exported game cannot init Steam even when the client runs.
if exist "steam_appid.txt" copy /y "steam_appid.txt" "build\windows\steam_appid.txt" >nul
if exist "build\windows\steam_appid.txt" echo       OK: steam_appid.txt

echo.
echo [2/4] Updater sidecar (Rust, about-updates-core SSOT)...
set "UPD_SRC=D:\Projects\cross-app-plugins\target\release\updater-cli.exe"
rem CARGO_TARGET_DIR хоста может вести в другое место - пробуем оба пути.
if not exist "%UPD_SRC%" set "UPD_SRC=D:\Programs\cargo-target\release\updater-cli.exe"
set "CARGO_CMD="
where cargo >nul 2>&1 && set "CARGO_CMD=cargo"
if defined CARGO_CMD (
    pushd D:\Projects\cross-app-plugins
    cargo build --release -p updater-cli
    set "CARGO_ERR=!errorlevel!"
    popd
) else (
    echo       cargo not in PATH - trying prebuilt binary only.
    set "CARGO_ERR=1"
)
if "%CARGO_ERR%"=="0" if exist "%UPD_SRC%" (
    copy /y "%UPD_SRC%" "build\windows\updater.exe" >nul
    for %%F in ("build\windows\updater.exe") do echo       OK: updater.exe ^(%%~zF bytes^)
) else (
    echo       [WARN] updater-cli.exe not found - game hides the Update button.
)
if not "%CARGO_ERR%"=="0" if not exist "%UPD_SRC%" (
    echo       [WARN] updater.exe NOT built - no cargo, no prebuilt - Update button hidden.
)

echo.
echo [3/4] Packing archive...
if exist "%OUT_ZIP%" del /q "%OUT_ZIP%"
powershell -NoProfile -ExecutionPolicy Bypass -Command "Compress-Archive -Path 'build\windows\*' -DestinationPath '%OUT_ZIP%' -CompressionLevel Optimal -Force"
if errorlevel 1 (
    echo [ERROR] Archive failed.
    pause
    exit /b 1
)
for %%F in ("%OUT_ZIP%") do echo       OK: %%~nxF  (%%~zF bytes)

rem Version SSOT = project.godot (application/config/version). The installer
rem must carry the SAME version, so substitute it into installer.nsi before
rem makensis (otherwise APP_VERSION silently drifts from the game).
rem The stamping itself lives in installer\stamp_version.ps1: a one-liner with
rem nested quotes/regex does not survive cmd caret-continuation (broke 28.11.26).
set "APP_VER="
for /f "tokens=2 delims==" %%V in ('findstr /r /c:"^config/version=" project.godot') do set "APP_VER=%%~V"
if not defined APP_VER set "APP_VER=0.1.0"
echo       Version from project.godot: %APP_VER%
powershell -NoProfile -ExecutionPolicy Bypass -File "installer\stamp_version.ps1" -Version "%APP_VER%"
if errorlevel 1 (
    echo [ERROR] Failed to stamp version into installer.nsi
    pause
    exit /b 1
)

rem Update channel manifest (PRP Phase 7): latest.json in Tauri v2 format,
rem consumed by updater.exe --check. Publish it next to the setup exe in the
rem GitHub release and keep the copy in the repo root (raw URL) in sync.
rem The setup URL is deterministic: GitHub release asset of tag v<version>.
set "SETUP_URL=https://github.com/Sankyuubigan/AetherWeave-Arena/releases/download/v%APP_VER%/ArenaGame_Setup.exe"
powershell -NoProfile -ExecutionPolicy Bypass -File "installer\make_latest_json.ps1" -Version "%APP_VER%" -Url "%SETUP_URL%" -Out "build\latest.json"
if errorlevel 1 (
    echo [ERROR] Failed to build build\latest.json
    pause
    exit /b 1
)
copy /y "build\latest.json" "latest.json" >nul
echo       OK: latest.json ^(update channel^)

echo.
set "MAKENSIS="
if exist "%ProgramFiles(x86)%\NSIS\makensis.exe" set "MAKENSIS=%ProgramFiles(x86)%\NSIS\makensis.exe"
if exist "%ProgramFiles%\NSIS\makensis.exe" set "MAKENSIS=%ProgramFiles%\NSIS\makensis.exe"
if not defined MAKENSIS (
    for %%P in (makensis.exe) do if not "%%~$PATH:P"=="" set "MAKENSIS=%%~$PATH:P"
)

if not defined MAKENSIS (
    echo [4/4] NSIS not found - installer skipped.
    echo       Install it once with:  choco install nsis -y
    echo       or from https://nsis.sourceforge.io/Download
    echo       Then rerun this bat and setup will be built.
    goto :done
)

echo [4/4] Building NSIS installer...
if exist "%OUT_SETUP%" del /q "%OUT_SETUP%"
pushd installer
"%MAKENSIS%" installer.nsi
set "NSIS_ERR=%errorlevel%"
popd
if not "%NSIS_ERR%"=="0" (
    echo [ERROR] makensis returned %NSIS_ERR%
    pause
    exit /b 1
)
for %%F in ("%OUT_SETUP%") do echo       OK: %%~nxF  (%%~zF bytes)

:done
echo.
echo ============================================================
echo   DONE. Files in build\:
echo     windows\ArenaGame.exe        - game
echo     windows\updater.exe          - update sidecar
echo     ArenaGame_for_friend.zip     - archive (send to friend)
if exist "%OUT_SETUP%" echo     ArenaGame_Setup.exe          - installer
echo ============================================================
echo.
pause
