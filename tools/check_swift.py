#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
FamilyBills（小家账本 iOS）Swift 源码自检 —— 开发机上没有 Xcode，用它做最低限度的机器检查。

检查项：
  1. 括号配对（忽略字符串与注释；支持 Swift 字符串插值 \\(...) 与多行字符串）
  1b. 单行字符串字面量（含其 \\(…) 插值）不能跨行 —— Swift 在解析阶段直接中断，后面的检查全白做
  2. 禁用 / 劝阻写法（WKWebView、try!、as!、TODO、fatalError、Timer、DispatchQueue.main、
     Task.detached、actor、@unchecked Sendable、伪玻璃 Material、iOS 27 起弃用的 MagnificationGesture 等）；
     Chart 内容闭包里不许有 if / switch（iOS 27 SDK + 部署目标 26 有崩溃风险）
  3. 契约符号：docs/01*.md、02-DESIGN-SYSTEM.md 约定的类型与成员是否已声明

用法（在仓库根目录）：
  python -I tools/check_swift.py                 # 全量检查
  python -I tools/check_swift.py --only Ledger   # 只检查路径包含 "Ledger" 的文件（禁用写法 + 括号）
  python -I tools/check_swift.py --strict        # 缺失契约符号也算错误（最终验收用）

退出码：有 ERROR → 1，否则 0。
"""
from __future__ import annotations

import argparse
import os
import plistlib
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(ROOT, "FamilyBills")
SCAN_DIRS = ("FamilyBills", "FamilyBillsTests", "FamilyBillsUITests")

# ---------------------------------------------------------------------------
# 1. 去掉字符串内容与注释（保留换行，便于报行号）
# ---------------------------------------------------------------------------


def _string_open(src: str, i: int) -> tuple[str, int, int] | None:
    """识别普通或扩展字符串起始定界符（" / \"\"\" / #" / #\"\"\" …），返回 (引号串, hash 数量, 总长度)。"""
    n = len(src)
    j = i
    while j < n and src[j] == "#":
        j += 1
    hashes = j - i
    if j >= n or src[j] != '"':
        return None
    if src.startswith('"""', j):
        return '"""', hashes, hashes + 3
    return '"', hashes, hashes + 1


def blank_code(src: str) -> str:
    out = []
    i, n = 0, len(src)
    in_string = None          # None / ('"' | '"""', hashes)
    saved_strings = []        # 进入插值前的字符串定界符栈
    interp = []               # 进入插值时的括号深度栈
    depth = 0
    escaped = False
    while i < n:
        c = src[i]
        if in_string is None:
            if src.startswith("//", i):
                j = src.find("\n", i)
                j = n if j < 0 else j
                out.append(" " * (j - i))
                i = j
                continue
            if src.startswith("/*", i):
                cd = 1
                j = i + 2
                while j < n and cd > 0:
                    if src.startswith("/*", j):
                        cd += 1
                        j += 2
                    elif src.startswith("*/", j):
                        cd -= 1
                        j += 2
                    else:
                        out.append("\n" if src[j] == "\n" else " ")
                        j += 1
                out.append(" " * 2)
                i = j
                continue
            # 字符串整体替换成空字面量 `""`：调用点检查需要知道「这里有一个字符串实参」
            opened = _string_open(src, i)
            if opened is not None:
                quote, hashes, span = opened
                in_string = (quote, hashes)
                out.append('""')
                i += span
                continue
            if c in "([{":
                depth += 1
            elif c in ")]}":
                depth -= 1
                if c == ")" and interp and depth == interp[-1]:
                    # 字符串插值 \( … ) 结束，回到字符串内部
                    interp.pop()
                    in_string = saved_strings.pop()
                    out.append(" ")
                    i += 1
                    continue
            out.append(c)
            i += 1
            continue
        # —— 字符串内 ——
        quote, hashes = in_string
        if escaped:
            escaped = False
            out.append("\n" if c == "\n" else " ")
            i += 1
            continue
        esc_prefix = "\\" + ("#" * hashes)
        if src.startswith(esc_prefix, i):
            after = i + len(esc_prefix)
            if after < n and src[after] == "(":
                # 进入插值：把这个 "(" 计入深度，遇到配对的 ")" 时回到字符串
                saved_strings.append(in_string)
                interp.append(depth)
                depth += 1
                in_string = None
                out.append(" " * (len(esc_prefix) + 1))
                i = after + 1
                continue
            escaped = True
            out.append(" " * len(esc_prefix))
            i = after
            continue
        closing = quote + ("#" * hashes)
        if src.startswith(closing, i):
            in_string = None
            out.append(" " * len(closing))
            i += len(closing)
            continue
        out.append("\n" if c == "\n" else " ")
        i += 1
    return "".join(out)


PAIRS = {")": "(", "]": "[", "}": "{"}


def check_brackets(rel: str, code: str) -> list[str]:
    errors = []
    stack = []
    line = 1
    for ch in code:
        if ch == "\n":
            line += 1
        elif ch in "([{":
            stack.append((ch, line))
        elif ch in ")]}":
            if not stack:
                errors.append(f"{rel}:{line}: 多余的 '{ch}'")
            else:
                open_ch, open_line = stack.pop()
                if open_ch != PAIRS[ch]:
                    errors.append(
                        f"{rel}:{line}: 括号不匹配 '{ch}'（第 {open_line} 行的 '{open_ch}' 未闭合）"
                    )
    for open_ch, open_line in stack:
        errors.append(f"{rel}:{open_line}: '{open_ch}' 没有闭合")
    return errors


