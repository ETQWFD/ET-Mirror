# ETOS Mirror · Windows 一键构建 + 打包脚本（需在 Windows 10/11 x64 上运行）
#
# 前置：Flutter SDK 3.47.7、Visual Studio 2022（“使用 C++ 的桌面开发”）、NSIS 3（makensis）
# 用法（PowerShell，在仓库根目录）：
#   powershell -ExecutionPolicy Bypass -File packaging\windows\build_windows.ps1 -Role server -Version 1.2.1
#   powershell -ExecutionPolicy Bypass -File packaging\windows\build_windows.ps1 -Role client -Version 1.2.1
# 产物（dist\windows\）：
#   ET-Mirror-<Server|Client>-Setup-<Version>-x64.exe            NSIS 安装包（RequestExecutionLevel=admin/user）
#   ET-Mirror-<Server|Client>-<Version>-windows-x64-portable.zip  免安装便携包
param(
  [ValidateSet('server', 'client')]
  [string]$Role = 'server',
  [string]$Version = '1.2.1'
)

$ErrorActionPreference = 'Stop'
$root = Resolve-Path (Join-Path $PSScriptRoot '..\..')
Set-Location $root

$roleCap = if ($Role -eq 'server') { 'Server' } else { 'Client' }
$appName = if ($Role -eq 'server') { 'ETOS Mirror 服务端' } else { 'ETOS Mirror 客户端' }

# 按角色写入 Windows 可执行文件权限清单：
# - 服务端：requireAdministrator，每次运行自动请求管理员权限（防火墙/录屏所需）
# - 客户端：asInvoker，普通权限运行即可观看
$elevation = if ($Role -eq 'server') { 'requireAdministrator' } else { 'asInvoker' }
$manifest = @"
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<assembly xmlns="urn:schemas-microsoft-com:asm.v1" manifestVersion="1.0">
  <application xmlns="urn:schemas-microsoft-com:asm.v3">
    <windowsSettings>
      <dpiAwareness xmlns="http://schemas.microsoft.com/SMI/2016/WindowsSettings">PerMonitorV2</dpiAwareness>
    </windowsSettings>
  </application>
  <trustInfo xmlns="urn:schemas-microsoft-com:asm.v3">
    <security>
      <requestedPrivileges>
        <requestedExecutionLevel level="$elevation" uiAccess="false"/>
      </requestedPrivileges>
    </security>
  </trustInfo>
  <compatibility xmlns="urn:schemas-microsoft-com:compatibility.v1">
    <application>
      <supportedOS Id="{8e0f7a12-bfb3-4fe8-b9a5-48fd50a15a9a}"/>
    </application>
  </compatibility>
</assembly>
"@
# 必须以无 BOM UTF-8 写入，否则 CI 的 mt.exe 合并清单会报 LNK1327。
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[IO.File]::WriteAllText((Join-Path $root 'windows\runner\runner.exe.manifest'), $manifest, $utf8NoBom)

# 按角色写入 Windows 可执行文件图标（服务端=手机发送信号，客户端=信号接收）
$roleIcon = Join-Path $root "assets\icons\windows\$Role.ico"
if (-not (Test-Path $roleIcon)) { throw "缺少角色图标：$roleIcon（先运行 packaging\icons\generate_icons.py）" }
Copy-Item -Force $roleIcon (Join-Path $root 'windows\runner\resources\app_icon.ico')

Write-Host "==> flutter build windows --release ($Role)"
flutter build windows --release -t "lib\main_$Role.dart"
if ($LASTEXITCODE -ne 0) { throw "flutter build windows 失败" }

$release = Join-Path $root 'build\windows\x64\runner\Release'
$stage = Join-Path $root "dist\windows\$Role"
if (Test-Path $stage) { Remove-Item -Recurse -Force $stage }
New-Item -ItemType Directory -Force -Path $stage | Out-Null
Copy-Item -Recurse -Force (Join-Path $release '*') $stage

# flutter build windows 不区分 role，两个角色都产出 et_mirror.exe；
# 这里把 exe 改名成角色专属文件名（Dart 代码不依赖 exe 名称，dll/data 仍在同目录）。
$exeName = if ($Role -eq 'server') { 'ETMirrorServer.exe' } else { 'ETMirrorClient.exe' }
Rename-Item (Join-Path $stage 'et_mirror.exe') $exeName

Write-Host "==> 便携包：ET-Mirror-$roleCap-$Version-windows-x64-portable.zip"
$portableName = "ET-Mirror-$roleCap-$Version-windows-x64-portable"
$portableStage = Join-Path $root "dist\windows\$portableName"
if (Test-Path $portableStage) { Remove-Item -Recurse -Force $portableStage }
Copy-Item -Recurse -Force $stage $portableStage
$portableZip = Join-Path $root "dist\windows\$portableName.zip"
if (Test-Path $portableZip) { Remove-Item -Force $portableZip }
Compress-Archive -Path (Join-Path $portableStage '*') -DestinationPath $portableZip
Remove-Item -Recurse -Force $portableStage

# 查找 makensis（NSIS 3）：优先 PATH，其次 NSIS 默认安装目录
$makensis = Get-Command makensis -ErrorAction SilentlyContinue
$makensisPath = if ($makensis) { $makensis.Source } else {
  $candidates = @(
    "${env:ProgramFiles(x86)}\NSIS\makensis.exe",
    "$env:ProgramFiles\NSIS\makensis.exe"
  )
  $candidates | Where-Object { Test-Path $_ } | Select-Object -First 1
}
if (-not $makensisPath) { throw "未找到 NSIS（makensis）。请先安装：choco install nsis -y" }

Write-Host "==> makensis /DAppRole=$Role /DAppVersion=$Version packaging\windows\etmirror.nsi"
& $makensisPath "/DAppRole=$Role" "/DAppVersion=$Version" (Join-Path $root 'packaging\windows\etmirror.nsi')
if ($LASTEXITCODE -ne 0) { throw "NSIS 安装包编译失败" }

Write-Host "==> 完成（$appName $Version）："
Write-Host "    dist\windows\ET-Mirror-$roleCap-Setup-$Version-x64.exe"
Write-Host "    dist\windows\ET-Mirror-$roleCap-$Version-windows-x64-portable.zip"
