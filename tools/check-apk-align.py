#!/usr/bin/env python3
"""检查安装包里不压缩的文件是不是 4 字节对齐（.so 要 4096），安卓 11 起 resources.arsc 必须不压缩、4 字节对齐。"""
import struct
import sys
import zipfile

path = sys.argv[1]
bad = []
with open(path, "rb") as raw, zipfile.ZipFile(path) as archive:
    for info in archive.infolist():
        if info.compress_type != zipfile.ZIP_STORED:
            if info.filename == "resources.arsc":
                bad.append("resources.arsc 被压缩了")
            continue
        raw.seek(info.header_offset)
        header = raw.read(30)
        name_len, extra_len = struct.unpack("<HH", header[26:30])
        data = info.header_offset + 30 + name_len + extra_len
        need = 4096 if info.filename.endswith(".so") else 4
        if data % need:
            bad.append(f"{info.filename} 偏移 {data} 没对齐 {need}")
if bad:
    print("对齐有问题：")
    print("\n".join(bad))
    sys.exit(1)
print("对齐检查通过")