def check_string_literal_newlines(rel: str, src: str) -> list[str]:
    """普通单行字符串字面量（"…"）不能包含原始换行符 —— 含它的 \\(… ) 插值内部：
    SwiftDriver 在解析阶段直接报 Unterminated string literal / Cannot find ')' to match '('，
    后面的类型检查全部中断（2026-12-13 云端编译 ReceivablesView 就栽在这）。
    多行字符串 \"\"\"…\"\"\" 里随便换行；注释里的引号不算字符串。"""
    errors: list[str] = []
    reported: set[int] = set()

    def report(start_line: int) -> None:
        if start_line in reported:
            return
        reported.add(start_line)
        errors.append(
            f"{rel}:{start_line}: [ERROR] 单行字符串字面量（含插值）不能跨行：Swift 解析阶段直接报错"
            f"（把表达式拆成 let 局部变量，或改用三引号多行字符串）"
        )

    i, n = 0, len(src)
    line = 1
    in_string = None          # None（代码）/ '"' / '"""'
    saved_strings = []        # 每进入一层插值，记录所在字符串的定界符
    lit_starts = []           # 与 saved_strings 平行：所在字面量的起始行
    interp = []               # 每层插值进入时的括号深度
    depth = 0
    escaped = False
    lit_start = 0             # 当前所在字面量的起始行
    while i < n:
        c = src[i]
        if in_string is None:
            if src.startswith("//", i):
                j = src.find("\n", i)
                j = n if j < 0 else j
                line += src.count("\n", i, j)
                i = j
                continue
            if src.startswith("/*", i):
                cd, j = 1, i + 2
                while j < n and cd > 0:
                    if src.startswith("/*", j):
                        cd += 1
                        j += 2
                    elif src.startswith("*/", j):
                        cd -= 1
                        j += 2
                    else:
                        if src[j] == "\n":
                            line += 1
                        j += 1
                i = j
                continue
            opened = _string_open(src, i)
            if opened is not None:
                quote, hashes, span = opened
                in_string = (quote, hashes)
                lit_start = line
                i += span
                continue
            if c in "([{":
                depth += 1
            elif c in ")]}":
                depth -= 1
                if c == ")" and interp and depth == interp[-1]:
                    # 字符串插值 \( … ) 结束，回到字符串内部
                    interp.pop()
                    in_string = saved_strings.pop()
                    lit_start = lit_starts.pop()
                    i += 1
                    continue
            if c == "\n":
                # 在某个单行字面量的插值内部遇到换行：这个字面量要跨行了
                if interp and saved_strings[-1][0] == '"':
                    report(lit_starts[-1])
                line += 1
            i += 1
            continue
        # —— 字符串内 ——
        quote, hashes = in_string
        if escaped:
            escaped = False
            if c == "\n":
                # \ 后面跟真实换行：单行字符串里没有这种合法转义，同样算跨行
                # （多行字符串里 \ 结尾是合法的续行，不报）
                if quote == '"':
                    report(lit_start)
                line += 1
            i += 1
            continue
        esc_prefix = "\\" + ("#" * hashes)
        if src.startswith(esc_prefix, i):
            after = i + len(esc_prefix)
            if after < n and src[after] == "(":
                saved_strings.append(in_string)
                lit_starts.append(lit_start)
                interp.append(depth)
                depth += 1
                in_string = None
                i = after + 1
                continue
            escaped = True
            i = after
            continue
        closing = quote + ("#" * hashes)
        if src.startswith(closing, i):
            in_string = None
            i += len(closing)
            continue
        if c == "\n":
            if quote == '"':
                report(lit_start)
            line += 1
            i += 1
            continue
        i += 1
    return errors


# ---------------------------------------------------------------------------
# 2. 禁用 / 劝阻写法
# ---------------------------------------------------------------------------

FORBIDDEN = [
    (r"WKWebView|SFSafariViewController|import\s+WebKit", "禁止网页套壳"),
    (r"\btry\s*!|\bas\s*!", "禁止 try! / as!"),
    (r"\b(TODO|FIXME|XXX)\b", "不允许遗留 TODO / FIXME"),
    (r"\bfatalError\s*\(", "禁止 fatalError"),
    (r"\bTimer\b|DispatchQueue\.main|\.asyncAfter\b", "定时任务请用 Task.sleep 循环 / .task"),
    (r"Task\.detached|@unchecked\s+Sendable|\bactor\s+[A-Z]", "禁止 Task.detached / @unchecked Sendable / actor"),
    (r"\basync\s+let\b|\bwith(Throwing|Discarding)?TaskGroup\b",
     "不要用 async let / 任务组：子任务是 @Sendable 非隔离闭包，捕获不了 MainActor 隔离的 app / model；并发请求用 Task { }.value"),
    (r"assumeIsolated|nonisolated\s*\(\s*unsafe\s*\)|@preconcurrency\s+import", "不要用 assumeIsolated / nonisolated(unsafe) / @preconcurrency import"),
    (r"\.ultraThinMaterial\b|\.thinMaterial\b|\.regularMaterial\b|\.thickMaterial\b|\.ultraThickMaterial\b|UIBlurEffect", "不要自绘毛玻璃模拟 Liquid Glass"),
    (r"\.tabViewBottomAccessory|ToolbarSpacer|Glass\.clear|\.tabViewSidebar", "不要使用未核实 / 不采用的 API"),
    (r"UIDesignRequiresCompatibility", "Info.plist 不得关闭 Liquid Glass"),
    (r"\bimport\s+(SwiftUICharts|Alamofire|Kingfisher|Lottie)\b", "禁止引入第三方依赖"),
    (r"\bMagnificationGesture\b|\bRotationGesture\b",
     "iOS 27 起弃用：改用 MagnifyGesture / RotateGesture（取值写 value.magnification / value.rotation，不是 CGFloat）"),
    # —— 以下是 2026-12-10 首次真实编译（Xcode 27）报出来的错误，固化成规则 ——
    (r"(\b[A-Za-z_]\w*)\?\.([A-Za-z_]\w*)\s*=\s*\(?\s*\1\?\.\2\b",
     "同一语句里对同一个可选链既读又写（a?.b = (a?.b ?? \"\") + x）是排他性访问冲突：先读到局部变量再拼"),
    (r"\bkCGImageSource(?:Property)?PixelWidth\b",
     "ImageIO 常量名写错了（这两个名字都不存在）：图片宽度是 kCGImagePropertyPixelWidth"),
    (r"\b(?:let|var)\s+\w+\s*=\s*Task\s*\{\s*\[weak\s+self\]\s*in\s*\n\s*await\s+self\?\.[^\n]*\n\s*\}",
     "这样声明的 Task 返回类型是 Void?，存不进 Task<Void, Never>：闭包里写成 `_ = await self?.…`"),
]
# Chart 内容闭包里不许出现条件 / 循环语句：部署目标低于 iOS 27 时有运行时崩溃风险
# （iOS 27 Release Notes「Swift Charts」）。可选内容用 ForEach 一个数组来表达。
# 参数括号支持一层嵌套：Chart(Array(items)) { 这类。
CHART_HEAD = re.compile(r"\bChart\s*(?:<[^<>\n]*>)?\s*(?:\((?:[^()\n]|\([^()\n]*\))*\))?\s*\{")
CHART_DESCEND_CALLS = {"ForEach", "Group"}
CHART_CONTROL = {"if", "guard", "switch", "for", "while", "repeat", "#if", "#available", "#else", "#elseif", "#endif"}
WARN = [
    (r"GeometryReader", "尽量不用 GeometryReader 做整页绝对布局"),
    (r"\.keyboardShortcut", "键盘快捷键暂不实现"),
    (r"[\w\)\]]\!(?!=)", "疑似强制解包 / 隐式解包，请改为安全写法"),
]

# 类型声明头：属性可以写在声明上方（跨行），修饰符顺序不限
TYPE_HEAD = re.compile(
    r"^[ \t]*(?:(?:@\w+(?:\([^)\n]*\))?\s+)*)"
    r"(?:(?:public|internal|private|fileprivate|open|final|indirect)\s+)*"
    r"(?:final\s+)?(class|struct|enum|protocol|actor|extension)\s+([A-Za-z_]\w*)",
    re.M,
)
FUNC_DECL = re.compile(
    r"^[ \t]*(?:@\w+(?:\([^)\n]*\))?\s+)*"
    r"(?:(?:private|fileprivate|internal|public|open|static|class|final|override|mutating|nonisolated|dynamic)[ \t]+)*"
    r"func[ \t]+\w+",
    re.M,
)
ISOLATED_PARAM = re.compile(r"\b(AppModel|SessionStore|Router|SheetCoordinator|ToastCenter|OfflineQueue|ChatStore|\w+Model)\b")


