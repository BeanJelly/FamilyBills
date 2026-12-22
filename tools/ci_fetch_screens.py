#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把 CI 截图任务发布在 ci-screens 分支上的截图取到本地，方便逐屏查看。

用法（仓库根目录）：python -I -X utf8 tools/ci_fetch_screens.py [输出目录]
输出目录默认 `.ci-screens/<提交号前 7 位>`（已加入 .gitignore）。已有的文件会跳过。
只花 1 次 GitHub API 调用（列文件），其余走 raw 下载，不占匿名额度。"""
import json
import os
import sys
import time
import urllib.parse
import urllib.request

REPO = "BeanJelly/FamilyBills"
BRANCH = "ci-screens"
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
try:
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
except Exception:
    pass


def fetch(url, binary=False):
    request = urllib.request.Request(url, headers={"User-Agent": "curl/8", "Cache-Control": "no-cache"})
    with urllib.request.urlopen(request, timeout=120) as response:
        data = response.read()
    return data if binary else data.decode("utf-8")


def say(text):
    print(text, flush=True)


source = fetch(f"https://raw.githubusercontent.com/{REPO}/{BRANCH}/SOURCE.txt")
commit = next((line.split(":", 1)[1].strip() for line in source.splitlines() if line.startswith("commit:")), "")
say(source.strip())
# tests: 的值不是 success 就提醒（failed / 部分失败 / 缺字段都算）：截图任务不因测试失败标红，
# 光看任务状态发现不了截图不全
tests_value = next((line.split(":", 1)[1].strip() for line in source.splitlines()
                    if line.startswith("tests:")), "")
if tests_value != "success":
    say(f"！！SOURCE.txt 的 tests: 是 {tests_value or '（缺失）'}（不是 success）："
        f"截图可能不全，看下面输出目录里的 ui-test.log 末尾")
out = sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, ".ci-screens", commit[:7])
os.makedirs(out, exist_ok=True)
items = json.loads(fetch(f"https://api.github.com/repos/{REPO}/contents/shots?ref={BRANCH}"))
shots = sorted((item for item in items if item["name"].endswith(".png")), key=lambda item: item["name"])
done = 0
for item in shots:
    # basename 防路径穿越；URL 里带中文文件名要 quote，否则请求 404
    fname = os.path.basename(item["name"])
    path = os.path.join(out, fname)
    if os.path.exists(path) and os.path.getsize(path) > 0:
        continue
    quoted = urllib.parse.quote(fname)
    with open(path, "wb") as handle:
        handle.write(fetch(f"https://raw.githubusercontent.com/{REPO}/{BRANCH}/shots/{quoted}", binary=True))
    done += 1
say(f"截图 {len(shots)} 张，本次下载 {done} 张 → {out}")
log = os.path.join(out, "ui-test.log")
if not os.path.exists(log):
    try:
        with open(log, "w", encoding="utf-8", newline="\n") as handle:
            handle.write(fetch(f"https://raw.githubusercontent.com/{REPO}/{BRANCH}/logs/ui-test.log"))
    except Exception as exc:  # noqa: BLE001
        say(f"（取测试日志失败：{exc}）")
