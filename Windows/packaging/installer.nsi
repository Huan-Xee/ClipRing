Unicode true
RequestExecutionLevel user
ManifestSupportedOS all
ManifestDPIAware true
SetCompressor /SOLID lzma
!include "MUI2.nsh"
!include "LogicLib.nsh"
!include "WinVer.nsh"
!include "x64.nsh"

!define APP "剪贴环 ClipRing"
!define UNINSTALL_KEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\ClipRing"
Name "${APP}"
OutFile "${SETUP_OUTPUT}"
InstallDir "$LOCALAPPDATA\Programs\ClipRing"
BrandingText "ClipRing"
Icon "${ICON_FILE}"
UninstallIcon "${ICON_FILE}"
VIProductVersion "${APP_VERSION}.0"
VIAddVersionKey /LANG=2052 "ProductName" "${APP}"
VIAddVersionKey /LANG=2052 "ProductVersion" "${APP_VERSION}"
VIAddVersionKey /LANG=2052 "FileVersion" "${APP_VERSION}.0"
VIAddVersionKey /LANG=2052 "FileDescription" "剪贴环 Windows ${ARCH} 安装程序"
VIAddVersionKey /LANG=2052 "LegalCopyright" "剪贴环"

!define MUI_FINISHPAGE_RUN "$INSTDIR\ClipRing.exe"
!define MUI_FINISHPAGE_RUN_TEXT "启动剪贴环"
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

Section "剪贴环"
  SetOutPath "$INSTDIR"
  File "/oname=ClipRing.new.exe" "${APP_BINARY}"
  replace:
  System::Call 'kernel32::MoveFileExW(w "$INSTDIR\ClipRing.new.exe", w "$INSTDIR\ClipRing.exe", i 9) i.r0'
  ${If} $0 == 0
    MessageBox MB_RETRYCANCEL|MB_ICONEXCLAMATION "无法更新程序文件。请从系统托盘退出剪贴环，然后重试。" /SD IDCANCEL IDRETRY replace
    Delete "$INSTDIR\ClipRing.new.exe"
    SetErrorLevel 1
    Abort
  ${EndIf}
  File "/oname=THIRD-PARTY-NOTICES.txt" "${NOTICES_FILE}"
  WriteUninstaller "$INSTDIR\Uninstall.exe"
  CreateShortcut "$SMPROGRAMS\剪贴环.lnk" "$INSTDIR\ClipRing.exe"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayName" "${APP}"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayVersion" "${APP_VERSION}"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayIcon" "$INSTDIR\ClipRing.exe"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "InstallLocation" "$INSTDIR"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "UninstallString" '"$INSTDIR\Uninstall.exe"'
  WriteRegDWORD HKCU "${UNINSTALL_KEY}" "NoModify" 1
  WriteRegDWORD HKCU "${UNINSTALL_KEY}" "NoRepair" 1
SectionEnd

Section "Uninstall"
  SetShellVarContext current
  remove_app:
  ClearErrors
  Delete "$INSTDIR\ClipRing.exe"
  ${If} ${Errors}
    MessageBox MB_RETRYCANCEL|MB_ICONEXCLAMATION "无法删除程序文件。请从系统托盘退出剪贴环，然后重试。" /SD IDCANCEL IDRETRY remove_app
    SetErrorLevel 1
    Abort
  ${EndIf}
  Delete "$INSTDIR\THIRD-PARTY-NOTICES.txt"
  Delete "$SMPROGRAMS\剪贴环.lnk"
  DeleteRegKey HKCU "${UNINSTALL_KEY}"
  Delete "$INSTDIR\Uninstall.exe"
  RMDir "$INSTDIR"
SectionEnd
