#!/usr/bin/env bash
# ET Mirror · macOS 构建 + 打包 DMG 脚本（需在 macOS 12+ 上运行，安装 Xcode 与 Flutter）
# 用法（仓库根目录）：
#   bash packaging/macos/build_dmg.sh server
#   bash packaging/macos/build_dmg.sh client
set -euo pipefail

ROLE="${1:-server}"
case "$ROLE" in
  server) APP_NAME="ETOS Mirror 服务端" ;;
  client) APP_NAME="ETOS Mirror 客户端" ;;
  *) echo "usage: $0 server|client" >&2; exit 1 ;;
esac

VERSION="1.2.0"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"

echo "==> flutter build macos --release (-t lib/main_${ROLE}.dart)"
flutter build macos --release -t "lib/main_${ROLE}.dart"

APP="build/macos/Build/Products/Release/et_mirror.app"
if [ ! -d "$APP" ]; then
  echo "未找到 $APP" >&2
  exit 1
fi

# 本地临时签名（正式分发请替换为 Developer ID 签名 + 公证）
codesign --force --deep --sign - "$APP" || true

STAGE="$(mktemp -d)"
mkdir -p "$STAGE/dmg"
cp -R "$APP" "$STAGE/dmg/$APP_NAME.app"
ln -s /Applications "$STAGE/dmg/Applications"

mkdir -p dist/macos
OUT="dist/macos/ET-Mirror-${ROLE}-${VERSION}-macos-universal.dmg"
hdiutil create -volname "$APP_NAME" -srcfolder "$STAGE/dmg" -ov -format UDZO -fs HFS+ "$OUT"
rm -rf "$STAGE"

echo "==> 完成：$OUT"
echo "提示：首次运行请在 系统设置 → 隐私与安全性 → 屏幕录制 中勾选「$APP_NAME」（服务端需要）。"
