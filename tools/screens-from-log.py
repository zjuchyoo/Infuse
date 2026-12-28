#!/usr/bin/env python3
"""把界面测试打进日志的截图（「截图数据 名字 序号 内容」）还原成图片。

    python3 tools/screens-from-log.py <日志文件> <输出文件夹>
"""
import base64
import collections
import pathlib
import re
import sys

parts = collections.defaultdict(dict)
for line in pathlib.Path(sys.argv[1]).read_text(errors="replace").splitlines():
    match = re.search(r"截图数据 (.+) (\d+) ([A-Za-z0-9+/=]+)\s*$", line)
    if match:
        parts[match[1]][int(match[2])] = match[3]
out = pathlib.Path(sys.argv[2])
out.mkdir(parents=True, exist_ok=True)
for name, pieces in parts.items():
    data = base64.b64decode("".join(pieces[n] for n in sorted(pieces)))
    path = out / (re.sub(r"[^\w\-（）]+", "_", name) + ".jpg")
    path.write_bytes(data)
    print(path, len(data))
