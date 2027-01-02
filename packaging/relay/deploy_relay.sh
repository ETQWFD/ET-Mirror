#!/usr/bin/env bash
# ET Relay 一键部署脚本（Debian / Ubuntu，需 root）
#
# 功能：
#   1. 安装并配置 coturn（STUN/TURN，TCP/UDP 3478，中继端口 49160-49200）
#   2. 安装 ET Relay 中继服务器（HTTP API + WebSocket 信令中继，TCP 45680）
#   3. 写入 systemd 服务并设置开机自启
#   4. 如系统启用了 ufw / firewalld，自动放行所需端口
#
# 用法：
#   内置 STUN 端口由本脚本关闭（ET_RELAY_STUN_PORT=0），统一使用同机 coturn 提供 STUN/TURN，避免 3478 端口冲突。
#   sudo bash deploy_relay.sh [--key <至少8位的随机密钥>] [--host <公网IP或域名>]
#                             [--port 45680] [--turn-port 3478] [--public-ip <NAT公网IP>]
#                             [--tls-cert fullchain.pem --tls-key privkey.pem]
# 不传 --key 时会自动生成一个 32 位随机 Key 并打印出来。
# 传入域名证书后中继直接以 HTTPS/WSS 对外服务（无需再配置 Nginx 反向代理）。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
KEY="${ET_RELAY_KEY:-}"
PUBLIC_HOST=""
RELAY_PORT="${ET_RELAY_PORT:-45680}"
TURN_PORT="${ET_RELAY_TURN_PORT:-3478}"
PUBLIC_IP=""
TLS_CERT=""
TLS_KEY=""
MIN_PORT=49160
MAX_PORT=49200

usage() {
  cat <<EOF
ET Relay 一键部署（Debian/Ubuntu，root）

用法：sudo bash deploy_relay.sh [选项]
  --key <密钥>         预共享密钥（至少 8 位）；不填则自动生成 32 位随机 Key
  --host <地址>        打印配置时使用的公网 IP 或域名（默认自动取本机 IP）
  --port <端口>        中继 HTTP/WebSocket 端口，默认 45680
  --turn-port <端口>   STUN/TURN 端口，默认 3478
  --public-ip <IP>     服务器位于 NAT 后时，coturn 对外宣告的公网 IP（写入 external-ip）
  --tls-cert <文件>    PEM 证书链（如 fullchain.pem），启用后中继直接提供 HTTPS/WSS
  --tls-key <文件>     证书私钥（privkey.pem），必须与 --tls-cert 同时提供
  -h, --help           显示帮助
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --key) KEY="${2:-}"; shift 2 ;;
    --key=*) KEY="${1#*=}"; shift ;;
    --host) PUBLIC_HOST="${2:-}"; shift 2 ;;
    --host=*) PUBLIC_HOST="${1#*=}"; shift ;;
    --port) RELAY_PORT="${2:-}"; shift 2 ;;
    --port=*) RELAY_PORT="${1#*=}"; shift ;;
    --turn-port) TURN_PORT="${2:-}"; shift 2 ;;
    --turn-port=*) TURN_PORT="${1#*=}"; shift ;;
    --public-ip) PUBLIC_IP="${2:-}"; shift 2 ;;
    --public-ip=*) PUBLIC_IP="${1#*=}"; shift ;;
    --tls-cert) TLS_CERT="${2:-}"; shift 2 ;;
    --tls-cert=*) TLS_CERT="${1#*=}"; shift ;;
    --tls-key) TLS_KEY="${2:-}"; shift 2 ;;
    --tls-key=*) TLS_KEY="${1#*=}"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "未知参数：$1" >&2; usage; exit 2 ;;
  esac
done

if [[ "$(id -u)" -ne 0 ]]; then
  echo "请使用 root 运行：sudo bash $0 ..." >&2
  exit 1
fi
if ! command -v systemctl >/dev/null 2>&1; then
  echo "本脚本需要 systemd（Debian/Ubuntu 服务器）。其他系统请参考同目录 README.md 手动部署。" >&2
  exit 1
fi
if ! command -v apt-get >/dev/null 2>&1; then
  echo "本脚本仅支持 apt 系（Debian/Ubuntu）。其他系统请参考同目录 README.md 手动部署。" >&2
  exit 1
