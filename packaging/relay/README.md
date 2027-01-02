# ET Relay 自部署中继服务器（ET Mirror v1.2.3）

ET Mirror 默认**不配置中继**，只支持同一局域网内直连。配置「连接中继器」后，服务端（共享屏幕的一端）与客户端（观看端）可以通过你自己的公网服务器跨网络观看实时画面。

本目录提供可直接部署的中继服务器，包含两部分能力：

| 组件 | 作用 | 端口 |
| --- | --- | --- |
| `et-relay-server` | ID 服务器 + WebSocket 信令中继 + 设备目录 API + **内置 STUN 应答器** | TCP 45680、UDP 3478 |
| coturn（由一键脚本安装） | STUN（UDP 打洞探测）+ TURN（严格 NAT/强制中继时转发） | TCP/UDP 3478、UDP 49160–49200 |

> 单独运行 `et-relay-server` 就能完成远程配对、设备发现、公网直连信令、HTTPS/WSS 与基础 STUN 打洞（不装 coturn 时内置 STUN 自动监听 UDP 3478）；coturn 负责完整 STUN/TURN 与强制中继兜底。推荐使用一键脚本同时部署两者。

## 一、Linux 服务器一键部署（推荐）

适用于有公网 IP 的 Debian / Ubuntu 云服务器（root 权限）。

1. 把以下文件上传到服务器同一目录：
   - `et-relay-server-linux-x64`
   - `deploy_relay.sh`
   - `README.md`（可选）
2. 执行：

```bash
chmod +x deploy_relay.sh et-relay-server-linux-x64
sudo bash deploy_relay.sh --host "relay.example.com"
```

脚本会自动：

- 安装 `coturn`；
- 安装 `/opt/et-relay/et-relay-server` 并写入系统服务 `et-relay.service`（开机自启、掉线自动重启）；
- 生成 32 位随机 Key，保存到 `/etc/et-relay/relay.env`（权限 600）；
- 写入 `/etc/turnserver.conf`（`use-auth-secret` + 与中继相同的密钥）；
- 放行 ufw / firewalld 对应端口（若启用）；
- 做一次本机健康检查并打印 App 里要填写的完整参数。

也可以指定自己的 Key、域名或 NAT 公网 IP：

```bash
sudo bash deploy_relay.sh --key "你的随机密钥至少8位" --host "relay.example.com" --public-ip "203.0.113.10"
```

### 直接启用 HTTPS / WSS（推荐）

中继服务器自身支持 TLS，传入证书与私钥即可，不需要再架设 Nginx / Caddy：

```bash
sudo bash deploy_relay.sh --host "relay.example.com" \
  --tls-cert /etc/letsencrypt/live/relay.example.com/fullchain.pem \
  --tls-key  /etc/letsencrypt/live/relay.example.com/privkey.pem
```

- 脚本会把证书安装到 `/etc/et-relay/tls/relay.crt`、私钥到 `/etc/et-relay/tls/relay.key`（权限 600），并把路径写入 `/etc/et-relay/relay.env` 的 `ET_RELAY_TLS_CERT` / `ET_RELAY_TLS_KEY`。
- 证书域名必须与 App 里填写的服务器域名一致（支持标准 SAN 证书；不支持自签名证书直接用于 App）。
- 续期证书后重新运行一次脚本并传入新的证书文件，或手动替换 `/etc/et-relay/tls/` 后执行 `systemctl restart et-relay`。
- 启用 TLS 后，App 里填写：
  - ID 服务器：`relay.example.com:45680`
  - 中继服务器：`wss://relay.example.com:45680/ws`
  - API 服务器：`https://relay.example.com:45680`

### 云服务器安全组

部署完成后，在云厂商控制台的安全组中放行：

- TCP `45680`：中继信令、设备目录 API（以及 HTTPS/WSS）；
- TCP `3478`、UDP `3478`：STUN/TURN；
- UDP `49160-49200`：TURN 中继端口段；
- 如需 IPv6 直连，请同时放行上述端口的 IPv6 流量。

