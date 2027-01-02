#Requires -Version 5.1
<#
.SYNOPSIS
  ET Relay 一键部署脚本（Windows，自动申请管理员权限）

.DESCRIPTION
  1. 安装 ET Relay 中继服务器（HTTP API + WebSocket 信令中继，TCP 45680）
  2. 自动下载并配置 coturn（STUN/TURN，TCP/UDP 3478，中继端口 49160-49200）
  3. 注册开机自启计划任务（SYSTEM 最高权限，后台常驻，异常自动重启）
  4. 自动放行 Windows 防火墙端口并做本地健康检查
  5. 打印服务端 / 客户端 App 中需要填写的 ID 服务器、中继服务器、API 服务器与 Key

.EXAMPLE
  # 右键“使用 PowerShell 运行”，或：
  powershell -ExecutionPolicy Bypass -File .\deploy_relay.ps1 -Key 你的至少8位密钥
  # 可填公网域名/公网 IP 生成 App 配置，NAT 后填写 -PublicIp：
  powershell -ExecutionPolicy Bypass -File .\deploy_relay.ps1 -Key 12345678 -PublicHost relay.example.com -PublicIp 1.2.3.4
#>
param(
    [string]$Key = '',
    [int]$Port = 45680,
    [int]$TurnPort = 3478,
    [string]$PublicHost = '',
    [string]$PublicIp = '',
    [string]$TlsCert = '',
    [string]$TlsKey = '',
    [string]$InstallDir = '',
    [switch]$NoTurn,
    [switch]$NoFirewall,
    [switch]$Help
)

$ErrorActionPreference = 'Stop'

if ($Help) {
    Write-Host @"
ET Relay Windows 一键部署（会自动申请管理员权限）

用法：powershell -ExecutionPolicy Bypass -File deploy_relay.ps1 [选项]
  -Key <密钥>         预共享密钥（至少 8 位可见 ASCII）；不填自动生成 32 位随机 Key
  -Port <端口>        中继 HTTP/WebSocket 端口，默认 45680
  -TurnPort <端口>    STUN/TURN 端口，默认 3478
  -PublicHost <地址>  打印 App 配置时使用的公网 IP 或域名（默认自动取本机 IP）
  -PublicIp <IP>      服务器位于 NAT 后时，coturn 对外宣告的公网 IP（external-ip）
  -TlsCert <文件>     PEM 证书链（如 fullchain.pem），启用后直接提供 HTTPS/WSS
  -TlsKey <文件>      证书私钥，必须与 -TlsCert 同时提供
  -InstallDir <目录>  安装目录，默认 %ProgramFiles%\ET Relay
  -NoTurn             不下载/启动 coturn（仅中继信令 + 内置 STUN）
  -NoFirewall         不修改 Windows 防火墙
  -Help               显示本帮助
"@
    exit 0
}

# ---------- 自动申请管理员权限并保留全部参数 ----------
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host '正在申请管理员权限…' -ForegroundColor Yellow
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ("`"$PSCommandPath`""))
    foreach ($kv in $PSBoundParameters.GetEnumerator()) {
        if ($kv.Value -is [switch]) {
            if ($kv.Value.IsPresent) { $argList += "-$($kv.Key)" }
        } else {
            $argList += "-$($kv.Key)"
            $argList += ("`"$($kv.Value)`"")
        }
    }
    try {
        $proc = Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList ($argList -join ' ') -Wait -PassThru
        exit $proc.ExitCode
    } catch {
        Write-Host '未获得管理员权限，部署已取消。请右键“以管理员身份运行” PowerShell 后重试。' -ForegroundColor Red
        exit 1
    }
}

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
if ([string]::IsNullOrWhiteSpace($InstallDir)) {
    $InstallDir = Join-Path $env:ProgramFiles 'ET Relay'
}
$TaskRelay = 'ET Relay Server'
$TaskTurn = 'ET Relay TURN'
$CoturnUrl = 'https://github.com/SjoerdNLD/coturn_cygwin_build/releases/download/4.10.0/turnserver_4.10.0_cygwinbuild.zip'
$CoturnSha256 = '5f319594eecba0a15251c1d78b8014b8878bf9e2a40c70dee79b8ee5d9fa047c'

