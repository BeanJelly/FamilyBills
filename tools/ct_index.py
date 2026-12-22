#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""check_types 的类型索引：从全仓源码收集每个类型的属性 / 方法 / 构造器 / 枚举 case / 嵌套类型，
以及文件级（全局）函数与常量。"""
from __future__ import annotations

from ct_lex import (MODIFIERS, TYPE_KWS, TYPE_STOP_OPS, Ty, UNKNOWN, parse_params, strip_nl,  # noqa: F401
                    ty_from_tokens)

WRAPPERS = {"State", "Binding", "FocusState", "Bindable", "Published", "ObservedObject", "StateObject",
            "EnvironmentObject", "Environment", "ScaledMetric", "AppStorage", "SceneStorage", "GestureState"}

#: 只以 extension 形式出现的系统类型（Color、Decimal…）：成员无法穷举，不做核对
KNOWN_PROTOCOLS = {
    "Codable", "Decodable", "Encodable", "Hashable", "Sendable", "Identifiable", "Equatable", "Comparable",
    "View", "UIViewControllerRepresentable", "UIViewRepresentable", "NSObjectProtocol", "UIApplicationDelegate",
    "UIImagePickerControllerDelegate", "UINavigationControllerDelegate", "URLSessionTaskDelegate",
    "ObservableObject", "Shape", "Transferable", "Error", "CustomStringConvertible",
}


def own(ty, info):
    """记录类型名所在的声明上下文（解析嵌套类型用）"""
    if ty is not None and ty.kind == "named":
        ty.owner = info


class Prop:
    __slots__ = ("name", "ty", "static", "has_default", "is_var", "stored", "wrapped", "private", "set_private")

    def __init__(self, name, ty, static=False, has_default=False, is_var=True, stored=True, wrapped=False,
                 private=False, set_private=False):
        self.name, self.ty, self.static = name, ty, static
        self.has_default, self.is_var, self.stored, self.wrapped, self.private = (
            has_default, is_var, stored, wrapped, private)
        self.set_private = set_private


class Func:
    __slots__ = ("name", "labels", "optional", "ptypes", "names", "ret", "static", "private")

    def __init__(self, name, labels, optional, ptypes, names, ret, static=False, private=False):
        self.name, self.labels, self.optional = name, labels, set(optional)
        self.ptypes, self.names, self.ret, self.static, self.private = ptypes, names, ret, static, private


class TypeInfo:
    def __init__(self, name, kind, path=""):
        self.name, self.kind, self.path = name, kind, path
        self.props: dict = {}      # 名称 → Prop
        self.funcs: dict = {}      # 名称 → [Func]
        self.inits: list = []      # [Func]
        self.cases: dict = {}      # case 名 → [载荷类型]
        self.nested: dict = {}     # 简单名 → TypeInfo（typealias 记为 None）
        self.generic = False
        self.order: list = []      # 声明顺序（memberwise init 用）
        self.supers: list = []     # 继承 / 遵从列表里的类型名
        self.external = False      # 只见到 extension、没见到本体（系统类型）
        self.from_nested = False   # 声明在别的类型体里
        self.generic_params: set = set()  # 泛型形参名（T、Content…）
        self.private = False         # private / fileprivate 声明：别的文件不能用
        self.open_world = False    # 有工程外的父类：成员不可能穷举，未知成员不报

    def stored_props(self):
        return [self.props[n] for n in self.order if n in self.props and self.props[n].stored
                and not self.props[n].static]

    def memberwise(self):
        """没有显式 init 的 struct 的成员构造器：let 带初值的属性不参与"""
        labels, optional, ptypes = [], set(), []
        for p in self.stored_props():
            if not p.is_var and p.has_default:
                continue
            labels.append(p.name)
            ptypes.append(p.ty)
            if p.has_default or (p.is_var and p.ty.kind == "optional"):
                optional.add(p.name)
        return Func("init", labels, optional, ptypes, list(labels), None)

    def constructors(self):
        if self.inits:
            return self.inits
        return [self.memberwise()] if self.kind == "struct" else [Func("init", [], set(), [], [], None)]


def close_angle(tokens, j):
    """从 '<' 起找到配对的 '>' 之后的位置"""
    d, n = 0, len(tokens)
    while j < n:
        x = tokens[j].text
        if x == "<":
            d += 1
        elif x == ">":
            if d > 0 and tokens[j - 1].text != "-":
                d -= 1
                if d == 0:
                    return j + 1
        elif x in (";", "{", "}"):
            return j
        j += 1
    return n


def read_type(tokens, p, e):
    """从 p 起读一段类型标注，返回 (Ty, 下一个下标)"""
    toks, d, a = [], 0, 0
    while p < e:
        t = tokens[p]
        x = t.text
        if t.kind == "nl":
            if d == 0 and a == 0:
                break
            p += 1
            continue
        if x in ("(", "["):
            d += 1
        elif x in (")", "]"):
            if d == 0:
                break
            d -= 1
        elif x == "<":
            if toks and toks[-1].kind in ("id", "kw"):
                a += 1
            else:
                break
        elif x == ">":
            if a > 0 and toks and toks[-1].text != "-":
                a -= 1
            else:
                break
        elif x == "{" or (d == 0 and a == 0 and x in TYPE_STOP_OPS):
            break
        toks.append(t)
        p += 1
        if d == 0 and a == 0 and (p >= e or tokens[p].kind == "nl"):
            break
    return ty_from_tokens(toks), p


def init_type(tokens) -> Ty:
    """由初始化表达式猜类型：Type( → Type；字面量按默认类型"""
    toks = strip_nl(tokens)
    if not toks:
        return UNKNOWN
    t0 = toks[0]
    if t0.kind == "id" and len(toks) > 1 and toks[1].text == "(" and t0.text[0].isupper():
        return Ty("named", t0.text)
    if t0.text == "[":
        return Ty("array", args=[UNKNOWN])
    if t0.kind == "str":
        return Ty("named", "String")
    if t0.text in ("true", "false"):
        return Ty("named", "Bool")
    if t0.kind == "num":
        return Ty("named", "Double" if "." in t0.text else "Int")
    return UNKNOWN


def init_tokens_end(tokens, j, e):
    """初始化表达式的结束下标：行尾（括号深度 0）或遇到块 '{'"""
    k, d = j, 0
    while k < e:
        u = tokens[k]
        if u.text in ("(", "["):
            d += 1
        elif u.text in (")", "]"):
            d -= 1
        elif u.text == "{":
            break
        if u.kind == "nl" and d == 0:
            break
        k += 1
    return k


def parse_members(info, tokens, match, s, e):
    """解析类型体（深度 1）的成员声明；函数体 / 访问器整块跳过"""
    i, depth, static, attrs, priv, set_priv = s, 0, False, [], False, False
    while i < e:
        t = tokens[i]
        x = t.text
        if t.kind == "nl":
            i += 1
            continue
        if x in ("(", "["):
            depth += 1
            i += 1
            continue
        if x in (")", "]"):
            depth -= 1
            i += 1
            continue
        if x == "{":
            if depth == 0:
                i = match.get(i, e) + 1
                static, attrs, priv, set_priv = False, [], False, False
            else:
                i += 1
            continue
        if x == "}" or depth > 0:
            i += 1
            continue
        if x == "@":
            name = tokens[i + 1].text if i + 1 < e else ""
            j = i + 2
            if j < e and tokens[j].text == "(":
                close = match.get(j, j)
                arg = strip_nl(tokens[j + 1:close])
                if name == "Environment" and arg and arg[0].kind == "id":
                    attrs.append("Environment:" + arg[0].text)
                j = close + 1
            attrs.append(name)
            i = j
            continue
        if x in MODIFIERS:
            if x == "static":
                static = True
            # fileprivate 在同一个文件内可用；这里只拦跨文件使用的 private
            if x == "private":
                if i + 1 < e and tokens[i + 1].text == "(":
                    set_priv = True  # private(set)：读在模块内可见，只有写是 private
                else:
                    priv = True
            i += 1
            continue
        if x in ("let", "var"):
            if i + 1 >= e or tokens[i + 1].kind != "id":
                i += 2
                continue
            name, j = tokens[i + 1].text, i + 2
            ty, has_default = None, False
            if j < e and tokens[j].text == ":":
                ty, j = read_type(tokens, j + 1, e)
            elif j < e and tokens[j].text == "=":
                has_default = True
                k = init_tokens_end(tokens, j + 1, e)
                ty = init_type(tokens[j + 1:k])
            if ty is None:
                for a in attrs:
                    if a.startswith("Environment:"):
                        ty = Ty("named", a.split(":", 1)[1])
            if j < e and tokens[j].text == "=":
                has_default = True
            if name not in info.props:
                info.order.append(name)
            # 紧跟 `{` 且首 token 是 didSet / willSet → 带观察器的存储属性；否则是计算属性（不需要 init 赋值）
            stored = True
            if not has_default and j < e and tokens[j].text == "{":
                k = j + 1
                while k < e and tokens[k].kind == "nl":
                    k += 1
                stored = k < e and tokens[k].text in ("didSet", "willSet")
            own(ty, info)
            info.props[name] = Prop(name, ty or UNKNOWN, static, has_default, x == "var", stored=stored,
                                    wrapped=any(a.split(":")[0] in WRAPPERS for a in attrs), private=priv,
                                    set_private=set_priv)
            static, attrs, priv, set_priv = False, [], False, False
            i = j
            continue
        if x == "func" and i + 1 < e and tokens[i + 1].kind in ("id", "kw"):
            fname, j = tokens[i + 1].text, i + 2
            if j < e and tokens[j].text == "<":
                j = close_angle(tokens, j)
            if j < e and tokens[j].text == "(":
                close = match.get(j)
                if close is not None:
                    labels, opt, ptypes, names = parse_params(tokens[j + 1:close])
                    k = close + 1
                    while k < e and tokens[k].text in ("async", "throws", "rethrows"):
                        k += 1
                    ret = UNKNOWN
                    if k < e and tokens[k].text == "->":
                        ret, k = read_type(tokens, k + 1, e)
                    own(ret, info)
                    for pt in ptypes:
                        own(pt, info)
                    info.funcs.setdefault(fname, []).append(
                        Func(fname, labels, opt, ptypes, names, ret, static, private=priv))
            static, attrs, priv, set_priv = False, [], False, False
            i += 1
            continue
        if x == "init" and i + 1 < e and tokens[i + 1].text in ("(", "<", "?", "!"):
            j = i + 1
            if tokens[j].text in ("?", "!"):
                j += 1  # 可失败构造器 init?(…) / init!(…)
            if j < e and tokens[j].text == "<":
                j = close_angle(tokens, j)
            if j < e and tokens[j].text == "(":
                close = match.get(j)
                if close is not None:
                    labels, opt, ptypes, names = parse_params(tokens[j + 1:close])
                    for pt in ptypes:
                        own(pt, info)
                    info.inits.append(Func("init", labels, opt, ptypes, names, None, private=priv))
            static, attrs, priv, set_priv = False, [], False, False
            i += 1
            continue
        if x == "case" and info.kind == "enum":
            k = i + 1
            while k < e and tokens[k].kind in ("id", "kw"):
                cname, ptypes = tokens[k].text, []
                k += 1
                if k < e and tokens[k].text == "(":
                    close = match.get(k)
                    if close is not None:
                        _, _, ptypes, _ = parse_params(tokens[k + 1:close])
                        for pt in ptypes:
                            own(pt, info)
                        k = close + 1
                info.cases[cname] = ptypes
                if k < e and tokens[k].text == ",":
                    k += 1
                    continue
                break
            i = k
            continue
        if x == "typealias" and i + 1 < e and tokens[i + 1].kind == "id":
            info.nested.setdefault(tokens[i + 1].text, None)
            i += 2
            continue
        if x in TYPE_KWS and i + 1 < e and tokens[i + 1].kind == "id":
            info.nested.setdefault(tokens[i + 1].text, None)
        i += 1


def depths(tokens):
    """每个 token 所在的花括号深度（用于识别文件级声明）"""
    out, d = [], 0
    for t in tokens:
        out.append(d)
        if t.text == "{":
            d += 1
        elif t.text == "}":
            d = max(0, d - 1)
    return out


class Index:
    def __init__(self, sources):
        """sources：{相对路径: (tokens, match)}"""
        self.types: dict = {}
        self.globals: dict = {}     # 全局函数名 → [Func]
        self.consts: dict = {}      # 全局常量名 → Ty
        # 各文件自己 private / fileprivate 声明的顶层类型：只在本文件可见，
        # 别的文件的同名类型（也是 private 桩）不参与本文件的查找
        self.privates: dict = {}    # 路径 → {类型名 → TypeInfo}
        for path, (tokens, match) in sources.items():
            self.index_file(path, tokens, match)
        for info in self.types.values():
            if info.kind == "extension":
                info.external = True
            elif info.kind == "class":
                info.open_world = any(s not in KNOWN_PROTOCOLS and s not in self.types for s in info.supers)

    def index_file(self, path, tokens, match):
        n, i, dep, stack = len(tokens), 0, depths(tokens), []
        while i < n:
            if stack and i > stack[-1][1]:
                stack.pop()
            t = tokens[i]
            if t.text in TYPE_KWS and i + 1 < n and tokens[i + 1].kind == "id":
                name, j = tokens[i + 1].text, i + 2
                if j < n and tokens[j].text == "<":
                    j = close_angle(tokens, j)
                k = j
                while k < n and tokens[k].text not in ("{", ";"):
                    k += 1
                if k >= n or tokens[k].text != "{" or k not in match:
                    i += 1
                    continue
                supers = []
                for part in _split_names(tokens[j:k]):
                    names = [t.text for t in part if t.kind in ("id", "kw")]
                    if names:
                        supers.append(names[0])
                is_private_decl = False
                q = i - 1
                while q >= 0 and tokens[q].kind == "nl":
                    q -= 1
                while q >= 0 and (tokens[q].text in MODIFIERS or tokens[q].text == "@"
                                  or (q > 0 and tokens[q - 1].text == "@")):
                    if tokens[q].text in ("private", "fileprivate"):
                        is_private_decl = True
                    q -= 1
                    while q >= 0 and tokens[q].kind == "nl":
                        q -= 1
                if t.text == "extension":
                    info = self.types.get(name)
                    if info is None:
                        info = TypeInfo(name, "extension", path)
                        self.types[name] = info
                else:
                    existing, nested_decl = self.types.get(name), dep[i] > 0
                    # 不同文件里的同名 private / fileprivate 顶层辅助类型（如多个测试文件里的 Mock 桩）互不干扰，不覆盖全局索引
                    private_shadow = is_private_decl and not nested_decl and existing is not None and existing.path != path
                    # 顶层声明总是占用简单名；嵌套类型与已有同名类型不是同一个，单独建一份、只经 Outer.nested 访问
                    fresh = (existing is None or existing.kind == "extension"
                             or private_shadow
                             or (nested_decl and existing.path != path)
                             or (not nested_decl and existing.from_nested))
                    if fresh:
                        info = TypeInfo(name, t.text, path)
                        if existing is not None and not nested_decl and not private_shadow and existing.kind == "extension":
                            info.props, info.funcs, info.inits, info.cases, info.order = (
                                existing.props, existing.funcs, existing.inits, existing.cases, existing.order)
                    else:
                        info = existing
                    if not private_shadow and (existing is None or not nested_decl):
                        self.types[name] = info
                    info.from_nested = nested_decl
                if is_private_decl:
                    info.private = True
                    if not nested_decl:
                        # 文件私有：记进 per-file 表。全局槽被先到的同名文件占用时，
                        # 后到的 private 声明（private_shadow）不覆盖全局索引，
                        # 但本文件的查找必须能拿到自己这份
                        self.privates.setdefault(path, {})[name] = info
                info.generic = tokens[i + 2].text == "<"
                if info.generic:
                    # 泛型形参名：<T: Decodable, U> → T、U
                    gp, prevx = set(), None
                    for u in tokens[i + 3: j - 1]:
                        if u.kind == "id" and prevx in ("<", ",", "in"):
                            gp.add(u.text)
                        if u.kind != "nl":
                            prevx = u.text
                    info.generic_params = gp
                if t.text != "extension":
                    info.supers = supers
                if stack:
                    stack[-1][0].nested[name] = info
                parse_members(info, tokens, match, k + 1, match[k])
                stack.append((info, match[k]))
                i = k + 1
                continue
            if dep[i] == 0 and i + 1 < n:
                nxt = tokens[i + 1]
                if t.text == "func" and nxt.kind in ("id", "kw"):
                    j = i + 2
                    if j < n and tokens[j].text == "<":
                        j = close_angle(tokens, j)
                    if j < n and tokens[j].text == "(" and j in match:
                        labels, opt, ptypes, names = parse_params(tokens[j + 1:match[j]])
                        k = match[j] + 1
                        while k < n and tokens[k].text in ("async", "throws", "rethrows"):
                            k += 1
                        ret = UNKNOWN
                        if k < n and tokens[k].text == "->":
                            ret, k = read_type(tokens, k + 1, n)
                        self.globals.setdefault(nxt.text, []).append(
                            Func(nxt.text, labels, opt, ptypes, names, ret))
                elif t.text in ("let", "var") and nxt.kind == "id":
                    ty, j = None, i + 2
                    if j < n and tokens[j].text == ":":
                        ty, j = read_type(tokens, j + 1, n)
                    elif j < n and tokens[j].text == "=":
                        ty = init_type(tokens[j + 1:init_tokens_end(tokens, j + 1, n)])
                    self.consts[nxt.text] = ty or UNKNOWN
            i += 1


def _split_names(toks):
    """继承列表：按顶层逗号切分"""
    from ct_lex import split_top_tokens

    return split_top_tokens(strip_nl(toks))
