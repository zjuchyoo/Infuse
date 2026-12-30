#!/usr/bin/env python3
"""核对安装包（.ipa / .tipa）：包名、版本、最低系统、用到的系统库、巨魔版的权限，有没有混进测试开关。哪里都能跑，不用 Mac。

    python3 tools/check-package.py Nyx-1.5.ipa
"""
import plistlib
import re
import struct
import sys
import zipfile

# 名字 → 从哪个 iOS 开始有。最低系统更低时，硬连这些库的 App 一打开就闪退（要「弱」连才行）
NEWER_LIBRARIES = {
    "SwiftUICore.framework": 18, "Observation": 17, "libswiftSynchronization": 18, "SwiftData.framework": 17,
    "libswift_StringProcessing": 16, "libswift_RegexParser": 16,
}
TEST_ONLY = [b"uiTesting", b"player.probe", b"home.orientLog", b"thumbPick.probe"]


def version(number):
    major, minor, patch = number >> 16, number >> 8 & 0xFF, number & 0xFF
    return f"{major}.{minor}" + (f".{patch}" if patch else "")


def read_binary(data):
    """Mach-O：(最低系统, SDK, [(库, 弱不弱)], 有没有加密, 签名里的权限)"""
    if data[:4] != b"\xcf\xfa\xed\xfe":
        sys.exit("主程序不是 64 位的 Mach-O")
    count = struct.unpack_from("<I", data, 16)[0]
    lowest = sdk = None
    libraries, encrypted, entitlements = [], False, None
    at = 32
    for _ in range(count):
        kind, size = struct.unpack_from("<II", data, at)
        if kind in (0xC, 0x80000018, 0x8000001F, 0x80000023):
            start = at + struct.unpack_from("<I", data, at + 8)[0]
            libraries.append((data[start:at + size].split(b"\0")[0].decode(), kind == 0x80000018))
        elif kind == 0x32:
            _, low, built = struct.unpack_from("<III", data, at + 8)
            lowest, sdk = version(low), version(built)
        elif kind == 0x2C:
            encrypted = struct.unpack_from("<I", data, at + 16)[0] != 0
        elif kind == 0x1D:
            entitlements = read_entitlements(data[struct.unpack_from("<I", data, at + 8)[0]:])
        at += size
    return lowest, sdk, libraries, encrypted, entitlements


def read_entitlements(signature):
    magic, _, count = struct.unpack_from(">III", signature)
    if magic != 0xFADE0CC0:
        return None
    for index in range(count):
        offset = struct.unpack_from(">II", signature, 12 + index * 8)[1]
        magic, length = struct.unpack_from(">II", signature, offset)
        if magic == 0xFADE7171:
            return plistlib.loads(signature[offset + 8:offset + length])
    return {}


path = sys.argv[1]
package = zipfile.ZipFile(path)
names = package.namelist()
info_path = next(name for name in names if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", name))
folder = info_path.rsplit("/", 1)[0] + "/"
info = plistlib.loads(package.read(info_path))
binary = package.read(folder + info["CFBundleExecutable"])
lowest, sdk, libraries, encrypted, entitlements = read_binary(binary)
is_trollstore = info.get("NyxEdition") == "TrollStore"
problems = []


def check(fine, problem):
    if not fine:
        problems.append(problem)


print(f"文件：{path}，压缩后 {sum(item.compress_size for item in package.infolist())} 字节，{len(names)} 项")
for key in ("CFBundleDisplayName", "CFBundleIdentifier", "CFBundleShortVersionString", "CFBundleVersion", "NyxEdition",
            "MinimumOSVersion", "UIDeviceFamily", "UIBackgroundModes", "UIFileSharingEnabled", "NSPhotoLibraryUsageDescription"):
    print(f"  {key} = {info.get(key)}")
print(f"  主程序：最低 iOS {lowest}，用 iOS {sdk} 的开发包编的")
print(f"  App 里带的库：{[name[len(folder):] for name in names if name.startswith(folder + 'Frameworks/') and not name.endswith('/')] or '没有'}")
print("  用到的系统库：" + "、".join(re.sub(r"^.*/", "", name) + ("（弱）" if weak else "") for name, weak in libraries))
print(f"  签名里的权限：{'没签名' if entitlements is None else entitlements}")

check(info["CFBundleIdentifier"] == "dev.local.infuse", "包名变了，覆盖安装会丢观看进度")
check(info["CFBundleDisplayName"] == "Nyx", "桌面名字不是 Nyx")
check(info["MinimumOSVersion"] == lowest, "Info.plist 和主程序写的最低系统不一样")
check(sorted(info["UIDeviceFamily"]) == [1, 2], "不是 iPhone 和 iPad 通用")
check("audio" in info.get("UIBackgroundModes", []), "没有后台播放，小窗会停")
check(not encrypted, "主程序是加密的")
for name, weak in libraries:
    for newer, since in NEWER_LIBRARIES.items():
        if newer in name and not weak:
            check(since <= int(lowest.split(".")[0]), f"硬连了 iOS {since} 才有的 {newer}，iOS {lowest} 上一打开就闪退")
for word in TEST_ONLY:
    check(word not in binary, f"混进了测试专用的「{word.decode()}」")
# 签名里的权限清单开头固定有一行苹果的格式说明，不是 App 要访问的网址
urls = {url for url in re.findall(rb"https?://[\w./-]+", binary) if not url.endswith(b"www.apple.com/DTDs/PropertyList-1.0.dtd")}
check(not urls, f"有网址：{urls}")
if is_trollstore:
    check(path.endswith(".tipa"), "巨魔版的后缀应该是 .tipa")
    check(bool(entitlements), "巨魔版没写明权限：巨魔会自己补一份带 get-task-allow 的，要求打开开发者模式")
    check(not (entitlements or {}).get("get-task-allow"), "带了 get-task-allow，会要求打开开发者模式")
    check(not any(name.endswith("embedded.mobileprovision") for name in names), "带了描述文件")
if problems:
    sys.exit("有问题：\n" + "\n".join(f"  {problem}" for problem in problems))
print("核对过了，没有问题")
