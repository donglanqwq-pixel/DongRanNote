; Supported electron-builder custom NSIS script. WriteUninstaller runs on the
; user's Windows computer during installation, so Linux builds need no Wine.
!include "common.nsh"
!include "MUI2.nsh"
!include "nsProcess.nsh"
!include "${PROJECT_DIR}/.cache/installer-payload.nsh"

RequestExecutionLevel user
InstallDir "$LOCALAPPDATA\Programs\QingjianNotes"
ShowInstDetails show
ShowUninstDetails show
!define UNINSTALL_KEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\QingjianNotes"
!define INSTALL_MARKER ".qingjian-install.ini"
!define MUI_ABORTWARNING
!define MUI_WELCOMEPAGE_TEXT "冬冉Note将安装到当前用户的本地程序目录。无需管理员权限。$\r$\n$\r$\n请先退出正在运行的冬冉Note。已有笔记保留在用户数据目录，升级与卸载不会删除笔记。$\r$\n$\r$\n本版本为 Electron 桌面封装，使用随包 Flutter Web 页面。"
!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro addLangs

!macro requireStopped
  ${nsProcess::FindProcess} "QingjianNotes.exe" $0
  ${If} $0 == 0
    MessageBox MB_OK|MB_ICONEXCLAMATION "冬冉Note仍在运行。请返回应用，确认保存后退出，再重新运行安装或卸载程序。"
    Abort
  ${EndIf}
  ${nsProcess::Unload}
!macroend

Function .onInit
  SetShellVarContext current
  SetRegView 64
  ${IfNot} ${AtLeastWin10}
    MessageBox MB_OK|MB_ICONSTOP "本版本需要 Windows 10 或更新版本（x64）。"
    Abort
  ${EndIf}
  ${IfNot} ${RunningX64}
    MessageBox MB_OK|MB_ICONSTOP "请在 x64 Windows 上安装此版本。"
    Abort
  ${EndIf}
  ; Fixed destination prevents an arbitrary command-line /D path from becoming
  ; an uninstall deletion target. There is no directory-selection page.
  StrCpy $INSTDIR "$LOCALAPPDATA\Programs\QingjianNotes"
  !insertmacro requireStopped
  IfFileExists "$INSTDIR\*.*" 0 new_install
  ReadINIStr $0 "$INSTDIR\${INSTALL_MARKER}" "application" "id"
  StrCmp $0 "${APP_ID}" new_install
    MessageBox MB_OK|MB_ICONSTOP "安装目录已存在其他内容。请先将该目录中的文件移至安全位置，再重新安装。$\r$\n$INSTDIR"
    Abort
  new_install:
FunctionEnd

Section "冬冉Note" INSTALL_SECTION
  !insertmacro requireStopped
  SetOverwrite on
  !insertmacro installQingjianFiles
  WriteINIStr "$INSTDIR\${INSTALL_MARKER}" "application" "id" "${APP_ID}"
  WriteINIStr "$INSTDIR\${INSTALL_MARKER}" "application" "version" "${VERSION}"
  WriteUninstaller "$INSTDIR\Uninstall QingjianNotes.exe"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayName" "冬冉Note"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayVersion" "${VERSION}"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "Publisher" "DongRan Note contributors"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "InstallLocation" "$INSTDIR"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayIcon" "$INSTDIR\QingjianNotes.exe"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "UninstallString" '$\"$INSTDIR\Uninstall QingjianNotes.exe$\"'
  WriteRegDWORD HKCU "${UNINSTALL_KEY}" "NoModify" 1
  WriteRegDWORD HKCU "${UNINSTALL_KEY}" "NoRepair" 1
  WriteRegDWORD HKCU "${UNINSTALL_KEY}" "EstimatedSize" ${APP_64_UNPACKED_SIZE}
  ; Remove only the known previous-brand shortcuts during an upgrade.
  Delete "$DESKTOP\轻笺 Qingjian Notes.lnk"
  Delete "$SMPROGRAMS\轻笺 Qingjian Notes.lnk"
  CreateShortCut "$DESKTOP\冬冉Note.lnk" "$INSTDIR\QingjianNotes.exe"
  CreateShortCut "$SMPROGRAMS\冬冉Note.lnk" "$INSTDIR\QingjianNotes.exe"
SectionEnd

Function un.onInit
  SetShellVarContext current
  SetRegView 64
  StrCmp $INSTDIR "$LOCALAPPDATA\Programs\QingjianNotes" 0 invalid_install
  ReadINIStr $0 "$INSTDIR\${INSTALL_MARKER}" "application" "id"
  StrCmp $0 "${APP_ID}" valid_install
  invalid_install:
    MessageBox MB_OK|MB_ICONSTOP "无法确认冬冉Note安装位置，已停止卸载，未删除任何文件。"
    Abort
  valid_install:
  !insertmacro requireStopped
FunctionEnd

Section "Uninstall"
  !insertmacro requireStopped
  ; Delete only files present in the build's payload. Unknown files and the
  ; independent %APPDATA%\QingjianNotes data directory are preserved.
  !insertmacro uninstallQingjianFiles
  Delete "$INSTDIR\Uninstall QingjianNotes.exe"
  Delete "$INSTDIR\${INSTALL_MARKER}"
  RMDir "$INSTDIR"
  Delete "$DESKTOP\冬冉Note.lnk"
  Delete "$SMPROGRAMS\冬冉Note.lnk"
  DeleteRegKey HKCU "${UNINSTALL_KEY}"
SectionEnd
