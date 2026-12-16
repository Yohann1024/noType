#!/bin/bash
# 编译并打包成 noType.app（放在 build/ 下）。加 --install 会装到 /Applications 并启动。
set -euo pipefail
cd "$(dirname "$0")"

# 本地转写环境由应用用 uv 安装；安装时缺 uv 就用 Homebrew 补上（查找位置与应用内一致）
if [ "${1:-}" = "--install" ]; then
  HAS_UV=""
  for p in "$HOME/.local/bin/uv" /opt/homebrew/bin/uv /usr/local/bin/uv "$HOME/.cargo/bin/uv"; do
    if [ -x "$p" ]; then HAS_UV=1; fi
  done
  if [ -z "$HAS_UV" ]; then
    if command -v brew >/dev/null 2>&1; then
      echo "缺少 uv，正在用 Homebrew 安装…"
      brew install uv
    else
      echo "提示：本地转写需要 uv，请先安装：https://docs.astral.sh/uv/" >&2
    fi
  fi
fi

swift build -c release
APP="build/noType.app"
rm -rf "$APP" "build/说写.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/ShuoXie "$APP/Contents/MacOS/ShuoXie"
cp Info.plist "$APP/Contents/Info.plist"
cp Resources/local_asr.py "$APP/Contents/Resources/local_asr.py"
cp Resources/*.wav "$APP/Contents/Resources/"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp Resources/logo.png "$APP/Contents/Resources/logo.png"
chmod +x "$APP/Contents/Resources/local_asr.py"

# 用固定的开发证书签名，重新编译后系统权限（麦克风、辅助功能、日历）不会丢；没有证书就临时签名
IDENTITY=$(security find-identity -v -p codesigning | grep -m1 "Apple Development" | sed -E 's/.*"(.*)"/\1/' || true)
if [ -n "$IDENTITY" ]; then
  codesign --force --sign "$IDENTITY" --identifier local.clay.shuoxie "$APP"
else
  codesign --force --sign - --identifier local.clay.shuoxie "$APP"
fi
echo "打包完成：$APP"

if [ "${1:-}" = "--install" ]; then
  pkill -x ShuoXie 2>/dev/null || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    pgrep -x ShuoXie >/dev/null 2>&1 || break
    sleep 0.2
  done
  rm -rf "/Applications/说写.app" "/Applications/noType.app"
  cp -R "$APP" "/Applications/noType.app"
  touch "/Applications/noType.app"
  open -n "/Applications/noType.app"
  echo "已安装并启动：/Applications/noType.app"
fi
