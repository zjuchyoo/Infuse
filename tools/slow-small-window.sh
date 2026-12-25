#!/bin/bash
# 试验用（2026-12-25）：给指定的几个工程临时加几行，让 Nyx 在小窗刚要开时卡住几秒，
# 看系统等到几秒就不等了、自己把小窗关掉、停下视频。只在云端那台机器上改，不进正式代码。
# 用法：tools/slow-small-window.sh <工程文件夹> …
set -euo pipefail
for folder in "$@"; do
  python3 - "$folder/App/Player/PlayerViewController.swift" <<'PY'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
start = "    private func pipWillStart() {\n"
assert text.count(start) == 1, f"{path} 里没找到小窗要开的地方"
extra = """        // 试验：马上卡住几秒；或者过 0.3 秒（小窗正在变出来）再卡住几秒
        let freezeNow = UserDefaults.standard.double(forKey: "uiTestingFreezeNow")
        if freezeNow > 0 { Thread.sleep(forTimeInterval: freezeNow) }
        let freezeLater = UserDefaults.standard.double(forKey: "uiTestingFreezeLater")
        if freezeLater > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { Thread.sleep(forTimeInterval: freezeLater) }
        }
"""
open(path, "w", encoding="utf-8").write(text.replace(start, start + extra))
print(f"{path}：加好了")
PY
done