function Write-Step([string]$msg) { Write-Host "==> $msg" -ForegroundColor Cyan }
function Write-Warn([string]$msg) { Write-Host "警告：$msg" -ForegroundColor Yellow }

# ---------- 参数校验 ----------
if ($Port -lt 1 -or $Port -gt 65535) { throw '端口必须在 1-65535 之间' }
if ($TurnPort -lt 1 -or $TurnPort -gt 65535) { throw 'TURN 端口必须在 1-65535 之间' }
if ($Key -eq '') {
    $bytes = New-Object byte[] 16
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
    $rng.GetBytes($bytes)
    $Key = ($bytes | ForEach-Object { $_.ToString('x2') }) -join ''
    $generatedKey = $true
} else {
    $Key = $Key.Trim()
    $generatedKey = $false
}
if ($Key.Length -lt 8) { throw 'Key 至少需要 8 位' }
if ($Key -notmatch '^[\x21-\x7E]+$') { throw 'Key 只能包含可见 ASCII 字符（字母、数字、符号），不能包含空格或中文' }
if (($TlsCert -ne '') -xor ($TlsKey -ne '')) { throw '启用 TLS 时必须同时提供 -TlsCert 与 -TlsKey' }
if ($TlsCert -ne '' -and (-not (Test-Path -LiteralPath $TlsCert) -or -not (Test-Path -LiteralPath $TlsKey))) {
    throw "TLS 证书或私钥文件不存在：$TlsCert / $TlsKey"
}

# ---------- 定位中继可执行文件 ----------
$RelaySrc = ''
foreach ($name in @('et-relay-server-windows-x64.exe', 'et-relay-server.exe')) {
    $candidate = Join-Path $ScriptDir $name
    if (Test-Path -LiteralPath $candidate) { $RelaySrc = $candidate; break }
}
if ($RelaySrc -eq '') {
    $installed = Join-Path $InstallDir 'et-relay-server-windows-x64.exe'
    if (Test-Path -LiteralPath $installed) { $RelaySrc = $installed }
}
if ($RelaySrc -eq '') {
    throw '未找到 et-relay-server-windows-x64.exe。请把本脚本与中继程序放在同一目录后重新运行。'
}

Write-Step "安装目录：$InstallDir"
New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null
$RelayDst = Join-Path $InstallDir 'et-relay-server-windows-x64.exe'

# 先停止旧任务/进程，避免覆盖正在运行的可执行文件失败
try { Stop-ScheduledTask -TaskName $TaskRelay -ErrorAction SilentlyContinue } catch {}
try { Stop-ScheduledTask -TaskName $TaskTurn -ErrorAction SilentlyContinue } catch {}
Get-Process -ErrorAction SilentlyContinue | Where-Object {
    try { $_.Path -and ((Resolve-Path -LiteralPath $_.Path -ErrorAction SilentlyContinue).Path -eq $RelayDst) } catch { $false }
} | ForEach-Object { try { Stop-Process -Id $_.Id -Force } catch {} }
Start-Sleep -Milliseconds 400

if ((Resolve-Path -LiteralPath $RelaySrc).Path -ne (Join-Path $InstallDir 'et-relay-server-windows-x64.exe')) {
    Copy-Item -LiteralPath $RelaySrc -Destination $RelayDst -Force
}
foreach ($extra in @('deploy_relay.ps1', 'README.md')) {
    $srcExtra = Join-Path $ScriptDir $extra
    if (Test-Path -LiteralPath $srcExtra) { Copy-Item -LiteralPath $srcExtra -Destination (Join-Path $InstallDir $extra) -Force }
}

# TLS 证书复制到安装目录
$tlsEnabled = $false
if ($TlsCert -ne '') {
    $tlsEnabled = $true
    $tlsDir = Join-Path $InstallDir 'tls'
    New-Item -ItemType Directory -Path $tlsDir -Force | Out-Null
    Copy-Item -LiteralPath $TlsCert -Destination (Join-Path $tlsDir 'relay.crt') -Force
    Copy-Item -LiteralPath $TlsKey -Destination (Join-Path $tlsDir 'relay.key') -Force
}

