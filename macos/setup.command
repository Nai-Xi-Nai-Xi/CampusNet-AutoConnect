#!/bin/zsh
set -euo pipefail

cd "${0:A:h}"

if ! command -v swift >/dev/null 2>&1; then
  print "缺少 Swift。请先运行 xcode-select --install，安装 Apple 命令行开发者工具后再双击本文件。"
  read -r "?按 Enter 关闭窗口"
  exit 1
fi

./build.sh
exec "${PWD}/.build/release/campusnet" setup
