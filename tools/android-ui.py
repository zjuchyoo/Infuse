#!/usr/bin/env python3
"""安卓模拟器冒烟测试的小工具：从 uiautomator 的界面结构里按编号（Compose 的 testTag）或文字找控件，打印它的中心坐标。

用法：
  android-ui.py find <界面结构.xml> <编号或文字> [--text]
找不到时退出码 1。
"""
import re
import sys
import xml.etree.ElementTree as ET


def main() -> int:
    if len(sys.argv) < 4 or sys.argv[1] != "find":
        print(__doc__)
        return 2
    path, key = sys.argv[2], sys.argv[3]
    by_text = "--text" in sys.argv[4:]
    prefix = "--prefix" in sys.argv[4:]
    try:
        root = ET.parse(path).getroot()
    except Exception as error:  # noqa: BLE001
        print(f"读不了界面结构：{error}", file=sys.stderr)
        return 1
    for node in root.iter("node"):
        value = node.get("text" if by_text else "resource-id", "")
        desc = node.get("content-desc", "")
        hit = (value.startswith(key) if prefix else value == key) or (by_text and desc == key)
        if not hit:
            continue
        match = re.match(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]", node.get("bounds", ""))
        if not match:
            continue
        x1, y1, x2, y2 = map(int, match.groups())
        print(f"{(x1 + x2) // 2} {(y1 + y2) // 2} {x1} {y1} {x2} {y2}")
        return 0
    return 1


if __name__ == "__main__":
    sys.exit(main())
