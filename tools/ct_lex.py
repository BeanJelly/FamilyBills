#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""check_types 的基础设施：词法分析、类型表示、类型字符串解析、参数表解析。"""
from __future__ import annotations

import re

KEYWORDS = {
    "associatedtype", "class", "deinit", "enum", "extension", "fileprivate", "func", "import", "init",
    "inout", "internal", "let", "open", "operator", "private", "precedencegroup", "protocol", "public",
    "rethrows", "static", "struct", "subscript", "typealias", "var", "break", "case", "catch", "continue",
    "default", "defer", "do", "else", "fallthrough", "for", "guard", "if", "in", "repeat", "return",
    "throw", "switch", "where", "while", "as", "false", "is", "nil", "self", "Self", "super", "throws",
    "true", "try", "await", "async", "some", "any", "borrowing", "consuming", "isolation", "indirect",
}
TYPE_KWS = {"struct", "class", "enum", "protocol", "extension", "actor"}
MODIFIERS = {
    "public", "private", "fileprivate", "internal", "open", "final", "override", "mutating", "weak",
    "lazy", "required", "convenience", "dynamic", "nonisolated", "unowned", "borrowing", "consuming",
    "static", "class",
}
OPS = ["...", "..<", "?.", "??", "->", "==", "!=", "<=", ">=", "&&", "||", "+=", "-=", "*=", "/=", "%=",
       "<<", ">>", "&+", "&-", "&*"]
TYPE_STOP_OPS = {"=", ",", ";", "&&", "||", "+", "-", "*", "/", "%", "!", "==", "!=", "<=", ">=",
                 "?=", ":", "??"}


class Tok:
    __slots__ = ("kind", "text", "line")

    def __init__(self, kind, text, line):
        self.kind, self.text, self.line = kind, text, line

    def __repr__(self):
        return self.text


def _string_open(src: str, i: int):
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


def lex(src: str) -> list:
    """Swift 源码 → token 列表。字符串整体记为一个 'str' token；插值里的代码只用于括号配平，不产出 token。"""
    toks, n, i, line = [], len(src), 0, 1
    mode = None            # None / (引号串, hash 数量)
    saved_modes, interp_depths, depth, interp_level = [], [], 0, 0
    while i < n:
        c = src[i]
        if mode is None:
            if src.startswith("//", i):
                j = src.find("\n", i)
                i = n if j < 0 else j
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
                mode = (quote, hashes)
                if interp_level == 0:
                    toks.append(Tok("str", quote, line))
                i += span
                continue
            if c == "\n":
                if interp_level == 0:
                    toks.append(Tok("nl", "\n", line))
                line += 1
                i += 1
                continue
            if c.isspace():
                i += 1
                continue
            if c.isalpha() or c in "_$":
                j = i + 1
                while j < n and (src[j].isalnum() or src[j] in "_$"):
                    j += 1
                word = src[i:j]
                if interp_level == 0:
                    toks.append(Tok("kw" if (word in KEYWORDS and c != "$") else "id", word, line))
                i = j
                continue
            if c.isdigit():
                j = i + 1
                while j < n and (src[j].isalnum() or src[j] in "._"):
                    j += 1
                if interp_level == 0:
                    toks.append(Tok("num", src[i:j], line))
                i = j
                continue
            if c == "`":
                j = src.find("`", i + 1)
                if interp_level == 0 and j > 0:
                    toks.append(Tok("id", src[i + 1:j], line))
                i = (j if j > 0 else i) + 1
                continue
            text = None
            for op in OPS:
                if src.startswith(op, i):
                    text = op
                    break
            if text is None:
                text = c
            if text in "([{":
                depth += 1
            elif text in ")]}":
                if text == ")" and interp_depths and depth == interp_depths[-1]:
                    interp_depths.pop()
                    depth -= 1
                    interp_level -= 1
                    mode = saved_modes.pop()
                    i += 1
                    continue
                depth -= 1
            if interp_level == 0:
                toks.append(Tok("op", text, line))
            i += len(text)
            continue
        # —— 字符串内 ——
        quote, hashes = mode
        esc_prefix = "\\" + ("#" * hashes)
        if src.startswith(esc_prefix + "(", i):
            saved_modes.append(mode)
            depth += 1
            interp_depths.append(depth)
            interp_level += 1
            mode = None
            i += len(esc_prefix) + 1
            continue
        if c == "\\":
            if src[i + 1: i + 2] == "\n":
                line += 1
            i += len(esc_prefix) + 1 if hashes else 2
            continue
        closing = quote + ("#" * hashes)
        if src.startswith(closing, i):
            mode = None
            i += len(closing)
            continue
        if c == "\n":
            if quote == '"':
                mode = None  # 未闭合的字符串：按行尾结束，避免后面全部被吞掉
            line += 1
        i += 1
    return toks


