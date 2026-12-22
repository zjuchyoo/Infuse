#!/bin/bash
# 跑一条命令，最多等这么多秒；超时就记下它卡在哪（每个线程正在做什么），再停掉它。
# 用法：with-limit.sh <秒> <命令…>
limit=$1
shift
"$@" &
pid=$!
(
  sleep "$limit"
  if kill -0 "$pid" 2>/dev/null; then
    echo "✘ $limit 秒还没跑完，卡在："
    report="${TMPDIR:-/tmp}/with-limit-$$.txt"
    sudo sample "$pid" 1 -mayDie -file "$report"
    sed -n '1,160p' "$report"
    kill -9 "$pid"
  fi
) &
watch=$!
wait "$pid"
status=$?
pkill -P "$watch" 2>/dev/null
kill "$watch" 2>/dev/null
wait "$watch" 2>/dev/null
exit "$status"
