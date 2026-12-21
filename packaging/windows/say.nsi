; SAY Windows installer (NSIS 3+)
Unicode true

!ifndef VERSION
  !define VERSION "0.1.0"
!endif
!ifndef BINARY
  !define BINARY "say.exe"
!endif
!ifndef LICENSE
  !define LICENSE "LICENSE"
!endif
!ifndef OUTFILE
  !define OUTFILE "say-setup.exe"
!endif

Name "SAY ${VERSION}"
OutFile "${OUTFILE}"
InstallDir "$PROGRAMFILES64\SAY"
InstallDirRegKey HKLM "Software\SAY" "InstallDir"
RequestExecutionLevel admin
ShowInstDetails show
ShowUninstDetails show

!include "MUI2.nsh"
!define MUI_ABORTWARNING
!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "English"

Section "Install"
  SetOutPath "$INSTDIR"
  File "${BINARY}"
  File /oname=LICENSE "${LICENSE}"
  WriteUninstaller "$INSTDIR\uninstall.exe"

  WriteRegStr HKLM "Software\SAY" "InstallDir" "$INSTDIR"
  WriteRegStr HKLM "Software\SAY" "Version" "${VERSION}"

  WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\SAY" "DisplayName" "SAY ${VERSION}"
  WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\SAY" "DisplayVersion" "${VERSION}"
  WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\SAY" "Publisher" "SAY Project"
  WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\SAY" "InstallLocation" "$INSTDIR"
  WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\SAY" "UninstallString" '"$INSTDIR\uninstall.exe"'

  ; Append the install directory to the machine PATH.
  ReadRegStr $0 HKLM "SYSTEM\CurrentControlSet\Control\Session Manager\Environment" "Path"
  StrCmp $0 "" 0 path_append
  WriteRegExpandStr HKLM "SYSTEM\CurrentControlSet\Control\Session Manager\Environment" "Path" "$INSTDIR"
  Goto path_broadcast
  path_append:
  WriteRegExpandStr HKLM "SYSTEM\CurrentControlSet\Control\Session Manager\Environment" "Path" "$0;$INSTDIR"
  path_broadcast:
  System::Call 'user32::SendMessageTimeoutW(i 0xffff, i 0x001A, i 0, w "Environment", i 2, i 5000, *i .r3)'
SectionEnd

Section "Uninstall"
  Delete "$INSTDIR\say.exe"
  Delete "$INSTDIR\LICENSE"
  Delete "$INSTDIR\uninstall.exe"
  RMDir "$INSTDIR"
  DeleteRegKey HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\SAY"
  DeleteRegKey HKLM "Software\SAY"
SectionEnd