def match_brackets(tokens: list) -> dict:
    """括号配对：开括号下标 → 闭括号下标，闭括号下标 → 开括号下标"""
    pairs, stack = {}, []
    for idx, t in enumerate(tokens):
        if t.text in ("(", "[", "{"):
            stack.append(idx)
        elif t.text in (")", "]", "}"):
            if stack:
                o = stack.pop()
                if (tokens[o].text, t.text) in (("(", ")"), ("[", "]"), ("{", "}")):
                    pairs[o], pairs[idx] = idx, o
    return pairs


def strip_nl(toks):
    return [t for t in toks if t.kind != "nl"]


def split_top_tokens(toks, sep=","):
    """按顶层分隔符切分 token 列表（括号、泛型尖括号内的分隔符不算）。
    泛型尖括号只认「大写开头的类型名 <」：`a > b` 这类比较不影响深度"""
    out, cur, d, a = [], [], 0, 0
    for t in toks:
        x = t.text
        if x in ("(", "[", "{"):
            d += 1
        elif x in (")", "]", "}"):
            d -= 1
        elif x == "<" and cur and cur[-1].kind in ("id", "kw") and cur[-1].text[:1].isupper():
            a += 1
        elif x == ">" and a > 0 and cur and cur[-1].text != "-":
            a -= 1
        if x == sep and d == 0 and a == 0:
            out.append(cur)
            cur = []
        else:
            cur.append(t)
    if cur:
        out.append(cur)
    return [strip_nl(p) for p in out if strip_nl(p)]


def canon(toks) -> str:
    """token 列表 → 规范化的类型字符串"""
    s, prev = "", None
    for t in toks:
        need = prev is not None and (
            (prev.kind in ("id", "kw", "num") and (t.kind in ("id", "kw", "num") or t.text in ("(", "<")))
            or t.text == "->" or prev.text == "->" or t.text == "@")
        if need:
            s += " "
        s += t.text
        prev = t
    return s


class Ty:
    """类型：named / optional / array / dict / set / func / tuple / unknown
    owner：该类型名出现在哪个类型的声明里（用于解析嵌套类型，如 Features.Settlement）"""
    __slots__ = ("kind", "name", "args", "ret", "owner")

    def __init__(self, kind, name=None, args=None, ret=None):
        self.kind, self.name, self.args, self.ret, self.owner = kind, name, args or [], ret, None

    def __repr__(self):
        if self.kind == "named":
            return self.name
        if self.kind == "optional":
            return repr(self.args[0]) + "?"
        if self.kind == "array":
            return "[" + repr(self.args[0]) + "]"
        if self.kind == "func":
            return "(" + ", ".join(repr(a) for a in self.args) + ") -> " + repr(self.ret)
        return self.kind


UNKNOWN = Ty("unknown")


def unwrap(ty):
    if ty is not None and ty.kind == "optional":
        return ty.args[0]
    return ty


def element(ty):
    ty = unwrap(ty)
    if ty is None or ty.kind not in ("array", "dict", "set"):
        return UNKNOWN
    return ty.args[0] if ty.args else UNKNOWN


def _find_close(s, i, open_c, close_c):
    d = 0
    for j in range(i, len(s)):
        if s[j] == open_c:
            d += 1
        elif s[j] == close_c:
            d -= 1
            if d == 0:
                return j
    return len(s) - 1


def _split(s, sep):
    out, cur, d = [], "", 0
    for k, c in enumerate(s):
        if c in "([<":
            d += 1
        elif c in ")]>":
            if not (c == ">" and k > 0 and s[k - 1] == "-"):
                d -= 1
        if c == sep and d == 0:
            out.append(cur)
            cur = ""
        else:
            cur += c
    out.append(cur)
    return [x.strip() for x in out if x.strip()]


