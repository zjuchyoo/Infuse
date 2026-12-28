#!/bin/bash
# 看着界面测试：正测着，日志却一分钟没有新内容，多半是卡住了。
# 记下电脑忙不忙、App 和模拟器桌面（SpringBoard）的主线程各自停在哪，好分清是 App 的毛病还是模拟器的毛病。
# 只看，不动手；最多记 6 次。用法：watch-hang.sh <测试日志> [几秒没动静算卡住]
log=$1
limit=${2:-60}
every=${3:-5}
last=-1
quiet=0
taken=0
report="${TMPDIR:-/tmp}/watch-hang-$$.txt"

# 主线程那一段：从「Call graph:」后面的第一个线程，到第二个线程之前
main_thread() {
  awk '/^Call graph:/ { on = 1; next } on && /^ +[0-9]+ Thread_/ { n++ } n > 1 { exit } n == 1 { print }' \
    | cut -c1-190 | head -110
}

while sleep "$every"; do
  size=$(wc -c 2>/dev/null < "$log" || echo 0)
  if [ "$size" -ne "$last" ]; then
    last=$size
    quiet=0
    continue
  fi
  quiet=$((quiet + every))
  [ "$quiet" -ge "$limit" ] || continue
  # 两个测试之间、还没开始测：不算
  if ! tail -c 200000 "$log" 2>/dev/null | grep -a "Test Case" | tail -1 | grep -aq "started"; then
    quiet=0
    continue
  fi
  taken=$((taken + 1))
  echo "◆ 第 $taken 次卡住（$(date +%T)）：测试日志 $quiet 秒没有新内容。电脑：$(uptime | sed 's/.*load/load/')"
  tail -n 3 "$log" | cut -c1-240 | sed 's/^/◆   /'
  ps -Ao pcpu,pid,comm -r 2>/dev/null | head -9 | sed 's|/.*/||; s/^/◆   /'
  for name in Infuse SpringBoard; do
    pids=$(pgrep -x "$name")
    [ -n "$pids" ] || echo "◆ $name 没在运行"
    for pid in $pids; do
      # 变量名后面紧跟中文括号时要加花括号：Mac 自带的旧版 bash 会把括号当成名字的一部分
      echo "◆ ${name}（${pid}）主线程停在："
      rm -f "$report"
      # 每 20 毫秒看一眼就够了：电脑正忙不过来，看得太勤会一直出不来结果
      message=$(sudo sample "$pid" 1 20 -mayDie -file "$report" 2>&1)
      if grep -aq '^Call graph:' "$report" 2>/dev/null; then
        main_thread < "$report" | sed 's/^/◆   /'
      else
        echo "◆   取不到：$(echo "$message" | tail -n 3 | tr '\n' ' ' | cut -c1-300)"
      fi
    done
  done
  quiet=0
  [ "$taken" -lt 6 ] || exit 0
done
