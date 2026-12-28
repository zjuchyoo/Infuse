#!/bin/bash
# run.sh <系统版本>：编小程序，在那个系统的 iPad 模拟器上直接打开测试程序，把结果和记录都打出来。
os=$1
cd "$(dirname "$0")" || exit 1
work=$(mktemp -d)
export SHOTS_DIR="${SHOTS_DIR:-$work/shots}"
mkdir -p "$SHOTS_DIR"
udid=$(python3 ../old-simulator.py ipad "$os") || exit 1
xcodegen generate --quiet
xcrun simctl boot "$udid"
if ! xcodebuild build-for-testing -project Mini.xcodeproj -scheme Mini -destination "generic/platform=iOS Simulator" \
  -derivedDataPath "$work/build" ONLY_ACTIVE_ARCH=NO ARCHS="$(uname -m)" > "$work/build.log" 2>&1; then
  grep -E "error:|BUILD" "$work/build.log" | head -20
  exit 1
fi
echo "编好了 $(date +%T)"
xcrun simctl bootstatus "$udid" -b | tail -2
echo "模拟器开好了 $(date +%T)"
products="$work/build/Build/Products/Debug-iphonesimulator"
xcrun simctl install "$udid" "$products/Mini.app"
xcrun simctl install "$udid" "$products/MiniUITests-Runner.app"
developer="$(xcrun --sdk iphonesimulator --show-sdk-platform-path)/Developer"
SIMCTL_CHILD_DYLD_FRAMEWORK_PATH="$developer/Library/Frameworks" SIMCTL_CHILD_DYLD_LIBRARY_PATH="$developer/usr/lib" \
  SIMCTL_CHILD_SHOTS="$SHOTS_DIR" xcrun simctl launch --console-pty --terminate-running-process "$udid" \
  dev.local.lab.mini.uitests.xctrunner > "$SHOTS_DIR/test.log" 2>&1 &
test=$!
( sleep 1200 && kill $test ) 2>/dev/null &
guard=$!
wait $test
pkill -P $guard sleep
echo "测完了 $(date +%T)"
tr -d '\r' < "$SHOTS_DIR/test.log" | grep -E "◆|按钮在|现在的|error:|Test Case.*(passed|failed)|Executed" | cut -c1-260
exit 0
