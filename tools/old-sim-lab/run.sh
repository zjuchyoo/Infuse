#!/bin/bash
# 查「测试工具连不上旧系统模拟器」：同一台模拟器上，换几种办法各试一次，连不上就记下卡在哪。
# 用法：run.sh <系统版本> <办法> …
#   cache    把系统缓存建好（没建好时，几百个系统文件要一个个打开，慢到测试程序连不上）。放在最前面就是开机之前建
#   nogiveway 关掉「后台程序读写硬盘要给别人让路」（只影响这台云端 Mac）。也可以放在最前面
#   direct   不经过 xcodebuild，用 simctl 直接打开测试程序
#   plain    照平时那样用 xcodebuild 测
#   quiet    同 plain，关掉两种线程检查
os=$1
shift
cd "$(dirname "$0")" || exit 1
work=$(mktemp -d)
export SHOTS_DIR="${SHOTS_DIR:-$work/shots}"
mkdir -p "$SHOTS_DIR"
udid=$(python3 ../old-simulator.py ipad "$os") || exit 1
runner=dev.local.lab.mini.uitests.xctrunner

busy() { # 电脑有多忙、最忙的是谁、系统缓存建到哪了
  echo "--- 忙不忙（$(date +%T)）：$(sysctl -n vm.loadavg)"
  ps -Ao pcpu,etime,comm -r | head -7 | sed 's|/.*/||'
  iostat -d -w 1 -c 3 disk0 2>/dev/null | tail -1
  ls -d /Library/Developer/CoreSimulator/Caches/dyld/*/* 2>/dev/null
  du -sh /Library/Developer/CoreSimulator/Caches/dyld 2>/dev/null
}

look() { # 连不上时：谁在跑、是不是被按住了、主线程停在哪
  busy
  echo "--- 相关的程序（stat 里 T 是被按住了，U 是在等硬盘）"
  ps -Ao pid,ppid,stat,wchan,pcpu,time,etime,command | grep -E "Mini|testmanagerd|DTServiceHub|xctest|debugserver" | grep -v grep | cut -c1-230
  for pid in $(pgrep -f MiniUITests-Runner | head -2); do
    echo "--- 系统给测试程序（${pid}）排的档次"
    sudo taskinfo "$pid" 2>/dev/null | grep -i -E "policy|role|tier|darwin|background|suspend|throttle|priority" | head -30
  done
  for name in MiniUITests-Runner; do
    for pid in $(pgrep -f "$name" | head -3); do
      echo "--- ${name}（${pid}）停在哪"
      sample "$pid" 1 -mayDie 2>/dev/null | awk '/^Call graph:/ { on = 1 } /^Binary Images:/ { exit } on' \
        | sed 's/^ *//' | cut -c1-190 | grep -v "loadDependents\|start_wqthread\|_pthread_wqthread\|__workq_kernreturn" | head -45
    done
  done
}

try_xcodebuild() { # try_xcodebuild <plain|quiet> <最多等几秒>
  local log="$work/$1-$RANDOM.log" test began=$SECONDS
  xcodebuild test-without-building -project Mini.xcodeproj -scheme Mini -destination "platform=iOS Simulator,id=$udid" \
    -derivedDataPath "$work/build" > "$log" 2>&1 &
  test=$!
  while kill -0 $test 2>/dev/null && [ $((SECONDS - began)) -lt "$2" ]; do
    if grep -q "Test Case.*started" "$log"; then break; fi
    sleep 2
  done
  if grep -q "Test Case.*started" "$log"; then
    echo "◆ ${1}：连上了，用了 $((SECONDS - began)) 秒"
    while kill -0 $test 2>/dev/null && [ $((SECONDS - began)) -lt 400 ]; do sleep 2; done
    grep -E "Test Case|error:" "$log" | head
  else
    echo "◆ ${1}：$((SECONDS - began)) 秒还没连上"
    tail -4 "$log" | cut -c1-300
    look
    for pid in $(pgrep -f MiniUITests-Runner); do kill -CONT "$pid"; done
    sleep 30
    if grep -q "Test Case.*started" "$log"; then echo "◆ 放行（SIGCONT）之后连上了"; else echo "◆ 放行（SIGCONT）之后也没连上"; fi
  fi
  kill $test 2>/dev/null
  pkill -f MiniUITests-Runner
  sleep 3
}

