#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

echo "🔍 正在查找已连接的真机 iPhone…"
# 用 JSON 取设备，避免手机名里有空格时取错；多台时可以用 DEVICE_ID=xxx 指定
DEVICES_JSON="$(mktemp -t notype-devices)"
trap 'rm -f "${DEVICES_JSON}"' EXIT
xcrun devicectl list devices -j "${DEVICES_JSON}" >/dev/null 2>&1 || true
DEVICE_ID="${DEVICE_ID:-$(/usr/bin/python3 - "${DEVICES_JSON}" <<'PY' || true
import json, sys
devs = json.load(open(sys.argv[1]))["result"]["devices"]
ok = [d for d in devs
      if d["hardwareProperties"].get("reality") == "physical"
      and d["hardwareProperties"].get("platform") == "iOS"
      and d["connectionProperties"].get("pairingState") == "paired"
      and d["connectionProperties"].get("tunnelState") != "unavailable"]
ok.sort(key=lambda d: d["connectionProperties"].get("transportType") != "wired")
if ok: print(ok[0]["hardwareProperties"]["udid"])
PY
)}"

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
