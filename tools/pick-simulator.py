# 从 `xcrun simctl list devices available -j` 的输出里挑一台模拟器，打印它的 UDID。
#   python3 tools/pick-simulator.py [iphone|ipad]   （默认 iphone）
# iPhone：系统版本最新的优先，同版本里优先 Pro Max（和你的 iPhone 最像）。
# iPad：系统版本最新的优先，同版本里优先 11 英寸的 iPad Pro（和你的 iPad 最像）。
import json
import re
import sys

kind = (sys.argv[1] if len(sys.argv) > 1 else "iphone").lower()
prefix = "iPad" if kind == "ipad" else "iPhone"
devices = json.load(sys.stdin)["devices"]
best = None
for runtime, items in devices.items():
    match = re.search(r"iOS-(\d+)-(\d+)(?:-(\d+))?$", runtime)
    if not match:
        continue
    version = tuple(int(part) for part in match.groups() if part is not None)
    for device in items:
        name = device["name"]
        if not name.startswith(prefix) or not device.get("isAvailable", True):
            continue
        if prefix == "iPad":
            score = (version, "Pro" in name, "11" in name, name)
        else:
            score = (version, "Pro Max" in name, "Pro" in name, name)
        if best is None or score > best[0]:
            best = (score, device["udid"], name, runtime)

if best is None:
    sys.exit("no available %s simulator" % prefix)
print("picked: %s (%s)" % (best[2], best[3]), file=sys.stderr)
print(best[1])
