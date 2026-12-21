#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""从 `xcrun simctl list devices available -j` 的输出里挑一个模拟器，打印它的 UDID。

用法：xcrun simctl list devices available -j | python3 tools/pick_simulator.py [设备名 | --any]
- 指定设备名（默认 iPhone 17）：同名设备有多个系统版本时取版本最高的那个。
- --any：不认名字，在所有可用的 iPhone 里挑「系统版本最高（iOS 26 及以上优先）、不是 SE / mini、型号数字最大」的那台。
  CI 的界面截图任务用这个模式，免得写死一个镜像里可能不存在的机型名。
找不到就报错退出，并列出当前可用的 iPhone。"""
import json
import re
import sys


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


def any_rank(device, version):
    name = device.get("name", "")
    regular = 0 if re.search(r"\b(SE|mini)\b", name, re.I) else 1
    number = re.search(r"iPhone\s+(\d+)", name)
    # 同一代里优先标准款（屏幕尺寸最常见），而不是 Pro Max / Duo 这类特殊机型
    base = 1 if re.fullmatch(r"iPhone\s+\d+", name.strip()) else 0
    return (1 if version[:1] >= (26,) else 0, version, regular, int(number.group(1)) if number else 0, base, name)


def available_iphones(data):
    """[(系统版本, 设备)]：所有可用的 iPhone，按系统版本从高到低"""
    found = []
    for runtime, devices in data.get("devices", {}).items():
        if ".iOS-" not in runtime:
            continue
        for device in devices:
            if usable(device) and "iPhone" in device.get("name", ""):
                found.append((ios_version(runtime), device))
    return sorted(found, key=lambda item: item[0], reverse=True)


mode = sys.argv[1] if len(sys.argv) > 1 else "iPhone 17"
data = json.load(sys.stdin)
iphones = available_iphones(data)
names = sorted({device.get("name", "") for _, device in iphones})

if mode == "--any":
    best = max(iphones, key=lambda item: any_rank(item[1], item[0]), default=None)
else:
    best = next(((version, device) for version, device in iphones if device.get("name") == mode), None)
if best is None:
    sys.exit(f"没有可用的 {mode} 模拟器；可用的 iPhone 有：{names}")
print(best[1]["udid"])
