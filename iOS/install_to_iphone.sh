#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

echo "🔍 正在查找已连接的真机 iPhone…"
DEVICE_ID=$(xcrun devicectl list devices --columns identifier,hardwareProperties.reality,connectionProperties.tunnelState 2>/dev/null \
  | awk '/physical/ && (/connected/ || /available/) {print $1; exit}' || true)
if [[ -z "${DEVICE_ID}" ]]; then
  DEVICE_ID=$(xcrun devicectl list devices 2>/dev/null \
    | awk '/iPhone[0-9]+,[0-9]+/ && !/simulated/ && (/available/ || /connected/) {for(i=1;i<=NF;i++) if($i ~ /^[0-9A-Fa-f-]{20,}$/) {print $i; exit}}' || true)
fi

if [[ -z "${DEVICE_ID}" ]]; then
  echo "⚠️  未检测到已连接的物理 iPhone。"
  echo "请用数据线连接 iPhone（或开启 Xcode 无线调试）并点「信任此电脑」，然后重新运行本脚本，或直接在 Xcode 里按 ⌘R 安装："
  echo "   open $(pwd)/noType.xcodeproj"
  exit 1
fi

echo "📱 发现真机：$DEVICE_ID"
echo "🔨 正在编译并签名 noType + noTypeKeyboard…"
BUILD_DIR="$(pwd)/build-iphoneos"
xcodebuild -project noType.xcodeproj \
  -scheme noType \
  -destination "id=${DEVICE_ID}" \
  -configuration Debug \
  -derivedDataPath "${BUILD_DIR}" \
  -allowProvisioningUpdates \
  build

APP_PATH="${BUILD_DIR}/Build/Products/Debug-iphoneos/noType.app"
echo "🚀 正在安装到 iPhone…"
xcrun devicectl device install app --device "${DEVICE_ID}" "${APP_PATH}"
echo "✅ 安装完成！请打开 iPhone 上的 noType，并在「设置 → 通用 → 键盘 → 添加新键盘 → noType → 允许完全访问」开启键盘。"
