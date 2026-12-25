#!/bin/bash
# 左右滑的模拟：用 Core 里真正的规则，按用户手机上量到的快慢照跑几种改法（说明见 main.swift 开头）。约半分钟。
# 要 Docker（swift:6.1-noble）或者本机装了 swiftc。用法：tools/scrub-sim/run.sh
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
core="$here/../../Core/Sources/InfuseCore"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp "$core"/{FrameCache,ScrubStats,Scrubbing}.swift "$here/main.swift" "$work/"
# 这个常数在模拟里要能调
sed -i 's/static let settleDelay/nonisolated(unsafe) static var settleDelay/' "$work/Scrubbing.swift"
build='swiftc -O -swift-version 5 *.swift -o sim && for i in 0 1 2 3 4; do ./sim $i > out-$i.txt & done; wait; cat out-*.txt'
if command -v swiftc > /dev/null; then
  (cd "$work" && bash -c "$build")
else
  docker run --rm --network none -v "$work":/sim -w /sim swift:6.1-noble bash -c "$build"
fi
