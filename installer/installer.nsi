; NSIS-установщик 3D Arena Game.
; Собирается батником build_release.bat, если установлен NSIS (makensis).
;
; Режимы запуска:
;   обычный            — выбор папки, ярлыки, деинсталлятор (для друга в первый раз)
;   /S                 — тихая установка (для автотестов)
;   /P /UPDATE /R      — автообновление: пассивный прогресс, папка из реестра,
;                        перезапуск игры после установки. Флаги совпадают с
;                        контрактом about-updates-core (NSIS_ARGS), чтобы
;                        будущий внутриигровой апдейтер не изобретал свой.

Unicode true
!include "MUI2.nsh"
!include "FileFunc.nsh"

!define APP_NAME "3D Arena Game"
!define APP_EXE "ArenaGame.exe"
!define APP_VERSION "0.1.0"
!define APP_PUBLISHER "3D Arena"
!define APP_REG "Software\${APP_NAME}"

Name "${APP_NAME}"
OutFile "..\build\ArenaGame_Setup.exe"
InstallDir "$LOCALAPPDATA\${APP_NAME}"
InstallDirRegKey HKCU "${APP_REG}" "InstallDir"
RequestExecutionLevel user
SetCompressor /SOLID lzma

; Иконка установщика и ярлыков — общая с игрой (29.11.26).
Icon "icon_arena.ico"
UninstallIcon "icon_arena.ico"

VIProductVersion "0.1.0.0"
VIAddVersionKey "ProductName" "${APP_NAME}"
VIAddVersionKey "ProductVersion" "${APP_VERSION}"
VIAddVersionKey "FileVersion" "${APP_VERSION}"
VIAddVersionKey "FileDescription" "${APP_NAME} installer"
VIAddVersionKey "LegalCopyright" "${APP_PUBLISHER}"
VIAddVersionKey "CompanyName" "${APP_PUBLISHER}"

; ── Флаги автообновления ─────────────────────────────────────────
Var IsUpdate
Var IsPassive
Var ShouldRestart

Function .onInit
  ${GetParameters} $R0

  ClearErrors
  ${GetOptions} $R0 "/UPDATE" $R1
  ${IfNot} ${Errors}
    StrCpy $IsUpdate "1"
  ${EndIf}

  ClearErrors
  ${GetOptions} $R0 "/P" $R1
  ${IfNot} ${Errors}
    StrCpy $IsPassive "1"
  ${EndIf}

  ClearErrors
  ${GetOptions} $R0 "/R" $R1
  ${IfNot} ${Errors}
    StrCpy $ShouldRestart "1"
  ${EndIf}

  ${If} $IsUpdate == "1"
    ; Обновление ставится в ту же папку, что выбрал пользователь при установке.
    ReadRegStr $0 HKCU "${APP_REG}" "InstallDir"
    ${If} $0 != ""
      StrCpy $INSTDIR $0
    ${EndIf}
    ; Обновление поверх работающей игры невозможно — закрываем её.
    ExecWait 'taskkill /f /im ${APP_EXE}' $R2
  ${EndIf}
FunctionEnd

; Обновление не показывает страницы — только прогресс установки.
Function SkipIfUpdate
  ${If} $IsUpdate == "1"
    Abort
  ${EndIf}
FunctionEnd

!define MUI_ABORTWARNING
!define MUI_FINISHPAGE_RUN "$INSTDIR\${APP_EXE}"
!define MUI_FINISHPAGE_RUN_TEXT "Запустить ${APP_NAME}"

!define MUI_PAGE_CUSTOMFUNCTION_PRE SkipIfUpdate
!insertmacro MUI_PAGE_WELCOME

!define MUI_PAGE_CUSTOMFUNCTION_PRE SkipIfUpdate
!insertmacro MUI_PAGE_DIRECTORY

!insertmacro MUI_PAGE_INSTFILES

!define MUI_PAGE_CUSTOMFUNCTION_PRE SkipIfUpdate
!insertmacro MUI_PAGE_FINISH

!insertmacro MUI_LANGUAGE "Russian"
!insertmacro MUI_LANGUAGE "English"

Section "Игра" SecMain
  SetOutPath "$INSTDIR"
  ; Весь билд: exe + dll + инструкция. Папка windows готовится батником.
  File /r "..\build\windows\*.*"

  WriteRegStr HKCU "${APP_REG}" "InstallDir" "$INSTDIR"
  WriteRegStr HKCU "${APP_REG}" "Version" "${APP_VERSION}"

  WriteUninstaller "$INSTDIR\Uninstall.exe"

  CreateDirectory "$SMPROGRAMS\${APP_NAME}"
  CreateShortcut "$SMPROGRAMS\${APP_NAME}\${APP_NAME}.lnk" "$INSTDIR\${APP_EXE}"
  CreateShortcut "$SMPROGRAMS\${APP_NAME}\Удалить ${APP_NAME}.lnk" "$INSTDIR\Uninstall.exe"
  CreateShortcut "$DESKTOP\${APP_NAME}.lnk" "$INSTDIR\${APP_EXE}"

  ${GetSize} "$INSTDIR" "/S=0K" $0 $1 $2
  IntFmt $0 "0x%08X" $0
  WriteRegDWORD HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\${APP_NAME}" "EstimatedSize" "$0"
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\${APP_NAME}" "DisplayName" "${APP_NAME}"
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\${APP_NAME}" "DisplayVersion" "${APP_VERSION}"
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\${APP_NAME}" "Publisher" "${APP_PUBLISHER}"
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\${APP_NAME}" "UninstallString" "$INSTDIR\Uninstall.exe"
SectionEnd

; Страница финиша при обновлении пропущена, поэтому перезапуск — здесь.
Function .onInstSuccess
  ${If} $IsUpdate == "1"
  ${AndIf} $ShouldRestart == "1"
    Exec '"$INSTDIR\${APP_EXE}"'
  ${EndIf}
FunctionEnd

Section "Uninstall"
  Delete "$INSTDIR\${APP_EXE}"
  Delete "$INSTDIR\*.dll"
  Delete "$INSTDIR\ЧИТАЙ_МЕНЯ.txt"
  Delete "$INSTDIR\Uninstall.exe"
  RMDir /r "$INSTDIR"

  Delete "$SMPROGRAMS\${APP_NAME}\${APP_NAME}.lnk"
  Delete "$SMPROGRAMS\${APP_NAME}\Удалить ${APP_NAME}.lnk"
  RMDir "$SMPROGRAMS\${APP_NAME}"
  Delete "$DESKTOP\${APP_NAME}.lnk"

  DeleteRegKey HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\${APP_NAME}"
  DeleteRegKey HKCU "${APP_REG}"
SectionEnd
