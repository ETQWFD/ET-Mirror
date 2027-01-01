# ET Relay 自部署中继服务器（ET Mirror v1.2.1）

ET Mirror 默认**不配置中继**，只支持同一局域网内直连。配置“连接中继器”后，服务端（手机/电脑发送端）与客户端（观看端）可以通过你自己的公网服务器跨网络观看实时画面。

本目录提供可直接部署的中继服务器，包含两部分能力：

| 组件 | 作用 | 端口 |
| --- | --- | --- |
| `et-relay-server` | ID 服务器 + WebSocket 信令中继 + 设备目录 API | TCP 45680 |
| coturn（由一键脚本安装） | STUN（UDP 打洞探测）+ TURN（严格 NAT/强制中继时转发） | TCP/UDP 3478、UDP 49160–49200 |

> 单独运行 `et-relay-server` 就能完成远程配对、设备发现与公网直连信令；coturn 负责 UDP 打洞与 TURN 兜底。推荐直接用一键脚本同时部署两者。

## 一、Linux 服务器一键部署（推荐）

适用于有公网 IP 的 Debian / Ubuntu 云服务器（root 权限）。

1. 把以下文件上传到服务器同一目录：
   - `et-relay-server-linux-x64`
   - `deploy_relay.sh`
   - `README.md`（可选）
2. 执行：

```bash
chmod +x deploy_relay.sh et-relay-server-linux-x64
sudo bash deploy_relay.sh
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

部署完成后，在云厂商控制台的安全组中放行：

- TCP `45680`：中继信令与设备目录 API；
- TCP `3478`、UDP `3478`：STUN/TURN；
- UDP `49160-49200`：TURN 中继端口段；
- 如需 IPv6 直连，请同时放行上述端口的 IPv6 流量。

## 二、Windows 服务器部署中继

仓库 Release `relay-v1.2.1` 提供 `et-relay-server-windows-x64.exe`。

```powershell
.\et-relay-server-windows-x64.exe --key "你的随机密钥至少8位" --port 45680
```

- 该二进制只包含 ID/中继/API 服务（TCP 45680），**不包含 STUN/TURN**。双方都有公网 IPv4/IPv6（或同局域网）时可直接 P2P 直连，无需 coturn；若需要 UDP 打洞或强制中继，请另装 coturn 并把 `static-auth-secret` 设为同一个 Key。
- 放行 Windows 防火墙入站 TCP 45680（以及 coturn 的 3478、49160–49200）。
- 长期运行建议用 `nssm` 注册为 Windows 服务，或使用 Linux 云服务器一键脚本。

## 三、App 里怎么填写（服务端与客户端相同）

打开 ET Mirror 服务端 / 客户端 → **设置 → 连接中继器**，在弹窗中填写：

| 字段 | 示例 | 说明 |
| --- | --- | --- |
| ID 服务器 | `relay.example.com:45680` 或 `203.0.113.10:45680` | 提供设备目录与信令入口；可省略端口（默认 45680） |
| 中继服务器 | `relay.example.com:45680` 或 `wss://relay.example.com/ws` | WebSocket 中继地址；无协议头时自动使用 `ws://` 并补 `/ws` |
| API 服务器 | `http://relay.example.com:45680` | 留空时自动按 ID 服务器推导为 `http://<ID服务器>` |
| Key | 与 `deploy_relay.sh` 打印的一致 | 至少 8 位、可见 ASCII 字符；服务端与客户端必须完全一致 |

弹窗下方三个开关（保存后立即真实生效）：

- **启用 UDP 打洞**：向 WebRTC 加入 `stun:<主机>:3478`，协助发现公网映射；NAT 严格时仍会走 TURN 转发。
- **启用 IPv6 P2P 连接**：允许 IPv6 候选直连；关闭后发送端与接收端都会过滤 IPv6 ICE 候选和 SDP 中的 IPv6 行，只保留 IPv4 / 中继。
- **启用 WebRTC P2P 连接**：开启 = P2P（直连/打洞）优先、TURN 兜底；关闭 = `iceTransportPolicy=relay`，强制走 TURN 中继转发。

保存后：

- **服务端**：设置页状态变为“正在连接中继服务器…”→“已连接中继服务器 · 远程 ID xxxxxxxxx”；主界面“中继状态”同步显示。远程客户端看到的服务端远程 ID 也是这 9 位数字。
- **客户端**：设置页状态显示“已连接中继服务器 · 发现 N 台远程服务端”；客户端首页设备列表顶部出现带“远程”标记的服务端，点击后输入服务端屏幕上显示的 4 位配对码，服务端弹窗确认即可观看。
- 点“清除中继配置（仅使用局域网）”或清空后确认：立刻断开中继并恢复为仅局域网直连（不发任何 STUN/TURN 探测）。

> 服务端必须配置中继器并成功上线后，远程客户端才能看到它并观看直播；服务端不配置时只支持局域网。

## 四、部署 HTTPS / WSS（可选但推荐）

`deploy_relay.sh` 直接暴露明文 HTTP/WS。对公网提供服务时建议用 Nginx 或 Caddy 反向代理 45680 并申请证书：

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

## 五、验证与运维

```bash
# 健康检查
curl http://127.0.0.1:45680/health

# 查看在线服务端目录（需 Key）
curl -H "x-et-key: 你的Key" http://127.0.0.1:45680/api/devices

# 服务状态与日志
systemctl status et-relay coturn
journalctl -u et-relay -n 100 --no-pager
tail -n 100 /var/log/turnserver.log
```

预期 `/health` 返回示例：

```json
{"ok":true,"service":"et-relay","name":"ET Relay","version":"1.2.1","protocol":1,"stunPort":3478,"turnPort":3478,"devices":0,"sessions":0}
```

## 六、协议与安全说明

- WebSocket：`ws(s)://<host>:45680/ws?role=host&id=<远程ID>&name=<设备名>` 为服务端注册；`...?role=client` 为客户端，先发 `{"op":"connect","target":"<远程ID>"}`，之后中继原样透传 `pair / pair_ok / pair_denied / offer / answer / ice` JSON 信令。
- 设备目录与信令均要求 `x-et-key` 请求头（或 `?key=`）与 `--key` 一致；Key 错误返回 401。
- WebRTC 媒体流为端到端 DTLS-SRTP 加密；TURN 转发只看到加密后的媒体包。强制 TURN 转发时带宽由你的服务器承担，建议按观看人数选择带宽。
- 请使用长随机 Key、妥善保管 `/etc/et-relay/relay.env`，不要把 Key 提交到公开仓库。
- 中继服务器只负责信令转发与设备目录，不保存屏幕内容。

## 七、命令行参数

```text
et-relay-server --key <预共享密钥> [--port 45680] [--bind 0.0.0.0]
环境变量：ET_RELAY_KEY、ET_RELAY_PORT、ET_RELAY_BIND
```

Ubuntu 22.04+ 的 coturn 若因权限无法写入日志，可检查 `/var/log/turnserver.log` 属主为 `turnserver`，或在 `/etc/turnserver.conf` 中临时注释 `log-file` 让日志进入 journald。
