#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""从 `xcrun simctl list devices available -j` 的输出里挑一个模拟器，打印它的 UDID。

用法：xcrun simctl list devices available -j | python3 tools/pick_simulator.py [设备名，默认 iPhone 17]
同名设备有多个系统版本时取版本最高的那个；找不到就报错退出。
"""
import json
import sys


def ios_version(runtime: str):
    """com.apple.CoreSimulator.SimRuntime.iOS-18-2 → (18, 2)：按数字比较，别按字符串比（'9' > '18' 的坑）"""
    tail = runtime.rsplit("iOS-", 1)[-1]
    try:
        return tuple(int(p) for p in tail.replace(".", "-").split("-"))
    except ValueError:
        return ()


wanted = sys.argv[1] if len(sys.argv) > 1 else "iPhone 17"
data = json.load(sys.stdin)
best = None
for runtime, devices in data.get("devices", {}).items():
    if ".iOS-" not in runtime:
        continue
    version = ios_version(runtime)
    for device in devices:
        # availabilityError 非空（runtime profile 缺失等）的设备不可用，即使 isAvailable 为真也不挑
        if device.get("isAvailable") and not device.get("availabilityError") and device.get("name") == wanted:
            if best is None or version > best[0]:
                best = (version, device["udid"])
if best is None:
    names = sorted({device.get("name", "") for devices in data.get("devices", {}).values() for device in devices
                    if device.get("isAvailable") and not device.get("availabilityError")
                    and "iPhone" in device.get("name", "")})
    sys.exit(f"没有可用的 {wanted} 模拟器；可用的 iPhone 有：{names}")
print(best[1])