def _match_close(text: str, open_pos: int, open_ch: str, close_ch: str) -> int:
    depth = 0
    for i in range(open_pos, len(text)):
        if text[i] == open_ch:
            depth += 1
        elif text[i] == close_ch:
            depth -= 1
            if depth == 0:
                return i
    return len(text) - 1


def type_intervals(code: str, isolated_types: dict) -> list:
    """类型体的区间：[(body 起点, body 终点, 是否 @MainActor 隔离, 种类, 名称, 继承列表, 声明行号)]。

    body 起点 / 终点是左右花括号的位置；`extension Foo` 的隔离随 `Foo` 本身的声明（isolated_types）。"""
    intervals, stack, last = [], [], 0
    for idx, ch in enumerate(code):
        if ch == "{":
            # 记下入栈时的正文起点：嵌套块会不断覆盖 last，行号必须按各自的 header 起点算
            stack.append((idx, last, code[last:idx]))
            last = idx + 1
        elif ch == "}":
            last = idx + 1
            if not stack:
                continue
            open_pos, header_start, header = stack.pop()
            m = TYPE_HEAD.search(header)
            if not m:
                continue
            kind, name = m.group(1), m.group(2)
            isolated = "@MainActor" in m.group(0)
            if kind == "extension" and not isolated:
                isolated = bool(isolated_types.get(name))
            intervals.append((open_pos, idx, isolated, kind, name, header[m.end():],
                              code.count("\n", 0, header_start + m.start()) + 1))
    return intervals


def check_isolation(code: str, rel: str, isolated_types: dict) -> list[str]:
    """Swift 6（默认 nonisolated）：View 结构体的辅助方法默认 nonisolated，访问 @State / 环境会编译失败，
    所以 View 结构体一律声明为 @MainActor；带 AppModel / Model 参数的函数必须处在 @MainActor 隔离里
    （自己标了 @MainActor，或位于 @MainActor 类型 / 其 extension 内）。"""
    problems = []
    intervals = type_intervals(code, isolated_types)

    for _start, _end, isolated, kind, _name, inherits, line in intervals:
        if kind != "struct" or isolated:
            continue
        if ":" in inherits and re.search(r"\bView\b", inherits):
            problems.append(
                f"{rel}:{line}: [ERROR] View 结构体必须写成 `@MainActor struct …: View`"
                f"（Swift 6 严格并发下辅助方法默认 nonisolated）"
            )

    for fm in FUNC_DECL.finditer(code):
        if "@MainActor" in fm.group(0):
            continue
        pos = fm.start()
        enclosing = None
        for start, end, isolated, _kind, _name, _inherits, _line in intervals:
            if start < pos < end and (enclosing is None or start > enclosing[0]):
                enclosing = (start, isolated)
        if enclosing is not None and enclosing[1]:
            continue  # 位于 @MainActor 类型（或其 extension）内：成员自动继承主线程隔离
        open_pos = code.find("(", fm.end())
        params = code[open_pos + 1: _match_close(code, open_pos, "(", ")")] if open_pos >= 0 else ""
        if ISOLATED_PARAM.search(params):
            problems.append(f"{rel}:{code.count(chr(10), 0, pos) + 1}: [WARN] 访问 AppModel / Model 的函数请标 @MainActor")
    return problems


def _callee_of_close(text: str, close_pos: int) -> str:
    """text[close_pos] 是 ')'：返回与它配对的 '(' 之前的调用名（ForEach、.annotation……），找不到返回空串。"""
    depth = 0
    k = close_pos
    while k >= 0:
        if text[k] == ")":
            depth += 1
        elif text[k] == "(":
            depth -= 1
            if depth == 0:
                break
        k -= 1
    if k < 0:
        return ""
    e = k - 1
    while e >= 0 and text[e].isspace():
        e -= 1
    s = e
    while s >= 0 and (text[s].isalnum() or text[s] in "_."):
        s -= 1
    return text[s + 1:e + 1]


def _word_before(text: str, pos: int) -> str:
    """text[pos] 起向前读出一个完整标识符（text[pos] 本身若是标识符字符则含它）；读不出返回空串。"""
    e = pos
    while e >= 0 and text[e].isspace():
        e -= 1
    s = e
    while s >= 0 and (text[s].isalnum() or text[s] == "_"):
        s -= 1
    word = text[s + 1:e + 1]
    return word if word and (word[0].isalpha() or word[0] == "_") else ""


def check_chart_content(code: str, rel: str) -> list[str]:
    """Chart { … } 的内容闭包（含其中 ForEach 的内容闭包）里不能有 if / switch 等控制语句。
    只走 Chart 内容闭包和 ForEach 的尾随闭包；其它花括号块（例如 .annotation { } 这种 ViewBuilder 闭包）整块跳过。"""
    problems, reported = [], set()
    for m in CHART_HEAD.finditer(code):
        open_pos = m.end() - 1
        body = code[open_pos + 1: _match_close(code, open_pos, "{", "}")]
        i, n = 0, len(body)
        while i < n:
            c = body[i]
            if c == "{":
                j = i - 1
                while j >= 0 and body[j].isspace():
                    j -= 1
                # ForEach(…) { 与 Group { / Group(…) { 的内容闭包仍是 Chart 内容，
                # 里面同样不许出现 if / switch：要继续往里扫；
                # 其它花括号块（.annotation { } 这类 ViewBuilder 闭包）整块跳过
                callee = _callee_of_close(body, j) if j >= 0 and body[j] == ")" else _word_before(body, j)
                if callee in CHART_DESCEND_CALLS:
                    i += 1
                else:
                    i = _match_close(body, i, "{", "}") + 1
                continue
            if c.isalpha() or c == "#":
                j = i + 1
                while j < n and (body[j].isalnum() or body[j] == "_"):
                    j += 1
                word = body[i:j]
                if word in CHART_CONTROL:
                    line = code.count("\n", 0, open_pos + 1 + i) + 1
                    if line not in reported:
                        reported.add(line)
                        problems.append(
                            f"{rel}:{line}: [ERROR] Chart 内容闭包里不要写 `{word}`：部署目标低于 iOS 27 时有运行时崩溃风险"
                            f"（iOS 27 Release Notes「Swift Charts」）；可选内容改成 ForEach 一个数组，"
                            f"或把条件写进修饰符的三元表达式"
                        )
                i = j
                continue
            i += 1
    return problems


