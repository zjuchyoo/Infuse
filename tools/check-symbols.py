#!/usr/bin/env python3
"""查 App 里用到的系统图标（SF Symbols），在最低支持的系统上有没有。只能在 Mac 上跑（编译检查里跑）。

    python3 tools/check-symbols.py <最低系统版本，比如 16.0>

图标是按名字写的，名字太新编译器不会报错，在旧系统上就是一片空白。
只在新系统上用的（同一行或前两行有 #available，写的版本够新）不算。
"""
import pathlib
import plistlib
import re
import sys

TABLE = "/System/Library/CoreServices/CoreGlyphs.bundle/Contents/Resources/name_availability.plist"


def number(version):
    return tuple(int(part) for part in version.split("."))


lowest = number(sys.argv[1])
with open(TABLE, "rb") as file:
    table = plistlib.load(file)
since = {name: table["year_to_release"][year]["iOS"] for name, year in table["symbols"].items()}

used, bad = {}, []
for path in sorted(pathlib.Path(__file__).resolve().parent.parent.joinpath("App").rglob("*.swift")):
    lines = path.read_text(encoding="utf-8").splitlines()
    for index, line in enumerate(lines):
        if line.lstrip().startswith("//"):
            continue
        for name in re.findall(r'"([a-z0-9]+(?:\.[a-z0-9]+)*)"', line):
            if name not in since:
                continue
            used[name] = since[name]
            near = "\n".join(lines[max(index - 2, 0):index + 1])
            guarded = [number(version) for version in re.findall(r"#available\(iOS ([\d.]+)", near)]
            if number(since[name]) > max([lowest, *guarded]):
                bad.append(f"{path.name}:{index + 1}  {name}（iOS {since[name]} 才有）")

print("、".join(f"{name}（{version}）" for name, version in sorted(used.items())))
if not used:
    sys.exit("一个图标都没找到，检查没起作用")
if bad:
    sys.exit("旧系统上没有的图标：\n" + "\n".join(bad))
print(f"{len(used)} 个图标在 iOS {sys.argv[1]} 上都有")