## 二、Windows 电脑一键部署（管理员身份运行，1.2.3 新增）

适用于有公网 IP 的 Windows 电脑 / Windows 云服务器。把以下文件放在同一目录：

- `et-relay-server-windows-x64.exe`
- `deploy_relay.ps1`
- `README.md`（可选）

右键 `deploy_relay.ps1` →「使用 PowerShell 运行」，或在 PowerShell 中执行（脚本会自动弹出管理员权限申请并保留参数）：

```powershell
powershell -ExecutionPolicy Bypass -File .\deploy_relay.ps1 -Key "你的随机密钥至少8位" -PublicHost "relay.example.com"
# 服务器在 NAT 后（云主机弹性 IP / 家宽）时补充 -PublicIp：
powershell -ExecutionPolicy Bypass -File .\deploy_relay.ps1 -Key "你的随机密钥至少8位" -PublicHost "relay.example.com" -PublicIp "203.0.113.10"
# 直接启用 TLS（HTTPS/WSS）：
powershell -ExecutionPolicy Bypass -File .\deploy_relay.ps1 -Key "你的随机密钥至少8位" -PublicHost "relay.example.com" -TlsCert C:\certs\fullchain.pem -TlsKey C:\certs\privkey.pem
```

脚本会自动完成：

- 自提权为管理员，安装中继服务器到 `%ProgramFiles%\ET Relay`；
- 注册开机自启计划任务 `ET Relay Server`（SYSTEM 最高权限，后台守护、异常重启）；
- 下载并校验 coturn Windows 构建包，生成 `turnserver.conf`（`use-auth-secret` 与中继同 Key），注册 `ET Relay TURN` 计划任务；如下载失败仍会保留信令中继 + 内置 STUN，并给出提示；
- 放行 Windows 防火墙 TCP `45680`、TCP/UDP `3478`、UDP `49160-49200`；
- 做本机 `/health` 健康检查并打印 App 中要填写的完整配置（Key 会显示一次，请妥善保存）。

可选参数：`-NoTurn`（不安装 coturn）、`-NoFirewall`、`-Port`、`-TurnPort`、`-InstallDir`、`-Help`。

查看状态与日志：

```powershell
Get-ScheduledTask -TaskName "ET Relay Server","ET Relay TURN"
Invoke-RestMethod http://127.0.0.1:45680/health
# coturn 日志：%ProgramFiles%\ET Relay\turn\turnserver.log（实际解压目录内）
```

> 也可命令行手动运行 `et-relay-server-windows-x64.exe --key "你的Key" --port 45680`，但推荐使用一键脚本以获得开机自启与 TURN 兜底。

## 三、Android 手机端中继部署（1.2.3 新增）

Release `relay-v1.2.3` 提供 Android 中继端 APK（`ET-Mirror-Relay-1.2.3-{arm64-v8a,armeabi-v7a,x86_64}.apk`），安装后应用名显示为「ET Relay 中继端」：

1. 打开 App，点击「随机生成 Key」或填写自己的 Key（至少 8 位），信令端口默认 `45680`；
2. 点击「启动中继服务」，状态变为「运行中」，底部会显示服务端/客户端需要填写的四项配置，可一键复制；
3. 点击「启动中继服务」后 App 会启动前台常驻服务与通知栏保活，切到后台/锁屏仍保持在线；建议在系统设置里允许自启动并关闭电池优化；
4. 手机需要拥有公网可达地址（公网 IPv4/IPv6，或在路由器把 TCP 45680、UDP 3478、UDP 49160-49200 映射到手机）才能跨公网/跨洲使用；
5. 中继端内置 STUN 应答器（UDP 3478），无 coturn 时也能引导 P2P 打洞；Android 上不运行 TURN 转发，若需要强制 TURN 中继请使用 Linux / Windows 一键部署。