# 字符串里直接插值整数：Text("…\(year)…") 这类（LocalizedStringKey）会按千分位格式化，年报页曾显示成「我们的 2,026」。
# 整数一律写成 \(String(…))。脚本不看类型，只按写法判断「看起来是整数」：
# .count、Int(…)、名字里有 year / count / total / usage / days / line 这些词。
INT_SAFE = re.compile(r"String\(|\.formatted\(|Money\.|LedgerDate\.|\bformat\w*\(|\bshort\(")
CAMEL_WORD = re.compile(r"[A-Z]+(?![a-z])|[A-Z][a-z]+|[a-z]+|\d+")
INT_WORDS = {
    "year", "years", "count", "total", "usage", "days", "age", "pct", "version",
    "line", "lines", "done", "ok", "failed", "duplicated", "skipped", "synced", "deleted",
    "length", "number", "periods", "rest", "months", "height",
}
INT_IDENTS = {"dayofmonth"}
IDENT = re.compile(r"[A-Za-z_]\w*")


def _interp_expr_end(src: str, i: int, n: int) -> int:
    """插值表达式 `\\(` 之后的位置起扫到配对 `)` 的下一位；正确跳过嵌套字符串、嵌套注释与嵌套插值。"""
    depth = 1
    while i < n:
        c = src[i]
        if c == "\n":
            i += 1
        elif src.startswith("//", i):
            j = src.find("\n", i)
            i = n if j < 0 else j
        elif src.startswith("/*", i):
            cd, i = 1, i + 2
            while i < n and cd > 0:
                if src.startswith("/*", i):
                    cd += 1
                    i += 2
                elif src.startswith("*/", i):
                    cd -= 1
                    i += 2
                else:
                    i += 1
        else:
            opened = _string_open(src, i)
            if opened is not None:
                quote, hashes, span = opened
                closing = quote + ("#" * hashes)
                esc_prefix = "\\" + ("#" * hashes)
                i += span
                while i < n and not src.startswith(closing, i):
                    if src.startswith(esc_prefix + "(", i):
                        i = _interp_expr_end(src, i + len(esc_prefix) + 1, n)
                    else:
                        if src.startswith(esc_prefix, i):
                            i += len(esc_prefix)  # 转义前缀（\ 或 \#）之后再跳过被转义的字符
                        i += 1
                i += len(closing)
            elif c == "(":
                depth += 1
                i += 1
            elif c == ")":
                depth -= 1
                i += 1
                if depth == 0:
                    return i
            else:
                i += 1
    return n


def string_interpolations(src: str) -> list[tuple[int, int, int, str]]:
    """字符串字面量里的插值：[(行号, 起点下标, 终点下标, 表达式)]。起点是 `\\(` 的反斜杠，终点是配对 `)` 的下一位。
    跳过注释（含嵌套块注释）；插值里的括号正常配对，且正确跳过表达式里的字符串字面量与注释。"""
    found = []
    i, n = 0, len(src)
    line = 1
    while i < n:
        c = src[i]
        if c == "\n":
            line += 1
            i += 1
        elif src.startswith("//", i):
            j = src.find("\n", i)
            i = n if j < 0 else j
        elif src.startswith("/*", i):
            cd, j = 1, i + 2
            while j < n and cd > 0:
                if src.startswith("/*", j):
                    cd += 1
                    j += 2
                elif src.startswith("*/", j):
                    cd -= 1
                    j += 2
                else:
                    if src[j] == "\n":
                        line += 1
                    j += 1
            # 行号在内层循环里已逐字符累加：这里再按区间数一遍会翻倍（多行块注释后的行号整体漂移）
            i = j
        else:
            opened = _string_open(src, i)
            if opened is None:
                i += 1
                continue
            quote, hashes, span = opened
            closing = quote + ("#" * hashes)
            esc_prefix = "\\" + ("#" * hashes)
            i += span
            while i < n and not src.startswith(closing, i):
                if src.startswith(esc_prefix + "(", i):
                    start_expr = i + len(esc_prefix) + 1
                    j = _interp_expr_end(src, start_expr, n)
                    found.append((line, i, j, src[start_expr:j - 1]))
                    line += src.count("\n", start_expr, j - 1)
                    i = j
                elif src.startswith(esc_prefix, i):
                    i += len(esc_prefix)
                    if i < n:
                        if src[i] == "\n":
                            line += 1
                        i += 1
                else:
                    if src[i] == "\n":
                        line += 1
                    i += 1
            i += len(closing)
    return found


def looks_like_int(expr: str) -> bool:
    """插值表达式看起来是不是整数（不看类型，只看写法）"""
    if INT_SAFE.search(expr):
        return False
    if ".count" in expr or re.search(r"\bInt\s*\(", expr):
        return True
    for name in IDENT.findall(expr):
        if name.lower() in INT_IDENTS or re.match(r"max[A-Z]", name):
            return True
        if any(word.lower() in INT_WORDS for word in CAMEL_WORD.findall(name)):
            return True
    return False


def check_int_interp(rel: str, raw: str) -> list[str]:
    problems = []
    for line, _start, _end, expr in string_interpolations(raw):
        if looks_like_int(expr):
            problems.append(
                f"{rel}:{line}: [WARN] 字符串里直接插值整数 `\\({expr})`：Text / LocalizedStringKey 会加千分位"
                f"（「我们的 2,026」），请写成 `\\(String(…))`"
            )
    return problems


# 金额类图表的 Y 轴刻度只能用 ChartStyle.amountTicks（2026-12-15，用户真机截图）：
# niceRangeTicks 是体重图的小量级步长表（最大到 100），分类走势误用它，月峰值近万元时算出 107 个刻度糊成一团。
RANGE_TICKS_FILES = {"ChartStyle.swift", "WeightTrendCard.swift", "ChartStyleTests.swift"}
RANGE_TICKS_CALL = re.compile(r"\bniceRangeTicks\s*\(")


def check_axis_ticks(code: str, rel: str) -> list[str]:
    """ChartStyle.swift（定义处）和体重图之外，不许调用 niceRangeTicks。"""
    if os.path.basename(rel.replace("\\", "/")) in RANGE_TICKS_FILES:
        return []
    if RANGE_TICKS_CALL.search(code):
        return [
            f"{rel}: [ERROR] 金额类图表的 Y 轴刻度用 ChartStyle.amountTicks；"
            f"niceRangeTicks 只给体重这类小量级用（步长表最大到 100，金额大时刻度会糊成一团）"
        ]
    return []


# Swift Testing：#expect(try …) / #require(try …) 里的错误要由测试函数自己的 throws 接住；函数没标 throws 时
# 宏展开处报「errors thrown from here are not handled」（2026-12-20 运行 #57，CI 的单测目标因此编译失败）。
# try 可以出现在宏括号内的任意位置（含跨行与嵌套表达式），所以要配对括号后在整段里找；
# do { … } catch 里的 try 由 catch 接住，函数不必 throws。
EXPECT_OPEN = re.compile(r"#(?:expect|require)\s*\(")
TRY_KEYWORD = re.compile(r"\btry(?![?!])(?!\w)")


