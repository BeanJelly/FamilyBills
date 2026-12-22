#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
FamilyBills 成员 / 参数标签检查 —— 没有 Xcode 时的「轻量类型检查」。

给局部变量、函数参数、闭包参数、类型属性做类型推断，然后核对：
  1. 它们访问的成员（属性 / 方法 / 枚举 case / 嵌套类型）在真实声明里是否存在；
  2. 方法调用的参数标签是否与声明一致；
  3. `类型名.成员`（静态成员 / 枚举 case）是否存在。

能抓到的典型错误：transfer.noteText（Transfer 没有这个属性）、把 `(_ x:)` 写成 `(x:)`、
拼错的枚举 case。它只是词法级别的近似：推断不出类型的表达式一律跳过（不报）。

用法（仓库根目录）：
  python -I tools/check_types.py                 # 全量
  python -I tools/check_types.py --only Ledger   # 只报告路径包含 Ledger 的文件
退出码：有问题 → 1。输出以 [TYPES] 开头的每一行是一个问题（文件:行号: 说明）。
"""
from __future__ import annotations

import argparse
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from ct_index import Func, Index, close_angle, read_type  # noqa: E402
from ct_lex import (TYPE_KWS, Ty, UNKNOWN, element, lex, match_brackets, parse_params,  # noqa: E402
                    split_top_tokens, unwrap)

IMPLICIT = {"rawValue", "allCases", "hashValue", "description", "debugDescription", "self", "init",
            "Type", "encode", "from"}
#: 标准库 / SwiftUI 上常见的实例成员名：报「没有成员」时几乎总是误报（Optional.map、修饰符链等），一律放过
STDLIB_MEMBERS = {
    "map", "flatMap", "compactMap", "filter", "first", "last", "count", "isEmpty", "contains", "sorted",
    "forEach", "reduce", "joined", "prefix", "suffix", "drop", "index", "indices", "min", "max", "sum",
    "removeAll", "append", "insert", "keys", "values", "lowercased", "uppercased", "trimmingCharacters",
    "hasPrefix", "hasSuffix", "split", "replacingOccurrences", "range", "firstIndex", "lastIndex", "isEqual",
    "hash", "frame", "font", "foregroundColor", "padding", "background", "overlay", "disabled", "opacity",
    "cornerRadius", "fill", "stroke", "aspectRatio", "resizable", "scaledToFit", "clipShape", "contentShape",
    "offset", "rotationEffect", "shadow", "blur", "onAppear", "onTapGesture", "gesture", "sheet", "task",
    "alert", "confirmationDialog", "id", "tag", "accessibilityLabel", "accessibilityHidden", "hidden",
    "layoutPriority", "zIndex", "bold", "italic", "weight", "monospacedDigit", "lineLimit",
    "multilineTextAlignment", "fixedSize", "symbolRenderingMode", "tint", "buttonStyle", "textContentType",
    "keyboardType", "focused", "submitLabel", "autocorrectionDisabled", "textInputAutocapitalization",
    "privacyRedacted", "glassEffect", "glassCapsule", "glassPill", "cardSurface",
    "listRowSeparator", "listRowInsets", "listStyle", "scrollContentBackground", "navigationTitle",
    "navigationBarTitleDisplayMode", "toolbar", "refreshable", "searchable", "sensoryFeedback",
    "interactiveDismissDisabled", "presentationDetents", "presentationDragIndicator", "ignoresSafeArea",
    "safeAreaInset",
}
SYSTEM_TYPES = {"String", "Int", "Double", "Float", "Bool", "Decimal", "Date", "URL", "Data",
                "CGFloat", "Character", "UUID"}
ARRAY_CLOSURE = {"map": "e", "compactMap": "e", "filter": "e", "contains": "e", "allSatisfy": "e",
                 "forEach": "e", "drop": "e", "prefix": "e", "removeAll": "e", "sorted": "ee",
                 "sort": "ee", "min": "ee", "max": "ee", "reduce": "?e"}
BIN_BOOL = {"&&", "||", "==", "!=", "<", ">", "<=", ">="}
#: 数值类型之间不做区分（整数字面量 / 变量可以按需转换，推断也分不清）
NUMERIC = {"Int", "Double", "CGFloat", "Float", "Decimal"}
#: 遵从这些协议的类型可以由字面量构造，字面量实参不算类型不符
LITERALABLE = {"ExpressibleByStringLiteral", "ExpressibleByIntegerLiteral", "ExpressibleByBooleanLiteral",
               "ExpressibleByFloatLiteral", "ExpressibleByArrayLiteral", "ExpressibleByDictionaryLiteral",
               "ExpressibleByNilLiteral", "ExpressibleByUnicodeScalarLiteral",
               "ExpressibleByExtendedGraphemeClusterLiteral"}


class Scope:
    __slots__ = ("parent", "names")

    def __init__(self, parent=None):
        self.parent, self.names = parent, {}

    def declare(self, name, ty):
        self.names[name] = ty

    def lookup(self, name):
        s = self
        while s is not None:
            if name in s.names:
                return s.names[name]
            s = s.parent
        return None


def closure_params_of(ty):
    fn = unwrap(ty)
    return list(fn.args) if fn is not None and fn.kind == "func" else None


def labels_of(args):
    labels = []
    for part in split_top_tokens(args):
        labels.append(part[0].text if len(part) > 1 and part[0].kind in ("id", "kw")
                      and part[1].text == ":" else "_")
    return labels


def accepts(f: Func, labels, trailing) -> bool:
    clos = {l for l, t in zip(f.labels, f.ptypes) if closure_params_of(t) is not None}
    resolved = list(labels)
    for t in trailing:
        if t:
            resolved.append(t)
            continue
        pick = ""
        for p in reversed(f.labels):
            if p in clos and p not in resolved:
                pick = p
                break
        resolved.append(pick)
    i = j = 0
    while j < len(resolved):
        if i >= len(f.labels):
            return False
        if f.labels[i] == resolved[j]:
            i += 1
            j += 1
        elif f.labels[i] in f.optional:
            i += 1
        else:
            return False
    return all(s in f.optional or s in clos for s in f.labels[i:])


def subscript_result(container, key):
    """容器[下标] 的类型：字典按键取值，数组 / 集合取元素"""
    c = unwrap(container)
    if c is None:
        return UNKNOWN
    if c.kind == "dict":
        k = unwrap(key)
        if (c.args and k is not None and k.kind == "named" and c.args[0].kind == "named"
                and k.name == c.args[0].name):
            return c.args[1] if len(c.args) > 1 else UNKNOWN
        return UNKNOWN
    if c.kind in ("array", "set"):
        return c.args[0] if c.args else UNKNOWN
    return UNKNOWN


def show_func(f: Func) -> str:
    return "(" + ", ".join(("*" if l in f.optional else "") + l for l in f.labels) + ")"


class Checker:
    def __init__(self, index: Index):
        self.index, self.types, self.reports = index, index.types, []
        self.toks, self.match, self.path = [], {}, ""
        self.cur_scope, self.cur_stack = None, []
        self._seen = set()

    # ------------------------------------------------------------------ 基础
    def report(self, line, message):
        key = (self.path, line, message)
        if key not in self._seen:
            self._seen.add(key)
            self.reports.append(f"[TYPES] {self.path}:{line}: {message}")

    def named(self, name):
        return Ty("named", name)

    def local_type(self, name):
        """本文件里 private / fileprivate 声明的顶层类型：同名时优先于全局索引里别的文件那份"""
        return self.index.privates.get(self.path, {}).get(name)

    def info_of(self, ty):
        ty = unwrap(ty)
        if ty is None or ty.kind != "named":
            return None
        if ty.owner is not None:
            nested = ty.owner.nested.get(ty.name)
            if nested is not None:
                return nested
        info = self.local_type(ty.name)
        if info is None:
            info = self.types.get(ty.name)
        return None if info is not None and info.external else info

    def prev(self, i):
        j = i - 1
        while j >= 0 and self.toks[j].kind == "nl":
            j -= 1
        return j

    def resolve(self, name, scope, stack):
        """标识符 → (类型, 是否静态上下文)；类型为 None 表示解析不了"""
        ty = scope.lookup(name)
        if ty is not None:
            return ty, False
        if name == "self" and stack:
            return self.named(stack[-1].name), False
        for info in reversed(stack):
            p = info.props.get(name)
            if p is not None:
                return p.ty, p.static
            if name in info.funcs:
                return UNKNOWN, all(f.static for f in info.funcs[name])
            if name in info.cases:
                return self.named(info.name), True
            nested = info.nested.get(name)
            if nested is not None:
                return self.named(nested.name), True
        if self.local_type(name) is not None:
            return self.named(name), True
        info = self.types.get(name)
        if info is not None and not info.external:
            if info.private and info.path != self.path and getattr(self, "reporting", False):
                self.report(getattr(self, "cur_line", 0),
                            f"类型 '{name}' 在 {info.path.split('/')[-1]} 里是 private，不能在这个文件里使用")
            return self.named(name), True
        if name in self.index.consts:
            return self.index.consts[name], False
        return None, False

    def match_overload(self, funcs, args, trailing):
        labels = labels_of(args)
        for f in funcs:
            if accepts(f, labels, trailing):
                return f
        return None

    def trailing_labels(self, close):
        toks, n = self.toks, len(self.toks)
        j = close + 1
        while j < n and toks[j].kind == "nl":
            j += 1
        if j >= n:
            return []
        if toks[j].text == "{":
            return [""]
        if toks[j].kind == "id" and j + 2 < n and toks[j + 1].text == ":" and toks[j + 2].text == "{":
            return [toks[j].text]
        return []

    # ------------------------------------------------------------------ 成员链
    def member_step(self, ty, static, j, end, check=False):
        """tokens[j] 是 '.' 或 '?.'；返回 (类型, static, 新下标, 成员是否存在)"""
        toks = self.toks
        member = toks[j + 1].text
        info = self.info_of(ty)
        k = j + 2
        while k < end and toks[k].kind == "nl":
            k += 1
        is_call, close = False, None
        if k < end and toks[k].text == "<":
            c = close_angle(toks, k)
            if c < end and toks[c].text == "(":
                k = c
        if k < end and toks[k].text == "(" and k in self.match:
            close = self.match[k]
            is_call = close < end
        if info is None:
            base = unwrap(ty)
            if base is not None and base.kind in ("array", "set") and member in ("first", "last") and not is_call:
                return Ty("optional", args=[element(base)]), False, k, True
            if base is not None and base.kind in ("array", "set") and member in ARRAY_CLOSURE:
                if is_call:
                    close = self.match[k]
                else:
                    close = k - 1
                return UNKNOWN, False, close + 1, True
            return UNKNOWN, False, k, True
        funcs = [f for f in info.funcs.get(member, []) if f.static] if static else info.funcs.get(member, [])
        p = info.props.get(member)
        if static:
            exists = member in info.cases or bool(funcs) or (p is not None and p.static) or member in info.nested
        else:
            exists = p is not None or bool(funcs)
        nested_decl = info.nested.get(member)
        if check and info.path != self.path and exists:
            # 访问级别：private / fileprivate 的成员不能在别的文件里用
            if p is not None and p.private:
                self.report(toks[j + 1].line, f"{info.name} 的 '{member}' 是 private，不能在别的文件里访问")
            elif (p is not None and p.set_private and k < end and toks[k].text == "="
                  and not (k + 1 < end and toks[k + 1].text == "=")):
                self.report(toks[j + 1].line, f"{info.name} 的 '{member}' 是 private(set)，不能在别的文件里赋值")
            elif not p and funcs and all(f.private for f in funcs):
                self.report(toks[j + 1].line, f"{info.name} 的方法 '{member}' 是 private，不能在别的文件里调用")
            elif nested_decl is not None and nested_decl.private:
                self.report(toks[j + 1].line, f"{info.name} 里嵌套的 '{member}' 是 private，不能在别的文件里使用")
        if not exists and member not in IMPLICIT and member not in STDLIB_MEMBERS and not info.open_world:
            return UNKNOWN, False, j, False
        if not exists:
            return UNKNOWN, False, k, True  # 标准库成员 / 开放世界的类型（有工程外的父类）：不核对
        if is_call:
            has_closure = any(closure_params_of(t) is not None for f in funcs for t in f.ptypes)
            trailing = self.trailing_labels(close) if has_closure else []
            if funcs:
                f = self.match_overload(funcs, toks[k + 1:close], trailing)
                if f is None and check:
                    shown = ("(" + ", ".join(l if l == "_" else l + ":" for l in labels_of(toks[k + 1:close])) + ")"
                             + "".join(" {" + (tr or "") + "…}" for tr in trailing))
                    self.report(toks[j + 1].line, f"{info.name} 没有方法 '{member}{shown}'；可用："
                                + " ; ".join(show_func(g) for g in funcs))
                elif f is not None and check:
                    self.check_arg_types(f, k + 1, close, toks[j + 1].line, member)
                return (f.ret if f is not None else UNKNOWN), False, close + 1, True
            fn = unwrap(p.ty) if p is not None else None
            return (fn.ret if fn is not None and fn.kind == "func" else UNKNOWN), False, close + 1, True
        if member in info.cases and static:
            return self.named(info.name), False, k, True
        if p is not None:
            return p.ty, False, k, True  # 取到的是值：之后按实例成员核对
        nested = info.nested.get(member)
        if nested is not None:
            return self.named(nested.name), True, k, True
        if funcs:
            return Ty("func", args=list(funcs[0].ptypes), ret=funcs[0].ret), False, k, True
        return UNKNOWN, False, k, True

    def chain(self, i, scope, stack, report, end):
        """从标识符 tokens[i] 起沿 `.` / `?.` 核对成员链；返回 (类型, 结束下标)"""
        toks = self.toks
        name = toks[i].text
        result = self.resolve(name, scope, stack)
        ty, static = result
        self.reporting = report
        self.cur_scope, self.cur_stack = scope, stack
        self.cur_line = toks[i].line
        j = i + 1
        while ty is not None and ty.kind != "unknown" and j + 1 < end and toks[j].text in (".", "?."):
            if toks[j + 1].kind not in ("id", "kw"):
                break
            info = self.info_of(ty)
            ty, static, j, ok = self.member_step(ty, static, j, end, check=report)
            if not ok:
                if report and info is not None:
                    self.report(toks[j + 1].line,
                                f"'{name}'（{info.name}）没有成员 '{toks[j + 1].text}'")
                break
        return ty, j

    # ------------------------------------------------------------------ 实参类型
    def arg_segments(self, s, e):
        """把实参 token 区间 [s, e) 切成每一段的 (起, 止)"""
        segs, d, a, start = [], 0, 0, s
        for i in range(s, e):
            x = self.toks[i].text
            if x in ("(", "[", "{"):
                d += 1
            elif x in (")", "]", "}"):
                d -= 1
            elif x == "<" and i > s and self.toks[i - 1].kind in ("id", "kw") and self.toks[i - 1].text[:1].isupper():
                a += 1
            elif x == ">" and a > 0 and self.toks[i - 1].text != "-":
                a -= 1
            if x == "," and d == 0 and a == 0:
                segs.append((start, i))
                start = i + 1
        if start < e:
            segs.append((start, e))
        return segs

    def check_arg_types(self, f: Func, s, e, line, member):
        """方法调用的每个实参：推断出的类型与形参声明明显不符就报告"""
        segs = [sg for sg in self.arg_segments(s, e) if any(t.kind != "nl" for t in self.toks[sg[0]:sg[1]])]
        exprs = []
        for start, stop in segs:
            j = start
            while j < stop and self.toks[j].kind == "nl":
                j += 1
            if j + 1 < stop and self.toks[j].kind in ("id", "kw") and self.toks[j + 1].text == ":":
                j += 2
            exprs.append((j, stop))
        # 按声明顺序对齐，跳过调用里省略掉的可选参数
        i = j = 0
        while j < len(exprs):
            if i >= len(f.labels):
                return
            arg_labels = labels_of(self.toks[segs[j][0]:segs[j][1]])[0]
            if f.labels[i] == arg_labels:
                es, ee = exprs[j]
                if es < ee:
                    aty, _ = self.infer(es, ee, self.cur_scope, self.cur_stack)
                    self.type_mismatch(aty, f.ptypes[i], line, f"'{member}' 的参数 '{f.labels[i]}'")
                i += 1
                j += 1
            elif f.labels[i] in f.optional:
                i += 1
            else:
                return

    def type_mismatch(self, aty, pty, line, what, assign=False):
        """右边（实参 / 赋值右侧）的类型 aty 与左边（形参 / 被赋值目标）的类型 pty 明显不符就报告"""
        right, left = ("右边", "目标") if assign else ("实参", "声明")
        a, p = unwrap(aty), unwrap(pty)
        if a is None or p is None or a.kind == "unknown" or p.kind == "unknown":
            return
        if a.kind == "named" and ((len(a.name) == 1 and a.name.isupper())
                                  or a.name in ("Value", "Key", "Element")):
            return  # 右边是泛型占位（T、Dictionary 的 Value…），推断不出具体类型
        if p.kind == "named" and len(p.name) == 1 and p.name.isupper():
            return  # 泛型函数的形参 T、U…
        if p.kind == "named" and p.owner is not None and (
                p.name in p.owner.generic_params
                or (p.name in p.owner.nested and p.owner.nested[p.name] is None)):
            return  # 泛型形参 / typealias：解析不出具体类型，不比对
        if aty.kind == "optional" and pty.kind != "optional" and a.kind == "named" and p.kind == "named" \
                and a.name == p.name and p.name in ("String", "Int", "Bool", "Double", "Decimal", "Date", "Data"):
            self.report(line, f"{what}：{left}是非可选的 {p.name}，{right}却是 {a.name}?"
                                + ("（可选值不能直接赋给非可选的变量 / 属性）" if assign
                                   else "（可选值不能直接传给非可选参数）"))
            return
        if a.kind == "named" and p.kind == "named":
            if a.name == p.name:
                return
            ainfo, pinfo = self.info_of(a), self.info_of(p)
            a_num, p_num = a.name in NUMERIC, p.name in NUMERIC
            if a_num and p_num:
                return
            scalars = {"String", "Int", "Bool", "Double", "CGFloat", "Float", "Decimal", "Date", "Data", "URL"}
            bad = ((ainfo is not None and pinfo is not None)
                   or (ainfo is not None and p.name in scalars)
                   or (pinfo is not None and a.name in scalars and not any(s in LITERALABLE for s in pinfo.supers))
                   or (a.name in ("String", "Bool") and p.name in scalars - NUMERIC - {"String", "Bool"})
                   or (p.name in ("String", "Bool") and a.name in scalars - NUMERIC - {"String", "Bool"}))
            if bad:
                self.report(line, f"{what} 的{right}类型是 {a.name}，{left}却是 {p.name}")
            return
        if a.kind in ("array", "set", "dict") and p.kind == "named":
            self.report(line, f"{what} 的{right}是一个集合，{left}却是 {p.name}")
            return
        if p.kind in ("array", "set", "dict") and a.kind == "named":
            self.report(line, f"{what} 的{right}类型是 {a.name}，{left}却是 {p}")
            return
        if a.kind == "array" and p.kind == "array":
            self.type_mismatch(a.args[0] if a.args else UNKNOWN, p.args[0] if p.args else UNKNOWN, line, what, assign)

    # ------------------------------------------------------------------ 表达式类型推断
    def infer(self, p, end, scope, stack):
        ty, p = self.infer_unary(p, end, scope, stack)
        toks = self.toks
        while p < end:
            while p < end and toks[p].kind == "nl":
                p += 1
            if p >= end:
                break
            x = toks[p].text
            if x == "??":
                ty2, p = self.infer_unary(p + 1, end, scope, stack)
                if ty.kind == "optional":
                    ty = ty.args[0]
                elif ty.kind == "unknown":
                    ty = ty2
                continue
            if x == "?" and (p + 1 >= end or toks[p + 1].text != ":"):
                a, p = self.infer(p + 1, end, scope, stack)
                if p < end and toks[p].text == ":":
                    p += 1
                b, p = self.infer(p, end, scope, stack)
                ty = a if a.kind != "unknown" else b
                continue
            if x in BIN_BOOL or x in ("+", "-", "*", "/", "%"):
                ty2, p = self.infer_unary(p + 1, end, scope, stack)
                if x in BIN_BOOL:
                    ty = self.named("Bool")
                elif ty.kind == "unknown":
                    ty = ty2
                continue
            break
        return ty, p

    def infer_unary(self, p, end, scope, stack):
        toks = self.toks
        while p < end and toks[p].kind == "nl":
            p += 1
        if p >= end:
            return UNKNOWN, p
        x = toks[p].text
        if x in ("try", "await"):
            p += 1
            if p < end and toks[p].text in ("?", "!"):
                p += 1
            return self.infer_unary(p, end, scope, stack)
        if x in ("-", "+", "!", "~", "&", "*"):
            return self.infer_unary(p + 1, end, scope, stack)
        ty, p, _static = self.infer_postfix(p, end, scope, stack)
        return ty, p

    def infer_postfix(self, p, end, scope, stack):
        toks = self.toks
        ty, p, static = self.infer_primary(p, end, scope, stack)
        while p < end:
            while p < end and toks[p].kind == "nl":
                p += 1
            if p >= end:
                break
            x = toks[p].text
            if x in (".", "?.") and p + 1 < end and toks[p + 1].kind in ("id", "kw"):
                ty, static, p, _ok = self.member_step(ty, static, p, end)
                continue
            if x == "(" and p in self.match and self.match[p] < end:
                ty = ty.ret if ty.kind == "func" else UNKNOWN
                p = self.match[p] + 1
                continue
            if x == "!":
                ty = unwrap(ty)
                p += 1
                continue
            if x == "as":
                q = p + 1
                if q < end and toks[q].text in ("?", "!"):
                    q += 1
                ty, p = read_type(toks, q, end)
                continue
            if x == "[" and p in self.match and self.match[p] < end:
                close = self.match[p]
                key, _ = self.infer(p + 1, close, scope, stack)
                ty = subscript_result(ty, key)
                p = close + 1
                continue
            if x == "{" and p in self.match and self.match[p] < end:
                p = self.match[p] + 1
                continue
            break
        return ty, p, static

    def infer_primary(self, p, end, scope, stack):
        toks = self.toks
        while p < end and toks[p].kind == "nl":
            p += 1
        if p >= end:
            return UNKNOWN, p, False
        t = toks[p]
        x = t.text
        if x in ("(", "[", "{"):
            close = self.match.get(p)
            if close is None or close >= end:
                return UNKNOWN, p + 1, False
            if x == "(":
                ty, q = self.infer(p + 1, close, scope, stack)
                if any(u.text == "," for u in toks[q:close]):
                    ty = UNKNOWN
                return ty, close + 1, False
            if x == "[":
                parts = split_top_tokens(toks[p + 1:close])
                et = UNKNOWN
                for part in parts[:4]:
                    if len(part) > 1 and part[0].kind == "id" and part[1].text == ":":
                        return Ty("dict", args=[UNKNOWN, UNKNOWN]), close + 1, False
                    if part:
                        start = p + 1 + toks[p + 1:close].index(part[0])
                        et, _ = self.infer(start, close, scope, stack)
                        if et.kind != "unknown":
                            break
                return Ty("array", args=[et]), close + 1, False
            return UNKNOWN, close + 1, False
        if t.kind == "str":
            return self.named("String"), p + 1, False
        if t.kind == "num":
            return self.named("Double" if "." in x else "Int"), p + 1, False
        if x in ("true", "false"):
            return self.named("Bool"), p + 1, False
        if x == "nil":
            return Ty("optional", args=[UNKNOWN]), p + 1, False
        if x == "self":
            return (self.named(stack[-1].name) if stack else UNKNOWN), p + 1, False
        if x == ".":
            q = p + 1
            if q < end and toks[q].text in ("(", "[") and q in self.match and self.match[q] < end:
                q = self.match[q] + 1
            else:
                q += 1
            return UNKNOWN, q, False
        if t.kind == "id" or (t.kind == "kw" and x == "init"):
            q = p + 1
            if q < end and toks[q].text == "(" and q in self.match and self.match[q] < end:
                close = self.match[q]
                info = self.local_type(x)
                if info is None:
                    info = self.types.get(x)
                if x == "Array":
                    ty, _ = self.infer(q + 1, close, scope, stack)
                    return Ty("array", args=[ty]), close + 1, False
                if info is not None and info.kind != "enum":
                    return (UNKNOWN if info.generic else self.named(x)), close + 1, False
                if info is None and x in self.index.globals:
                    f = self.match_overload(self.index.globals[x], toks[q + 1:close], self.trailing_labels(close))
                    return (f.ret if f is not None else UNKNOWN), close + 1, False
                return (self.named(x) if x in SYSTEM_TYPES else UNKNOWN), close + 1, False
            ty, static = self.resolve(x, scope, stack)
            return (ty if ty is not None else UNKNOWN), q, static
        return UNKNOWN, p + 1, False


# ---------------------------------------------------------------------- 入口
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(ROOT, "FamilyBills")
TESTS_SRC = os.path.join(ROOT, "FamilyBillsTests")


def load_sources(include_tests: bool = True):
    out = {}
    roots = [SRC]
    if include_tests and os.path.isdir(TESTS_SRC):
        roots.append(TESTS_SRC)
    for root_dir in roots:
        for base, _dirs, names in os.walk(root_dir):
            for nm in sorted(names):
                if nm.endswith(".swift"):
                    path = os.path.join(base, nm)
                    rel = os.path.relpath(path, ROOT).replace("\\", "/")
                    with open(path, "r", encoding="utf-8") as fh:
                        toks = lex(fh.read())
                    out[rel] = (toks, match_brackets(toks))
    return out


def main() -> int:
    try:
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    except Exception:
        pass
    ap = argparse.ArgumentParser(description="FamilyBills 成员 / 参数标签检查")
    ap.add_argument("--only", default="", help="只报告路径包含该子串的文件")
    ap.add_argument("--dump", default="", help="打印某个类型的索引信息（调试用）")
    ap.add_argument("--app-only", action="store_true", help="仅检查 FamilyBills 主目标（跳过 FamilyBillsTests）")
    args = ap.parse_args()
    sources = load_sources(include_tests=not args.app_only)
    index = Index(sources)
    if args.dump:
        info = index.types.get(args.dump)
        if info is None:
            print("未找到类型", args.dump)
            return 1
        print(f"{info.kind} {info.name}（{info.path}）")
        for nm, p in info.props.items():
            print(f"  var {nm}: {p.ty}{' [static]' if p.static else ''}")
        for nm, fs in info.funcs.items():
            for f in fs:
                print(f"  func {nm}{show_func(f)} -> {f.ret}{' [static]' if f.static else ''}")
        for f in info.inits:
            print("  init" + show_func(f))
        for nm, pays in info.cases.items():
            print(f"  case {nm}({', '.join(repr(p) for p in pays)})")
        return 0
    from ct_walk import Walker  # 延迟导入：ct_walk 依赖本模块

    walker = Walker(index)
    for rel in sorted(sources):
        tokens, match = sources[rel]
        walker.run_file(rel, tokens, match, index.consts)
    problems = [r for r in walker.reports if not args.only or args.only in r]
    for line in problems:
        print(line)
    print(f"\n成员 / 标签检查完成：检查 {len(sources)} 个文件，问题 {len(problems)} 个")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
