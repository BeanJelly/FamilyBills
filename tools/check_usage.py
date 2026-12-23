#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
FamilyBills 调用点检查 —— 没有 Xcode 时的「穷人类型检查」：核对视图代码对契约符号的**调用**是否与真实声明一致。

检查项：
  1. app.xxx / app.session.xxx / app.services.entries.xxx … 的成员 / 方法是否存在
  2. Theme.xxx、Money.xxx、LedgerDate.xxx … 静态成员是否存在
  3. Route.xxx / AppSheet.xxx / EditorMode.xxx … 枚举 case 是否存在
  4. 项目内自定义类型的构造调用：参数标签是否与 init（显式 init 或 memberwise）一致、必填参数是否齐全

用法（仓库根目录）：
  python -I tools/check_usage.py                 # 全量
  python -I tools/check_usage.py --only Ledger   # 只检查路径包含 Ledger 的调用点（索引仍基于全量源码）
  python -I tools/check_usage.py --types         # 只做 1 / 2 / 3 项（视图尚未齐备时）

退出码：有问题 → 1。输出以 [USAGE] 开头的每一行是一个问题（文件:行号: 说明）。
"""
from __future__ import annotations

import argparse
import importlib.util
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(ROOT, "FamilyBills")
TESTS_SRC = os.path.join(ROOT, "FamilyBillsTests")

_spec = importlib.util.spec_from_file_location("chk", os.path.join(ROOT, "tools", "check_swift.py"))
chk = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(chk)
blank_code = chk.blank_code

# app.<x> → 承接类型
APP_MEMBERS = {
    "session": "SessionStore", "router": "Router", "sheets": "SheetCoordinator", "toast": "ToastCenter",
    "features": "FeaturesStore", "offlineQueue": "OfflineQueue", "offlineCache": "OfflineCache",
    "quickEntry": "QuickEntryStore", "usage": "UsageTracker", "chat": "ChatStore", "editor": "EditorState",
    "settings": "AppSettings", "api": "APIClient", "connectivity": "ConnectivityMonitor",
    "notifications": "NotificationScheduler", "revisions": "DataRevisions",
}
SERVICE_TYPES = {"auth": "AuthService", "entries": "EntryService", "accounts": "AccountService",
                 "settlement": "SettlementService", "statements": "StatementService",
                 "statistics": "StatisticsService", "recurring": "RecurringService",
                 "savings": "SavingsService", "weights": "WeightService", "budgets": "BudgetService",
                 "backup": "BackupService", "tokens": "TokenService", "chat": "ChatService",
                 "admin": "AdminService"}
STATIC_TYPES = ["Theme", "Money", "LedgerDate", "Beneficiary", "Hashtags", "RecurringMath", "QuickTags",
                "ArithmeticEvaluator", "CSVImportParser", "ImageCompression", "KeyValueStore", "FileReading",
                "CategorySymbols", "ChatSeq", "APIJSON", "AppConfig",
                "ChartStyle", "HealthWeightService", "NotificationPayloadBuilder", "MonthPickerMath",
                "StorageProtection", "OrderedPageMerger", "UITestSupport"]
CASE_ENUMS = ["Route", "AppSheet", "EditorMode", "AppTab", "EntryType", "AccountType", "EntrySort",
              "BusinessKind", "RecoveryOrigin", "AppearanceSetting", "UsageFeature", "EditorFormType",
              "StatisticsMode", "StatisticsScope", "TrendViewMode", "MarkAfterSave", "DraftStatus",
              "PendingStatus", "RecurringStatus", "SessionPhase", "ChatConnection", "ToastStyle",
              "MoneySign", "ImportFormat", "QueuedKind", "BeneficiaryTone",
              "NotificationDestination", "QuickAction", "DataDomain", "HealthWeightErrorKind"]
NOT_CASES = {"self", "allCases", "rawValue", "init"}
# 这些名字的调用不来自项目类型（系统 / Foundation / SwiftUI 自带），即使与项目类型重名也跳过
SYSTEM_CALLS = {"Task", "String", "Int", "Double", "Float", "Bool", "Array", "Dictionary", "Set", "Data",
                "URL", "Date", "Calendar", "DateComponents", "DateFormatter", "UUID", "Color", "Font",
                "Text", "Label", "Binding", "URLRequest", "URLComponents", "URLQueryItem",
                "JSONDecoder", "JSONEncoder", "NSRegularExpression", "Decimal", "TimeZone", "Locale",
                "AnyView", "Timer", "FileManager", "UserDefaults", "UIPasteboard", "LAContext", "CGPoint",
                "CGSize", "CGRect", "ImageRenderer", "HTTPURLResponse", "HTTPCookie", "URLSession",
                "AsyncStream", "ProcessInfo", "NWPathMonitor", "Shader",
                "LocalizedStringKey", "OpenURLAction", "SharePreview"}

DECL = re.compile(
    r"\b(final\s+class|class|struct|enum|protocol|actor)\s+([A-Za-z_]\w*)(<[^{]*?>)?\s*(:\s*[^{]*?)?\{")
EXT = re.compile(r"\bextension\s+([A-Za-z_]\w*)\s*(:\s*[^{]*?)?\{")


def load_sources(include_tests: bool = True) -> dict[str, str]:
    out = {}
    roots = [SRC]
    if include_tests and os.path.isdir(TESTS_SRC):
        roots.append(TESTS_SRC)
    for root_dir in roots:
        for base, _d, names in os.walk(root_dir):
            for nm in sorted(names):
                if nm.endswith(".swift"):
                    path = os.path.join(base, nm)
                    rel = os.path.relpath(path, ROOT).replace("\\", "/")
                    with open(path, "r", encoding="utf-8") as fh:
                        raw = fh.read()
                    out[rel] = blank_code(raw)
    return out


def block_at(code: str, brace: int) -> str:
    depth = 0
    for j in range(brace, len(code)):
        c = code[j]
        if c == "{":
            depth += 1
        elif c == "}":
            depth -= 1
            if depth == 0:
                return code[brace:j + 1]
    return code[brace:]


def leading_indent(code: str, pos: int) -> str:
    line_start = code.rfind("\n", 0, pos) + 1
    m = re.match(r"[ \t]*", code[line_start:pos])
    return m.group(0) if m else ""


class TypeIndex:
    def __init__(self, sources: dict[str, str]):
        self.types: dict[str, dict] = {}
        for rel, code in sources.items():
            is_test = rel.startswith("FamilyBillsTests/")
            for m in DECL.finditer(code):
                name = m.group(2)
                line_start = code.rfind("\n", 0, m.start()) + 1
                prefix = code[line_start:m.start()]
                is_private = re.search(r"\b(?:private|fileprivate)\b", prefix) is not None
                if is_test and is_private and name in self.types:
                    continue
                brace = code.find("{", m.end() - 1)
                t = self.types.get(name)
                if t is None:
                    # conforms：声明里「: 协议 / 父类」那一段（判断是不是 Layout 协议的类型时用）
                    t = {"kind": m.group(1).split()[-1], "blocks": [], "ext_blocks": [],
                         "main": None, "indent": "", "conforms": m.group(4) or ""}
                    self.types[name] = t
                block = block_at(code, brace)
                t["blocks"].append(block)
                if t["main"] is None:
                    t["main"] = block
                    t["indent"] = leading_indent(code, m.start())
            for m in EXT.finditer(code):
                name = m.group(1)
                brace = code.find("{", m.end() - 1)
                t = self.types.get(name)
                if t is None:
                    t = {"kind": "extension", "blocks": [], "ext_blocks": [],
                         "main": None, "indent": ""}
                    self.types[name] = t
                # extension 里的声明单独放：extension 的 init 不 suppress 类型体的 memberwise init
                t["ext_blocks"].append(block_at(code, brace))

    def members(self, type_name: str):
        t = self.types.get(type_name)
        if t is None:
            return None
        names = set()
        for block in t["blocks"] + t.get("ext_blocks", []):
            for mm in re.finditer(r"\b(?:func|var|let)\s+([A-Za-z_]\w*)", block):
                names.add(mm.group(1))
            for mm in re.finditer(r"\bcase\s+([^\n{]+)", block):
                nm = re.match(r"\s*([A-Za-z_]\w*)", mm.group(1))
                if nm:
                    names.add(nm.group(1))
        return names

    def init_signatures(self, type_name: str):
        """返回 [(labels, optional, closures)]；None = 不做构造检查（枚举 / 协议 / 未声明）"""
        t = self.types.get(type_name)
        if t is None or t["kind"] not in ("struct", "class"):
            return None
        main = t["main"]
        # 显式 init 只认类型体第一层（花括号深度 1）行首的声明：嵌套类型 / 方法体内的 init 不算，
        # 也不依赖「缩进恰好 4 空格」的假设
        init_line = re.compile(
            r"(?:@\w+(?:\([^)\n]*\))?[ \t]+)*"
            r"(?:(?:public|internal|private|fileprivate|open|convenience|required|override|nonisolated)[ \t]+)*"
            r"init[?!]?[ \t]*(?:<[^>\n]*>)?[ \t]*\(")
        explicit = []
        for block in t["blocks"]:
            matches = list(init_line.finditer(block))
            line_starts = [block.rfind("\n", 0, mm.start()) + 1 for mm in matches]
            depths = _brace_depths_at(block, line_starts)
            for mm, depth, line_start in zip(matches, depths, line_starts):
                if depth != 1 or block[line_start:mm.start()].strip():
                    continue  # 不在类型体第一层的行首（嵌套类型 / self.init 调用都不算）
                explicit.append(parse_params(block[mm.end():]))
        if explicit:
            return explicit
        if t["kind"] == "class":
            # 没有显式 init 的类：只要存储属性都有默认值就有隐式 init()，只放行无参构造
            return [([], set(), set())]
        # memberwise：只看类型体第一层的属性行
        labels, optional, closures = [], set(), set()
        lines = main.split("\n")
        starts, off = [], 0
        for line in lines:
            starts.append(off)
            off += len(line) + 1
        depths = _brace_depths_at(main, starts)
        for line, depth in zip(lines, depths):
            s = line.strip()
            if not s or depth != 1:
                continue
            if "{" in s or s.startswith("func") or s.startswith("init") or s.startswith("//"):
                continue
            if re.search(r"\b(private|fileprivate|static|lazy)\b", s.split(" var ")[0].split(" let ")[0]):
                continue
            pm = re.match(r"(?:@\w+(?:\([^)]*\))?\s+)*(var|let)\s+([A-Za-z_]\w*)\s*(:\s*[^=]+?)?\s*(=.*)?$", s)
            if not pm:
                continue
            kind, name, typ, default = pm.groups()
            if kind == "let" and default is not None:
                continue
            labels.append(name)
            if default is not None or (kind == "var" and typ and typ.strip().endswith("?")):
                optional.add(name)
            if typ and "->" in typ:
                closures.add(name)
        return [(labels, optional, closures)]


def find_close(text: str, open_pos: int, open_ch: str = "(", close_ch: str = ")") -> int:
    depth = 0
    for i in range(open_pos, len(text)):
        c = text[i]
        if c == open_ch:
            depth += 1
        elif c == close_ch:
            depth -= 1
            if depth == 0:
                return i
    return len(text) - 1


def _brace_depths_at(code: str, positions: list[int]) -> list[int]:
    """code 里各下标位置的花括号深度（positions 升序；源码已 blank，字符串注释不会干扰计数）"""
    out, pos_idx, depth, total = [], 0, 0, len(positions)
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


def iter_depth(text: str):
    """逐字符产出 (字符, 深度)：深度统计 () [] {} 与泛型 <>；'->' 与比较运算符（两侧是空格的 < >）不计入"""
    depth = angle = 0
    prev = ""
    for c in text:
        if c in "([{":
            depth += 1
        elif c in ")]}":
            depth -= 1
        elif c == "<":
            if prev.isalnum() or prev in "_>":
                angle += 1
                depth += 1
        elif c == ">":
            if angle > 0 and prev != "-":
                angle -= 1
                depth -= 1
        yield c, depth
        prev = c


def split_top(text: str) -> list[str]:
    cur, out = "", []
    for c, depth in iter_depth(text):
        if c == "," and depth == 0:
            out.append(cur)
            cur = ""
        else:
            cur += c
    if cur.strip():
        out.append(cur)
    return out


def split_default(rest: str):
    """把形参「标签:」之后的部分切成 (类型, 默认值)；默认值取深度 0 上第一个不属于 '==' '<=' 等的 '='"""
    for i, (c, depth) in enumerate(iter_depth(rest)):
        if c == "=" and depth == 0:
            if rest[i + 1: i + 2] != "=" and rest[max(i - 1, 0): i] not in ("=", "<", ">", "!"):
                return rest[:i].strip(), rest[i + 1:].strip()
    return rest.strip(), None


def parse_params(after_paren: str):
    """after_paren = '(' 之后的内容；返回 (labels, optional, closures)。
    labels 里 '_' 表示无标签参数；closures 是闭包类型参数的标签集合。"""
    # find_close 是在前面补了 '(' 的串上算的：配对 ')' 的下标减 1 才是内容终点（补进去的 '(' 占了第 0 位）
    inner = after_paren[: find_close("(" + after_paren, 0) - 1]
    labels, optional, closures = [], set(), set()
    for raw in split_top(inner):
        p = raw.strip()
        if not p:
            continue
        p = re.sub(r"^(@\w+(?:\([^)]*\))?\s+)+", "", p)
        # 外部参数标签可以是关键字（如 `in range: …`）：`label internal: Type` 或 `label: Type`；
        # 无标签参数写作 `_ internal: Type`
        m2 = re.match(r"`?([A-Za-z_]\w*)`?\s+`?([A-Za-z_]\w*)`?\s*:", p)
        m1 = re.match(r"(_\s+)?`?([A-Za-z_]\w*)`?\s*:", p)
        if m2:
            label, rest = m2.group(1), p[m2.end():]
        elif m1:
            label, rest = ("_" if m1.group(1) else m1.group(2)), p[m1.end():]
        else:
            continue
        labels.append(label)
        typ, default = split_default(rest)
        if default is not None:
            optional.add(label)
        if "->" in typ:
            closures.add(label)
    return labels, optional, closures


def call_labels(code: str, open_pos: int):
    end = find_close(code, open_pos)
    labels = []
    for arg in split_top(code[open_pos + 1:end]):
        m = re.match(r"\s*\\?\[?\s*([A-Za-z_]\w*)\s*:", arg)
        labels.append(m.group(1) if m else "_")
    return labels


def trailing_labels(code: str, close_pos: int) -> list[str]:
    """调用右括号之后的尾随闭包标签；不带标签的尾随闭包记为 ''"""
    out, pos = [], close_pos + 1
    while True:
        m = re.match(r"\s*(?:([A-Za-z_]\w*)\s*:)?\s*\{", code[pos:])
        if not m:
            break
        out.append(m.group(1) or "")
        pos = find_close(code, pos + m.end() - 1, "{", "}") + 1
    return out


def signature_accepts(sig, optional, closures, labels, trailing) -> bool:
    resolved = list(labels)
    for t in trailing:
        if t:
            resolved.append(t)
            continue
        # 不带标签的尾随闭包：对应最后一个尚未使用的闭包参数
        pick = ""
        for p in reversed(sig):
            if p in closures and p not in resolved:
                pick = p
                break
        resolved.append(pick)
    i = j = 0
    while j < len(resolved):
        if i >= len(sig):
            return False
        if sig[i] == resolved[j]:
            i += 1
            j += 1
        elif sig[i] in optional:
            i += 1
        else:
            return False
    return all(s in optional for s in sig[i:])


def is_layout_call(idx, name, trailing) -> bool:
    """Layout 协议的类型用尾随闭包传内容（callAsFunction(_ content:)）：
    最后一个不带标签的尾随闭包不是 init 的参数（2026-12-23，FlowLayout）。"""
    info = idx.types.get(name)
    return (info is not None and re.search(r"\bLayout\b", info.get("conforms", "")) is not None
            and bool(trailing) and trailing[-1] == "")


def main() -> int:
    try:
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    except Exception:
        pass
    ap = argparse.ArgumentParser(description="FamilyBills 调用点检查")
    ap.add_argument("--only", default="")
    ap.add_argument("--types", action="store_true", help="只检查 app 链 / 静态成员 / 枚举 case")
    ap.add_argument("--app-only", action="store_true", help="仅检查 FamilyBills 主目标（跳过 FamilyBillsTests）")
    args = ap.parse_args()

    everything = load_sources(include_tests=not args.app_only)
    idx = TypeIndex(everything)
    targets = everything if not args.only else {k: v for k, v in everything.items() if args.only in k}
    problems: list[str] = []

    app_members = idx.members("AppModel")
    static_re = re.compile(r"\b(" + "|".join(STATIC_TYPES) + r")\s*\.\s*([A-Za-z_]\w*)")
    case_re = re.compile(r"\b(" + "|".join(CASE_ENUMS) + r")\s*\.\s*([A-Za-z_]\w*)")
    chain_re = re.compile(r"app\s*((?:\?\s*\.|\.)\s*[A-Za-z_]\w*)+")
    call_re = re.compile(r"(?<![\w.])([A-Z]\w*)\s*(?:<[^<>\n]*>)?\s*\(")

    for rel in sorted(targets):
        code = everything[rel]

        for m in re.finditer(r"(?<![\w.])app\b", code):
            cm = chain_re.match(code, m.start())
            if not cm:
                continue
            names = re.findall(r"[A-Za-z_]\w*", cm.group(0))[1:]
            line = code.count("\n", 0, m.start()) + 1
            first = names[0]
            if first == "services":
                if len(names) < 2:
                    problems.append(f"{rel}:{line}: app.services 后缺少服务名")
                    continue
                svc_type = SERVICE_TYPES.get(names[1])
                if svc_type is None:
                    problems.append(f"{rel}:{line}: app.services.{names[1]} 不是契约里的服务")
                    continue
                if len(names) >= 3:
                    mem = idx.members(svc_type)
                    if mem is not None and names[2] not in mem:
                        problems.append(f"{rel}:{line}: {svc_type} 没有成员 / 方法 '{names[2]}'")
                continue
            if first in APP_MEMBERS:
                if len(names) >= 2:
                    mem = idx.members(APP_MEMBERS[first])
                    if mem is not None and names[1] not in mem:
                        problems.append(f"{rel}:{line}: {APP_MEMBERS[first]} 没有成员 / 方法 '{names[1]}'")
                continue
            if app_members is not None and first not in app_members:
                problems.append(f"{rel}:{line}: AppModel 没有成员 '{first}'")

        for m in static_re.finditer(code):
            mem = idx.members(m.group(1))
            if mem is not None and m.group(2) not in mem:
                line = code.count("\n", 0, m.start()) + 1
                problems.append(f"{rel}:{line}: {m.group(1)} 没有静态成员 '{m.group(2)}'")

        for m in case_re.finditer(code):
            if m.group(2) in NOT_CASES:
                continue
            mem = idx.members(m.group(1))
            if mem is not None and m.group(2) not in mem:
                line = code.count("\n", 0, m.start()) + 1
                problems.append(f"{rel}:{line}: {m.group(1)} 没有枚举 case '{m.group(2)}'")

        if args.types:
            continue
        for m in call_re.finditer(code):
            name = m.group(1)
            if name in SYSTEM_CALLS or name not in idx.types:
                continue
            sigs = idx.init_signatures(name)
            if sigs is None:
                continue
            open_pos = code.find("(", m.end() - 1)
            labels = call_labels(code, open_pos)
            trailing = trailing_labels(code, find_close(code, open_pos))
            if is_layout_call(idx, name, trailing):
                trailing = trailing[:-1]
            if not any(signature_accepts(sig, opt, clos, labels, trailing) for sig, opt, clos in sigs):
                line = code.count("\n", 0, m.start()) + 1
                shown = ("(" + ", ".join(labels) + ")"
                         + "".join(" {" + (t + ": " if t else "") + "…}" for t in trailing))
                avail = " ; ".join(
                    "(" + ", ".join(("*" if p in opt else "") + p for p in sig) + ")" for sig, opt, _c in sigs)
                problems.append(f"{rel}:{line}: 构造调用 '{name}{shown}' 与 init 不匹配；可用：{avail or '（无带参 init）'}")

    unique = sorted(set(problems))
    for p in unique:
        print("[USAGE]", p)
    print(f"\n调用点检查完成：检查 {len(targets)} 个文件，问题 {len(unique)} 个")
    return 1 if unique else 0


if __name__ == "__main__":
    sys.exit(main())
