; ETOS Mirror · Inno Setup 安装包脚本（Windows）
; 用法（先运行 packaging\windows\build_windows.ps1）：
;   iscc packaging\windows\etmirror.iss /DAppRole=server
;   iscc packaging\windows\etmirror.iss /DAppRole=client
; 或在 Inno Setup Compiler 里打开本文件直接编译（默认 AppRole=server）。

#ifndef AppRole
  #define AppRole "server"
#endif
#ifndef AppVersion
  #define AppVersion "1.1.0"
#endif

#define AppVersion4 AppVersion + ".0"
#define AppPublisher "ETOS"

#if AppRole == "server"
  #define AppId "com.et.etmirror.server"
  #define AppRoleCap "Server"
  #define AppName "ETOS Mirror 服务端"
  #define AppExe "ETMirrorServer.exe"
  #define AppDesc "ETOS · 局域网实时投屏 · 画面源（共享本机屏幕）"
#elif AppRole == "client"
  #define AppId "com.et.etmirror.client"
  #define AppRoleCap "Client"
  #define AppName "ETOS Mirror 客户端"
  #define AppExe "ETMirrorClient.exe"
  #define AppDesc "ETOS · 局域网实时投屏 · 观看端（查看服务端画面）"
#else
  #error AppRole 必须是 server 或 client
#endif

; 源目录：仓库根目录下 dist\windows\<role>\（由 build_windows.ps1 生成）
#define StageDir "..\..\dist\windows\" + AppRole
#define OutDir "..\..\dist\windows"

[Setup]
AppId={{#AppId}}
AppName={#AppName}
AppVersion={#AppVersion}
AppPublisher={#AppPublisher}
AppComments={#AppDesc}
DefaultDirName={autopf}\ETOS Mirror\{#AppName}
DefaultGroupName={#AppName}
DisableProgramGroupPage=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog commandline
OutputDir={#OutDir}
OutputBaseFilename=ET-Mirror-{#AppRoleCap}-Setup-{#AppVersion}-x64
SetupIconFile=..\..\windows\runner\resources\app_icon.ico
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
Name: "chinesesimp"; MessagesFile: "compiler:Languages\ChineseSimplified.isl"; Flags: skipifmissing
Name: "english"; MessagesFile: "compiler:Default.isl"

[Files]
Source: "{#StageDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\{#AppName}"; Filename: "{app}\{#AppExe}"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExe}"; Tasks: desktopicon

[Tasks]
Name: "desktopicon"; Description: "创建桌面快捷方式"; GroupDescription: "附加任务:"

[Run]
Filename: "{app}\{#AppExe}"; Description: "立即运行 {#AppName}"; Flags: nowait postinstall skipifsilent

[UninstallDelete]
Type: filesandordirs; Name: "{app}"
