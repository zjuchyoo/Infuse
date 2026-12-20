#!/usr/bin/env bash
# 安卓模拟器冒烟测试（.github/workflows/android.yml 里跑）。
# 装调试包、放 3 段测试视频，然后点一遍首页和播放页，截图、读调试包每秒打的「探针」日志（NyxProbe）判断对不对。
# 用法：android-smoke.sh <调试包.apk> <测试视频目录> <输出目录>
set -u
APK="$1"
VIDEOS="$2"
OUT="$3"
RELEASE_APK="${4:-}"
mkdir -p "$OUT"
PKG=dev.local.nyx.debug
UI="python3 tools/android-ui.py"
FAILS=0

log() { echo "== $*" | tee -a "$OUT/steps.txt"; }
check() { # 描述 条件(0=通过)
  if [ "$2" = "0" ]; then log "通过：$1"; else log "没过：$1"; FAILS=$((FAILS + 1)); fi
}
shot() { adb exec-out screencap -p > "$OUT/$1.png" 2>/dev/null; log "截图 $1"; }
dump() {
  dismiss_dialogs
  adb shell uiautomator dump /sdcard/ui.xml > /dev/null 2>&1
  adb pull /sdcard/ui.xml "$OUT/ui-$1.xml" > /dev/null 2>&1
}
# find <截图名> <编号或文字> [--text] -> 设 FX FY X1 Y1 X2 Y2
find() {
  dump "$1"
  local result
  result=$($UI find "$OUT/ui-$1.xml" "$2" ${3:-})
  if [ -z "$result" ]; then FX=""; return 1; fi
  read -r FX FY X1 Y1 X2 Y2 <<< "$result"
  return 0
}
probe() { adb logcat -d -s NyxProbe:D | grep "event=" | tail -1 | sed 's/.*event=/event=/'; }
probe_field() { probe | tr ' ' '\n' | grep "^$1=" | head -1 | cut -d= -f2; }
screen_size() { # 现在屏幕的宽高（转屏后会变）
  read -r PW PH < <(adb shell wm size | grep -o '[0-9]*x[0-9]*' | tail -1 | tr 'x' ' ')
  dump size
  local rot
  rot=$(grep -o 'rotation="[0-9]"' "$OUT/ui-size.xml" | head -1 | grep -o '[0-9]')
  if [ "${rot:-0}" = "1" ] || [ "${rot:-0}" = "3" ]; then SW=$PH; SH=$PW; else SW=$PW; SH=$PH; fi
}
# 模拟器上桌面程序有时卡住弹「isn't responding」，挡住界面：点「Wait」关掉
dismiss_dialogs() {
  adb shell uiautomator dump /sdcard/ui.xml > /dev/null 2>&1
  adb pull /sdcard/ui.xml "$OUT/ui-dialog.xml" > /dev/null 2>&1
  if grep -q 'text="Got it"' "$OUT/ui-dialog.xml" 2>/dev/null; then
    local got
    got=$($UI find "$OUT/ui-dialog.xml" "Got it" --text)
    if [ -n "$got" ]; then read -r DX DY _ <<< "$got"; adb shell input tap "$DX" "$DY"; log "关掉了全屏说明"; sleep 1; fi
  fi
  if grep -q "isn't responding\|keeps stopping" "$OUT/ui-dialog.xml" 2>/dev/null; then
    local result
    result=$($UI find "$OUT/ui-dialog.xml" "Wait" --text) || result=$($UI find "$OUT/ui-dialog.xml" "Close app" --text)
    if [ -n "$result" ]; then
      read -r DX DY _ <<< "$result"
      adb shell input tap "$DX" "$DY"
      log "关掉了系统的「没有响应」提示"
      sleep 1
    fi
  fi
}

inp() { dismiss_dialogs; adb shell input "$@"; }

