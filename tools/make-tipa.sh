#!/bin/bash
# 把编好的 Infuse.app 打包成巨魔（TrollStore）版。
#   tools/make-tipa.sh <Infuse.app> <输出文件，比如 dist/Nyx-1.5-TrollStore.tipa>
#
# 和自签版是同一份代码，只差这几处：
# 1. 编译时填了 NYX_EDITION=TrollStore：首页最下面写着「巨魔版」，提示去哪开相册权限时也按巨魔版的说法。
# 2. 先「假签」一次，写明要哪些权限（和 Xcode 给普通 App 的一样，没有多要）。
#    不写的话，巨魔会自己补一份带 get-task-allow（允许调试）的，iPadOS 16 就要求先打开「开发者模式」、重启一次才能用。
#    巨魔安装时会按这份权限重新签名。
# 3. 后缀是 .tipa：在「文件」里点一下、隔空投送过来，都直接用巨魔打开。
set -euo pipefail

APP="$1"
mkdir -p "$(dirname "$2")"
OUT="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

mkdir "$WORK/Payload"
cp -R "$APP" "$WORK/Payload/"
APP="$WORK/Payload/$(basename "$APP")"
PLIST="$APP/Info.plist"
if [ "$(/usr/libexec/PlistBuddy -c "Print :NyxEdition" "$PLIST")" != TrollStore ]; then
  echo "这个不是巨魔版：编译时没填 NYX_EDITION=TrollStore"
  exit 1
fi
ID=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$PLIST")

# TROLLTROLL：巨魔给没有团队编号的 App 用的就是这个
cat > "$WORK/entitlements.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>application-identifier</key>
	<string>TROLLTROLL.${ID}</string>
	<key>com.apple.developer.team-identifier</key>
	<string>TROLLTROLL</string>
	<key>keychain-access-groups</key>
	<array>
		<string>TROLLTROLL.${ID}</string>
	</array>
</dict>
</plist>
PLIST
# 巨魔的说明里用的是 ldid，但 Homebrew 没有给 Intel Mac 编好的，要现场编译、很慢。系统自带的 codesign 写进去的是同一种东西
codesign --force --sign - --timestamp=none --entitlements "$WORK/entitlements.plist" "$APP"

echo "写进去的权限："
codesign --display --entitlements - --xml "$APP" | tee "$WORK/signed.plist"
echo
grep -q "TROLLTROLL.${ID}" "$WORK/signed.plist"
if grep -q "get-task-allow" "$WORK/signed.plist"; then
  echo "带了 get-task-allow，装上会要求打开开发者模式"
  exit 1
fi

rm -f "$OUT"
(cd "$WORK" && zip -qry "$OUT" Payload)
ls -lh "$OUT"