> 跨洲（例如美国 ↔ 澳大利亚）时，把中继端部署在双方网络都能访问的公网主机（建议延迟居中的区域），服务端与客户端填写相同配置即可通过中继信令 + WebRTC 打洞/TURN 建立连接；打开「启用 WebRTC P2P 连接」会在打洞失败时自动回退 TURN 中继，关闭则强制走 TURN 转发。

## 四、App 里怎么填写（服务端与客户端相同）

打开 ET Mirror 服务端 / 客户端 → **设置 → 连接中继器**，在弹窗中填写：

| 字段 | 明文示例 | TLS 直连示例 | 说明 |
| --- | --- | --- | --- |
| ID 服务器 | `relay.example.com:45680` | `relay.example.com:45680` | 提供设备目录与信令入口；可省略端口（默认 45680） |
| 中继服务器 | `relay.example.com:45680` | `wss://relay.example.com:45680/ws` | WebSocket 中继地址；无协议头时自动使用 `ws://` 并补 `/ws` |
| API 服务器 | `http://relay.example.com:45680` | `https://relay.example.com:45680` | 留空时按 ID 服务器推导；使用 TLS 时必须显式填写 `https://` |
| Key | 与 `deploy_relay.sh` 打印的一致 | 同左 | 至少 8 位可见 ASCII 字符；服务端与客户端必须完全一致 |

弹窗下方三个开关（保存后立即真实生效）：

- **启用 UDP 打洞**：向 WebRTC 加入 `stun:<主机>:3478`，协助发现公网映射；NAT 严格时仍会走 TURN 转发。
- **启用 IPv6 P2P 连接**：允许 IPv6 候选直连；关闭后发送端与接收端都会过滤 IPv6 ICE 候选和 SDP 中的 IPv6 行，只保留 IPv4 / 中继。
- **启用 WebRTC P2P 连接**：开启 = P2P（直连/打洞）优先、TURN 兜底；关闭 = `iceTransportPolicy=relay`，强制走 TURN 中继转发。

保存后：

- **服务端**：设置页状态变为「正在连接中继服务器…」→「已连接中继服务器 · 远程 ID xxxxxxxxx」；主界面「中继状态」同步显示。远程客户端看到的服务端远程 ID 也是这 9 位数字。
- **客户端**：设置页状态显示「已连接中继服务器 · 发现 N 台远程服务端」；客户端首页设备列表顶部出现带「远程」标记的服务端。首次点击输入服务端屏幕上显示的 4 位配对码即可直接连接（**无需服务端确认**）；配对一次后永久免输入配对码直接点选连接，扫码配对自动填入配对码直接连接。
- 点「清除中继配置（仅使用局域网）」或清空后确认：立刻断开中继并恢复为仅局域网直连（不发任何 STUN/TURN 探测）。

> 服务端必须配置中继器并成功上线后，远程客户端才能看到它并观看直播；服务端不配置时只支持局域网。

## 五、通过 Nginx / Caddy 反向代理（可选）

不启用中继内置 TLS 时，也可以在前面架设 Nginx 或 Caddy 申请证书：

- `API 服务器` 填 `https://你的域名`
- `中继服务器` 填 `wss://你的域名/ws`（反向代理需要开启 WebSocket Upgrade，`/ws` 反代到 `http://127.0.0.1:45680`）
- `ID 服务器` 可填 `你的域名:45680` 或 `你的域名`（仅用于推导，实际连接以中继/API 为准）
- coturn 仍使用 TCP/UDP 3478 和 UDP 49160–49200，无需经过反向代理。

Nginx 关键片段：

```nginx
location /ws {
    proxy_pass http://127.0.0.1:45680;
    proxy_http_version 1.1;
    proxy_set_header Upgrade $http_upgrade;
    proxy_set_header Connection "upgrade";
    proxy_read_timeout 3600s;
}
location / {
    proxy_pass http://127.0.0.1:45680;
}
```

