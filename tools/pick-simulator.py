# 从 `xcrun simctl list devices available -j` 的输出里挑一台 iPhone 模拟器：
# 系统版本最新的优先，同版本里优先 Pro Max（和你的 iPhone 最像）。打印它的 UDID。
# 第一个参数可以是 iPad（1.3：iPhone 模拟器不支持画中画，测画中画用 iPad 模拟器），默认 iPhone。
import json
import re
import sys

family = sys.argv[1] if len(sys.argv) > 1 else "iPhone"
devices = json.load(sys.stdin)["devices"]
best = None
for runtime, items in devices.items():
    match = re.search(r"iOS-(\d+)-(\d+)(?:-(\d+))?$", runtime)
    if not match:
        continue
    version = tuple(int(part) for part in match.groups() if part is not None)
    for device in items:
        name = device["name"]
        if not name.startswith(family) or not device.get("isAvailable", True):
            continue
        score = (version, "Pro Max" in name, "Pro" in name, "11-inch" in name, name)
        if best is None or score > best[0]:
            best = (score, device["udid"], name, runtime)

if best is None:
    sys.exit("no available %s simulator" % family)
print("picked: %s (%s)" % (best[2], best[3]), file=sys.stderr)
print(best[1])
