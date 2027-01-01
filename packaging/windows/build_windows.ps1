# ETOS Mirror · Windows 一键构建 + 打包脚本（需在 Windows 10/11 x64 上运行）
#
# 前置：Flutter SDK 3.47.7、Visual Studio 2022（“使用 C++ 的桌面开发”）、NSIS 3（makensis）
# 用法（PowerShell，在仓库根目录）：
#   powershell -ExecutionPolicy Bypass -File packaging\windows\build_windows.ps1 -Role server -Version 1.2.2
#   powershell -ExecutionPolicy Bypass -File packaging\windows\build_windows.ps1 -Role client -Version 1.2.2
# 产物（dist\windows\）：
#   ET-Mirror-<Server|Client>-Setup-<Version>-x64.exe            NSIS 安装包（RequestExecutionLevel=admin/user）
#   ET-Mirror-<Server|Client>-<Version>-windows-x64-portable.zip  免安装便携包
param(
  [ValidateSet('server', 'client')]
  [string]$Role = 'server',
  [string]$Version = '1.2.2'
)

$ErrorActionPreference = 'Stop'
$root = Resolve-Path (Join-Path $PSScriptRoot '..\..')
Set-Location $root

$roleCap = if ($Role -eq 'server') { 'Server' } else { 'Client' }
$appName = if ($Role -eq 'server') { 'ETOS Mirror 服务端' } else { 'ETOS Mirror 客户端' }

# 按角色写入编译期角色开关：服务端启动时若未提权会自动通过 UAC 以管理员身份重启，
# 保证每次运行都能拿到管理员权限（防火墙规则 / 系统级录屏）；客户端保持普通权限。
$roleFlag = if ($Role -eq 'server') { 1 } else { 0 }
$roleHeader = "#pragma once`n#define ET_ROLE_SERVER $roleFlag`n"
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[IO.File]::WriteAllText((Join-Path $root 'windows\runner\role_config.h'), $roleHeader, $utf8NoBom)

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
