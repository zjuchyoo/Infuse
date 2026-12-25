"""把界面测试日志里压缩过的系统日志（tools/busy-and-watch.sh 打的）还原出来。
用法：python3 -I tools/system-log-from-log.py <下载的日志> <存到哪>"""
import base64
import gzip
import re
import sys

parts = []
for line in open(sys.argv[1], encoding="utf-8", errors="replace"):
    found = re.search(r"系统日志 ([A-Za-z0-9+/=]{4,})\s*$", line)
    if found:
        parts.append(found.group(1))
if not parts:
    sys.exit("没找到系统日志")
data = gzip.decompress(base64.b64decode("".join(parts)))
open(sys.argv[2], "wb").write(data)
print(f"{len(parts)} 段 → {len(data) >> 10} KB，{data.count(10)} 行")