def check_expect_try(code: str, rel: str) -> list[str]:
    """#expect(try …) / #require(try …) 所在的 func 必须声明 throws（签名可以跨行）。"""
    problems, lines, reported = [], code.split("\n"), set()
    for m in EXPECT_OPEN.finditer(code):
        close = _match_close(code, m.end() - 1, "(", ")")
        if not TRY_KEYWORD.search(code[m.end():close]):
            continue
        line_no = min(code.count("\n", 0, m.start()), len(lines) - 1)
        indent = len(lines[line_no]) - len(lines[line_no].lstrip())
        for j in range(line_no - 1, -1, -1):
            prev = lines[j]
            stripped = prev.strip()
            if not stripped:
                continue
            prev_indent = len(prev) - len(prev.lstrip())
            if prev_indent >= indent:
                continue
            # 缩进回退了：这一行才是外层上下文（do { 或函数声明；中间的属性行继续往上找）
            indent = prev_indent
            # 外层是 do {：这个 try 的错误由同层 catch 接住，函数不必 throws
            if re.match(r"do\s*\{?\s*$", stripped):
                break
            if FUNC_DECL.match(prev):
                signature, k = prev, j
                while "{" not in signature and k + 1 < len(lines) and k - j < 8:
                    k += 1
                    signature += " " + lines[k].strip()
                if not re.search(r"\bthrows\b", signature.split("{")[0]) and j not in reported:
                    reported.add(j)
                    problems.append(
                        f"{rel}:{line_no + 1}: [ERROR] #expect(try …) / #require(try …) 里的错误要由测试函数自己接住："
                        f"给第 {j + 1} 行的函数声明加 `throws`（否则宏展开处报 errors thrown from here are not handled）"
                    )
                break
    return problems


def scan_file(rel: str, raw: str, isolated_types: dict) -> tuple[list[str], str]:
    problems = []
    code = blank_code(raw)
    # 禁用 / 劝退写法按「去掉字符串与注释后的代码」核对（注释里提到 Timer、字符串里有感叹号都不算）；
    # TODO / FIXME 与 Markdown 混入这两类按原文核对（注释与字符串恰恰是它们出现的地方）。
    for pattern, why in FORBIDDEN:
        haystack = raw if pattern.startswith(r"\b(TODO|FIXME|XXX)\b") else code
        if re.search(pattern, haystack):
            problems.append(f"{rel}: [ERROR] {why}（匹配 /{pattern}/）")
    for pattern, why in WARN:
        hits = [m.start() for m in re.finditer(pattern, code)]
        if hits:
            line = code.count("\n", 0, hits[0]) + 1
            problems.append(f"{rel}:{line}: [WARN] {why}（共 {len(hits)} 处）")
    if raw.count("```") or re.search(r"^\s*#{1,6}\s", raw, re.M):
        problems.append(f"{rel}: [ERROR] 文件里疑似混入了 Markdown")
    problems.extend(check_brackets(rel, code))
    problems.extend(check_string_literal_newlines(rel, raw))
    problems.extend(check_isolation(code, rel, isolated_types))
    problems.extend(check_chart_content(code, rel))
    problems.extend(check_int_interp(rel, raw))
    problems.extend(check_axis_ticks(code, rel))
    problems.extend(check_expect_try(code, rel))
    return problems, code


# ---------------------------------------------------------------------------
# 3. 契约符号
# ---------------------------------------------------------------------------

ENUM_TYPES = {
    "EntryType", "AccountType", "EntrySort", "BusinessKind", "RecoveryOrigin", "APIConstants",
    "HTTPMethod", "EntryExportFormat", "ImportFormat", "UsageFeature", "QueueError",
    "QueuedKind", "RecurringStatus", "BeneficiaryTone", "NoteSegment", "PendingStatus", "ChatSeq",
    "ToastStyle", "SessionPhase", "AppearanceSetting", "AppTab", "Route", "EditorMode",
    "ReceivableEditorContext", "AppSheet", "ChatConnection", "MoneySign", "Kind",
}

