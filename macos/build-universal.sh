#!/bin/zsh
set -euo pipefail

cd "${0:A:h}"
swift build -c release --arch arm64 --arch x86_64
bin_dir="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"
executable="${bin_dir}/campusnet"
codesign --force --sign - --identifier io.github.campusnet.autoconnect --timestamp=none "$executable"
codesign --verify --strict "$executable"
print "通用二进制已构建并完成本机临时签名：${executable}"
