#!/bin/bash
# 查「测试工具连不上旧系统模拟器」：同一台模拟器上，换几种 Xcode、几种设置各试一次，连不上就记下卡在哪。
# 用法：run.sh <系统版本> <Xcode 路径:设置> …    设置：plain（原样）、quiet（关掉两种线程检查）
os=$1
shift
cd "$(dirname "$0")" || exit 1
work=$(mktemp -d)
udid=$(python3 ../old-simulator.py ipad "$os") || exit 1
xcrun simctl boot "$udid"
xcrun simctl bootstatus "$udid" -b | tail -2
echo "模拟器开好了 $(date +%T)"

look() { # 连不上时：谁在跑、主线程停在哪、系统日志怎么说
  echo "--- 相关的程序"
  ps -Ao pid,pcpu,etime,command | grep -E "Mini|testmanagerd|DTServiceHub|xctest" | grep -v grep | cut -c1-260
  for name in MiniUITests-Runner testmanagerd; do
    for pid in $(pgrep -f "$name" | head -4); do
      echo "--- ${name}（${pid}）停在哪"
      sample "$pid" 2 -mayDie 2>/dev/null | awk '/^Call graph:/ { on = 1 } /^Binary Images:/ { exit } on' | cut -c1-200 | head -60
    done
  done
  echo "--- 模拟器里的日志"
  xcrun simctl spawn "$udid" log show --last 4m --style compact --info \
    --predicate 'process CONTAINS "Mini" OR process CONTAINS "testmanagerd" OR eventMessage CONTAINS "testmanagerd" OR eventMessage CONTAINS "MiniUITests"' \
    2>/dev/null | cut -c1-330 | tail -120
  echo "--- 崩溃记录"
  find ~/Library/Logs/DiagnosticReports -mmin -6 -type f 2>/dev/null | head -20
}

for item in "$@"; do
  xcode=${item%%:*}
  setting=${item##*:}
  [ -d "$xcode" ] || { echo "没有 $xcode"; continue; }
  export DEVELOPER_DIR="$xcode/Contents/Developer"
  name="$(basename "$xcode" .app) $setting"
  echo
  echo "======== ${name}（$(xcodebuild -version | tr '\n' ' ')） $(date +%T)"
  rm -rf Mini.xcodeproj
  xcodegen generate --quiet
  if [ "$setting" = quiet ]; then
    sed -i '' 's/<TestAction/<TestAction disableMainThreadChecker = "YES" disablePerformanceAntipatternChecker = "YES"/' \
      Mini.xcodeproj/xcshareddata/xcschemes/Mini.xcscheme
  fi
  data="$work/$(basename "$xcode" .app)-$setting"
  log="$data.log"
  if ! xcodebuild build-for-testing -project Mini.xcodeproj -scheme Mini -destination "platform=iOS Simulator,id=$udid" \
    -derivedDataPath "$data" > "$data-build.log" 2>&1; then
    grep -E "error:|BUILD" "$data-build.log" | head -20
    continue
  fi
  echo "编好了 $(date +%T)"
  xcodebuild test-without-building -project Mini.xcodeproj -scheme Mini -destination "platform=iOS Simulator,id=$udid" \
    -derivedDataPath "$data" > "$log" 2>&1 &
  test=$!
  began=$SECONDS
  while kill -0 $test 2>/dev/null && [ $((SECONDS - began)) -lt 150 ]; do
    if grep -q "Test Case.*started" "$log"; then break; fi
    sleep 2
  done
  if grep -q "Test Case.*started" "$log"; then
    echo "◆ ${name}：连上了，用了 $((SECONDS - began)) 秒"
    while kill -0 $test 2>/dev/null && [ $((SECONDS - began)) -lt 300 ]; do sleep 2; done
    grep -E "Test Case|error:" "$log" | head
  else
    echo "◆ ${name}：$((SECONDS - began)) 秒还没连上"
    tail -5 "$log" | cut -c1-300
    look
  fi
  kill $test 2>/dev/null
  pkill -f MiniUITests-Runner
  sleep 2
done
exit 0
