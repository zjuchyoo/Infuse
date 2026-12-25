#!/bin/bash
# 左右滑、拖进度条的模拟：用 Core 里真正的规则，按用户手机上量到的快慢照跑，和 1.4 比（说明见 main.swift 开头）。约一分钟。
# 要 Docker（swift:6.1-noble）或者本机装了 swiftc。用法：tools/scrub-sim/run.sh [只跑哪几项，如 0 1 b0]
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
core="$here/../../Core/Sources/InfuseCore"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp "$core"/{FrameCache,ScrubOverview,ScrubPlanner,ScrubStats,Scrubbing}.swift "$here/main.swift" "$work/"
# 这些常数在模拟里要能调
sed -i -E 's/static let (preparedSettleDelay|denseGap|enough|comfortable|urgent)\b/nonisolated(unsafe) static var \1/' "$work"/{Scrubbing,ScrubPlanner}.swift
parts=${*:-0 1 2 3 4 5 6 7 b0 b1 b2 b3 b4 b5 b6 b7 f0 f1 f2 f3}
build="swiftc -O -swift-version 5 *.swift -o sim 2>&1 | grep -E 'error' ; test -x sim && (printf '%s\n' $parts | xargs -P 4 -I{} sh -c './sim {} > out-{}.txt'); for i in $parts; do cat out-\$i.txt; done"
if command -v swiftc > /dev/null; then
  (cd "$work" && bash -c "$build")
else
  docker run --rm --network none -v "$work":/sim -w /sim swift:6.1-noble bash -c "$build"
fi
