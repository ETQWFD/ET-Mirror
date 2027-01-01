Unicode true
!include "MUI2.nsh"
!include "LogicLib.nsh"
!include "x64.nsh"

; ETOS Mirror · NSIS 安装包脚本（Windows x64）
; 用法（先运行 packaging\windows\build_windows.ps1 生成 dist\windows\<role>\）：
;   makensis /DAppRole=server /DAppVersion=1.2.1 packaging\windows\etmirror.nsi
;   makensis /DAppRole=client /DAppVersion=1.2.1 packaging\windows\etmirror.nsi

!ifndef AppRole
  !define AppRole "server"
!endif
!ifndef AppVersion
  !define AppVersion "1.2.1"
!endif

!if "${AppRole}" == "server"
  !define AppId "com.et.etmirror.server"
  !define AppRoleCap "Server"
  !define AppName "ETOS Mirror 服务端"
  !define AppExe "ETMirrorServer.exe"
  !define AppDesc "ETOS · 局域网 / 中继远程实时投屏 · 画面源（启动即实时监控，扫码免确认配对）"
  !define AppIcon "..\..\assets\icons\windows\server.ico"
  !define StageDir "..\..\dist\windows\server"
  !define RequestLevel "admin"
  !define InstallDirValue "$PROGRAMFILES64\ETOS Mirror\${AppName}"
  !define UninstallRegRoot "HKLM"
!else if "${AppRole}" == "client"
  !define AppId "com.et.etmirror.client"
  !define AppRoleCap "Client"
  !define AppName "ETOS Mirror 客户端"
  !define AppExe "ETMirrorClient.exe"
  !define AppDesc "ETOS · 局域网 / 中继远程实时投屏 · 观看端（扫码自动配对）"
  !define AppIcon "..\..\assets\icons\windows\client.ico"
  !define StageDir "..\..\dist\windows\client"
  !define RequestLevel "user"
  !define InstallDirValue "$LOCALAPPDATA\Programs\ETOS Mirror\${AppName}"
  !define UninstallRegRoot "HKCU"
!else
  !error "AppRole 必须是 server 或 client"
!endif

!define OutDir "..\..\dist\windows"
!define OutFile "ET-Mirror-${AppRoleCap}-Setup-${AppVersion}-x64.exe"
!define UninstallKey "Software\Microsoft\Windows\CurrentVersion\Uninstall\${AppId}"

Name "${AppName}"
Caption "${AppName} ${AppVersion} 安装"
BrandingText "ETOS · 版权所有 © 2027 ETOS"
OutFile "${OutDir}\${OutFile}"
InstallDir "${InstallDirValue}"
RequestExecutionLevel ${RequestLevel}
Icon "${AppIcon}"
UninstallIcon "${AppIcon}"
SetCompressor /SOLID lzma
ShowInstDetails show
ShowUnInstDetails show

VIProductVersion "${AppVersion}.0"
VIAddVersionKey /LANG=2052 "ProductName" "${AppName}"
VIAddVersionKey /LANG=2052 "ProductVersion" "${AppVersion}"
VIAddVersionKey /LANG=2052 "CompanyName" "ETOS"
VIAddVersionKey /LANG=2052 "FileDescription" "${AppDesc}"
VIAddVersionKey /LANG=2052 "FileVersion" "${AppVersion}.0"
VIAddVersionKey /LANG=2052 "LegalCopyright" "Copyright (C) 2027 ETOS"

!define MUI_ICON "${AppIcon}"
!define MUI_UNICON "${AppIcon}"
!define MUI_ABORTWARNING
!define MUI_FINISHPAGE_RUN "$INSTDIR\${AppExe}"
!define MUI_FINISHPAGE_RUN_TEXT "立即运行 ${AppName}"

!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH

!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_UNPAGE_FINISH

!insertmacro MUI_LANGUAGE "SimpChinese"
!insertmacro MUI_LANGUAGE "English"

Function .onInit
  SetRegView 64
  ${IfNot} ${RunningX64}
    MessageBox MB_ICONSTOP "ETOS Mirror 仅支持 64 位 Windows 10/11。" /SD IDOK
    Abort
  ${EndIf}