REQUIRED_TYPES = {
    # ---- Models ----
    "Models": [
        "EntryType", "AccountType", "EntrySort", "BusinessKind", "APIConstants",
        "SessionUser", "Member", "Family", "Session", "LoginRequest", "RegisterRequest", "JoinRequest",
        "JoinExistingRequest", "ProfileUpdateRequest", "PasswordChangeRequest", "FamilyRenameRequest",
        "InvitationPreview", "CreatedInvitation", "PasskeyCredential", "TokenRow", "TokenCreation",
        "Category", "Entry", "TrashEntry", "TrashPage", "Totals", "DayTotal", "EntriesPage", "EntryInput",
        "HistoryChange", "HistoryActor", "HistoryItem", "HistoryPage", "VersionedID", "BatchFailure",
        "BatchResult", "EmptyTrashResult", "RestoreResult", "RecognizedItem", "RecognitionResponse",
        "EntryAttachment", "TagOption",
        "ConsumptionSummary", "ConsumptionCategory", "ConsumptionMember", "ConsumptionBeneficiary",
        "ConsumptionMonth", "ConsumptionView", "CategoryTotal", "MemberTotal", "MonthTotal",
        "BeneficiaryTotal", "Statistics", "CategoryTrend", "CategoryTrends", "HeatmapDay", "HeatmapResponse",
        "FundFlowLink", "FundFlowResponse",
        "Account", "AccountOption", "AccountInput", "CreditBill", "Transfer", "TransferPage", "TransferInput",
        "NetWorthAccount", "NetWorthMonth", "NetWorth",
        "RefundSummary", "ReceiptSummary", "ReceivableBrief", "SettlementView", "CommandResult",
        "ReceivableSource", "ReceivableView", "ReceivableListItem", "ReceivableTotals", "ReceivableList",
        "ReceivableCommandResult", "ReceivableHistoryItem", "ReceivableHistoryPage", "LinkCandidatePage",
        "RefundRequest", "RecoveryActionRequest", "LinkIncomeRequest", "MarkReceivableRequest",
        "EditReceivableRequest", "ReceiptRequest", "ReceivableActionRequest", "RecoveryOrigin",
        "StatementTotals", "StatementCategory", "StatementMember", "StatementReceivables", "StatementChanges",
        "ReopenDiff", "StatementSnapshot", "StatementRow", "StatementDetailMember", "StatementEvent",
        "StatementDetail", "StatementGenerateRequest", "StatementEventRequest",
        "CategoryBudget", "BudgetOverview", "CategoryBudgetInput", "BudgetSaveRequest", "BudgetYearlyMonth",
        "BudgetYearly", "BudgetYearlySaveRequest", "YearCompareCategory", "YearCompareMonth", "YearCompare",
        "SubscriptionItem", "SubscriptionsOverview", "BackupImportResult",
        "Recurring", "RecurringInput", "SavingsContribution", "SavingsGoal", "GoalInput",
        "GoalVersionRequest", "ContributionInput", "GoalBrief",
        "WeightItem", "BodyProfile", "WeightResponse", "WeightRecordRequest", "BodyProfileRequest",
        "ChatPeer", "ChatState", "ChatAttachment", "ChatMessage", "ChatPage", "ChatSendRequest",
        "ChatReadRequest", "ChatAttachmentConfig", "PendingStatus", "PendingMessage", "ChatSeq",
        "ReviewData", "HealthReport", "ReportData",
        "AdminSettings", "AdminSettingsUpdate", "AdminInviteCodeClear", "InviteCodeResult", "RestoreDrill",
        "UsageOverview", "AutomationTasksResponse", "AutomationTask", "FeatureUsageRow",
    ],
    # ---- Utilities / Networking ----
    "Core": [
        "Money", "LedgerDate", "KeyValueStore", "ArithmeticEvaluator", "RecurringMath", "FileReading",
        "RecurringProgress", "RecurringPlanEntry", "RecurringPlan", "Hashtags", "QuickTags", "Beneficiary",
        "BeneficiaryOption", "CSVImportParser", "ImportRow", "ImportFormat", "ImportParseResult",
        "ImageCompression", "APIError", "HTTPMethod", "DownloadedFile", "APIClient", "APIJSON",
        "MultipartBody", "UploadProgressDelegate", "EntryListQuery", "TrashQuery", "EntryExportFormat",
        "StatisticsQuery",
    ],
    # ---- Services / Stores ----
    "Services": [
        "Services", "AuthService", "EntryService", "AccountService", "SettlementService",
        "StatementService", "StatisticsService", "RecurringService", "SavingsService", "WeightService",
        "BudgetService", "BackupService", "TokenService", "ChatService", "AdminService",
        "FeaturesStore", "UsageTracker", "UsageFeature",
    ],
    "Stores": [
        "SessionStore", "SessionPhase", "OfflineCache", "CachedEnvelope", "OfflineQueue", "QueuedWrite",
        "QueuedKind", "QueueError", "QueuedFailure", "ReplayResult", "QuickEntryStore", "RecentTemplate",
        "ToastCenter", "Toast", "ToastStyle", "ConnectivityMonitor",
    ],
    # ---- App ----
    "App": [
        "AppConfig", "AppearanceSetting", "AppSettings", "AppTab", "Route", "Router", "LedgerFilterRequest", "EntrySeed",
        "TransferSeed", "ReceivableMarkSource", "EditorMode", "ReceivableEditorContext", "AppSheet",
        "EditorState", "SheetCoordinator", "AppModel", "FamilyBillsApp", "RootView", "BootView",
        "ConnectionGateView", "MainTabView", "RouteDestinationView", "AppSheetView",
        "PrivacyShield", "ShieldCoverView", "ParkedDraft",
    ],
    # ---- DesignSystem ----
    "DesignSystem": [
        "Theme", "CategorySymbols", "CategoryIconView", "MoneySign", "MoneyText", "AnimatedMoneyText",
        "SummaryCards", "BudgetBar", "AvatarView", "TaggedNoteText", "PanelCard", "ProgressBar",
        "StatusChip", "AsyncStateView", "ErrorBanner", "SkeletonListView", "MonthPicker", "MemberPicker",
        "AccountPicker", "AmountField", "DateField", "TimeField", "AuthenticatedImage", "ToastOverlay",
        "AmbientBackground",
    ],
    # ---- Chat ----
    "Chat": ["ChatStore", "ChatConnection", "ChatSheet"],
    # ---- Features（路由目的地与根级 Sheet）----
    "Features": [
        "AuthFlowView", "SettingsHomeView", "HelpView", "DemoLedgerView", "DemoStatsView",
        "LedgerView", "StatisticsView", "ReviewView", "ReportView", "NetWorthView", "AccountFlowView",
        "FamilySettingsView", "CategorySettingsView", "TagsSettingsView", "BudgetSettingsView",
        "SubscriptionsView", "RecurringSettingsView", "AccountsSettingsView", "GoalSettingsView",
        "ReceivablesView", "TrashView", "ImportView", "WeightSettingsView", "SecuritySettingsView",
        "SystemSettingsView", "EntryEditorSheet", "RecoveryEditorSheet", "ReceivableEditorSheet",
        "EntryDetailSheet", "TransferManagerSheet", "StatementSheet", "AppLockView", "LoginView",
    ],
}