# ---------- 下载并配置 coturn（STUN/TURN） ----------
$bootTrigger = New-ScheduledTaskTrigger -AtStartup
$sysPrincipal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
$turnReady = $false
$turnExeFound = ''
if (-not $NoTurn) {
    Write-Step '配置 coturn（STUN/TURN，TCP/UDP 3478，中继端口 49160-49200）'
    $turnDir = Join-Path $InstallDir 'turn'
    $existingTurn = Get-ChildItem -Path $turnDir -Filter 'turnserver.exe' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -eq $existingTurn) {
        try {
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
            $zipPath = Join-Path $InstallDir 'turn-package.zip'
            Write-Host '    下载 coturn Windows 构建包…'
            Invoke-WebRequest -Uri $CoturnUrl -OutFile $zipPath -UseBasicParsing -TimeoutSec 120
            $hash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
            if ($hash -ne $CoturnSha256) {
                Remove-Item -LiteralPath $zipPath -Force -ErrorAction SilentlyContinue
                throw "下载包校验失败（SHA256=$hash）"
            }
            New-Item -ItemType Directory -Path $turnDir -Force | Out-Null
            Expand-Archive -LiteralPath $zipPath -DestinationPath $turnDir -Force
            Remove-Item -LiteralPath $zipPath -Force -ErrorAction SilentlyContinue
            $existingTurn = Get-ChildItem -Path $turnDir -Filter 'turnserver.exe' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
        } catch {
            Write-Warn "coturn 下载/解压失败：$($_.Exception.Message)。中继信令与内置 STUN 仍会运行；强制 TURN 中继需稍后手动安装 coturn。"
        }
    }
    if ($null -ne $existingTurn) {
        $turnDir = $existingTurn.DirectoryName
        $turnExeFound = $existingTurn.FullName
        $turnConf = Join-Path $turnDir 'et-turnserver.conf'
        $turnLog = Join-Path $turnDir 'turnserver.log'
        $conf = @(
            '# Generated by ET Relay deploy_relay.ps1',
            "listening-port=$TurnPort",
            'min-port=49160',
            'max-port=49200',
            'fingerprint',
            'lt-cred-mech',
            'use-auth-secret',
            "static-auth-secret=$Key",
            'realm=etmirror',
            'server-name=et-relay',
            'no-cli',
            'no-tls',
            'no-dtls',
            'no-multicast-peers',
            'no-loopback-peers',
            'stale-nonce=600',
            "log-file=$turnLog",
            'simple-log',
            'listening-ip=0.0.0.0'
        )
        if ($PublicIp -ne '') { $conf += "external-ip=$PublicIp" }
        Set-Content -LiteralPath $turnConf -Value ($conf -join "`r`n") -Encoding ASCII
        $turnAction = New-ScheduledTaskAction -Execute $turnExeFound `
            -Argument "-c `"$turnConf`"" -WorkingDirectory $turnDir
        $turnSettings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
            -StartWhenAvailable -ExecutionTimeLimit ([TimeSpan]::Zero) `
            -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1)
        Register-ScheduledTask -TaskName $TaskTurn -Action $turnAction -Trigger $bootTrigger `
            -Principal $sysPrincipal -Settings $turnSettings -Force | Out-Null
        Start-ScheduledTask -TaskName $TaskTurn
        $turnReady = $true
    }
} else {
    Write-Host '已跳过 coturn 安装（-NoTurn）：仅信令中继 + 内置 STUN。' -ForegroundColor Yellow
}

