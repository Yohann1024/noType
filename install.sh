#!/bin/bash
# noType 一键安装 / 更新（同一条命令，装过就是更新）
#   Mac：   curl -fsSL https://raw.githubusercontent.com/Yohann1024/noType/main/install.sh | bash
#   iPhone：在源码目录里运行 ./install.sh --ios
# 源码放在 ~/.notype-src，可以用 NOTYPE_DIR 改；在已有的源码目录里运行就用那个目录。
set -euo pipefail

REPO="https://github.com/Yohann1024/noType.git"
MODE="${1:-}"

main() {
  if [ "$(uname -m)" != "arm64" ] || [ "$(uname -s)" != "Darwin" ]; then
    echo "noType 需要 Apple 芯片的 Mac。" >&2; exit 1
  fi
  if ! xcode-select -p >/dev/null 2>&1; then
    echo "缺少苹果命令行工具，正在弹出安装窗口。装好后重新运行这条命令。" >&2
    xcode-select --install || true
    exit 1
  fi

  local here="" dir
  if [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ]; then here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; fi
  if [ -n "$here" ] && [ -d "$here/.git" ]; then dir="$here"; else dir="${NOTYPE_DIR:-$HOME/.notype-src}"; fi

  if [ -d "$dir/.git" ]; then
    echo "正在获取最新代码…"
    # 自己改过的地方（比如 iOS 的标识）会先收起来，更新后再放回去
    git -C "$dir" pull --rebase --autostash --quiet origin main || {
      echo "更新没成功，可能是你改过的地方和新版冲突。到 $dir 里处理后再试。" >&2; exit 1; }
  else
    echo "正在下载 noType…"
    git clone --quiet --depth 1 "$REPO" "$dir"
  fi
  cd "$dir"
  echo "当前版本：$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Info.plist)（$(git rev-parse --short HEAD)）"

  case "$MODE" in
    --ios) ios ;;
    --build-only) ./build.sh ;;
    *) ./build.sh --install ;;
  esac
}

ios() {
  command -v xcodegen >/dev/null 2>&1 || brew install xcodegen
  local team="${DEVELOPMENT_TEAM:-}"
  # 装过一次后，团队 ID 从上次生成的工程里取
  if [ -z "$team" ] && [ -f iOS/noType.xcodeproj/project.pbxproj ]; then
    team="$(sed -nE 's/.*DEVELOPMENT_TEAM = ([A-Z0-9]{10});.*/\1/p' iOS/noType.xcodeproj/project.pbxproj | head -1)"
  fi
  if [ -z "$team" ]; then
    echo "第一次安装要带上你的苹果开发团队 ID：DEVELOPMENT_TEAM=你的团队ID ./install.sh --ios" >&2; exit 1
  fi
  (cd iOS && DEVELOPMENT_TEAM="$team" xcodegen generate --quiet && ./install_to_iphone.sh)
}

# 整个脚本读完再执行，避免下载到一半就开始跑
main
