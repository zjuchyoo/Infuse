#!/usr/bin/env python3
"""界面测试时不录屏。用法：no-screen-recording.py <Infuse.xcodeproj>（xcodegen generate 之后跑）

Xcode 15 起默认把每个测试从头录到尾。云端 Mac 没有编码芯片，光录屏就占掉将近两个核（2026-12-22 抓到 VTEncoderXPCService 174%），
长按菜单这种带模糊、动画的画面一多，整个模拟器会卡住几分钟，测试跟着失败。测试自己存的截图不受影响。
"""
import pathlib
import re
import sys

SETTINGS = {"systemAttachmentLifetime": "keepNever", "preferredScreenCaptureFormat": "screenshots"}


def patch(match: re.Match) -> str:
    tag = match.group(0)
    for name, value in SETTINGS.items():
        tag = re.sub(rf'\s+{name}\s*=\s*"[^"]*"', "", tag)
        tag = f'{tag[:-1].rstrip()}\n      {name} = "{value}">'
    return tag


changed = 0
for path in pathlib.Path(sys.argv[1]).rglob("*.xcscheme"):
    text = path.read_text(encoding="utf-8")
    text, count = re.subn(r"<TestAction\b[^>]*>", patch, text)
    path.write_text(text, encoding="utf-8")
    changed += count
    print(f"不录屏：{path}（改了 {count} 处）")
if changed == 0:
    sys.exit("没找到测试方案，录屏没关掉")