# ---------- 放行 Windows 防火墙 ----------
if (-not $NoFirewall) {
    Write-Step '放行 Windows 防火墙端口'
    $rules = @(
        @{ Name = 'ET Relay WebSocket'; Proto = 'TCP'; Port = "$Port" },
        @{ Name = 'ET Relay TURN TCP'; Proto = 'TCP'; Port = "$TurnPort" },
        @{ Name = 'ET Relay TURN UDP'; Proto = 'UDP'; Port = "$TurnPort" },
        @{ Name = 'ET Relay TURN Media'; Proto = 'UDP'; Port = '49160-49200' }
    )
    foreach ($r in $rules) {
        try {
            Get-NetFirewallRule -DisplayName $r.Name -ErrorAction SilentlyContinue | Remove-NetFirewallRule -ErrorAction SilentlyContinue
            New-NetFirewallRule -DisplayName $r.Name -Direction Inbound -Action Allow -Protocol $r.Proto `
                -LocalPort $r.Port -Profile Any | Out-Null
        } catch {
            Write-Warn "防火墙规则 $($r.Name) 设置失败：$($_.Exception.Message)"
        }
    }
    Write-Host "    已放行 TCP $Port、TCP/UDP $TurnPort、UDP 49160-49200"
} else {
    Write-Host '已跳过 Windows 防火墙配置（-NoFirewall）。' -ForegroundColor Yellow
}

# ---------- 写入服务启动脚本并注册中继开机自启计划任务 ----------
if ($turnReady) { $stunPortEnv = '0' } else { $stunPortEnv = "$TurnPort" }
# ---------- 写入服务启动脚本（Key 通过环境变量传入，不写进计划任务命令行） ----------
$runRelay = Join-Path $InstallDir 'run-relay.ps1'
$keyEsc = $Key.Replace("'", "''")
$relayDstEsc = $RelayDst.Replace("'", "''")
$lines = @(
    '# ET Relay 启动脚本（由 deploy_relay.ps1 生成）',
    "`$env:ET_RELAY_KEY = '$keyEsc'",
    "`$env:ET_RELAY_PORT = '$Port'",
    "`$env:ET_RELAY_STUN_PORT = '$stunPortEnv'"
)
if ($tlsEnabled) {
    $certEsc = (Join-Path $InstallDir 'tls\relay.crt').Replace("'", "''")
    $keyPathEsc = (Join-Path $InstallDir 'tls\relay.key').Replace("'", "''")
    $lines += "`$env:ET_RELAY_TLS_CERT = '$certEsc'"
    $lines += "`$env:ET_RELAY_TLS_KEY = '$keyPathEsc'"
}
$lines += "& '$relayDstEsc'"
Set-Content -LiteralPath $runRelay -Value ($lines -join "`r`n") -Encoding UTF8
try {
    & icacls.exe $runRelay /inheritance:r /grant:r 'SYSTEM:(F)' 'Administrators:(F)' | Out-Null
} catch {}

# ---------- 注册中继开机自启计划任务 ----------
Write-Step '注册开机自启计划任务（ET Relay Server）'
$relayAction = New-ScheduledTaskAction -Execute 'powershell.exe' `
    -Argument ("-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$runRelay`"")
$taskSettings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -StartWhenAvailable -ExecutionTimeLimit ([TimeSpan]::Zero) `
    -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1)
Register-ScheduledTask -TaskName $TaskRelay -Action $relayAction -Trigger $bootTrigger `
    -Principal $sysPrincipal -Settings $taskSettings -Force | Out-Null
Start-ScheduledTask -TaskName $TaskRelay


# ---------- 健康检查 ----------
Write-Step '等待服务就绪并做健康检查'
Start-Sleep -Seconds 3
$scheme = if ($tlsEnabled) { 'https' } else { 'http' }
$healthOk = $false
try {
    if ($tlsEnabled) {
        Add-Type @"
using System.Net;
using System.Security.Cryptography.X509Certificates;
public class EtTrustAllCerts {
    public static void Enable() {
        ServicePointManager.ServerCertificateValidationCallback = delegate { return true; };
    }
}
"@
        [EtTrustAllCerts]::Enable()
    }
    $resp = Invoke-RestMethod -Uri "${scheme}://127.0.0.1:$Port/health" -TimeoutSec 5
    if ($resp.ok -eq $true) {
        $healthOk = $true
        Write-Host "    中继服务器健康检查通过：$($resp | ConvertTo-Json -Compress)" -ForegroundColor Green
    }
} catch {
    Write-Warn "健康检查未通过：$($_.Exception.Message)。请查看计划任务 $TaskRelay 的状态。"
}
$relayTask = Get-ScheduledTask -TaskName $TaskRelay -ErrorAction SilentlyContinue
if ($null -ne $relayTask -and $relayTask.State -ne 'Running') {
    Write-Warn "计划任务 $TaskRelay 当前状态：$($relayTask.State)（可运行 Start-ScheduledTask -TaskName '$TaskRelay' 重试）"
}
if (-not $NoTurn) {
    $turnTask = Get-ScheduledTask -TaskName $TaskTurn -ErrorAction SilentlyContinue
    if ($turnReady -and $null -ne $turnTask -and $turnTask.State -ne 'Running') {
        Write-Warn "coturn 任务状态：$($turnTask.State)，请查看 $turnExeFound 所在目录的 turnserver.log"
    }
    if (-not $turnReady) {
        Write-Warn 'coturn 未就绪：当前仅中继信令 + 内置 STUN，UDP 打洞在多数网络可用；若需强制 TURN 中继请重新运行脚本并保持网络可访问 GitHub。'
    }
}

# ---------- 探测本机 IP 并打印 App 配置 ----------
if ($PublicHost -eq '') {
    try {
        $ip = (Get-NetIPConfiguration | Where-Object { $_.IPv4DefaultGateway -ne $null } |
            Select-Object -First 1).IPv4Address.IPAddress
        if ([string]::IsNullOrWhiteSpace($ip)) { $ip = '127.0.0.1' }
        $PublicHost = $ip
    } catch {
        $PublicHost = '127.0.0.1'
    }
}
if ($tlsEnabled) {
    $relayValue = "wss://$PublicHost`:$Port/ws"
    $apiValue = "https://$PublicHost`:$Port"
} else {
    $relayValue = "$PublicHost`:$Port"
    $apiValue = "http://$PublicHost`:$Port"
}

Write-Host ''
Write-Host '============================================================' -ForegroundColor Green
Write-Host ' ET Relay Windows 部署完成' -ForegroundColor Green
Write-Host '============================================================' -ForegroundColor Green
Write-Host '服务端 / 客户端 App：设置 → 连接中继器 → 填写：'
Write-Host "  ID 服务器：   $PublicHost`:$Port"
Write-Host "  中继服务器：  $relayValue"
Write-Host "  API 服务器：  $apiValue"
Write-Host "  Key：         $Key"
Write-Host ''
Write-Host '  UDP 打洞：开（STUN 使用本机 3478；未装 coturn 时为内置 STUN）'
Write-Host '  WebRTC P2P 连接：开 = P2P 优先 + TURN 兜底；关 = 强制 TURN 中继转发'
Write-Host ''
Write-Host '云服务器 / 路由器安全组请放行：'
Write-Host "  TCP $Port             （中继信令与设备目录 API）"
Write-Host "  TCP/UDP $TurnPort        （STUN/TURN）"
Write-Host '  UDP 49160-49200   （TURN 中继端口段）'
Write-Host ''
if ($PublicHost -eq '127.0.0.1' -or $PublicHost -match '^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.)') {
    Write-Host '提示：当前使用的是内网地址。跨公网/跨洲使用时请把配置里的地址改为公网 IP 或域名，'
    Write-Host '      并在云安全组/路由器上把上述端口映射到本机；NAT 后请带 -PublicIp 参数重新运行。'
}
if ($turnReady) {
    Write-Host '已安装 coturn：STUN/TURN 已随系统启动。'
} else {
    Write-Host '未安装 coturn：仅内置 STUN + 信令中继（强制 TURN 中继模式不可用）。'
}
if ($healthOk) {
    Write-Host '服务健康检查：通过（/health 返回 ok=true）'
} else {
    Write-Host '服务健康检查：未通过，请运行 Get-ScheduledTask -TaskName "ET Relay Server" 检查状态。' -ForegroundColor Yellow
}
if ($generatedKey) {
    Write-Host ''
    Write-Host '本次 Key 为自动生成，请妥善保存；重新运行脚本会生成/覆盖为新 Key。' -ForegroundColor Yellow
}
