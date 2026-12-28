#!/usr/bin/env python3
"""核对编好的主程序用到的系统函数，旧系统上是不是都有：缺一个，App 在那个系统上一打开就闪退。

    python3 tools/check-imports.py <Infuse.app/Infuse> <旧系统的模拟器放系统文件的地方（old-simulator.py root 打印的）>

真机上没法自动测，模拟器里跑的又是另外编的一份，所以拿真正要交付的那份主程序，逐个对照同版本模拟器里的系统库。
"""
import os
import struct
import sys

LOAD, WEAK, REEXPORT, UPWARD = 0xC, 0x80000018, 0x8000001F, 0x80000023


def arm64_slice(data):
    if data[:4] == b"\xca\xfe\xba\xbe":
        for index in range(struct.unpack_from(">I", data, 4)[0]):
            cpu, _, offset, size, _ = struct.unpack_from(">IIIII", data, 8 + index * 20)
            if cpu == 0x0100000C:
                return data[offset:offset + size]
        return None
    return data if data[:4] == b"\xcf\xfa\xed\xfe" and struct.unpack_from("<I", data, 4)[0] == 0x0100000C else None


def commands(data):
    at = 32
    for _ in range(struct.unpack_from("<I", data, 16)[0]):
        kind, size = struct.unpack_from("<II", data, at)
        yield kind, at, size
        at += size


def libraries(data):
    """[(装在哪, 哪种连法)]，按编号顺序"""
    found = []
    for kind, at, size in commands(data):
        if kind in (LOAD, WEAK, REEXPORT, UPWARD):
            start = at + struct.unpack_from("<I", data, at + 8)[0]
            found.append((data[start:at + size].split(b"\0")[0].decode(), kind))
    return found


def imports(data):
    """[(函数名, 第几个库, 弱不弱)]"""
    for kind, at, _ in commands(data):
        if kind != 0x80000034:  # LC_DYLD_CHAINED_FIXUPS
            continue
        base = struct.unpack_from("<I", data, at + 8)[0]
        _, _, table, names, count, layout, _ = struct.unpack_from("<7I", data, base)
        for index in range(count):
            if layout == 1:
                raw = struct.unpack_from("<I", data, base + table + index * 4)[0]
            elif layout == 2:
                raw = struct.unpack_from("<I", data, base + table + index * 8)[0]
            else:
                sys.exit(f"没见过的格式：{layout}")
            start = base + names + (raw >> 9)
            yield data[start:data.index(b"\0", start)].decode(), raw & 0xFF, bool(raw >> 8 & 1)
        return
    sys.exit("主程序里没有要对照的清单")


def number(data, at):
    """不定长的整数：(值, 下一个位置)"""
    value = shift = 0
    while True:
        byte = data[at]
        value |= (byte & 0x7F) << shift
        at, shift = at + 1, shift + 7
        if byte < 0x80:
            return value, at


def exports(data):
    for kind, at, _ in commands(data):
        if kind == 0x80000033:  # LC_DYLD_EXPORTS_TRIE
            start, size = struct.unpack_from("<II", data, at + 8)
        elif kind in (0x22, 0x80000022):  # LC_DYLD_INFO
            start, size = struct.unpack_from("<II", data, at + 40)
        else:
            continue
        if not size:
            continue
        tree, names, todo = data[start:start + size], set(), [(0, b"")]
        while todo:
            node, name = todo.pop()
            length, node = number(tree, node)
            if length:
                names.add(name.decode(errors="replace"))
            node += length
            for _ in range(tree[node]):
                end = tree.index(b"\0", node + 1)
                child, following = number(tree, end + 1)
                todo.append((child, name + tree[node + 1:end]))
                node = following - 1
        return names
    return set()


class System:
    def __init__(self, root):
        self.root = root
        self.known = {}

    def names(self, path):
        """这个库（连同它转手提供的）有哪些函数；没有这个库是 None"""
        if path not in self.known:
            self.known[path] = None
            file = self.root + path
            if os.path.exists(file):
                with open(file, "rb") as opened:
                    data = arm64_slice(opened.read())
                if data:
                    names = exports(data)
                    for other, kind in libraries(data):
                        if kind == REEXPORT:
                            names |= self.names(other) or set()
                    self.known[path] = names
        return self.known[path]


with open(sys.argv[1], "rb") as opened:
    program = arm64_slice(opened.read())
linked = libraries(program)
system = System(sys.argv[2])
missing, skipped, checked = [], [], 0
for path, kind in linked:
    names = system.names(path)
    print(f"  {path}{'（弱）' if kind == WEAK else ''}：{'没有' if names is None else f'{len(names)} 个'}")
    if names is None and kind != WEAK:
        missing.append(f"整个库：{path}")
for name, ordinal, weak in imports(program):
    if not 1 <= ordinal <= len(linked):
        continue
    path, kind = linked[ordinal - 1]
    checked += 1
    if name in (system.names(path) or ()):
        continue
    if weak or kind == WEAK:
        skipped.append(name)
    else:
        missing.append(f"{name}（{path}）")
print(f"对照了 {checked} 个函数")
if skipped:
    print(f"旧系统上没有、程序也知道可能没有的（用之前都先看系统版本）：{len(skipped)} 个\n  " + "\n  ".join(skipped))
if missing:
    sys.exit("旧系统上没有，一打开就会闪退：\n  " + "\n  ".join(missing))
if checked < 500:
    sys.exit("对照的太少，检查没起作用")
print("都有")
