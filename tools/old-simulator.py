#!/usr/bin/env python3
"""备一台旧系统的模拟器，把它的 UDID 打印出来（界面测试填了 os 时用，见 ui-tests.yml）。

    python3 tools/old-simulator.py <iphone|ipad> <系统版本，比如 16.1>
    python3 tools/old-simulator.py root <系统版本>    只装系统、不建设备，打印系统文件放在哪（给 check-imports.py 用）

云端 Mac 只自带最新的几个系统，旧的要现下载（16.1 有 6.3 GB）。苹果的下载清单里写着 iOS 15 到 16.4 都还能配 macOS 26、Xcode 26 用。
iPad 用 11 英寸 iPad Pro 第 4 代（2022 年那款，用户的就是它），iPhone 用 iOS 16 时最大的 14 Pro Max。
"""
import json
import subprocess
import sys
import time

DEVICES = {
    "ipad": ("iPad Pro", "11", "4th generation"),
    "iphone": ("iPhone 14 Pro Max",),
}


def say(text):
    print(f"{time.strftime('%T')} {text}", file=sys.stderr, flush=True)


def simctl(*arguments):
    done = subprocess.run(["xcrun", "simctl", *arguments], capture_output=True, text=True)
    if done.returncode != 0:
        sys.exit(f"simctl {' '.join(arguments)} 失败：{done.stderr.strip()}")
    return done.stdout


def find_runtime(version):
    for item in json.loads(simctl("list", "runtimes", "-j"))["runtimes"]:
        if ".iOS-" in item["identifier"] and item.get("isAvailable") and f"{item['version']}.".startswith(f"{version}."):
            return item
    return None


def download(version):
    for attempt in (1, 2, 3):
        say(f"下载 iOS {version} 的模拟器（第 {attempt} 次）")
        done = subprocess.run(
            ["xcodebuild", "-downloadPlatform", "iOS", "-buildVersion", version],
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
        )
        # 进度一行行刷出来有几百行，只留最后几行
        for line in done.stdout.replace("\r", "\n").strip().splitlines()[-6:]:
            say(f"  {line}")
        if done.returncode == 0:
            break
        time.sleep(20)
    # 下载完系统还要验一遍、挂上才能用
    for _ in range(60):
        runtime = find_runtime(version)
        if runtime:
            return runtime
        time.sleep(5)
    say(simctl("runtime", "list"))
    sys.exit(f"iOS {version} 的模拟器没装上")


def build_cache():
    """把系统缓存建好。

    刚装上的旧系统没有它，每个程序启动都要从安装盘里一个个打开几百个系统文件，云端 Mac 上十几分钟都起不来，
    测试工具就报「The test runner hung before establishing connection」，看着像 App 或测试有毛病，其实不是。
    """
    say("建系统缓存（没有它，模拟器里的程序十几分钟都起不来）")
    began = time.time()
    done = subprocess.run(
        ["xcrun", "simctl", "runtime", "dyld_shared_cache", "update", "--all"],
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
    )
    for line in done.stdout.strip().splitlines()[-6:]:
        say(f"  {line}")
    if done.returncode != 0:
        sys.exit("系统缓存没建成")
    say(f"建好了，用了 {time.time() - began:.0f} 秒")


kind, version = sys.argv[1].lower(), sys.argv[2]
runtime = find_runtime(version) or download(version)
say(f"系统：{runtime['name']}（{runtime['buildversion']}）")
if kind == "root":
    print(runtime["runtimeRoot"])
    sys.exit()
build_cache()

types = json.loads(simctl("list", "devicetypes", "-j"))["devicetypes"]
fitting = [item for item in types if all(word in item["name"] for word in DEVICES[kind])]
if not fitting:
    sys.exit(f"没有这种模拟器：{DEVICES[kind]}。有的：{', '.join(item['name'] for item in types)}")
# 同一款有大内存和小内存两种，名字短的是普通的那种
device = min(fitting, key=lambda item: len(item["name"]))
udid = simctl("create", f"Nyx {device['name']}", device["identifier"], runtime["identifier"]).strip()
say(f"设备：{device['name']}（{udid}）")
print(udid)