log "安装 $APK"
adb install -r -g "$APK" || { log "装不上"; exit 1; }
adb shell pm grant $PKG android.permission.READ_MEDIA_VIDEO 2>/dev/null
adb shell settings put system screen_brightness 102
adb shell settings put global hide_error_dialogs 1
# 第一次全屏时系统弹「Viewing full screen」说明，先标成看过了
adb shell settings put secure immersive_mode_confirmations confirmed
# 刚开机桌面程序忙，等它缓一缓
sleep 20
adb shell am broadcast -a android.intent.action.CLOSE_SYSTEM_DIALOGS > /dev/null 2>&1
for f in "$VIDEOS"/*.mp4; do adb push "$f" /sdcard/Movies/ > /dev/null; done
for f in "$VIDEOS"/*.mp4; do
  adb shell am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d "file:///sdcard/Movies/$(basename "$f")" > /dev/null
done
adb shell content call --uri content://media/ --method scan_volume --arg external_primary > /dev/null 2>&1
sleep 5
adb logcat -c

log "打开首页"
adb shell am start -W -n $PKG/dev.local.nyx.MainActivity > /dev/null
sleep 12
shot 01-home
find home "home.title"; check "首页有 Nyx 标题" $?
find home2 "video:1280x720"; check "首页有横的测试视频" $?
find home3 "video:720x1280"; check "首页有竖拍的测试视频" $?
find home4 "video:640x360"; R=$?; check "3 秒短片默认不显示" $((R == 0 ? 1 : 0))

log "打开横的视频（10 秒一个关键帧）"
if find open "video:1280x720"; then inp tap "$FX" "$FY"; fi
sleep 6
shot 02-player
P=$(probe); echo "$P" >> "$OUT/probes.txt"
[ "$(probe_field ready)" = "true" ]; check "视频准备好了" $?
[ "$(probe_field playing)" = "true" ]; check "自动开始播放" $?
[ "$(probe_field orient)" = "LANDSCAPE" ]; check "横的视频自动横屏" $?
sleep 5
[ "$(probe_field controls)" = "false" ]; check "播放中 4 秒后控制栏自动隐藏" $?
shot 03-playing
screen_size
log "屏幕 ${SW}x${SH}"

log "往前左右滑"
BEFORE=$(probe_field pos)
inp swipe $((SW * 3 / 10)) $((SH / 2)) $((SW * 7 / 10)) $((SH / 2)) 1200
sleep 2
AFTER=$(probe_field pos)
probe >> "$OUT/probes.txt"
python3 -c "import sys; sys.exit(0 if float('$AFTER') - float('$BEFORE') > 12 else 1)"; check "往前滑了 40% 屏宽，位置前进 12 秒以上（$BEFORE → $AFTER）" $?
shot 04-after-swipe

log "往回左右滑"
BEFORE=$(probe_field pos)
inp swipe $((SW * 7 / 10)) $((SH / 2)) $((SW * 4 / 10)) $((SH / 2)) 1200
sleep 4
AFTER=$(probe_field pos)
python3 -c "import sys; sys.exit(0 if float('$BEFORE') - float('$AFTER') > 8 else 1)"; check "往回滑，位置后退 8 秒以上（$BEFORE → $AFTER）" $?
SEEKS=$(probe_field seeks); log "跳转次数（精确/关键帧）$SEEKS，画面出来/等超时/平均毫秒 $(probe_field land)，关键帧间隔 $(probe_field gop)"

log "长按 2 倍速"
inp swipe $((SW / 2)) $((SH / 2)) $((SW / 2)) $((SH / 2)) 3000 &
sleep 1.8
shot 05-speed
[ "$(probe_field speed)" = "2.0" ]; check "长按时 2 倍速" $?
wait
sleep 1.2
[ "$(probe_field speed)" = "1.0" ]; check "松手回到 1 倍速" $?

log "双击右边快进"
BEFORE=$(probe_field pos)
dismiss_dialogs; adb shell "input tap $((SW * 4 / 5)) $((SH / 2)); input tap $((SW * 4 / 5)) $((SH / 2))"
sleep 0.4
shot 06-doubletap
sleep 1.5
AFTER=$(probe_field pos)
python3 -c "import sys; d=float('$AFTER')-float('$BEFORE'); sys.exit(0 if 9 < d < 18 else 1)"; check "双击右边前进 10 秒（$BEFORE → $AFTER）" $?

log "左半屏往上滑调亮度（滑过 100% 进画面增亮）"
inp swipe $((SW / 5)) $((SH * 9 / 10)) $((SW / 5)) $((SH / 10)) 900
sleep 0.3
adb shell input swipe $((SW / 5)) $((SH * 9 / 10)) $((SW / 5)) $((SH / 10)) 1500 &
sleep 1.2
shot 07-brightness
wait
sleep 1.5
probe >> "$OUT/probes.txt"
B=$(probe_field bright); log "亮度 $B%，上限 $(probe_field max)%，增亮 $(probe_field boost)"
[ "${B:-0}" -gt 100 ] 2>/dev/null; check "亮度调到 100% 以上（$B%）" $?
inp swipe $((SW / 5)) $((SH / 10)) $((SW / 5)) $((SH * 9 / 10)) 800
sleep 1.5
[ "$(probe_field err)" = "false" ]; check "增亮后视频照常（没有报错）" $?

log "暂停、设为封面（播放 / 暂停按钮在屏幕正中间）"
dismiss_dialogs
if [ "$(probe_field controls)" = "false" ]; then adb shell input tap $((SW / 2)) $((SH / 3)); sleep 0.4; fi
adb shell input tap $((SW / 2)) $((SH / 2))
sleep 1.5
[ "$(probe_field wants)" = "false" ]; check "点了暂停" $?
shot 08-paused
find cover "player.setCover"; check "暂停时有「设为封面」" $?
if [ -n "$FX" ]; then inp tap "$FX" "$FY"; sleep 2.5; shot 09-cover-toast; fi

log "拖进度条"
if find bar "player.seekBar"; then
  W=$((X2 - X1))
  inp swipe $((X1 + W / 5)) "$FY" $((X1 + W * 3 / 5)) "$FY" 1000
  sleep 2
  POS=$(probe_field pos)
  DUR=$(probe_field dur)
  python3 -c "import sys; p=float('$POS')/float('$DUR'); sys.exit(0 if 0.5 < p < 0.7 else 1)"; check "进度条拖到 3/5 左右（$POS 秒，片长 $DUR）" $?
  shot 10-seekbar
  log "进度条精调（手指往上移）"
  adb shell input motionevent DOWN $((X1 + W / 2)) "$FY"
  adb shell input motionevent MOVE $((X1 + W / 2)) $((FY - 200))
  adb shell input motionevent MOVE $((X1 + W / 2)) $((FY - 420))
  adb shell input motionevent MOVE $((X1 + W / 2 + 40)) $((FY - 420))
  sleep 0.5
  shot 11-fine-scrub
  adb shell input motionevent UP $((X1 + W / 2 + 80)) $((FY - 420))
  sleep 1
fi

log "小窗（暂停时控制栏一直在，小窗按钮会先开始播放）"
if find pip "player.pip"; then
  inp tap "$FX" "$FY"
  sleep 4
  shot 12-pip
  [ "$(probe_field pip)" = "true" ]; check "点小窗按钮进了小窗" $?
  [ "$(probe_field playing)" = "true" ]; check "小窗里接着播" $?
  log "首页再点同一个视频，回到播放界面"
  if find again "video:1280x720"; then inp tap "$FX" "$FY"; fi
  sleep 4
  shot 13-restored
  [ "$(probe_field pip)" = "false" ]; check "小窗回到全屏" $?
else
  check "有小窗按钮" 1
fi

log "返回首页"
if [ "$(probe_field controls)" = "false" ]; then adb shell input tap $((SW / 2)) $((SH / 3)); sleep 0.5; fi
if find close "player.close"; then adb shell input tap "$FX" "$FY"; else inp keyevent 4; fi
sleep 3
shot 14-home-after

log "长按卡片 → 重选缩略图"
if find card "video:1280x720"; then
  inp swipe "$FX" "$FY" "$FX" "$FY" 1200
  sleep 1.5
  shot 15-card-menu
  if find menu "重选缩略图" --text; then
    inp tap "$FX" "$FY"
    sleep 15
    shot 16-thumb-choices
    find cand "thumb.candidate.2"; check "重选缩略图里有推荐候选" $?
    if find drag "thumb.tab.drag"; then
      inp tap "$FX" "$FY"
      sleep 8
      shot 17-thumb-drag
      find use "thumb.useFrame"; check "拖动选帧页有「用这张当封面」" $?
      if [ -n "$FX" ]; then inp tap "$FX" "$FY"; sleep 2; fi
    fi
  else
    check "长按菜单里有「重选缩略图」" 1
  fi
fi
shot 18-home-cover
inp keyevent 4 > /dev/null 2>&1
sleep 1

log "打开竖拍视频"
adb shell am start -W -n $PKG/dev.local.nyx.MainActivity > /dev/null
sleep 2
if find portrait "video:720x1280"; then inp tap "$FX" "$FY"; fi
sleep 5
shot 19-portrait
[ "$(probe_field orient)" = "PORTRAIT" ]; check "竖拍视频竖屏" $?
inp keyevent 4
sleep 2

if [ -n "$RELEASE_APK" ] && [ -f "$RELEASE_APK" ]; then
  log "装正式包（压缩混淆过的）试一下"
  adb install -r -g "$RELEASE_APK" > /dev/null && check "正式包装得上" 0 || check "正式包装得上" 1
  adb shell pm grant dev.local.nyx android.permission.READ_MEDIA_VIDEO 2>/dev/null
  adb shell am start -W -n dev.local.nyx/dev.local.nyx.MainActivity > /dev/null
  sleep 10
  shot 20-release-home
  if find rhome "video:1280x720"; then
    check "正式包首页有视频" 0
    adb shell input tap "$FX" "$FY"
    sleep 6
    shot 21-release-player
    inp swipe $((SW * 3 / 10)) $((SH / 2)) $((SW * 6 / 10)) $((SH / 2)) 1000
    sleep 2
    shot 22-release-swipe
    inp keyevent 4
    sleep 2
  else
    check "正式包首页有视频" 1
  fi
  if adb shell pidof dev.local.nyx > /dev/null; then check "正式包还在运行（没闪退）" 0; else check "正式包还在运行（没闪退）" 1; fi
fi

adb logcat -d > "$OUT/logcat.txt"
adb logcat -d -s NyxProbe:D > "$OUT/probe-log.txt"
if grep -A 2 "FATAL EXCEPTION" "$OUT/logcat.txt" | grep -q "Process: dev.local.nyx"; then
  grep -A 30 "FATAL EXCEPTION" "$OUT/logcat.txt" > "$OUT/crash.txt"
  check "没有闪退" 1
else
  check "没有闪退" 0
fi

log "没过的项：$FAILS"
cp "$OUT/steps.txt" "$OUT/README.txt" 2>/dev/null
exit 0
