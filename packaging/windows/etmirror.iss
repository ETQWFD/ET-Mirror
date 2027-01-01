; ETOS Mirror · Inno Setup 安装包脚本（Windows）
; 用法（先运行 packaging\windows\build_windows.ps1）：
;   iscc packaging\windows\etmirror.iss /DAppRole=server
;   iscc packaging\windows\etmirror.iss /DAppRole=client
; 或在 Inno Setup Compiler 里打开本文件直接编译（默认 AppRole=server）。

#ifndef AppRole
  #define AppRole "server"
#endif
#ifndef AppVersion
  #define AppVersion "1.1.1"
#endif

#define AppVersion4 AppVersion + ".0"
#define AppPublisher "ETOS"

#if AppRole == "server"
  #define AppId "com.et.etmirror.server"
  #define AppRoleCap "Server"
  #define AppName "ETOS Mirror 服务端"
  #define AppExe "ETMirrorServer.exe"
  #define AppDesc "ETOS · 局域网实时投屏 · 画面源（启动即实时监控与投屏）"
  #define AppIcon "..\..\assets\icons\windows\server.ico"
  #define AppPrivileges "admin"
#elif AppRole == "client"
  #define AppId "com.et.etmirror.client"
  #define AppRoleCap "Client"
  #define AppName "ETOS Mirror 客户端"
  #define AppExe "ETMirrorClient.exe"
  #define AppDesc "ETOS · 局域网实时投屏 · 观看端（接收并查看服务端画面）"
  #define AppIcon "..\..\assets\icons\windows\client.ico"
  #define AppPrivileges "lowest"
#else
  #error AppRole 必须是 server 或 client
#endif

; 源目录：仓库根目录下 dist\windows\<role>\（由 build_windows.ps1 生成）
#define StageDir "..\..\dist\windows\" + AppRole
#define OutDir "..\..\dist\windows"

[Setup]
AppId={#AppId}
AppName={#AppName}
AppVersion={#AppVersion}
AppPublisher={#AppPublisher}
AppComments={#AppDesc}
DefaultDirName={autopf}\ETOS Mirror\{#AppName}
DefaultGroupName={#AppName}
DisableProgramGroupPage=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
; 服务端需要写入 Windows 防火墙入站规则（TCP 45679 / UDP 45678），否则手机客户端会出现“连接超时”。
PrivilegesRequired={#AppPrivileges}
#if AppRole == "client"
PrivilegesRequiredOverridesAllowed=dialog commandline
#endif
OutputDir={#OutDir}
OutputBaseFilename=ET-Mirror-{#AppRoleCap}-Setup-{#AppVersion}-x64
SetupIconFile={#AppIcon}
UninstallDisplayIcon={app}\{#AppExe}
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
VersionInfoVersion={#AppVersion4}
VersionInfoProductName={#AppName}
VersionInfoDescription={#AppDesc}
VersionInfoCompany=ETOS
VersionInfoCopyright=Copyright (C) 2027 ETOS

[Languages]
Name: "chinesesimp"; MessagesFile: "ChineseSimplified.isl"
Name: "english"; MessagesFile: "compiler:Default.isl"

[Files]
Source: "{#StageDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\{#AppName}"; Filename: "{app}\{#AppExe}"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExe}"; Tasks: desktopicon

[Tasks]
Name: "desktopicon"; Description: "创建桌面快捷方式"; GroupDescription: "附加任务:"

[Run]
#if AppRole == "server"
Filename: "netsh.exe"; Parameters: "advfirewall firewall add rule name=ETOS-Mirror-Server-TCP-45679 dir=in action=allow protocol=TCP localport=45679 profile=any enable=yes"; Flags: runhidden; StatusMsg: "正在添加 Windows 防火墙入站规则（TCP 45679）..."
Filename: "netsh.exe"; Parameters: "advfirewall firewall add rule name=ETOS-Mirror-Server-UDP-45678 dir=in action=allow protocol=UDP localport=45678 profile=any enable=yes"; Flags: runhidden; StatusMsg: "正在添加 Windows 防火墙入站规则（UDP 45678）..."
#endif
Filename: "{app}\{#AppExe}"; Description: "立即运行 {#AppName}"; Flags: nowait postinstall skipifsilent

#if AppRole == "server"
[UninstallRun]
Filename: "netsh.exe"; Parameters: "advfirewall firewall delete rule name=ETOS-Mirror-Server-TCP-45679"; Flags: runhidden; RunOnceId: "ETMirrorRemoveServerTcpRule"
Filename: "netsh.exe"; Parameters: "advfirewall firewall delete rule name=ETOS-Mirror-Server-UDP-45678"; Flags: runhidden; RunOnceId: "ETMirrorRemoveServerUdpRule"
#endif

[UninstallDelete]
Type: filesandordirs; Name: "{app}"
