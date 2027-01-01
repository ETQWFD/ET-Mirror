#!/usr/bin/env bash
# 构建 Linux 服务端/客户端 release，并打包成 tar.gz 与 deb。
# 用法: bash packaging/linux/build_linux.sh [server|client|all]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"

VERSION="1.2.2"
ARCH="amd64"
DIST="$ROOT/dist/linux"
FLUTTER_BIN="${FLUTTER_BIN:-/home/user/dev/flutter/bin/flutter}"

role_meta() {
  case "$1" in
    server) NAME_ZH="ETOS Mirror 服务端"; DESC="共享本机屏幕，向局域网或自部署中继的远程观看端实时投屏" ;;
    client) NAME_ZH="ETOS Mirror 客户端"; DESC="发现并观看局域网或中继远程服务端的实时画面" ;;
    *) echo "unknown role: $1" >&2; exit 1 ;;
  esac
}

build_role() {
  local role="$1"
  role_meta "$role"
  local exe="et-mirror-$role"
  local pkg="et-mirror-$role"

  echo "==> flutter build linux --release ($role)"
  # CMake 只在配置期读取 ET_ROLE；清掉该角色构建目录，确保可执行文件名与 APPLICATION_ID 正确。
  rm -rf "$ROOT/build/linux/x64/$role"
  ET_ROLE="$role" "$FLUTTER_BIN" build linux --release -t "lib/main_${role}.dart" --flavor "$role"

  local bundle="$ROOT/build/linux/x64/$role/release/bundle"
  mkdir -p "$DIST"

  # ---------- tar.gz（免安装） ----------
  local tgz_root
  tgz_root="$(mktemp -d)"
  chmod 755 "$tgz_root"
  mkdir -p "$tgz_root/$pkg-$VERSION"
  cp -a "$bundle/." "$tgz_root/$pkg-$VERSION/"
  touch "$tgz_root/$pkg-$VERSION/README.txt"
  cat > "$tgz_root/$pkg-$VERSION/README.txt" <<EOF
$NAME_ZH $VERSION (Linux x64) · 由 ETOS 提供
解压后直接运行 ./$exe
依赖：GTK3、libayatana-appindicator3 等桌面库（见 deb 包 Depends）
EOF
  tar -C "$tgz_root" -czf "$DIST/$pkg-$VERSION-linux-x64.tar.gz" "$pkg-$VERSION"
  rm -rf "$tgz_root"

  # ---------- deb ----------
  local debroot
  debroot="$(mktemp -d)"
  chmod 755 "$debroot"
  install -d "$debroot/DEBIAN" \
             "$debroot/opt/et-mirror/$role" \
             "$debroot/usr/bin" \
             "$debroot/usr/share/applications"
  cp -a "$bundle/." "$debroot/opt/et-mirror/$role/"
  ln -s "/opt/et-mirror/$role/$exe" "$debroot/usr/bin/$exe"

  local role_icon="$ROOT/assets/linux_icon_${role}_512.png"
  if [ ! -f "$role_icon" ]; then
    role_icon="$ROOT/assets/icon_512.png"
  fi
  python3 "$ROOT/packaging/linux/make_icons.py" \
    "$role_icon" "$debroot/usr/share/icons/hicolor" "et-mirror-$role"

  cat > "$debroot/usr/share/applications/et-mirror-$role.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=$NAME_ZH
Comment=$DESC
Exec=/opt/et-mirror/$role/$exe
Icon=et-mirror-$role
Terminal=false
Categories=Network;Utility;RemoteAccess;
StartupNotify=true
StartupWMClass=com.et.etmirror.$role
EOF

  local size_kb
  size_kb="$(du -sk "$debroot/opt" | awk '{print $1}')"

  cat > "$debroot/DEBIAN/control" <<EOF
Package: $pkg
Version: $VERSION
Section: net
Priority: optional
Architecture: $ARCH
Installed-Size: $size_kb
Depends: libgtk-3-0, libayatana-appindicator3-1, libdbusmenu-gtk3-4, libepoxy0, libgbm1, libegl1, libx11-6, libxcb-randr0, libxrandr2, libxcomposite1, libxdamage1, libxfixes3, libxinerama1, libxi6, libxcursor1, libwayland-client0, libglib2.0-0, libgdk-pixbuf-2.0-0, libatspi2.0-0, libfontconfig1, libstdc++6
Recommends: pulseaudio | pipewire-pulse
Maintainer: ET <by ET>
Description: $NAME_ZH - 局域网 / 中继远程实时投屏
 ET Mirror 局域网实时投屏：$DESC。
 局域网：UDP 45678 发现、WebSocket 45679 信令、WebRTC 直连；远程：自部署 ET Relay（WebSocket 45680 + STUN/TURN 3478）与 WebRTC 打洞/中继。
EOF

  dpkg-deb --root-owner-group --build "$debroot" "$DIST/${pkg}_${VERSION}_${ARCH}.deb" >/dev/null
  rm -rf "$debroot"

  echo "==> done: $DIST/$pkg-$VERSION-linux-x64.tar.gz"
  echo "==> done: $DIST/${pkg}_${VERSION}_${ARCH}.deb"
}

case "${1:-all}" in
  server) build_role server ;;
  client) build_role client ;;
  all) build_role server; build_role client ;;
  *) echo "usage: $0 [server|client|all]" >&2; exit 1 ;;
esac
