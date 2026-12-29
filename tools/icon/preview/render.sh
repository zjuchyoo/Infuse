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
# 光从不同角度照过来（手机一歪，高光会跟着跑）
for n in ${ANGLES_FOR:-}; do for a in -180 -135 -90 -45 0 45 90 135; do
  "$ICT" "$HERE/icons/$n.icon" --export-image --output-file "$OUT/$n-angle$a.png" --platform iOS --rendition Default --width 512 --height 512 --scale 1 --light-angle "$a" 2>&1 | head -3
done; done
exit 0
