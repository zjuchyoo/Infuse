#!/bin/bash
# 用苹果自己的 ictool 把每种图标的六种外观画出来：render.sh <输出文件夹>
OUT=$1; mkdir -p "$OUT"; HERE=$(cd "$(dirname "$0")" && pwd); DEV=$(xcode-select -p)
ICT=$(find "$DEV/../Applications" "$DEV/.." /Applications -maxdepth 6 -name ictool -type f 2>/dev/null | head -1); echo "ictool：$ICT"; [ -n "$ICT" ] || exit 1
"$ICT" --help 2>&1 | head -60; "$ICT" --version 2>&1 | head -5
for icon in "$HERE"/icons/*.icon; do n=$(basename "$icon" .icon)
  for r in Default Dark TintedLight TintedDark ClearLight ClearDark; do
    f="$OUT/$n-$r.png"
    "$ICT" "$icon" --export-image --output-file "$f" --platform iOS --rendition $r --width 512 --height 512 --scale 1 > "$OUT/$n-$r.txt" 2>&1 \
      || "$ICT" "$icon" --export-preview iOS $r 512 512 1 "$f" >> "$OUT/$n-$r.txt" 2>&1 || true
    [ -s "$f" ] && { echo "画好：$n $r"; rm -f "$OUT/$n-$r.txt"; } || { echo "没画出来：$n $r"; head -5 "$OUT/$n-$r.txt"; }
  done
done
# 光从不同角度照过来。只有 Xcode 26 的 ictool 认这个参数；iOS 27 的画法光固定从正上方照，画出来都一样
for n in ${ANGLES_FOR:-Nyx FlatIcon}; do for a in $(seq -180 10 170); do
  "$ICT" "$HERE/icons/$n.icon" --export-image --output-file "$OUT/$n-angle$a.png" --platform iOS --rendition Default --width 512 --height 512 --scale 1 --light-angle "$a" 2>&1 | head -3
done; done
# 真正用到的小尺寸：主屏 60pt、「设置」29pt、通知 20pt，都是三倍屏
for n in ${ANGLES_FOR:-Nyx FlatIcon}; do for z in 60 29 20; do for r in Default ClearLight ClearDark TintedDark; do
  "$ICT" "$HERE/icons/$n.icon" --export-image --output-file "$OUT/$n-size$z-$r.png" --platform iOS --rendition $r --width $z --height $z --scale 3 2>&1 | head -3
done; done; done
exit 0
