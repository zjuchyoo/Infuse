#!/bin/bash
# 在旧系统的模拟器上跑界面测试：不经过 xcodebuild，直接打开测试程序，一项一项来（ui-tests.yml 填了 os 时用）。
# 旧系统上由 xcodebuild 打开的测试程序好几分钟都起不来，最后报「The test runner hung before establishing connection」；
# 直接打开只要几秒（2026-12-28 查清的，见 NOTES.md「1.5 巨魔版」）。测试是同一份，只是没有结果包，截图由测试自己存到文件夹里。
#
# 用法：UDID=<模拟器> ui-tests-directly.sh <InfuseUITests-Runner.app 所在的文件夹> <结果文件夹> [InfuseUITests/类名[/测试名] …]
# 不写测试就全跑。每项最多 5 分钟。REPEAT 填了几，就每项跑几遍。
products=$1
results=$2
shift 2
log="$results/xcodebuild-test.log"
runner=dev.local.infuse.uitests.xctrunner
developer="$(xcrun --sdk iphonesimulator --show-sdk-platform-path)/Developer"
limit=300

# 所有测试：类名/测试名，从源码里认
all_tests() {
  awk '/^final class [A-Za-z]+: XCTestCase/ { sub(":", "", $3); name = $3 }
       /^extension |^private extension / { name = "" }
       name != "" && match($0, /func test[A-Za-z0-9_]*\(/) { print name "/" substr($0, RSTART + 5, RLENGTH - 6) }' UITests/*.swift
}

wanted=()
if [ $# -eq 0 ]; then
  while IFS= read -r test; do wanted+=("$test"); done < <(all_tests)
fi
for name in "$@"; do
  name=${name#InfuseUITests/}
  found=0
  while IFS= read -r test; do
    if [ "$test" = "$name" ] || [ "${test%%/*}" = "$name" ]; then
      wanted+=("$test")
      found=1
    fi
  done < <(all_tests)
  [ $found -eq 1 ] || { echo "没有这个测试：$name"; exit 1; }
done

run_one() { # run_one <类名/测试名> <第几遍>：跑一项，结果接着写进日志
  local test=$1 shots="$results/shots/${1#*/}"
  [ "$2" -gt 1 ] && shots="${shots}（第 $2 遍）"
  mkdir -p "$shots"
  # 卡住的那项到点就关掉，不拖垮后面的
  (
    # 测完了会把 sleep 关掉，这时后面的就不做了
    sleep $limit && {
      echo "$(date +%T) $test 超过 $limit 秒，关掉" | tee -a "$log"
      xcrun simctl terminate "$UDID" "$runner"
    }
  ) 2>/dev/null &
  local guard=$!
  SIMCTL_CHILD_DYLD_FRAMEWORK_PATH="$developer/Library/Frameworks" SIMCTL_CHILD_DYLD_LIBRARY_PATH="$developer/usr/lib" \
    SIMCTL_CHILD_NYX_SHOTS="$shots" \
    xcrun simctl launch --console-pty --terminate-running-process "$UDID" "$runner" -XCTest "InfuseUITests.$test" 2>&1 \
    | tr -u -d '\r' | tee -a "$log" "$results/last.log" \
    | grep --line-buffered -E "Test Case|error:|探针|截图数据|Library not loaded|failed to initialize" \
    | while IFS= read -r line; do echo "$(date +%T) $line"; done
  pkill -P $guard sleep
  wait $guard 2>/dev/null
}

outcome() { # 刚跑的那项：passed / failed / skipped，没跑起来是空的
  grep -E "Test Case .* (passed|failed|skipped) \(" "$results/last.log" | tail -1 | sed -E "s/.* (passed|failed|skipped) \(.*/\1/"
}

xcrun simctl install "$UDID" "$products/InfuseUITests-Runner.app" || exit 1
bad=0
summary=""
for test in "${wanted[@]}"; do
  for round in $(seq 1 "${REPEAT:-1}"); do
    : > "$results/last.log"
    run_one "$test" "$round"
    result=$(outcome)
    if [ -z "$result" ] && ! grep -q "Test Case .* started" "$results/last.log"; then
      echo "$(date +%T) $test 没跑起来，重来一次。它最后说："
      tail -5 "$results/last.log" | cut -c1-300
      run_one "$test" "$round"
      result=$(outcome)
    fi
    case "$result" in
      passed) mark="过了" ;;
      skipped) mark="跳过" ;;
      failed) mark="没过"; bad=$((bad + 1)) ;;
      *) mark="没有结果"; bad=$((bad + 1)) ;;
    esac
    summary="${summary}${mark}  ${test}"$'\n'
  done
done
rm -f "$results/last.log"
echo "======== 一共 ${#wanted[@]} 项"
printf '%s' "$summary" | tee "$results/summary.txt"
[ $bad -eq 0 ]