def ty_from_string(s: str) -> Ty:
    s = re.sub(r"@\w+\s*", "", s.replace("`", "")).strip()
    for kw in ("inout", "escaping", "borrowing", "consuming", "__shared"):
        s = re.sub(r"^\s*" + kw + r"\s+", "", s)
    if not s:
        return UNKNOWN
    if s.startswith("some ") or s.startswith("any ") or s == "some" or s == "any":
        return UNKNOWN
    if (s.endswith("?") or s.endswith("!")) and not s.endswith("-> ?"):
        inner = ty_from_string(s[:-1])
        return inner if inner.kind == "optional" else Ty("optional", args=[inner])
    if s.startswith("[") and _find_close(s, 0, "[", "]") == len(s) - 1:
        parts = _split(s[1:-1], ":")
        if len(parts) == 2:
            return Ty("dict", args=[ty_from_string(p) for p in parts])
        return Ty("array", args=[ty_from_string(s[1:-1])])
    if s.startswith("("):
        close = _find_close(s, 0, "(", ")")
        inner, rest = s[1:close], s[close + 1:].strip()
        if rest.startswith("->"):
            params = [ty_from_string(re.sub(r"^\w+\s*:\s*", "", p)) for p in _split(inner, ",")]
            return Ty("func", args=params, ret=ty_from_string(rest[2:]))
        if not rest:
            return Ty("tuple", args=[ty_from_string(re.sub(r"^\w+\s*:\s*", "", p)) for p in _split(inner, ",")])
        return UNKNOWN
    m = re.match(r"^([A-Za-z_]\w*)\s*(?:<(.*)>)?$", s, re.S)
    if not m:
        return UNKNOWN
    name, args_s = m.group(1), m.group(2)
    args = [ty_from_string(p) for p in _split(args_s, ",")] if args_s is not None else []
    if name in ("Array", "Set"):
        return Ty("array" if name == "Array" else "set", args=args[:1] or [UNKNOWN])
    if name == "Dictionary":
        return Ty("dict", args=args[:2] or [UNKNOWN, UNKNOWN])
    if name == "Optional":
        return Ty("optional", args=args[:1] or [UNKNOWN])
    return Ty("named", name, args)


def ty_from_tokens(toks) -> Ty:
    return ty_from_string(canon(toks))


def parse_params(toks):
    """形参表 → (外部标签, 可省略标签, 类型, 内部名)"""
    labels, optional, ptypes, names = [], set(), [], []
    for part in split_top_tokens(toks):
        k = 0
        while k < len(part) and part[k].text == "@":
            k += 2
            if k < len(part) and part[k].text == "(":
                d = 0
                while k < len(part):
                    if part[k].text == "(":
                        d += 1
                    elif part[k].text == ")":
                        d -= 1
                        if d == 0:
                            k += 1
                            break
                    k += 1
        if k >= len(part):
            continue
        t0, label, name = part[k], "_", "_"
        # 外部参数标签可以是关键字（`for tab:`、`in range:`）
        is_name = t0.kind == "id" or (t0.kind == "kw" and t0.text not in ("inout", "escaping", "borrowing", "consuming"))
        if t0.text == "_":
            k += 1
            if k + 1 < len(part) and part[k].kind in ("id", "kw") and part[k + 1].text == ":":
                name, k = part[k].text, k + 1
        elif is_name and k + 1 < len(part) and part[k + 1].text == ":":
            label = name = t0.text
            k += 1
        elif is_name and k + 2 < len(part) and part[k + 1].kind in ("id", "kw") and part[k + 2].text == ":":
            label, name, k = t0.text, part[k + 1].text, k + 1
        else:
            continue
        if k < len(part) and part[k].kind == "id":
            k += 1  # 跳过内部参数名（`label internal: Type`）
        if k < len(part) and part[k].text == ":":
            k += 1
        else:
            continue
        tt, d, a = [], 0, 0
        while k < len(part):
            u = part[k].text
            if u in ("(", "["):
                d += 1
            elif u in (")", "]"):
                d -= 1
            elif u == "<" and tt and tt[-1].kind == "id" and tt[-1].text[:1].isupper():
                a += 1
            elif u == ">" and a > 0 and tt and tt[-1].text != "-":
                a -= 1
            if u == "=" and d == 0:
                optional.add(label)
                break
            if u in ("inout", "escaping", "borrowing", "consuming", "__shared"):
                k += 1
                continue
            tt.append(part[k])
            k += 1
        labels.append(label)
        names.append(name)
        ptypes.append(ty_from_tokens(tt))
    return labels, optional, ptypes, names