FunctionEnd

Function un.onInit
  SetRegView 64
FunctionEnd

Section "${AppName}" SecMain
  SectionIn RO
  SetOutPath "$INSTDIR"
  File /r "${StageDir}\*.*"
  WriteUninstaller "$INSTDIR\Uninstall.exe"

  CreateDirectory "$SMPROGRAMS\${AppName}"
  CreateShortCut "$SMPROGRAMS\${AppName}\${AppName}.lnk" "$INSTDIR\${AppExe}" "" "$INSTDIR\${AppExe}" 0
  CreateShortCut "$SMPROGRAMS\${AppName}\卸载 ${AppName}.lnk" "$INSTDIR\Uninstall.exe" "" "$INSTDIR\Uninstall.exe" 0
  CreateShortCut "$DESKTOP\${AppName}.lnk" "$INSTDIR\${AppExe}" "" "$INSTDIR\${AppExe}" 0

  WriteRegStr ${UninstallRegRoot} "${UninstallKey}" "DisplayName" "${AppName}"
  WriteRegStr ${UninstallRegRoot} "${UninstallKey}" "DisplayVersion" "${AppVersion}"
  WriteRegStr ${UninstallRegRoot} "${UninstallKey}" "Publisher" "ETOS"
  WriteRegStr ${UninstallRegRoot} "${UninstallKey}" "DisplayIcon" "$INSTDIR\${AppExe}"
  WriteRegStr ${UninstallRegRoot} "${UninstallKey}" "InstallLocation" "$INSTDIR"
  WriteRegStr ${UninstallRegRoot} "${UninstallKey}" "UninstallString" '"$INSTDIR\Uninstall.exe"'
  WriteRegStr ${UninstallRegRoot} "${UninstallKey}" "QuietUninstallString" '"$INSTDIR\Uninstall.exe" /S'
  WriteRegDWORD ${UninstallRegRoot} "${UninstallKey}" "NoModify" 1
  WriteRegDWORD ${UninstallRegRoot} "${UninstallKey}" "NoRepair" 1

!if "${AppRole}" == "server"
  DetailPrint "正在添加 Windows 防火墙入站规则（TCP 45679 / UDP 45678）..."
  nsExec::ExecToLog '"$SYSDIR\netsh.exe" advfirewall firewall delete rule name=ETOS-Mirror-Server-TCP-45679'
  Pop $0
  nsExec::ExecToLog '"$SYSDIR\netsh.exe" advfirewall firewall delete rule name=ETOS-Mirror-Server-UDP-45678'
  Pop $0
  nsExec::ExecToLog '"$SYSDIR\netsh.exe" advfirewall firewall add rule name=ETOS-Mirror-Server-TCP-45679 dir=in action=allow protocol=TCP localport=45679 profile=any enable=yes'
  Pop $0
  nsExec::ExecToLog '"$SYSDIR\netsh.exe" advfirewall firewall add rule name=ETOS-Mirror-Server-UDP-45678 dir=in action=allow protocol=UDP localport=45678 profile=any enable=yes'
  Pop $0
!endif
SectionEnd

Section "Uninstall"
!if "${AppRole}" == "server"
  nsExec::ExecToLog '"$SYSDIR\netsh.exe" advfirewall firewall delete rule name=ETOS-Mirror-Server-TCP-45679'
  Pop $0
  nsExec::ExecToLog '"$SYSDIR\netsh.exe" advfirewall firewall delete rule name=ETOS-Mirror-Server-UDP-45678'
  Pop $0
!endif
  Delete "$DESKTOP\${AppName}.lnk"
  Delete "$SMPROGRAMS\${AppName}\${AppName}.lnk"
  Delete "$SMPROGRAMS\${AppName}\卸载 ${AppName}.lnk"
  RMDir "$SMPROGRAMS\${AppName}"
  DeleteRegKey ${UninstallRegRoot} "${UninstallKey}"
  RMDir /r "$INSTDIR"
SectionEnd