try_direct() { # try_direct <最多等几秒> [传给测试程序的参数…]
  local limit=$1 log="$work/direct-$RANDOM.log" test began=$SECONDS
  shift
  local developer
  developer="$(xcrun --sdk iphonesimulator --show-sdk-platform-path)/Developer"
  SIMCTL_CHILD_DYLD_FRAMEWORK_PATH="$developer/Library/Frameworks" SIMCTL_CHILD_DYLD_LIBRARY_PATH="$developer/usr/lib" \
    SIMCTL_CHILD_SHOTS="$SHOTS_DIR" xcrun simctl launch --console-pty --terminate-running-process "$udid" "$runner" "$@" > "$log" 2>&1 &
  test=$!
  while kill -0 $test 2>/dev/null && [ $((SECONDS - began)) -lt "$limit" ]; do sleep 2; done
  if grep -q "Test Case.*started" "$log"; then
    echo "◆ 直接打开（$*）：跑起来了，一共 $((SECONDS - began)) 秒"
  else
    echo "◆ 直接打开（$*）：$((SECONDS - began)) 秒没跑起来"
    look
  fi
  echo "--- 它打印的"
  tr -d '\r' < "$log" | cut -c1-300 | head -60
  kill $test 2>/dev/null
  xcrun simctl terminate "$udid" "$runner" 2>/dev/null
  sleep 3
}

build_cache() {
  xcrun simctl runtime dyld_shared_cache help 2>&1 | head -20
  local began=$SECONDS
  xcrun simctl runtime dyld_shared_cache update --all 2>&1 | tail -5
  echo "◆ 建系统缓存用了 $((SECONDS - began)) 秒"
  busy
}

xcodegen generate --quiet
echo "$(xcodebuild -version | tr '\n' ' ')，$(uname -m)"
while [ "$1" = cache ] || [ "$1" = nogiveway ]; do
  if [ "$1" = cache ]; then build_cache; else sudo sysctl debug.lowpri_throttle_enabled=0; fi
  shift
done
echo "开机 $(date +%T)"
xcrun simctl boot "$udid"
xcrun simctl bootstatus "$udid" -b | tail -2
echo "模拟器开好了 $(date +%T)"
busy
if ! xcodebuild build-for-testing -project Mini.xcodeproj -scheme Mini -destination "platform=iOS Simulator,id=$udid" \
  -derivedDataPath "$work/build" > "$work/build.log" 2>&1; then
  grep -E "error:|BUILD" "$work/build.log" | head -20
  exit 1
fi
echo "编好了 $(date +%T)"
products="$work/build/Build/Products/Debug-iphonesimulator"

for item in "$@"; do
  echo
  echo "======== ${item} $(date +%T)"
  case "$item" in
    cache) build_cache ;;
    nogiveway) sudo sysctl debug.lowpri_throttle_enabled=0 ;;
    direct)
      xcrun simctl install "$udid" "$products/Mini.app"
      xcrun simctl install "$udid" "$products/MiniUITests-Runner.app"
      try_direct 240
      try_direct 120 -XCTest MiniUITests.MiniUITests/testTap
      ;;
    plain) try_xcodebuild plain 200 ;;
    quiet)
      sed -i '' 's/<TestAction/<TestAction disableMainThreadChecker = "YES" disablePerformanceAntipatternChecker = "YES"/' \
        Mini.xcodeproj/xcshareddata/xcschemes/Mini.xcscheme
      try_xcodebuild quiet 200
      ;;
  esac
done
exit 0
