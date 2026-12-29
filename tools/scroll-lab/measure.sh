#!/bin/bash
# 临时试验（查清就删）：在云端机器上编试验版、量首页。每一步一个词，见最下面的 case。
set -uo pipefail
PRODUCTS=new/build/Build/Products/Debug-iphonesimulator
RESULTS="$RUNNER_TEMP/results"
mkdir -p "$RESULTS"

# 编一份试验版：build <new|old> <arm64|x86_64>
build() {
  curl -fsSL -o "$RUNNER_TEMP/xcodegen.zip" "https://github.com/yonaskolb/XcodeGen/releases/download/2.49.0/xcodegen.zip" || exit 1
  unzip -q -o "$RUNNER_TEMP/xcodegen.zip" -d "$RUNNER_TEMP/xcodegen"
  mkdir "$1" && git archive HEAD | tar xf - -C "$1"
  python3 "$1/tools/scroll-lab/patch.py" "$1" "$1" || exit 1
  cd "$1"
  "$RUNNER_TEMP/xcodegen/xcodegen/bin/xcodegen" generate && python3 tools/no-screen-recording.py Infuse.xcodeproj || exit 1
  xcodebuild build-for-testing \
    -project Infuse.xcodeproj -scheme Infuse -configuration Debug \
    -destination "generic/platform=iOS Simulator" -derivedDataPath build ARCHS="$2" ONLY_ACTIVE_ARCH=NO \
    2>&1 | tee "$RUNNER_TEMP/build.log" | grep -E "error:|TEST BUILD" | sort -u | head -40
  local ok=${PIPESTATUS[0]}
  cd ..
  if [ "$1" = new ]; then swift new/tools/make-test-videos.swift "$PWD/media" > /dev/null || exit 1; fi
  return "$ok"
}

pack() {
  rm -rf new/build/Build/Intermediates.noindex new/build/Index.noindex
  if [ -d new ]; then tar czf work.tgz new media; else
    mkdir old-app && cp -R old/build/Build/Products/Debug-iphonesimulator/Infuse.app old-app/ && tar czf work.tgz old-app
  fi
  ls -lh work.tgz
}

# 取这次提交编好的包（这次没编，就取分支上最近的），还没编好就等：get new [old]
get() {
  for style in "$@"; do
    for _ in $(seq 1 90); do
      runs="repos/$GITHUB_REPOSITORY/actions/workflows/tmp-build.yml/runs?per_page=1&branch=$GITHUB_REF_NAME"
      run=$(gh api "$runs&head_sha=$GITHUB_SHA" --jq '.workflow_runs[0].id // empty')
      if [ -z "$run" ]; then run=$(gh api "$runs" --jq '.workflow_runs[0].id // empty'); fi
      if [ -n "$run" ] && gh run download "$run" -R "$GITHUB_REPOSITORY" -n "work-$style" -D "work-$style" 2> /dev/null; then break; fi
      sleep 10
    done
    tar xzf "work-$style/work.tgz" || exit 1
    echo "拿到 ${style}（运行 ${run}）"
  done
}

# 选一台模拟器、开机。机器上只有 Xcode 27 时，测试程序用它再编一遍，App 还用 26.6 编的
boot() {
  UDID=$(xcrun simctl list devices available -j | python3 new/tools/pick-simulator.py iphone)
  echo "UDID=$UDID" >> "$GITHUB_ENV"
  nohup xcrun simctl boot "$UDID" > "$RUNNER_TEMP/simctl-boot.log" 2>&1 &
  if xcodebuild -version | grep -q "Xcode 27"; then
    mkdir new-app && cp -R $PRODUCTS/Infuse.app new-app/
    rm -rf new/build
    (cd new && xcodebuild build-for-testing \
      -project Infuse.xcodeproj -scheme Infuse -configuration Debug \
      -destination "generic/platform=iOS Simulator" -derivedDataPath build ARCHS=arm64 \
      2>&1 | grep -E "error:|TEST BUILD" | head -40)
    rm -rf $PRODUCTS/Infuse.app && cp -R new-app/Infuse.app $PRODUCTS/
  fi
  xcrun simctl bootstatus "$UDID" -b | tail -1
  sleep 15; uptime
  xcrun simctl install "$UDID" $PRODUCTS/Infuse.app
  xcrun simctl privacy "$UDID" grant photos "$BUNDLE_ID" || true
  xcrun simctl addmedia "$UDID" media/landscape.mp4 media/portrait.mp4
  data=$(xcrun simctl get_app_container "$UDID" "$BUNDLE_ID" data)
  mkdir -p "$data/Documents"
  cp media/landscape.mp4 media/portrait.mp4 "$data/Documents/"
}

# 跑几项测试：tests <记到哪个日志> <要跑的…>
tests() {
  log="$RESULTS/$1.log"; shift
  only=(); for name in "$@"; do only+=("-only-testing:InfuseUITests/$name"); done
  (cd new && xcodebuild test-without-building \
    -project Infuse.xcodeproj -scheme Infuse -configuration Debug \
    -destination "platform=iOS Simulator,id=$UDID" -derivedDataPath build \
    -test-timeouts-enabled YES -default-test-execution-time-allowance 600 -maximum-test-execution-time-allowance 600 \
    "${only[@]}" 2>&1 | tee "$log" \
    | grep --line-buffered -E "Test Case|error:|探针|failed to initialize|hung before" \
    | while IFS= read -r line; do echo "$(date +%T) $line"; done || true)
}

# 边录屏边跑：film <日志名> <要跑的…>
film() {
  xcrun simctl io "$UDID" recordVideo --codec=h264 --force "$RESULTS/$1.mp4" &
  recorder=$!
  sleep 3
  tests "$@"
  kill -INT $recorder; wait $recorder || true
}

# 换成把毛病放回去的那份 App
swap() {
  rm -rf $PRODUCTS/Infuse.app && cp -R old-app/Infuse.app $PRODUCTS/
  xcrun simctl install "$UDID" $PRODUCTS/Infuse.app
}

collect() {
  data=$(xcrun simctl get_app_container "$UDID" "$BUNDLE_ID" data)
  cp "$data/Documents/scroll-log.txt" "$RESULTS/" || true
  ls -lh "$RESULTS"
}

# 录屏已经传上去了，别再传一遍
clear_film() { rm -f "$RESULTS"/*.mp4; }

"$@"
