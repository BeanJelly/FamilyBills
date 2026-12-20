#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""提交信息检查：标题和正文里都不能出现「跳过构建」的标记，除非明确允许。

GitHub 只要看到这些字符串，就不为这次推送触发 push / pull_request 工作流——在正文里解释机制时提到一句也算
（2026-12-21：提交 70a1f89 的正文里解释了自己新加的机制，结果那次构建根本没跑起来，白等了 45 分钟）。

用法（仓库根目录）：
    python -I -X utf8 tools/check_commit_msg.py <提交信息文件>          git commit -F 之前跑
    git log -1 --format=%B HEAD | python -I -X utf8 tools/check_commit_msg.py -     检查最近一次提交
    python -I -X utf8 tools/check_commit_msg.py <文件> --allow-skip    确实要跳过构建时（CI 自己推的版本递增提交）
只依赖标准库。退出码：0 = 没问题；1 = 含跳过标记；2 = 用法或读取失败。"""
import re
import sys

try:
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
except Exception:
    pass

# GitHub 认的五种方括号写法，外加提交信息结尾的 skip-checks: true 尾注
SKIP_PATTERN = re.compile(
    r"\[\s*(?:skip\s+ci|ci\s+skip|no\s+ci|skip\s+actions|actions\s+skip)\s*\]"
    r"|^\s*skip-checks:\s*true\s*$",
    re.IGNORECASE | re.MULTILINE,
)

arguments = [argument for argument in sys.argv[1:] if argument != "--allow-skip"]
allow_skip = "--allow-skip" in sys.argv[1:]
if len(arguments) != 1:
    print(__doc__)
    sys.exit(2)
source = arguments[0]
try:
    if source == "-":
        message = sys.stdin.buffer.read().decode("utf-8", "replace")
    else:
        with open(source, encoding="utf-8") as handle:
            message = handle.read()
except OSError as error:
    print(f"读不到 {source}：{error}")
    sys.exit(2)

hits = [line.strip() for line in message.splitlines() if SKIP_PATTERN.search(line)]
if not hits:
    print("提交信息里没有跳过构建的标记，可以推。")
    sys.exit(0)
for line in hits:
    print(f"含跳过构建的标记：{line}")
if allow_skip:
    print("已加 --allow-skip：这次推送不会触发构建，照常提交。")
    sys.exit(0)
print("GitHub 看到这些标记就不会为这次推送触发构建（正文里提到也算）。")
print("要描述这个机制，写成「跳过构建的标记」之类的说法，不要把标记原样写进提交信息；确实要跳过就加 --allow-skip。")
sys.exit(1)
