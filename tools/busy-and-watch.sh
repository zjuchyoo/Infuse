# 界面测试用（ui-tests.yml 里 source）。两件事：
# 1. LOAD 填了几，就占住几个处理器核，让机器变慢：有些毛病只在机器很忙时才出，等不来，只能逼出来。
# 2. 测小窗时，把系统自己开、关小窗和停播放器的记录抓下来，测完压缩好打进日志
#    （云端助手下载不了产物，用 tools/system-log-from-log.py 还原）。
# 用到的变量：LOAD、ONLY_TESTS、UDID、RESULTS。

echo "这台机器 $(sysctl -n hw.ncpu) 个核、$(($(sysctl -n hw.memsize) >> 30)) GB 内存"
BURNERS=()
SYSTEM_LOG=""
if [ "${LOAD:-0}" -gt 0 ] 2>/dev/null; then
  for _ in $(seq 1 "$LOAD"); do
    # 优先级调到最高：不然系统会让着界面，机器不会真的变慢
    sudo nice -n -20 yes > /dev/null &
    BURNERS+=($!)
  done
  echo "占住 $LOAD 个核"
fi
case "$ONLY_TESTS" in
  *Pip*)
    SYSTEM_LOG="$RESULTS/system.log"
    xcrun simctl spawn "$UDID" log stream --level info --style compact --predicate '
      (subsystem CONTAINS[c] "pegasus") OR (subsystem CONTAINS[c] "avkit")
      OR (senderImagePath CONTAINS[c] "pegasus") OR (senderImagePath CONTAINS[c] "/AVKit")
      OR (category CONTAINS[c] "pip") OR (category CONTAINS[c] "PictureInPicture")
      OR (eventMessage CONTAINS[c] "PictureInPicture") OR (eventMessage CONTAINS[c] "picture in picture")
      OR (eventMessage CONTAINS "PIP") OR (eventMessage CONTAINS "PiP") OR (eventMessage CONTAINS "Nyx")
      OR (processImagePath CONTAINS "SpringBoard" AND eventMessage CONTAINS "dev.local.infuse")
      OR (processImagePath CONTAINS "Infuse" AND (eventMessage CONTAINS[c] "setRate" OR eventMessage CONTAINS[c] "interruption" OR eventMessage CONTAINS[c] "enterBackground"))
    ' > "$SYSTEM_LOG" 2>&1 &
    LOG_STREAM=$!
    sleep 3
    kill -0 "$LOG_STREAM" 2>/dev/null && echo "开始记系统日志" || { echo "系统日志记不了："; head -5 "$SYSTEM_LOG"; }
    ;;
esac

stop_busy_and_watch() {
  local pid
  for pid in "${BURNERS[@]}"; do
    # sudo 会把信号转给它开的那个
    sudo kill "$pid" 2>/dev/null || true
  done
  if [ -n "$SYSTEM_LOG" ]; then
    kill "$LOG_STREAM" 2>/dev/null || true
    echo "系统日志 $(wc -l < "$SYSTEM_LOG") 行、$(($(wc -c < "$SYSTEM_LOG") >> 10)) KB"
    echo "系统日志开始"
    # 太长就只留最后 60 MB（压缩以后几 MB）
    tail -c 60000000 "$SYSTEM_LOG" | gzip -9 | base64 -b 3000 | sed 's/^/系统日志 /'
    echo "系统日志结束"
  fi
}
