# -*- coding: utf-8 -*-
"""核对 GitHub Release：读取 latest 的元数据，下载 FamilyBills.ipa 并检查包内容。"""
import io
import json
import plistlib
import struct
import sys
import urllib.request
import zipfile

REPO = "BeanJelly/FamilyBills"


def fetch(url, binary=False):
    req = urllib.request.Request(url, headers={"User-Agent": "curl/8"})
    with urllib.request.urlopen(req, timeout=120) as resp:
        data = resp.read()
        return data if binary else data.decode("utf-8")


def out(text):
    sys.stdout.buffer.write((text + "\n").encode("utf-8"))


try:
    rel = json.loads(fetch(f"https://api.github.com/repos/{REPO}/releases/latest"))
except Exception as exc:  # noqa: BLE001
    out(f"读取 latest Release 失败：{exc}")
    sys.exit(1)

out(f"Release：tag={rel.get('tag_name')} | title={rel.get('name')} | draft={rel.get('draft')} | prerelease={rel.get('prerelease')}")
out(f"  target_commitish={rel.get('target_commitish')} | published={rel.get('published_at')} | html={rel.get('html_url')}")
for asset in rel.get("assets") or []:
    out(f"  附件：{asset['name']} | {asset['size']} bytes | 下载 {asset['download_count']} 次 | {asset['browser_download_url']}")
if not rel.get("assets"):
    out("  （没有附件）")
    sys.exit(1)
out("  说明：" + (rel.get("body") or "").replace("\n", " / ")[:400])

# 固定下载地址（不带 api 域名，模拟手机浏览器直接下）
fixed = f"https://github.com/{REPO}/releases/latest/download/FamilyBills.ipa"
try:
    blob = fetch(fixed, binary=True)
    out(f"固定地址下载成功：{len(blob)} bytes")
except Exception as exc:  # noqa: BLE001
    out(f"固定地址下载失败：{exc}")
    blob = fetch(rel["assets"][0]["browser_download_url"], binary=True)
    out(f"改用附件地址下载：{len(blob)} bytes")

with zipfile.ZipFile(io.BytesIO(blob)) as zf:
    names = zf.namelist()
    out(f"ipa 内 {len(names)} 个文件；顶层：{sorted({n.split('/')[0] for n in names})}")
    app = next(n for n in names if n.startswith("Payload/") and n.endswith(".app/Info.plist"))
    info = plistlib.loads(zf.read(app))
    for key in ("CFBundleIdentifier", "CFBundleDisplayName", "CFBundleShortVersionString", "CFBundleVersion",
                "MinimumOSVersion", "DTPlatformName", "DTSDKName", "DTXcode", "DTXcodeBuild", "UIDeviceFamily",
                "CFBundleSupportedPlatforms", "CFBundleExecutable"):
        if key in info:
            out(f"  {key} = {info[key]!r}")
    out(f"  UILaunchScreen 存在 = {'UILaunchScreen' in info} | UIApplicationSceneManifest 存在 = {'UIApplicationSceneManifest' in info}")
    out(f"  UISupportedInterfaceOrientations = {info.get('UISupportedInterfaceOrientations')}")
    out(f"  NSAppTransportSecurity = {info.get('NSAppTransportSecurity')}")
    exe = f"Payload/{info['CFBundleExecutable']}.app/{info['CFBundleExecutable']}"
    exe_size = zf.getinfo(exe).file_size
    head = zf.read(exe)[: 32]
    magic = head[:4]
    fat = magic == b"\xCA\xFE\xBA\xBE"
    if fat:
        # Fat（通用）二进制是大端（0xCAFEBABE 按大端读）：magic + nfat_arch 各 4 字节，
        # 第一个 arch 条目从偏移 8 开始（cputype 8:12、cpusubtype 12:16）
        cputype = struct.unpack(">I", head[8:12])[0]
        cpusubtype = struct.unpack(">I", head[12:16])[0]
    else:
        cputype = struct.unpack("<I", head[4:8])[0]
        cpusubtype = struct.unpack("<I", head[8:12])[0]
    arch = {0x0100000C: "arm64", 0x01000007: "x86_64", 0x0200000C: "arm64_32"}.get(cputype, hex(cputype))
    out(f"  可执行文件：{exe} | 架构 {arch}（fat={fat}）| {exe_size} bytes")
    # 真机签名目录与开发期塞进去的描述文件要分开看：CI 是 ad-hoc 签名（带 HealthKit entitlement 打包），
    # _CodeSignature 应为 True；embedded.mobileprovision 是开发期描述文件，正式包应为 False
    codesig = any("_CodeSignature/" in n for n in names)
    provision = any(n.endswith("embedded.mobileprovision") for n in names)
    out(f"  含 _CodeSignature = {codesig}（ad-hoc 签名应为 True）| "
        f"含 embedded.mobileprovision = {provision}（应为 False）")
bundles = sorted({n.split('.bundle/')[0].split('.appex/')[0].split('/')[-1] for n in names if n.endswith(('.bundle/', '.appex/', '.framework/'))})
out(f"  内含 bundle / framework：{bundles if bundles else '无'}")
# .app 顶层条目：Info.plist / 可执行文件这些恰好 3 段（>3 会把整个顶层漏掉，只剩二级目录）
assets = sorted({n.split('/')[2] for n in names
                 if n.startswith('Payload/FamilyBills.app/') and len(n.split('/')) >= 3})
out(f"  .app 内顶层条目：{assets}")