## 六、验证与运维

```bash
# 健康检查（明文）
curl http://127.0.0.1:45680/health
# 健康检查（TLS）
curl https://relay.example.com:45680/health

# 查看在线服务端目录（需 Key）
curl -H "x-et-key: 你的Key" http://127.0.0.1:45680/api/devices

# 服务状态与日志
systemctl status et-relay coturn
journalctl -u et-relay -n 100 --no-pager
tail -n 100 /var/log/turnserver.log
```

预期 `/health` 返回示例（`tls` 在启用 HTTPS/WSS 后为 `true`）：

```json
{"ok":true,"service":"et-relay","name":"ET Relay","version":"1.2.3","protocol":1,"tls":true,"stunPort":3478,"stunActive":true,"turnPort":3478,"devices":0,"sessions":0}
```

部署前或改配置后可先运行自检（使用临时端口，不影响正在运行的服务）：

```bash
./et-relay-server-linux-x64 --check --key "你的Key"
./et-relay-server-linux-x64 --check --key "你的Key" --tls-cert /etc/et-relay/tls/relay.crt --tls-key /etc/et-relay/tls/relay.key
```

自检通过会输出 `ET Relay 1.2.3 自检通过：…`；证书路径错误、私钥不匹配或端口无法监听时会返回非零退出码并打印原因。

## 七、协议与安全说明

- WebSocket：`ws(s)://<host>:45680/ws?role=host&id=<远程ID>&name=<设备名>` 为服务端注册；`...?role=client` 为客户端，先发 `{"op":"connect","target":"<远程ID>"}`，之后中继原样透传 `pair / pair_ok / pair_denied / offer / answer / ice / quality / quality_ok` JSON 信令。
- 设备目录与信令均要求 `x-et-key` 请求头（或 `?key=`）与 `--key` 一致；Key 错误返回 401。
- Key 至少 8 位且只允许可见 ASCII 字符（字母、数字、符号）；建议使用 `openssl rand -hex 16` 生成的随机密钥。
- WebRTC 媒体流为端到端 DTLS-SRTP 加密；TURN 转发只看到加密后的媒体包。强制 TURN 转发时带宽由你的服务器承担，建议按观看人数选择带宽。
- 请妥善保管 `/etc/et-relay/relay.env` 与 `/etc/et-relay/tls/relay.key`，不要把 Key 或私钥提交到公开仓库。
- 中继服务器只负责信令转发与设备目录，不保存屏幕内容。

## 八、命令行参数

```text
et-relay-server --key <预共享密钥> [--port 45680] [--bind 0.0.0.0]
                [--stun-port 3478] [--tls-cert fullchain.pem --tls-key privkey.pem] [--check]
环境变量：ET_RELAY_KEY、ET_RELAY_PORT、ET_RELAY_BIND、ET_RELAY_STUN_PORT、
          ET_RELAY_TLS_CERT、ET_RELAY_TLS_KEY
```

- `--key`：必填，至少 8 位可见 ASCII 字符。
- `--port`：默认 45680。
- `--stun-port`：内置 STUN 端口，默认 3478；填 `0` 可关闭；端口已被 coturn 占用时自动跳过，不影响中继启动。
- `--bind`：默认监听双栈 IPv4 + IPv6；可填 `0.0.0.0` 或 `::`。
- `--tls-cert` / `--tls-key`：必须同时提供，启用后直接提供 HTTPS / WSS。
- `--check`：验证 Key、证书与监听（临时端口），通过后退出，不启动常驻服务。
- `--version` / `--help`：查看版本与帮助。

Ubuntu 22.04+ 的 coturn 若因权限无法写入日志，可检查 `/var/log/turnserver.log` 属主为 `turnserver`，或在 `/etc/turnserver.conf` 中临时注释 `log-file` 让日志进入 journald。
