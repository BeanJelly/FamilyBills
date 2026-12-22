#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""check_types 的作用域遍历：按作用域登记变量 / 参数 / 闭包参数，逐个核对成员链。"""
from __future__ import annotations

from check_types import ARRAY_CLOSURE, Checker, Scope, closure_params_of, labels_of
from ct_index import close_angle, own, read_type
from ct_lex import TYPE_KWS, UNKNOWN, element, parse_params, split_top_tokens, unwrap


class Walker(Checker):
    def run_file(self, path, tokens, match, global_names):
        self.toks, self.match, self.path = tokens, match, path
        scope = Scope()
        for name, ty in global_names.items():
            scope.declare(name, ty)
        self.walk(0, len(tokens), scope, [])

    def idx_of(self, tok):
        return self.toks.index(tok)

    # ------------------------------------------------------------------ 声明
    def declare(self, i, end, scope, stack):
        toks = self.toks
        nt = toks[i + 1] if i + 1 < end else None
        if nt is None or nt.kind != "id":
            return
        name, j, ty = nt.text, i + 2, None
        if j < end and toks[j].text == ":":
            ty, _ = read_type(toks, j + 1, end)
            if stack:
                own(ty, stack[-1])  # 类型标注里的简单名先按所在类型的嵌套类型解析
        elif j + 1 < end and toks[j].text == "=" and toks[j + 1].text != "=":
            ty, _ = self.infer(j + 1, end, scope, stack)
            if self.in_condition(i) and toks[j + 1].text != "nil":
                ty = unwrap(ty)  # if let / guard let x = 可选值：绑定出来的是解包后的值
        elif j < end and toks[j].text in ("{", ",", ")", "else"):
            # `if let x {` / `guard let x, … else` 简写：x 就是解包后的值
            base, _static = self.resolve(name, scope, stack)
            ty = unwrap(base) if base is not None else UNKNOWN
        if ty is not None:
            scope.declare(name, ty)

    def in_condition(self, i):
        """tokens[i] 是 `let`：判断它是否处在 if / guard / while 的条件里（条件绑定的值是解包后的）"""
        toks = self.toks
        k = self.prev(i)
        while k >= 0 and toks[k].text not in ("{", "}", ";"):
            if toks[k].text in ("if", "guard", "while"):
                return True
            if toks[k].kind == "nl":
                p2 = self.prev(k)
                if p2 < 0 or toks[p2].text != ",":
                    break
            k -= 1
        return False

    def for_binding(self, i, end, scope, stack):
        toks, j, names = self.toks, i + 1, []
        if j < end and toks[j].text == "case":
            j += 1
        if j < end and toks[j].text in ("let", "var"):
            j += 1
        if j < end and toks[j].text == "(" and j in self.match:
            close = self.match[j]
            names = [t.text for t in toks[j + 1:close] if t.kind == "id"]
            j = close + 1
        elif j < end and toks[j].kind == "id":
            names, j = [toks[j].text], j + 1
            if j < end and toks[j].text == ":":
                _, j = read_type(toks, j + 1, end)
        if j < end and toks[j].text == "in":
            ty, _ = self.infer(j + 1, end, scope, stack)
            for nm in names:
                scope.declare(nm, element(ty) if len(names) == 1 else UNKNOWN)
            return j + 1
        return i + 1

    # ------------------------------------------------------------------ 闭包参数类型
    def enclosing_open(self, idx):
        toks, d = self.toks, 0
        while idx >= 0:
            x = toks[idx].text
            if x in (")", "]", "}"):
                d += 1
            elif x in ("[", "{"):
                if d == 0:
                    return None
                d -= 1
            elif x == "(":
                if d == 0:
                    return idx
                d -= 1
            idx -= 1
        return None

    def closure_context(self, i, scope, stack):
        """tokens[i] == '{'：根据前面的调用推断闭包各参数的类型"""
        toks = self.toks
        p = self.prev(i)
        if p < 0:
            return []
        x = toks[p].text
        if x == ")":
            k = self.match.get(p)
            return self.call_closure(k, toks[k + 1:p], None, scope, stack) if k is not None else []
        if x == ":" and toks[p - 1].kind == "id":
            k = self.enclosing_open(p - 2)
            return self.call_closure(k, toks[k + 1:p - 1], toks[p - 1].text, scope, stack) if k is not None else []
        if toks[p].kind == "id" and p - 1 >= 0 and toks[p - 1].text in (".", "?."):
            return self.method_closure(p - 1, None, scope, stack)
        return []

    def call_closure(self, k, args, label, scope, stack):
        toks = self.toks
        q = self.prev(k)
        if q < 0 or toks[q].kind != "id":
            return []
        name = toks[q].text
        if q - 1 >= 0 and toks[q - 1].text in (".", "?."):
            return self.method_closure(q - 1, args, scope, stack)
        if name == "ForEach" and label is None:
            parts = split_top_tokens(args)
            if not parts:
                return []
            start = self.idx_of(parts[0][0])
            ty, _ = self.infer(start, k + 1 + len(args), scope, stack)
            return [element(ty)]
        local = self.local_type(name)
        if local is not None and local.kind != "enum":
            sigs = local.constructors()
        elif name in self.types and self.types[name].kind != "enum":
            sigs = self.types[name].constructors()
        elif name in self.index.globals:
            sigs = self.index.globals[name]
        else:
            return []
        provided = labels_of(args)
        cands = [f for f in sigs if (label is None or label in f.labels)
                 and all(l == "_" or l in f.labels for l in provided)]
        f = cands[0] if cands else (sigs[0] if len(sigs) == 1 else None)
        if f is None:
            return []
        if label is not None:
            return closure_params_of(f.ptypes[f.labels.index(label)]) or [] if label in f.labels else []
        for nm, ty in zip(f.labels, f.ptypes):
            cp = closure_params_of(ty)
            if cp is not None and nm not in provided:
                return cp
        return []

    def method_closure(self, dot, args, scope, stack):
        """`.name { … }` / `.name(…) { … }`：数组高阶方法或项目类型的方法闭包参数类型"""
        toks = self.toks
        name = toks[dot + 1].text
        s = dot - 1
        while s - 2 >= 0 and toks[s - 1].text in (".", "?.") and toks[s - 2].kind in ("id", "kw"):
            s -= 2
        receiver = None
        if s >= 0 and toks[s].kind in ("id", "kw") and (s == 0 or toks[s - 1].text not in (".", "?.")):
            receiver, _, _ = self.infer_postfix(s, dot, scope, stack)
        r = unwrap(receiver)
        if r is not None and r.kind in ("array", "set"):
            sig = ARRAY_CLOSURE.get(name)
            if sig is None:
                return []
            if name in ("first", "last", "index", "firstIndex") and args and not any(
                    l == "where" for l in labels_of(args)):
                return []
            return [element(r) if c == "e" else UNKNOWN for c in sig]
        if name == "onChange" and args:
            for part in split_top_tokens(args):
                if len(part) > 2 and part[0].text == "of" and part[1].text == ":":
                    start = self.idx_of(part[2])
                    ty, _ = self.infer(start, self.idx_of(part[-1]) + 1, scope, stack)
                    return [ty, ty]
        info = self.info_of(r) if r is not None else None
        if info is None or name not in info.funcs:
            return []
        provided = labels_of(args or [])
        # 重载逐个看：第一个重载推不出闭包参数（对应参数不是闭包），别的重载可能推得出；
        # 标签对不上的重载不参与（有实参标签时它是被调用的那个重载的判据）
        for f in info.funcs[name]:
            if any(l != "_" and l not in f.labels for l in provided):
                continue
            for nm, ty in zip(f.labels, f.ptypes):
                cp = closure_params_of(ty)
                if cp is not None and nm not in provided:
                    return cp
        return []

    def closure_params(self, i, end, scope, stack):
        toks = self.toks
        j = i + 1
        if j < end and toks[j].text == "[":
            j = self.match.get(j, j) + 1
        if j < end and toks[j].text == "@":
            j += 2
        names, ok = [], False
        if j < end and toks[j].text == "(" and j in self.match:
            close = self.match[j]
            for part in split_top_tokens(toks[j + 1:close]):
                ids = [t.text for t in part if t.kind == "id"]
                names.append(ids[0] if ids else "_")
            j = close + 1
            ok = j < end and toks[j].text == "in"
            if ok:
                j += 1
        else:
            k = j
            # `$0` 是匿名参数，不是参数表
            while k < end and ((toks[k].kind == "id" and not toks[k].text.startswith("$"))
                               or toks[k].text == "_"):
                names.append(toks[k].text)
                k += 1
                if k < end and toks[k].text == ":":
                    _, k = read_type(toks, k + 1, end)
                if k < end and toks[k].text == ",":
                    k += 1
                    continue
                break
            ok = k < end and toks[k].text == "in"
            if ok:
                j = k + 1
            elif names:
                return None  # 块的首个语句不是闭包参数表
        types = self.closure_context(i, scope, stack) or []
        out = []
        for idx, nm in enumerate(names):
            if nm != "_":
                out.append((nm, types[idx] if idx < len(types) else UNKNOWN))
        if not names:
            for idx in range(min(len(types), 4)):
                out.append((f"${idx}", types[idx]))
        return out

    # ------------------------------------------------------------------ 赋值类型
    def check_assign(self, i, e, scope, stack):
        """tokens[i] 是赋值号：被赋值的变量 / 属性 与 右边表达式 的类型明显不符就报告。
        声明（let / var）、条件绑定（if let x = …）、闭包参数默认值不核对。"""
        toks = self.toks
        p = self.prev(i)
        if p < 0 or toks[p].kind not in ("id", "kw"):
            return  # 下标 / 元组等左值不核对
        q = self.prev(p)
        if q >= 0 and toks[q].text in ("let", "var", ",", "in", ":"):
            return
        head = p
        while head - 2 >= 0 and toks[head - 1].text in (".", "?.") and toks[head - 2].kind in ("id", "kw"):
            head -= 2
        before = self.prev(head)
        if before >= 0 and toks[before].text in ("let", "var", ",", "in", "(", ":"):
            return
        target, j = self.chain(head, scope, stack, False, i)
        if j != i or target is None or target.kind == "unknown":
            return
        value, _ = self.infer(i + 1, e, scope, stack)
        label = "".join(t.text for t in toks[head: p + 1] if t.kind != "nl")
        self.type_mismatch(value, target, toks[i].line, f"赋值给 '{label}'", assign=True)

    # ------------------------------------------------------------------ switch 穷举
    def check_switch(self, i, e, scope, stack):
        """switch 的主题是工程内的枚举时：既没有 default、也没有覆盖全部 case 就报告"""
        toks, match = self.toks, self.match
        j, d = i + 1, 0
        while j < e and not (toks[j].text == "{" and d == 0):
            x = toks[j].text
            if x in ("(", "["):
                d += 1
            elif x in (")", "]"):
                d -= 1
            j += 1
        if j >= e or j == i + 1 or j not in match:
            return
        ty, _ = self.infer(i + 1, j, scope, stack)
        info = self.info_of(ty)
        if info is None or not info.cases:
            return
        close = match[j]
        covered, has_default, wildcard, depth, k = set(), False, False, 0, j + 1
        while k < close:
            x = toks[k].text
            if x in ("{", "(", "["):
                depth += 1
            elif x in ("}", ")", "]"):
                depth -= 1
            elif depth == 0 and x in ("case", "default"):
                has_default = has_default or x == "default"
                m, dd, where_seen = k + 1, 0, False
                while m < close:
                    y = toks[m].text
                    if y in ("(", "["):
                        dd += 1
                    elif y in (")", "]"):
                        dd -= 1
                    if dd == 0 and y in (":", "{"):  # `.a:` / `.a?:`（'?' 已在下面处理）
                        break
                    if dd == 0 and y == "?" and m + 1 < close and toks[m + 1].text == ":":
                        break
                    if dd == 0 and y == "where":
                        where_seen = True
                    if not where_seen and toks[m].kind == "id" and m > k + 1:
                        if toks[m - 1].text in (".", "?.") and y in info.cases:
                            covered.add(y)
                    if dd == 0 and y in ("let", "_", "is"):
                        wildcard = True
                    m += 1
                k = m
                continue
            k += 1
        missing = [c for c in info.cases if c not in covered]
        if missing and not has_default and not wildcard:
            self.report(toks[i].line, f"switch 没有穷举 '{info.name}' 的 case：{'、'.join(missing)}（也没有 default）")

    # ------------------------------------------------------------------ 遍历
    def walk(self, s, e, scope, stack, pending=None, init_track=None):
        toks, match = self.toks, self.match
        pend_params, pend_self = pending or (None, None)
        pend_init, track = None, init_track
        i = s
        while i < e:
            t = toks[i]
            kind, x = t.kind, t.text
            if kind == "nl":
                i += 1
                continue
            if track is not None and (kind == "id" or x in ("super", "self", "let", "var")):
                track.feed(i, e)
            if x == "{":
                close = match.get(i, e)
                child, stack2 = Scope(scope), stack
                params = pend_params
                if pend_self is not None:
                    for nm, p in pend_self.props.items():
                        child.declare(nm, p.ty)
                    for nm in pend_self.cases:
                        child.declare(nm, UNKNOWN)
                    stack2 = stack + [pend_self]
                elif params is None:
                    params = self.closure_params(i, e, scope, stack)
                for nm, ty in params or []:
                    child.declare(nm, ty)
                inner = None
                if pend_init is not None:
                    # init 体交给子 walk 跟踪初始化顺序
                    inner = InitTrack(self, pend_init[0], [nm for nm, _ty in params or []], pend_init[1])
                elif track is not None:
                    inner = track  # init 体内的嵌套块（if / else 等）：继续记录赋值，不再核对读取
                    inner.shallow = True
                prev_shallow = track.shallow if track is not None else None
                self.walk(i + 1, close, child, stack2, init_track=inner)
                if track is not None:
                    track.shallow = prev_shallow  # 退出嵌套块后恢复：后续语句的顺序核对继续生效
                if inner is not None and pend_init is not None:
                    inner.finish(toks[close].line)
                pend_params = pend_self = pend_init = None
                i = close + 1
                continue
            if x in TYPE_KWS and i + 1 < e and toks[i + 1].kind == "id":
                name = toks[i + 1].text
                # 嵌套类型优先按外层类型的 nested 解析，再退回全局索引
                pend_self = (stack[-1].nested.get(name) if stack else None) or self.types.get(name)
                j = i + 2
                while j < e and toks[j].text != "{":
                    j += 1
                i = j
                continue
            if x in ("func", "init") and i + 1 < e:
                if x == "init":
                    q = self.prev(i)
                    if q >= 0 and toks[q].text in (".", "?."):
                        i += 1  # `.init(…)` 是构造调用，不是 init 声明
                        continue
                j = i + 1
                if x == "func":
                    if toks[j].kind not in ("id", "kw"):
                        i += 1
                        continue
                    j += 1
                if j < e and toks[j].text == "<":
                    j = close_angle(toks, j)
                if j < e and toks[j].text == "(" and j in match:
                    _l, _o, ptypes, names = parse_params(toks[j + 1:match[j]])
                    pend_params = [(nm, ty) for nm, ty in zip(names, ptypes) if nm != "_"]
                    pend_self = None
                    pend_init = None
                    if (x == "init" and stack and toks[self.prev(i)].text != "convenience"
                            and match[j] + 1 < e):
                        pend_init = (stack[-1], toks[match[j] + 1].text in ("?", "!"))
                    i = match[j] + 1
                    continue
                i += 1
                continue
            if x in ("let", "var"):
                self.declare(i, e, scope, stack)
                i += 1
                continue
            if x == "for":
                i = self.for_binding(i, e, scope, stack)
                continue
            if x == "@":
                j = i + 2
                if j < e and toks[j].text == "(" and j in match:
                    j = match[j] + 1
                i = j
                continue
            if x == "switch":
                self.check_switch(i, e, scope, stack)
            if x == "=" and kind == "op":
                self.check_assign(i, e, scope, stack)
            # 成员链只在链头起步：前一个 token 是 '.' / '?.' 说明它在别的链中间，交给链头那次核对
            if kind == "id" and i + 1 < e and toks[i + 1].text in (".", "?."):
                q = self.prev(i)
                if q < 0 or toks[q].text not in (".", "?."):
                    self.chain(i, scope, stack, True, e)
            i += 1


