Unicode true
RequestExecutionLevel user
ManifestSupportedOS all
ManifestDPIAware true
SetCompressor /SOLID lzma
!include "MUI2.nsh"
!include "LogicLib.nsh"
!include "WinVer.nsh"
!include "x64.nsh"

!define APP "PasteBack"
; Keep one Settings entry across the rename. Upgrades reuse its InstallLocation.
!define UNINSTALL_KEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\ClipRing"
Name "${APP}"
OutFile "${SETUP_OUTPUT}"
InstallDir "$LOCALAPPDATA\Programs\PasteBack"
InstallDirRegKey HKCU "${UNINSTALL_KEY}" "InstallLocation"
BrandingText "${APP}"
Icon "${ICON_FILE}"
UninstallIcon "${ICON_FILE}"
VIProductVersion "${APP_VERSION}.0"
VIAddVersionKey /LANG=2052 "ProductName" "${APP}"
VIAddVersionKey /LANG=2052 "ProductVersion" "${APP_VERSION}"
VIAddVersionKey /LANG=2052 "FileVersion" "${APP_VERSION}.0"
VIAddVersionKey /LANG=2052 "FileDescription" "PasteBack Windows ${ARCH} 安装程序"
VIAddVersionKey /LANG=2052 "LegalCopyright" "${APP}"

!define MUI_FINISHPAGE_RUN "$INSTDIR\PasteBack.exe"
!define MUI_FINISHPAGE_RUN_TEXT "启动 PasteBack"
!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "SimpChinese"

Function .onInit
  SetShellVarContext current
  ${IfNot} ${AtLeastWin10}
    MessageBox MB_OK|MB_ICONSTOP "本程序需要 Windows 10 或更新版本。" /SD IDOK
    SetErrorLevel 1
    Abort
  ${EndIf}
  !if "${ARCH}" == "x64"
    ${IfNot} ${RunningX64}
      MessageBox MB_OK|MB_ICONSTOP "当前系统需要 32 位版本，请使用 x86 安装包。" /SD IDOK
      SetErrorLevel 1
      Abort
    ${EndIf}
  !endif
FunctionEnd

Section "${APP}"
  SetOutPath "$INSTDIR"
  ; Only the legacy installer's registered executable belongs to this upgrade.
  ReadRegStr $2 HKCU "${UNINSTALL_KEY}" "DisplayIcon"
  File "/oname=PasteBack.new.exe" "${APP_BINARY}"
  StrCpy $1 0
  ${IfNot} ${FileExists} "$INSTDIR\PasteBack.exe"
    StrCpy $1 1
  ${EndIf}
  replace:
  System::Call 'kernel32::MoveFileExW(w "$INSTDIR\PasteBack.new.exe", w "$INSTDIR\PasteBack.exe", i 9) i.r0'
  ${If} $0 == 0
    MessageBox MB_RETRYCANCEL|MB_ICONEXCLAMATION "无法更新程序文件。请从系统托盘退出 PasteBack，然后重试。" /SD IDCANCEL IDRETRY replace
    Delete "$INSTDIR\PasteBack.new.exe"
    SetErrorLevel 1
    Abort
  ${EndIf}
  ${If} $2 == "$INSTDIR\ClipRing.exe"
  ${AndIf} ${FileExists} "$INSTDIR\ClipRing.exe"
    remove_previous:
    ClearErrors
    Delete "$INSTDIR\ClipRing.exe"
    ${If} ${Errors}
      MessageBox MB_RETRYCANCEL|MB_ICONEXCLAMATION "请从系统托盘退出正在运行的旧版本，然后重试。" /SD IDCANCEL IDRETRY remove_previous
      ; On a first upgrade, cancelling leaves the old install and shortcut intact.
      ${If} $1 == 1
        Delete "$INSTDIR\PasteBack.exe"
      ${EndIf}
      SetErrorLevel 1
      Abort
    ${EndIf}
  ${EndIf}
  File "/oname=THIRD-PARTY-NOTICES.txt" "${NOTICES_FILE}"
  WriteUninstaller "$INSTDIR\Uninstall.exe"
  CreateShortcut "$SMPROGRAMS\PasteBack.lnk" "$INSTDIR\PasteBack.exe"
  ${If} $2 == "$INSTDIR\ClipRing.exe"
    Delete "$SMPROGRAMS\剪贴环.lnk"
  ${EndIf}
  WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayName" "${APP}"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayVersion" "${APP_VERSION}"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayIcon" "$INSTDIR\PasteBack.exe"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "InstallLocation" "$INSTDIR"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "UninstallString" '"$INSTDIR\Uninstall.exe"'
  WriteRegDWORD HKCU "${UNINSTALL_KEY}" "NoModify" 1
  WriteRegDWORD HKCU "${UNINSTALL_KEY}" "NoRepair" 1
SectionEnd

Section "Uninstall"
  SetShellVarContext current
  remove_app:
  ClearErrors
  Delete "$INSTDIR\PasteBack.exe"
  ${If} ${Errors}
    MessageBox MB_RETRYCANCEL|MB_ICONEXCLAMATION "无法删除程序文件。请从系统托盘退出 PasteBack，然后重试。" /SD IDCANCEL IDRETRY remove_app
    SetErrorLevel 1
    Abort
  ${EndIf}
  Delete "$INSTDIR\THIRD-PARTY-NOTICES.txt"
  Delete "$SMPROGRAMS\PasteBack.lnk"
  DeleteRegKey HKCU "${UNINSTALL_KEY}"
  Delete "$INSTDIR\Uninstall.exe"
  RMDir "$INSTDIR"
SectionEnd
