#!/bin/bash
# 做几个空壳 App，每个用一种图标，装进模拟器：make-apps.sh <模拟器 UDID>
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd); ROOT=$(cd "$HERE/../../.." && pwd); T=$(mktemp -d); UDID=$1
echo 'int main(void) { return 0; }' > "$T/m.c"
xcrun -sdk iphonesimulator clang -target "$(uname -m)-apple-ios17.0-simulator" -o "$T/bin" "$T/m.c"
one() { # one <名字> <图标文件> <图标名> <主屏上显示的名字>
  local APP="$T/$1.app"; mkdir -p "$APP"; cp "$T/bin" "$APP/$1"
  xcrun actool "$2" --compile "$APP" --app-icon "$3" --platform iphonesimulator --target-device iphone --target-device ipad \
    --minimum-deployment-target 17.0 --output-partial-info-plist "$T/$1.plist" --errors --warnings --notices --output-format human-readable-text
  cat > "$APP/Info.plist" <<XML
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>dev.local.iconpreview.$(echo "$1" | tr 'A-Z' 'a-z')</string><key>CFBundleName</key><string>$1</string><key>CFBundleDisplayName</key><string>$4</string>
<key>CFBundleExecutable</key><string>$1</string><key>CFBundlePackageType</key><string>APPL</string><key>CFBundleVersion</key><string>1</string><key>CFBundleShortVersionString</key><string>1.0</string>
<key>MinimumOSVersion</key><string>17.0</string><key>UIDeviceFamily</key><array><integer>1</integer><integer>2</integer></array><key>UILaunchScreen</key><dict/></dict></plist>
XML
  /usr/libexec/PlistBuddy -c "Merge $T/$1.plist" "$APP/Info.plist"; ls -l "$APP"; codesign -s - --force "$APP"; xcrun simctl install "$UDID" "$APP"; echo "装好：$1"
}
# 平图：1.6 用的就是这张，照老办法放进资源目录
FLAT="$T/Flat.xcassets/AppIcon.appiconset"; mkdir -p "$FLAT"; cp "$ROOT/tools/icon/concepts/moon-ink.png" "$FLAT/AppIcon.png"
echo '{"images":[{"filename":"AppIcon.png","idiom":"universal","platform":"ios","size":"1024x1024"}],"info":{"author":"xcode","version":1}}' > "$FLAT/Contents.json"
# 按装的先后排位置：iOS 27 上第一个落在第二行末尾，后面三个在第三行挨着，好对比
one Lens "$HERE/icons/NyxLens.icon" NyxLens 月牙玻璃
one Flat "$T/Flat.xcassets" AppIcon 平图
one Nyx "$HERE/icons/Nyx.icon" Nyx 分层版
one Light "$HERE/icons/NyxLight.icon" NyxLight 亮一点