class InitTrack:
    """init 体内的初始化顺序：Swift 要求全部存储属性赋初值之后才能使用 self
    （调用实例方法、读未初始化的属性、super.init）。"""

    def __init__(self, ck, info, params, failable):
        self.ck, self.info, self.failable = ck, info, failable
        self.unassigned = {p.name for p in info.stored_props()
                           if not p.has_default and not p.wrapped and not (p.is_var and p.ty.kind == "optional")}
        self.shadowed = set(params)
        self.done = False
        self.shallow = False  # 进入 init 体里的嵌套块后只记录赋值，不再核对读取 / 方法调用

    def left(self):
        return "、".join(sorted(self.unassigned))

    def feed(self, i, e):
        toks, ck = self.ck.toks, self.ck
        x = toks[i].text
        if self.done:
            return
        prev_i = ck.prev(i)
        prev = toks[prev_i].text if prev_i >= 0 else ""
        if x in ("self", "super") and i + 2 < e and toks[i + 1].text == "." and toks[i + 2].text == "init":
            if x == "super" and self.unassigned:
                ck.report(toks[i].line, "init 在 super.init() 之前还有存储属性没赋初值：" + self.left())
            self.done = True  # super.init() 之后 / 委托给本类型的另一个 init
            return
        if x in ("let", "var"):
            if i + 1 < e and toks[i + 1].kind == "id" and not self.shallow:
                self.shadowed.add(toks[i + 1].text)
            return
        if toks[i].kind != "id":
            return
        if prev in (".", "?."):
            base_i = ck.prev(prev_i)
            if base_i < 0 or toks[base_i].text != "self":
                return  # 别的对象的成员
        elif x in self.shadowed:
            return  # 同名的局部变量 / 参数
        if x in self.unassigned:
            if i + 1 < e and toks[i + 1].text == "=":
                self.unassigned.discard(x)
            elif not self.shallow:
                ck.report(toks[i].line, f"init 在给存储属性 '{x}' 赋初值之前就读到了它")
            return
        if self.shallow:
            return
        if i + 1 < e and toks[i + 1].text == "(" and x in self.info.funcs and self.unassigned:
            if not all(f.static for f in self.info.funcs[x]):
                ck.report(toks[i].line, f"init 在存储属性（{self.left()}）初始化之前调用了实例方法 '{x}'")

    def finish(self, line):
        if not self.done and not self.failable and self.unassigned:
            self.ck.report(line, "init 结束时存储属性还没赋初值：" + self.left())