fi
if ! [[ "$RELAY_PORT" =~ ^[0-9]+$ ]] || ! [[ "$TURN_PORT" =~ ^[0-9]+$ ]]; then
  echo "端口必须是数字" >&2
  exit 1
fi
if [[ ${#RELAY_PORT} -gt 5 || ${#TURN_PORT} -gt 5 ]]; then
  echo "端口不合法" >&2
  exit 1
fi

if [[ -z "$KEY" ]]; then
  if command -v openssl >/dev/null 2>&1; then
    KEY="$(openssl rand -hex 16)"
  else
    KEY="$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')"
  fi
  GENERATED_KEY=1
else
  GENERATED_KEY=0
fi
KEY="$(printf '%s' "$KEY" | tr -d '[:space:]')"
if [[ ${#KEY} -lt 8 ]]; then
  echo "Key 至少需要 8 位" >&2
  exit 1
fi
if [[ ! "$KEY" =~ ^[[:graph:]]+$ ]]; then
  echo "Key 只能包含可见 ASCII 字符（字母、数字、符号），不能包含空格或中文" >&2
  exit 1
fi

if [[ -n "$TLS_CERT" || -n "$TLS_KEY" ]]; then
  if [[ -z "$TLS_CERT" || -z "$TLS_KEY" ]]; then
    echo "启用 TLS 时必须同时传入 --tls-cert 与 --tls-key" >&2
    exit 1
  fi
  if [[ ! -r "$TLS_CERT" || ! -r "$TLS_KEY" ]]; then
    echo "证书或私钥文件不存在/不可读：$TLS_CERT / $TLS_KEY" >&2
    exit 1
  fi
fi

# 定位中继服务器二进制（与本脚本同目录，或系统已安装）
BIN_SRC="${ET_RELAY_BIN:-}"
if [[ -z "$BIN_SRC" ]]; then
  for candidate in \
    "$SCRIPT_DIR/et-relay-server-linux-x64" \
    "$SCRIPT_DIR/et-relay-server" \
    "/opt/et-relay/et-relay-server"; do
    if [[ -f "$candidate" ]]; then BIN_SRC="$candidate"; break; fi
  done
fi
if [[ -z "$BIN_SRC" && -f "/opt/et-relay/et-relay-server" ]]; then
  BIN_SRC="/opt/et-relay/et-relay-server"
fi
if [[ -z "$BIN_SRC" || ! -f "$BIN_SRC" ]]; then
  echo "未找到 et-relay-server-linux-x64。请把本脚本与 et-relay-server-linux-x64 放在同一目录后重新运行。" >&2
  exit 1
fi

echo "==> 安装依赖（coturn / ca-certificates）"
export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get install -y --no-install-recommends coturn ca-certificates curl

echo "==> 安装 ET Relay 中继服务器到 /opt/et-relay"
install -d -m 755 /opt/et-relay
install -m 755 "$BIN_SRC" /opt/et-relay/et-relay-server.new
mv -f /opt/et-relay/et-relay-server.new /opt/et-relay/et-relay-server
if [[ -f "$SCRIPT_DIR/deploy_relay.sh" ]]; then
  install -m 755 "$SCRIPT_DIR/deploy_relay.sh" /opt/et-relay/deploy_relay.sh
fi
if [[ -f "$SCRIPT_DIR/README.md" ]]; then
  install -m 644 "$SCRIPT_DIR/README.md" /opt/et-relay/README.md
fi

echo "==> 写入 /etc/et-relay/relay.env（权限 600）"
install -d -m 700 /etc/et-relay
TLS_ENABLED=0
if [[ -n "$TLS_CERT" ]]; then
  TLS_ENABLED=1
  echo "==> 安装 TLS 证书到 /etc/et-relay/tls"
  install -d -m 700 /etc/et-relay/tls
  install -m 644 "$TLS_CERT" /etc/et-relay/tls/relay.crt.new
  mv -f /etc/et-relay/tls/relay.crt.new /etc/et-relay/tls/relay.crt
  install -m 600 "$TLS_KEY" /etc/et-relay/tls/relay.key.new
  mv -f /etc/et-relay/tls/relay.key.new /etc/et-relay/tls/relay.key
fi
umask 077
cat > /etc/et-relay/relay.env <<EOF
ET_RELAY_KEY=$KEY
ET_RELAY_PORT=$RELAY_PORT
ET_RELAY_STUN_PORT=0
EOF
if [[ "$TLS_ENABLED" == "1" ]]; then
  cat >> /etc/et-relay/relay.env <<EOF
ET_RELAY_TLS_CERT=/etc/et-relay/tls/relay.crt
ET_RELAY_TLS_KEY=/etc/et-relay/tls/relay.key
EOF
fi
umask 022

echo "==> 写入 /etc/systemd/system/et-relay.service"
cat > /etc/systemd/system/et-relay.service <<EOF
[Unit]
Description=ET Relay Server (ET Mirror self-hosted relay)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
EnvironmentFile=/etc/et-relay/relay.env
ExecStart=/opt/et-relay/et-relay-server
Restart=always
RestartSec=2
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
EOF

echo "==> 配置 coturn（STUN/TURN）"
if [[ -f /etc/turnserver.conf ]]; then
  cp -a /etc/turnserver.conf "/etc/turnserver.conf.bak.$(date +%s)"
fi
{
  echo "# Generated by ET Relay deploy_relay.sh"
  echo "listening-port=$TURN_PORT"
  echo "min-port=$MIN_PORT"
  echo "max-port=$MAX_PORT"
  echo "fingerprint"
  echo "lt-cred-mech"
  echo "use-auth-secret"
  echo "static-auth-secret=$KEY"
  echo "realm=etmirror"
  echo "server-name=et-relay"
  echo "no-cli"
  echo "no-tls"
  echo "no-dtls"
  echo "no-multicast-peers"
  echo "no-loopback-peers"
  echo "stale-nonce=600"
  echo "log-file=/var/log/turnserver.log"
  echo "simple-log"
  echo "listening-ip=0.0.0.0"
  if [[ -f /proc/net/if_inet6 ]]; then
    echo "listening-ip=::"
  fi
  if [[ -n "$PUBLIC_IP" ]]; then
    echo "external-ip=$PUBLIC_IP"
  fi
} > /etc/turnserver.conf
chmod 640 /etc/turnserver.conf
if getent group turnserver >/dev/null 2>&1; then
  chgrp turnserver /etc/turnserver.conf || true
fi
touch /var/log/turnserver.log
if id turnserver >/dev/null 2>&1; then
  chown turnserver:turnserver /var/log/turnserver.log || true
fi
# 部分 Debian/Ubuntu 版本默认禁用 coturn 服务
if [[ -f /etc/default/coturn ]]; then
  sed -i 's/^#\?TURNSERVER_ENABLED=.*/TURNSERVER_ENABLED=1/' /etc/default/coturn
fi
# 让 coturn 读取上述配置（不同发行版默认配置路径略有差异，显式指定最稳妥）
COUNTRY_SERVICE=""
if systemctl list-unit-files | grep -q '^coturn\.service'; then
  COUNTRY_SERVICE="coturn"
  mkdir -p /etc/systemd/system/coturn.service.d
  cat > /etc/systemd/system/coturn.service.d/override.conf <<EOF
[Service]
ExecStart=
ExecStart=/usr/bin/turnserver -c /etc/turnserver.conf
Restart=always
RestartSec=2
EOF
fi

echo "==> 启动服务"
systemctl daemon-reload
systemctl enable --now et-relay.service
systemctl restart et-relay.service
if [[ -n "$COUNTRY_SERVICE" ]]; then
  systemctl enable coturn.service || true
  systemctl restart coturn.service || true
fi

echo "==> 放行防火墙端口"
if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -qi "Status: active"; then
  ufw allow "$RELAY_PORT"/tcp >/dev/null || true
  ufw allow "$TURN_PORT"/tcp >/dev/null || true
  ufw allow "$TURN_PORT"/udp >/dev/null || true
  ufw allow "$MIN_PORT:$MAX_PORT"/udp >/dev/null || true
  echo "    已通过 ufw 放行 TCP $RELAY_PORT、TCP/UDP $TURN_PORT、UDP $MIN_PORT-$MAX_PORT"
fi
if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
  firewall-cmd --permanent --add-port="$RELAY_PORT"/tcp >/dev/null || true
  firewall-cmd --permanent --add-port="$TURN_PORT"/tcp >/dev/null || true
  firewall-cmd --permanent --add-port="$TURN_PORT"/udp >/dev/null || true
  firewall-cmd --permanent --add-port="$MIN_PORT-$MAX_PORT"/udp >/dev/null || true
  firewall-cmd --reload >/dev/null || true
  echo "    已通过 firewalld 放行 TCP $RELAY_PORT、TCP/UDP $TURN_PORT、UDP $MIN_PORT-$MAX_PORT"
fi

# 等待就绪并做自检
sleep 1
if [[ "$TLS_ENABLED" == "1" ]]; then
  HEALTH="$(curl -k -fsS --max-time 3 "https://127.0.0.1:$RELAY_PORT/health" 2>/dev/null || true)"
else
  HEALTH="$(curl -fsS --max-time 3 "http://127.0.0.1:$RELAY_PORT/health" 2>/dev/null || true)"
fi
if [[ "$HEALTH" != *'"ok":true'* ]]; then
  echo "警告：ET Relay 健康检查未通过，请运行 journalctl -u et-relay -n 50 --no-pager 查看日志。" >&2
else
  echo "    中继服务器健康检查通过：$HEALTH"
fi
if ! systemctl is-active --quiet coturn.service; then
  echo "警告：coturn 服务未处于运行状态，请运行 journalctl -u coturn -n 50 --no-pager 查看日志。" >&2
fi

if [[ -z "$PUBLIC_HOST" ]]; then
  PUBLIC_HOST="$(hostname -I 2>/dev/null | awk '{print $1}')"
  if [[ -z "$PUBLIC_HOST" ]]; then PUBLIC_HOST="<服务器公网IP或域名>"; fi
fi

if [[ "$TLS_ENABLED" == "1" ]]; then
  API_SCHEME="https"
  WS_SCHEME="wss"
  RELAY_VALUE="wss://$PUBLIC_HOST:$RELAY_PORT/ws"
  API_VALUE="https://$PUBLIC_HOST:$RELAY_PORT"
else
  API_SCHEME="http"
  WS_SCHEME="ws"
  RELAY_VALUE="$PUBLIC_HOST:$RELAY_PORT"
  API_VALUE="http://$PUBLIC_HOST:$RELAY_PORT"
fi

cat <<EOF

============================================================
 ET Relay 部署完成（版本与 App 一致）
============================================================
服务端 / 客户端 App 里打开：设置 → 连接中继器 → 填写：

  ID 服务器：   $PUBLIC_HOST:$RELAY_PORT
  中继服务器：  $RELAY_VALUE
  API 服务器：  $API_VALUE
  Key：         $KEY

  启用 UDP 打洞：开（STUN 使用 $PUBLIC_HOST:$TURN_PORT）
  启用 IPv6 P2P 连接：按需（公网 IPv6 可直接点对点）
  启用 WebRTC P2P 连接：开 = P2P 优先、TURN 兜底；关 = 强制 TURN 中继转发

云服务器安全组 / 防火墙请放行：
  TCP $RELAY_PORT           （中继信令与设备目录 API）
  TCP/UDP $TURN_PORT        （STUN/TURN）
  UDP $MIN_PORT-$MAX_PORT   （TURN 中继端口段）
  如使用 IPv6 直连，请同时放行上述端口的 IPv6 流量。

提示：
  * 服务端和客户端必须填写完全相同的 ID 服务器、中继服务器、API 服务器与 Key。
  * 已启用直连 TLS：$API_SCHEME://$PUBLIC_HOST:$RELAY_PORT（证书域名必须与 $PUBLIC_HOST 一致；
    续期证书后重新运行本脚本并传入新的 --tls-cert / --tls-key 即可）。
  * 未启用 TLS 时，也可以在前面架设 Nginx/Caddy 反向代理，把 API 服务器写成
    https://你的域名，中继服务器写成 wss://你的域名/ws。
  * 不配置中继器时，App 默认只支持局域网直连。
  * 查看状态：systemctl status et-relay coturn
EOF
if [[ "$GENERATED_KEY" == "1" ]]; then
  echo "  * 本次 Key 为自动生成，请妥善保存；重新运行脚本会覆盖为新 Key。"
fi