REQUIRED_MEMBERS: dict[str, list[str]] = {
    "AppModel": [
        "settings", "api", "services", "router", "sheets", "toast", "connectivity", "offlineCache",
        "session", "features", "editor", "offlineQueue", "quickEntry", "usage", "chat", "revision",
        "recentEntry", "resumeTick", "demo", "bootstrap", "didBecomeActive", "didEnterBackground",
        "dataChanged", "handleUnauthorized", "signOut", "enterDemo", "exitDemo",
        "handleURL", "updateServerURL", "currentMemberID", "didSignIn", "replayPending",
        "identityChanged", "isLocked", "lockIfNeeded", "unlock",
    ],
    "Router": [
        "selectedTab", "paths", "binding", "open", "popToRoot", "goLedger", "showLedgerStatement",
        "requestLedgerSearchFocus", "requestLedgerFilter", "consumeStatementRequest", "consumeFilterRequest",
        "ledgerStatementMonth", "ledgerSearchFocusTick", "ledgerFilterRequest", "pendingJoinToken",
    ],
    "LedgerFilterRequest": ["type", "beneficiary", "memberID", "start", "end", "sort", "keyword", "allDates"],
    "SheetCoordinator": ["current", "present", "replace", "dismiss", "dismissAll", "handleDismissed"],
    "EditorState": ["isDirty", "isBusy", "ownerUserID", "pendingScreenshot", "parkedDraft", "parksDraftOnSignOut"],
    "AppSettings": [
        "serverURLString", "appearance", "privacyOn", "biometricLockEnabled", "onboardingSkipped",
        "baseURL", "colorScheme",
    ],
    "AppConfig": ["defaultServerURLString", "loginDevice", "clientProtocol", "appVersion"],
    "Route": [
        "review", "report", "netWorth", "family", "categories", "tags", "budget", "subscriptions",
        "recurring", "accounts", "goals", "receivables", "trash", "importCSV", "weight", "security",
        "notifications", "system", "help", "accountFlow", "tab", "title",
    ],
    "AppSheet": ["editor", "recovery", "receivableEditor", "entryDetail", "transfers", "statement", "chat", "join", "id"],
    "EditorMode": ["newEntry", "editEntry", "copyEntry", "newTransfer", "editTransfer"],
    "Services": [
        "auth", "entries", "accounts", "settlement", "statements", "statistics", "recurring", "savings",
        "weights", "budgets", "backup", "tokens", "chat", "admin",
    ],
    "SessionStore": [
        "current", "categories", "budgetTotal", "budgetCarry", "budgetCategories", "initialized",
        "checking", "connectionError", "phase", "user", "family", "members", "isOwner", "scope",
        "initialize", "refresh", "loadCategories", "loadBudget", "invalidateBudget", "setCategories",
        "setSession", "clear", "member", "memberIndex",
    ],
    "OfflineQueue": [
        "items", "failures", "pendingCount", "pendingTotal", "isReplaying", "enqueue", "belongsToCurrent",
        "dismissFailure", "replay", "clear",
    ],
    "OfflineCache": ["save", "load", "clear", "clearAll"],
    "QuickEntryStore": [
        "bumpCategory", "topCategory", "pushRecent", "recentTemplates", "allTemplates",
        "togglePinTemplate", "removeTemplate",
    ],
    "ToastCenter": ["current", "show", "success", "error", "dismiss"],
    "ConnectivityMonitor": ["isOnline", "start", "stop"],
    "FeaturesStore": ["current", "get", "invalidate"],
    "UsageTracker": ["track"],
    "Money": [
        "format", "signed", "plain", "compact", "isValidAmount", "isDecimalText", "parse",
    ],
    "LedgerDate": [
        "today", "nowTime", "currentMonth", "currentYear", "monthRange", "shiftMonth", "shiftDays",
        "daysInMonth", "year", "monthNumber", "isValidMonth", "isValidDate", "dayLabel",
        "monthLabel", "timeLabel", "normalizeTime", "clockTime", "timestamp", "parse", "string",
    ],
    "KeyValueStore": ["save", "load", "remove", "removeAll"],
    "ArithmeticEvaluator": ["evaluate"],
    "RecurringMath": [
        "nextDue", "status", "progress", "remainingDuration", "plan", "daysUntilNextDue", "frequencyLabel",
    ],
    "Hashtags": ["segments", "tags"],
    "QuickTags": ["tags"],
    "Beneficiary": ["options", "label", "tone"],
    "CSVImportParser": ["decodeText", "parse", "parseInBackground", "stableRequestID"],
    "FileReading": ["readInBackground"],
    "ImageCompression": ["compress", "isImage", "compressInBackground", "prepareAttachmentInBackground",
                        "jpegDataInBackground", "decodeInBackground"],
    "APIError": [
        "status", "code", "message", "existing", "isNetworkError", "isCancelled", "isUnauthorized",
        "network", "cancelled", "message",
    ],
    "APIClient": [
        "session", "baseURL", "onUnauthorized", "url", "request", "requestEmpty", "encode", "download",
        "data", "upload", "eventStream",
    ],
    "MultipartBody": ["build"],
    "AuthService": [
        "login", "register", "logout", "updateProfile", "changePassword", "invitationPreview",
        "join", "joinExisting", "createInvitation", "renameFamily", "listPasskeys", "deletePasskey",
    ],
    "EntryService": [
        "list", "entry", "create", "update", "delete", "recognize", "history", "batchDelete",
        "batchChangeCategory", "linkCandidates", "linkIncome", "attachments", "uploadAttachment",
        "deleteAttachment", "attachmentContent", "export", "trash", "trashEntry", "restoreEntry",
        "purgeEntry", "emptyTrash", "categories", "createCategory", "updateCategory", "deleteCategory",
        "tags", "renameTag", "deleteTag", "subscriptionsOverview",
    ],
    "AccountService": [
        "list", "options", "creditBills", "create", "update", "delete", "restore", "reconcile",
        "transfers", "createTransfer", "transfer", "updateTransfer", "deleteTransfer", "netWorth",
    ],
    "SettlementService": [
        "settlement", "createRefund", "cancelRecovery", "restoreRecovery", "unlinkRecovery", "receivables",
        "receivable", "markReceivable", "editReceivable", "addReceipt", "cancelReceivable",
        "restoreReceivable", "receivableHistory",
    ],
    "StatementService": ["list", "detail", "generate", "event"],
    "StatisticsService": [
        "statistics", "categoryTrends", "heatmap", "fundFlow", "yearCompare", "report", "review",
        "healthCheck",
    ],
    "RecurringService": ["list", "create", "update", "disable", "skip", "generateNow"],
    "SavingsService": [
        "list", "create", "update", "archive", "restore", "delete", "contribute", "removeContribution",
    ],
    "WeightService": ["list", "record", "delete", "saveProfile"],
    "BudgetService": ["overview", "save", "yearly", "saveYearly"],
    "BackupService": ["downloadBackup", "importBackup"],
    "TokenService": ["list", "create", "revoke"],
    "ChatService": [
        "state", "page", "send", "markRead", "attachmentConfig", "uploadAttachment", "downloadAttachment",
        "attachmentContent", "eventStream",
    ],
    "AdminService": [
        "settings", "updateSettings", "clearInviteCode", "generateInviteCode", "overview",
        "automationTasks", "runAutomationTask", "featureUsage",
    ],
    "ChatStore": ["unread", "connection", "start", "stop", "resume", "pause"],
    "Theme": [
        "primary", "primaryDark", "primarySoft", "text", "textSecondary", "textMuted", "textFaint",
        "textHeading", "onPrimary", "income", "danger", "dangerBackground", "warning",
        "pageBackground", "panel", "subtleBackground", "insetBackground", "warmBackground", "border",
        "borderLight", "borderStrong", "memberOwner", "memberPartner", "creditTag", "creditTagBackground",
        "beneficiaryChild", "categoryColor", "spacing", "cardRadius", "chipRadius",
    ],
    "CategorySymbols": ["symbol"],
    "UsageFeature": [
        "entryCreate", "transferCreate", "entryRecognize", "chatMessage", "chatAttachment",
        "offlineEnqueue", "offlineReplay", "backupExport", "backupImport", "tagManage", "exportFile",
        "recurringAdvance", "statementGenerate", "csvImport",
    ],
    "ChatSeq": ["compare", "max", "zero"],
    "RecentTemplate": ["type", "amount", "categoryID", "note", "at", "pinned", "key"],
    "QueuedWrite": [
        "kind", "queuedAt", "enqueuerId", "path", "body", "requestId", "entryType", "amount", "note",
    ],
    "ReplayResult": ["synced", "failures"],
}


def collect_blocks(codes: dict[str, str]) -> dict[str, list[str]]:
    """类型名 → 声明块（含 extension）的源码片段列表"""
    blocks: dict[str, list[str]] = {}
    decl = re.compile(r"\b(?:final\s+class|class|struct|enum|protocol|actor)\s+([A-Za-z_]\w*)")
    ext = re.compile(r"\bextension\s+([A-Za-z_]\w*)")
    for code in codes.values():
        for rx in (decl, ext):
            for m in rx.finditer(code):
                name = m.group(1)
                brace = code.find("{", m.end())
                semi = code.find("\n", m.end())
                if brace < 0 or (0 <= semi < brace and ";" in code[m.end():semi]):
                    blocks.setdefault(name, []).append("")
                    continue
                depth = 0
                j = brace
                while j < len(code):
                    if code[j] == "{":
                        depth += 1
                    elif code[j] == "}":
                        depth -= 1
                        if depth == 0:
                            break
                    j += 1
                blocks.setdefault(name, []).append(code[brace:j + 1])
    return blocks


# 顶层类型重名检测：同一 target 内不得重复声明同名非 private 顶层类型（防止单测 / 拆分文件重名直到 CI 才暴露）
TOP_LEVEL_TYPE_DECL = re.compile(
    r"^[ \t]*(?:(?:@\w+(?:\([^)\n]*\))?\s+)*)"
    r"(?P<mods>(?:(?:public|internal|private|fileprivate|open|final|indirect)\s+)*)"
    r"(?:final\s+)?(?P<kind>class|struct|enum|protocol|actor)\s+(?P<name>[A-Za-z_]\w*)\b",
    re.M,
)


