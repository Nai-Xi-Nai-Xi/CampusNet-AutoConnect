#!/bin/zsh
set -euo pipefail

cd "${0:A:h}"
swift build -c release
executable="${PWD}/.build/release/campusnet"
codesign --force --sign - --identifier io.github.campusnet.autoconnect --timestamp=none "$executable"
codesign --verify --strict "$executable"
print "构建完成：${PWD}/.build/release/campusnet"
