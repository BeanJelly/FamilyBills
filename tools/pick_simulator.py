#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""从 `xcrun simctl list devices available -j` 的输出里挑一个模拟器，打印它的 UDID。

用法：xcrun simctl list devices available -j | python3 tools/pick_simulator.py [设备名 | --any] [--min-ios=N]
- 指定设备名（默认 iPhone 17）：同名设备有多个系统版本时取版本最高的那个。
- --any：不认名字，在所有可用的 iPhone 里挑「系统版本最高（iOS 26 及以上优先）、不是 SE / mini、
  型号数字最大」的那台。CI 用这个模式，免得写死一个镜像里可能不存在的机型名。
- --min-ios=N：只要 iOS >= N 的设备（build-ipa.yml 传 --min-ios=26，xcode 27 镜像里配 iOS 26 runtime）；
  没有满足的设备就报错退出，避免挑到旧 runtime 上跑不了部署目标 26 的 App。
- 状态是 Booted 的设备优先（CI 里可能已经 boot 过一台）；deviceTypeIdentifier 不是 iPhone 机型
  的设备（同名 iPad 等）跳过。
找不到就报错退出，并列出当前可用的 iPhone。"""
import json
import re
import sys

try:
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    sys.stderr.reconfigure(encoding="utf-8", errors="replace")
except Exception:  # noqa: BLE001
    pass


def ios_version(runtime: str):
    """com.apple.CoreSimulator.SimRuntime.iOS-18-2 → (18, 2)：按数字比较，别按字符串比（'9' > '18' 的坑）"""
    tail = runtime.rsplit("iOS-", 1)[-1]
    try:
        return tuple(int(p) for p in tail.replace(".", "-").split("-"))
    except ValueError:
        return ()


def usable(device) -> bool:
    """availabilityError 非空（runtime profile 缺失等）的设备不可用，即使 isAvailable 为真也不挑"""
    return bool(device.get("isAvailable")) and not device.get("availabilityError")


def is_phone_type(device) -> bool:
    """deviceTypeIdentifier 是 iPhone 机型（com.apple.CoreSimulator.SimDeviceType.iPhone-…）；
    identifier 缺失时按名字兜底。"""
    identifier = device.get("deviceTypeIdentifier", "")
    if identifier:
        return ".SimDeviceType.iPhone-" in identifier
    return "iPhone" in device.get("name", "")


def any_rank(device, version):
    name = device.get("name", "")
    regular = 0 if re.search(r"\b(SE|mini)\b", name, re.I) else 1
    number = re.search(r"iPhone\s+(\d+)", name)
    # 同一代里优先标准款（屏幕尺寸最常见），而不是 Pro Max / Duo 这类特殊机型
    base = 1 if re.fullmatch(r"iPhone\s+\d+", name.strip()) else 0
    booted = 1 if device.get("state") == "Booted" else 0
    return (booted, 1 if version[:1] >= (26,) else 0, version, regular,
            int(number.group(1)) if number else 0, base, name)


def available_iphones(data, min_ios):
    """[(系统版本, 设备)]：所有可用的 iPhone，按系统版本从高到低；min_ios 非空时只留 >= 它的"""
    found = []
    for runtime, devices in data.get("devices", {}).items():
        if ".iOS-" not in runtime:
            continue
        version = ios_version(runtime)
        if min_ios is not None and (not version or version < (min_ios,)):
            continue
        for device in devices:
            if usable(device) and is_phone_type(device):
                found.append((version, device))
    return sorted(found, key=lambda item: item[0], reverse=True)


def parse_args(argv):
    mode, min_ios = None, None
    i = 0
    while i < len(argv):
        arg = argv[i]
        if arg == "--any":
            mode = "--any"
        elif arg.startswith("--min-ios="):
            min_ios = int(arg.split("=", 1)[1])
        elif arg == "--min-ios":
            i += 1
            min_ios = int(argv[i])
        elif mode is None:
            mode = arg
        i += 1
    return (mode if mode is not None else "iPhone 17"), min_ios


mode, min_ios = parse_args(sys.argv[1:])
data = json.load(sys.stdin)
iphones = available_iphones(data, min_ios)
names = sorted({device.get("name", "") for _, device in iphones})

if mode == "--any":
    best = max(iphones, key=lambda item: any_rank(item[1], item[0]), default=None)
else:
    # 同名设备取系统版本最高的；已 Booted 的那台优先（排序列表里同名靠前）
    same_name = [(version, device) for version, device in iphones if device.get("name") == mode]
    same_name.sort(key=lambda item: any_rank(item[1], item[0]), reverse=True)
    best = same_name[0] if same_name else None
if best is None:
    suffix = f"（iOS >= {min_ios}）" if min_ios is not None else ""
    sys.exit(f"没有可用的 {mode}{suffix} 模拟器；可用的 iPhone 有：{names}")
print(best[1]["udid"])