def _brace_depths(code: str, positions: list[int]) -> list[int]:
    out: list[int] = []
    pos_idx, depth, total = 0, 0, len(positions)
    for i, ch in enumerate(code):
        while pos_idx < total and positions[pos_idx] == i:
            out.append(depth)
            pos_idx += 1
        if pos_idx >= total:
            break
        if ch == "{":
            depth += 1
        elif ch == "}":
            depth = max(0, depth - 1)
    while pos_idx < total:
        out.append(depth)
        pos_idx += 1
    return out


def check_duplicate_top_level_types(all_codes: dict[str, str], only: str = "") -> list[str]:
    """按顶层目录（FamilyBills / FamilyBillsTests / FamilyBillsUITests）分别检测非 private 顶层类型重名。"""
    seen: dict[tuple[str, str], tuple[str, int]] = {}
    errors: list[str] = []
    for rel in sorted(all_codes):
        code = all_codes[rel]
        target = rel.split("/", 1)[0]
        matches = list(TOP_LEVEL_TYPE_DECL.finditer(code))
        if not matches:
            continue
        depths = _brace_depths(code, [m.start("kind") for m in matches])
        for m, depth in zip(matches, depths):
            if depth != 0:
                continue
            mods = set(m.group("mods").split())
            if "private" in mods or "fileprivate" in mods:
                continue
            name = m.group("name")
            line = code.count("\n", 0, m.start("name")) + 1
            key = (target, name)
            if key in seen:
                first_rel, first_line = seen[key]
                if not only or only in rel or only in first_rel:
                    errors.append(
                        f"{rel}:{line}: [ERROR] 同一目标（{target}）重复声明顶层类型 '{name}'"
                        f"（首次见于 {first_rel}:{first_line}）"
                    )
            else:
                seen[key] = (rel, line)
    return errors


def check_info_plist(rel: str) -> list[str]:
    """Info.plist 不得声明 UIDesignRequiresCompatibility（iOS 26 会关闭 Liquid Glass 外观）。
    plistlib 解析后只看真实键：注释里提到这个键名不算（现文件正文就有这样的注释）。"""
    path = os.path.join(ROOT, rel)
    try:
        with open(path, "rb") as fh:
            plist = plistlib.load(fh)
    except Exception as exc:
        return [f"{rel}: [ERROR] Info.plist 解析失败：{exc}"]
    if not isinstance(plist, dict) or "UIDesignRequiresCompatibility" in plist:
        return [
            f"{rel}: [ERROR] Info.plist 不得声明 UIDesignRequiresCompatibility"
            f"（iOS 26 会关闭 Liquid Glass 外观）"
        ]
    return []


def check_contract(codes: dict[str, str], strict: bool) -> tuple[list[str], list[str]]:
    errors, missing = [], []
    blocks = collect_blocks(codes)
    for group, names in REQUIRED_TYPES.items():
        for name in names:
            if name not in blocks:
                missing.append(f"[MISS] 类型未声明：{name}（{group}）")
    for name, members in REQUIRED_MEMBERS.items():
        parts = blocks.get(name)
        if parts is None:
            continue
        body = "\n".join(parts)
        is_enum = name in ENUM_TYPES
        for member in members:
            if is_enum:
                ok = re.search(r"\b" + re.escape(member) + r"\b", body) is not None
            else:
                ok = re.search(r"\b(?:func|var|let)\s+" + re.escape(member) + r"\b", body) is not None
            if not ok:
                missing.append(f"[MISS] 成员未声明：{name}.{member}")
    if strict:
        errors.extend(missing)
        missing = []
    return errors, missing


# ---------------------------------------------------------------------------


def main() -> int:
    # Windows 控制台默认不是 UTF-8，统一输出编码，避免中文乱码
    try:
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    except Exception:
        pass
    parser = argparse.ArgumentParser(description="FamilyBills Swift 自检")
    parser.add_argument("--only", default="", help="只检查路径包含该子串的文件")
    parser.add_argument("--strict", action="store_true", help="缺失契约符号视为错误")
    parser.add_argument("--app-only", action="store_true", help="仅检查 FamilyBills 主目标（跳过测试目标）")
    args = parser.parse_args()

    scan_dirs = ("FamilyBills",) if args.app_only else SCAN_DIRS
    files = []
    for sub in scan_dirs:
        root_dir = os.path.join(ROOT, sub)
        if not os.path.isdir(root_dir):
            continue
        for base, _dirs, names in os.walk(root_dir):
            for nm in names:
                if nm.endswith(".swift"):
                    files.append(os.path.join(base, nm))
    files.sort()

    # 先读全部文件（不受 --only 影响），得到「类型名 → 是否 @MainActor」，供 extension 的隔离判断使用
    isolated_types: dict[str, bool] = {}
    all_codes: dict[str, str] = {}
    app_codes: dict[str, str] = {}
    for path in files:
        rel_all = os.path.relpath(path, ROOT).replace("\\", "/")
        with open(path, "r", encoding="utf-8") as fh:
            blanked = blank_code(fh.read())
        all_codes[rel_all] = blanked
        if rel_all.startswith("FamilyBills/"):
            app_codes[rel_all] = blanked
        for _s, _e, isolated, kind, name, _inh, _line in type_intervals(blanked, {}):
            if kind != "extension":
                isolated_types[name] = isolated_types.get(name, False) or isolated

    errors: list[str] = []
    codes: dict[str, str] = {}
    for path in files:
        rel = os.path.relpath(path, ROOT).replace("\\", "/")
        if args.only and args.only not in rel:
            continue
        with open(path, "r", encoding="utf-8") as fh:
            raw = fh.read()
        problems, code = scan_file(rel, raw, isolated_types)
        errors.extend(problems)
        codes[rel] = code

    errors.extend(check_duplicate_top_level_types(all_codes, args.only))

    # Info.plist 不在 *.swift 扫描里：单独查 UIDesignRequiresCompatibility（真实键，注释不算）
    plist_rel = "FamilyBills/Support/Info.plist"
    if os.path.isfile(os.path.join(ROOT, plist_rel)) and (not args.only or args.only in plist_rel):
        errors.extend(check_info_plist(plist_rel))

    # 契约符号仅按主工程（FamilyBills/）统计，避免测试桩掩盖主工程缺失
    contract_errors, missing = check_contract(app_codes, args.strict)
    errors.extend(contract_errors)

    for line in errors:
        print(line)
    for line in missing:
        print(line)
    real_errors = [e for e in errors if "[WARN]" not in e]
    print(
        f"\n检查了 {len(codes)} 个 Swift 文件：ERROR {len(real_errors)}，"
        f"WARN {len(errors) - len(real_errors)}，MISS {len(missing)}"
    )
    return 1 if real_errors else 0


if __name__ == "__main__":
    sys.exit(main())
