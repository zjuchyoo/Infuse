#!/bin/bash
# 重画全部图标方案，成品写到上一级目录。
# 依赖：pip install numpy scipy pillow bpy（bpy 就是 Blender，只有布帘那款要用，约 2 分钟；其余几款每张不到 1 分钟）
# 用法：./make.sh            全部重画
#       ./make.sh ink        只画一款：ink blue teal moonrise curtain
set -e; cd "$(dirname "$0")"; PY=${PY:-python3}; W=${1:-all}; OUT=${OUT:-..}
want(){ [ "$W" = all ] || [ "$W" = "$1" ]; }
want ink  && $PY moon3.py $OUT/moon-ink.png  '{"N":2048,"pal":"ink","bg0":0.54,"phase":116,"tex":0.10,"rimk":1.1}'
want blue && $PY moon3.py $OUT/moon-blue.png '{"N":2048,"pal":"blue","bg0":0.56,"phase":116,"tex":0.10}'
want teal && $PY moon3.py $OUT/moon-teal.png '{"N":2048,"pal":"teal","bg0":0.55,"phase":116,"tex":0.10,"rimk":1.1}'
want moonrise && $PY moonrise.py $OUT/moonrise.png '{"N":2048,"glow":0.22,"glowc":"#C8507A","tex":0.075,"bg":[[0,"#211D47"],[0.45,"#13122E"],[1,"#080816"]],"cols":[["#4A35A0","#251A5E"],["#B23C78","#6F2468"],["#FF8A3A","#E8492C"],["#FFFDF6","#FFE0A6"]]}'
if want curtain; then T=$(mktemp -d); $PY curtain.py $T/curtain "$(cat curtain.json)" >/dev/null; $PY curtain_post.py $T/curtain $OUT/curtain.png; rm -r "$T"; fi
