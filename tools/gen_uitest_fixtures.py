#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""从 Core/Models 的 Swift 定义自动生成「界面截图用的假数据」。

开发机没有 Xcode，界面只能靠 CI 在模拟器里截图来看。截图时不能连真实服务器，
所以 DEBUG 构建在带 -uitest 启动参数时，把所有接口请求交给 UITestStub 回答，
回答内容就是本脚本生成的 JSON（写进 FamilyBills/App/UITestFixtures+Generated.swift）。

用法（仓库根目录）：python -I tools/gen_uitest_fixtures.py [--list]
  --list  只打印解析出来的类型和字段，不写文件
"""
from __future__ import annotations

import base64
import datetime
import json
import os
import random
import re
import struct
import sys
import zlib
from decimal import Decimal, InvalidOperation, ROUND_HALF_UP

TOOLS = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, TOOLS)
from ct_lex import lex, match_brackets  # noqa: E402

ROOT = os.path.dirname(TOOLS)
MODELS = os.path.join(ROOT, "FamilyBills", "Core", "Models")
OUT = os.path.join(ROOT, "FamilyBills", "App", "UITestFixtures+Generated.swift")


class Field:
    def __init__(self, name: str, type_text: str, default: str | None):
        self.name, self.type, self.default = name, type_text, default

    def __repr__(self):
        return f"{self.name}:{self.type}" + (f"={self.default}" if self.default else "")


class TypeInfo:
    def __init__(self, kind: str, name: str, inherits: list[str]):
        self.kind, self.name, self.inherits = kind, name, inherits
        self.fields: list[Field] = []
        self.cases: list[tuple[str, str | None]] = []

    @property
    def decodable(self) -> bool:
        return any(base in ("Codable", "Decodable") for base in self.inherits)

    def __repr__(self):
        return f"{self.kind} {self.name}: {self.fields}"


def read_type(tokens, start, end):
    """从 tokens[start] 起读一个类型标注；返回 (类型文本, 结束下标)。
    括号 / 泛型成对时跨行读；深度为 0 时遇到换行、`=`、`;`、`{`、下一个 let / var 就停。"""
    depth, parts, i = 0, [], start
    while i < end:
        t = tokens[i]
        text = t.text
        if text in ("(", "[", "<"):
            depth += 1
        elif text in (")", "]", ">"):
            if depth == 0:
                break
            depth -= 1
        elif depth == 0 and (t.kind == "nl" or text in ("=", ";", "{", "}") or (t.kind == "kw" and t.text in ("let", "var"))):
            break
        parts.append(text)
        i += 1
    return " ".join(parts), i


def skip_static(tokens, index):
    """tokens[index] 是 let / var：判断它是不是 static（static 前后可能夹着访问修饰符或属性宏）。"""
    k, steps = index - 1, 0
    while k >= 0 and steps < 6:
        text = tokens[k].text
        if text == "static":
            return True
        if text in ("private", "fileprivate", "public", "internal", "weak", "unowned", "final",
                    "lazy", "override", "nonisolated", "@"):
            k, steps = k - 1, steps + 1
            continue
        if text == ")":
            depth = 0
            while k >= 0:
                if tokens[k].text == ")":
                    depth += 1
                elif tokens[k].text == "(":
                    depth -= 1
                    if depth == 0:
                        break
                k -= 1
            k, steps = k - 2, steps + 1
            continue
        if tokens[k].kind == "id" and k > 0 and tokens[k - 1].text == "@":
            k, steps = k - 2, steps + 1
            continue
        break
    return False


def _skip_string(src: str, i: int) -> int:
    """src[i] 起若是字符串字面量（普通 / \"\"\"三引号 / #\"…\"#原始串），返回结束定界符之后的位置；不是则原样返回 i。"""
    n = len(src)
    hashes = 0
    j = i
    while j < n and src[j] == "#":
        hashes += 1
        j += 1
    if j >= n or src[j] != '"':
        return i
    if src.startswith('"""', j):
        closing, j = '"""' + "#" * hashes, j + 3
    else:
        closing, j = '"' + "#" * hashes, j + 1
    while j < n:
        if hashes == 0 and src[j] == "\\":
            j += 2  # 普通串里的 \" 不会结束字符串；原始串里反斜杠没有转义力
            continue
        if src.startswith(closing, j):
            return j + len(closing)
        j += 1
    return n


def brace_body(src: str, open_at: int) -> str:
    """src[open_at] 是 '{'：返回花括号内的正文（跳过字符串与注释里的括号）。"""
    depth, i, n = 0, open_at, len(src)
    while i < n:
        if src.startswith("//", i):
            i = src.find("\n", i)
            i = n if i < 0 else i
            continue
        if src.startswith("/*", i):
            i = src.find("*/", i + 2)
            i = n if i < 0 else i + 2
            continue
        c = src[i]
        if c == '"' or c == "#":
            nxt = _skip_string(src, i)
            if nxt != i:
                i = nxt
                continue
        if c == "{":
            depth += 1
        elif c == "}":
            depth -= 1
            if depth == 0:
                return src[open_at + 1:i]
        i += 1
    return src[open_at + 1:]


def collect():
    types: dict[str, TypeInfo] = {}
    sources = [os.path.join(MODELS, name) for name in sorted(os.listdir(MODELS)) if name.endswith(".swift")]
    # Features 定义在服务层文件里
    sources.append(os.path.join(ROOT, "FamilyBills", "Core", "Services", "FeaturesStore.swift"))
    for path in sources:
        src = open(path, encoding="utf-8").read()
        tokens = lex(src)
        match = match_brackets(tokens)

        def walk(lo, hi, prefix):
            i = lo
            while i < hi:
                t = tokens[i]
                if t.kind != "kw" or t.text not in ("struct", "enum", "final", "class"):
                    i += 1
                    continue
                kind, j = t.text, i + 1
                if kind == "final":
                    if j >= hi or tokens[j].kind != "kw" or tokens[j].text != "class":
                        i += 1
                        continue
                    kind, j = "class", j + 1
                if j >= hi or tokens[j].kind != "id":
                    i += 1
                    continue
                full = prefix + tokens[j].text
                inherits, k = [], j + 1
                mode = False
                while k < hi and tokens[k].text not in ("{", ";"):
                    if tokens[k].text == ":":
                        mode = True
                    elif tokens[k].text == "where":
                        mode = False
                    elif tokens[k].text == ",":
                        pass
                    elif mode and tokens[k].kind == "id":
                        inherits.append(tokens[k].text)
                    k += 1
                info = TypeInfo(kind, full, inherits)
                types[full] = info
                if k < hi and tokens[k].text == "{" and k in match:
                    close = match[k]
                    walk(k + 1, close, full + ".")
                    if kind == "enum":
                        # 词法分析不保留字符串内容，case 与原始值直接从源码正文里读。
                        # 按行号定位这个 enum 的正文：enum 名可能出现在更早的注释或别的同名声明里，
                        # src.index("enum " + name) 会命中第一个出现处（嵌套同名类型时必错）
                        open_at = None
                        for em in re.finditer(r"\benum\s+" + re.escape(tokens[j].text) + r"\b", src):
                            if src.count("\n", 0, em.start()) + 1 == t.line:
                                open_at = src.index("{", em.end())
                                break
                        if open_at is not None:
                            body_src = brace_body(src, open_at)
                            # case a, b = "y" 这类逗号分隔的多个 case 逐段取；关联值 case 只取名字
                            info.cases = []
                            for cm in re.finditer(r"\bcase\s+([^\n]+)", body_src):
                                for part in cm.group(1).split(","):
                                    pm = re.match(
                                        r"\s*(?:indirect\s+)?([A-Za-z_]\w*)\s*(?:=\s*\"([^\"]*)\")?", part)
                                    if pm:
                                        info.cases.append((pm.group(1), pm.group(2) or None))
                        i = close + 1
                        continue
                    m = k + 1
                    while m < close:
                        tk = tokens[m]
                        if tk.kind == "kw" and tk.text in ("struct", "enum", "class", "final", "actor"):
                            # 嵌套类型的声明体不是外层类型的字段：整段跳过
                            q = m
                            while q < close and tokens[q].text != "{":
                                q += 1
                            if q < close and q in match:
                                m = match[q] + 1
                                continue
                            m += 1
                            continue
                        # 枚举的 case 在上面 kind == "enum" 分支已经整块处理过（那里 continue 了），
                        # 走到这里的一定是 struct / class，只看字段
                        if tk.kind == "kw" and tk.text in ("let", "var") and not skip_static(tokens, m):
                            if m + 1 < close and tokens[m + 1].kind == "id":
                                fname, p = tokens[m + 1].text, m + 2
                                ftype, default = "", None
                                if p < close and tokens[p].text == ":":
                                    ftype, p = read_type(tokens, p + 1, close)
                                if p < close and tokens[p].text == "=":
                                    q, d = p + 1, 0
                                    while q < close:
                                        x = tokens[q].text
                                        if x in ("(", "["):
                                            d += 1
                                        elif x in (")", "]"):
                                            d -= 1
                                        elif x in (";", "}") and d == 0:
                                            break
                                        q += 1
                                    default = " ".join(x.text for x in tokens[p + 1:q])
                                nxt = tokens[p].text if p < close else ""
                                # 紧跟 { 只有以 didSet / willSet 开头才是带观察器的存储属性；
                                # 真计算属性不进 JSON，跳过
                                observed = False
                                if nxt == "{":
                                    k = p + 1
                                    while k < close and tokens[k].kind == "nl":
                                        k += 1
                                    observed = k < close and tokens[k].text in ("didSet", "willSet")
                                if ftype and (nxt != "{" or observed):
                                    info.fields.append(Field(fname, ftype, default))
                                elif not ftype and default is not None:
                                    info.fields.append(Field(fname, "", default))
                                m = p + 1
                                continue
                            m += 1
                            continue
                        m += 1
                    i = close + 1
                    continue
                i = k

        walk(0, len(tokens), "")
    return types


SKIP = object()
# --today=YYYY-MM-DD：用指定「今天」生成（验证月初 / 月末等边界日期），缺省用真实今天
_today_arg = next((a.split("=", 1)[1] for a in sys.argv[1:] if a.startswith("--today=")), None)
# 「今天」按北京时间算：App 的 LedgerDate.today() 用的是上海时区，而 CI 的 runner 是 UTC——
# 北京时间 0–8 点跑截图时 UTC 还是前一天，假数据的日期就会比 App 里显示的「今天」晚一天
#（运行 #78：订阅页按假数据算「6 天后」，周期账单页按 App 的今天算「5 天后」）。--today= 仍然优先。
SHANGHAI = datetime.timezone(datetime.timedelta(hours=8))
TODAY = (datetime.date.fromisoformat(_today_arg) if _today_arg
         else datetime.datetime.now(SHANGHAI).date())
YEAR, MONTH = TODAY.year, TODAY.month
rng = random.Random(20261211)

MEMBERS = [
    {"id": 1, "username": "hel", "nickname": "Hel"},
    {"id": 2, "username": "wife", "nickname": "老婆"},
]
CATEGORY_SEEDS = [
    # 居住：房租是每月固定项（见 month_entries），这里的小额区间是物业费 / 水电燃气这类日常支出
    ("居住", "house", "#c4a16d", "EXPENSE", (60, 420)),
    ("购物", "shopping-bag", "#be92a8", "EXPENSE", (39, 980)),
    ("交通", "train", "#8da7c4", "EXPENSE", (3, 68)),
    ("买菜", "carrot", "#80a17e", "EXPENSE", (6, 128)),
    ("餐饮", "utensils", "#cd956a", "EXPENSE", (8, 186)),
    ("日用", "coffee", "#b59a7a", "EXPENSE", (12, 268)),
    ("娱乐", "gamepad", "#89aab0", "EXPENSE", (20, 299)),
    ("人情", "gift", "#d391a6", "EXPENSE", (50, 800)),
    ("医疗", "heart-pulse", "#c98484", "EXPENSE", (10, 320)),
    ("其他", "shapes", "#9aa39d", "EXPENSE", (5, 120)),
    ("工资", "briefcase", "#3ecf9a", "INCOME", (8000, 26000)),
    ("理财", "trending-up", "#4cc3d4", "INCOME", (20, 600)),
    # 结算类的三个收入分类照后端的全局种子分类（退款 104 / 报销回款 106 / 代垫收回 107）：后端的分类列表
    # 会把它们一并返回，真实家庭的分类表里一定有。只用在下面写死的几笔流水上，不随机生成，所以没有金额区间
    ("退款", "rotate-ccw", "#92a87b", "INCOME", (0, 0)),
    ("报销回款", "receipt", "#8fa3a0", "INCOME", (0, 0)),
    ("代垫收回", "hand-coins", "#8fa3b0", "INCOME", (0, 0)),
]
CATEGORIES = [
    {"id": i + 1, "type": c[3], "name": c[0], "icon": c[1], "color": c[2], "sortOrder": i + 1, "familyId": None}
    for i, c in enumerate(CATEGORY_SEEDS)
]
CAT_BY_NAME = {c["name"]: c for c in CATEGORIES}
REFUND_CAT = CAT_BY_NAME["退款"]
REIMBURSE_CAT = CAT_BY_NAME["报销回款"]
ADVANCE_RETURN_CAT = CAT_BY_NAME["代垫收回"]
ACCOUNTS = [
    {"id": 1, "name": "招商银行", "icon": "landmark", "color": "#c0392b", "type": "ASSET"},
    {"id": 2, "name": "微信钱包", "icon": "smartphone", "color": "#22c55e", "type": "ASSET"},
    {"id": 3, "name": "支付宝", "icon": "wallet", "color": "#1677ff", "type": "ASSET"},
    {"id": 4, "name": "信用卡", "icon": "credit-card", "color": "#8e6fd8", "type": "CREDIT"},
]
# 每个分类自己的备注（以前是所有分类共用一池备注，账单里会出现「娱乐 · 感冒药」「购物 · 话费充值」）。
# 备注里出现的 #标签 只用 TAGS 里有的那几个。
NOTE_POOLS = {
    "餐饮": [None, None, "午饭", "和朋友聚餐 #聚会", "外卖", "面食"],
    "买菜": [None, None, "周末买菜", "水果", "生鲜", "超市采购 #囤货"],
    "交通": [None, None, "地铁通勤 #通勤", "打车", "公交", "共享单车", "停车费"],
    "购物": [None, None, "衣服", "鞋子", "网购日用品", "给家里添了个小家电", "家居收纳",
           "一份比较长的备注，用来检查两行截断是否正常工作，再加几个字 #长文本"],
    "日用": [None, None, "纸巾和洗衣液", "洗漱用品", "日用杂货 #囤货"],
    "娱乐": [None, None, "电影票两张 #约会", "游戏充值", "视频会员", "景点门票"],
    "人情": [None, None, "给爸妈买的东西 #人情", "朋友的生日礼物 #人情", "份子钱"],
    "医疗": [None, None, "感冒药", "挂号费", "维生素", "创可贴"],
    "其他": [None, None, "快递费", "复印费", "各种杂项"],
    "居住": [None, None, "物业费", "水电燃气费", "宽带费"],
}

# 餐饮的备注还要和时刻搭：早上才是「早餐」，上午和下午两三点不是「晚饭」「火锅」。按发生时刻选池子
MEAL_POOLS = {
    "morning": [None, None, "早餐", "包子豆浆", "咖啡和面包"],
    "noon": NOTE_POOLS["餐饮"],
    "afternoon": [None, None, "外卖", "和朋友聚餐 #聚会", "咖啡和面包"],
    "evening": [None, None, "晚饭", "和朋友聚餐 #聚会", "外卖", "火锅"],
}
# 「#团购」是周期规则的备注，也是一个标签（规则每周一自动记一笔，标签页的使用次数是按备注实算的）
TAGS = ["囤货", "聚会", "约会", "人情", "通勤", "长文本", "退货", "团购"]

# 金额跟着备注走。以前金额只按分类的范围抽、和备注无关，账单里出现过「和朋友聚餐 ¥8.01」「创可贴 ¥279.29」
# 「共享单车 ¥65.84」「包子豆浆 ¥178.75」。写了备注的账目按备注自己的范围重新抽一次（同样偏小：
# 多数是小额，偶尔大额）；没写备注的照旧用分类的范围。键是备注原文（含 #标签）
NOTE_AMOUNTS = {
    "地铁通勤 #通勤": (2, 10), "公交": (1, 6), "共享单车": (1.5, 6), "停车费": (5, 30), "打车": (12, 60),
    "早餐": (5, 30), "包子豆浆": (4, 16), "咖啡和面包": (12, 42),
    "午饭": (12, 55), "外卖": (14, 60), "面食": (9, 38), "晚饭": (18, 110), "和朋友聚餐 #聚会": (60, 320),
    "火锅": (70, 280),
    "周末买菜": (30, 150), "水果": (8, 60), "生鲜": (15, 90), "超市采购 #囤货": (40, 200),
    "衣服": (99, 899), "鞋子": (120, 799), "网购日用品": (35, 220), "给家里添了个小家电": (129, 1999),
    "家居收纳": (25, 200), "一份比较长的备注，用来检查两行截断是否正常工作，再加几个字 #长文本": (39, 500),
    "纸巾和洗衣液": (18, 110), "洗漱用品": (22, 130), "日用杂货 #囤货": (15, 120),
    "电影票两张 #约会": (55, 150), "游戏充值": (25, 328), "视频会员": (15, 198), "景点门票": (40, 300),
    "给爸妈买的东西 #人情": (150, 1200), "朋友的生日礼物 #人情": (80, 450), "份子钱": (200, 1600),
    "感冒药": (14, 68), "挂号费": (10, 50), "维生素": (45, 260), "创可贴": (6, 25),
    "快递费": (6, 28), "复印费": (3, 20), "各种杂项": (8, 90),
    "物业费": (120, 480), "水电燃气费": (60, 380), "宽带费": (50, 160),
}
# 一天里不太会来两次的备注（午饭、通勤这种一天几笔是常事，不在此列）：同一天同一个分类里尽量不重复
OCCASIONAL_NOTES = {
    "给家里添了个小家电", "份子钱", "朋友的生日礼物 #人情", "给爸妈买的东西 #人情", "景点门票", "电影票两张 #约会",
}
_notes_of_day = {}

# 周期规则里「到期自动记」的三条扣款 (备注, 分类, 金额, 付到哪个账户, 时, 分)；房租和两份工资在
# month_entries 里另外记。已经到期的每一期都要在账单里——以前只登记了规则，账单里却一笔都没有，
# 周期账单页还写着「到期自动记」
RECURRING_CHARGES = [
    ("自动续费", "娱乐", "25.00", ACCOUNTS[2], 9, 5),
    ("健身卡", "医疗", "2400.00", ACCOUNTS[0], 10, 20),
    ("#团购", "买菜", "80.00", ACCOUNTS[1], 18, 30),
]
# 这些备注的账目是规则 / 固定项生成的：不能被当成退款 / 报销的来源，也不能挪进回收站
FIXED_NOTES = {"房租", "Hel 的工资", "老婆的工资", "基金收益"} | {row[0] for row in RECURRING_CHARGES}
# 退款的来源不同，说法也不同：衣服鞋子才谈「尺码」
REFUND_NOTES = {2: "尺码不合适，退货退款 #退货", 1: "不想要了，退货退款 #退货", 0: "退货退款 #退货"}
# 「朋友小王」那笔垫付已经收回的部分：账单里要有一笔「代垫收回」，应收详情里的回款记录说的就是它
ADVANCE_RETURN = {"daysAgo": 1, "amount": "100.00", "note": "先还一部分", "member": MEMBERS[1],
                  "account": ACCOUNTS[1], "hh": 12, "mm": 30}
_advance_return = {}

# 每月固定项：房租 1 日（家庭公共支出）、两份工资 10 日。周期规则、账单、订阅页的「周期收入」用的都是这几个数
RENT = 6900
SALARY_DAY = 10
SALARY_HEL, SALARY_WIFE = 23500, 8600
# 聊天里那张票据图片的大小（字节），和 App 里显示的「180.0 KB」对得上
CHAT_ATTACHMENT_BYTES = 184320
# 对账单列哪几个月（相对当月）：上个月那期没确认，更早的都已确认。
# 账单往前有 12 个月，帮助页写着「每月 1 日自动生成上月的对账单」，对账单也该有那么多份
STATEMENT_MONTHS = tuple(range(-1, -12, -1))

# 应收款对应的两笔原账目：(名字, 几天前, 分类, 金额, 备注, 谁付的, 付到哪个账户, 时, 分)。
# 它们要真的出现在账单里，收款记录、应收详情里引用的才是同一笔
EXTRA_SPECS = [
    ("travel", 20, "交通", "1280.00", "出差垫付的酒店和高铁票", MEMBERS[0], ACCOUNTS[0], 15, 40),
    ("dinner", 3, "餐饮", "260.00", "和朋友聚餐 #聚会", MEMBERS[1], ACCOUNTS[1], 19, 5),
]
_extra_entries = {}
# 本月账目里被挪进回收站的几笔（生成 month_entries(0) 时挑出来）
_trashed = []


def dstr(d):
    return d.strftime("%Y-%m-%d")


def money(x):
    """Decimal 半 Up 舍入到分：二进制浮点直接 f"{x:.2f}" 是银行家舍入（0.125 → "0.12"），
    金额统一先转十进制再舍入。"""
    return str(Decimal(str(x)).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP))


def month_first(offset):
    y, m = YEAR, MONTH + offset
    while m < 1:
        y, m = y - 1, m + 12
    while m > 12:
        y, m = y + 1, m - 12
    return datetime.date(y, m, 1)


def month_last(offset):
    first = month_first(offset)
    nxt = month_first(offset + 1)
    return nxt - datetime.timedelta(days=1)


def iso(d, hh=9, mm=30):
    """北京时间 d 日 hh:mm 对应的绝对时刻（UTC，带 Z）。createdAt 这类是绝对时刻，App 按上海时区显示；
    以前把北京时间直接当成 UTC 写出去，账目详情里的「录入时间」比「发生时间」晚 8 小时。"""
    local = datetime.datetime(d.year, d.month, d.day, hh, mm) - datetime.timedelta(hours=8)
    return local.strftime("%Y-%m-%dT%H:%M:%SZ")


def now_shanghai():
    """此刻的北京时间。"""
    return datetime.datetime.now(SHANGHAI)


def note_pool(category, hour):
    """这个分类在这个时刻可能出现的备注。"""
    if category["name"] == "餐饮":
        if hour < 10:
            return MEAL_POOLS["morning"]
        if hour < 14:
            return MEAL_POOLS["noon"]
        if hour < 16:
            return MEAL_POOLS["afternoon"]
        return MEAL_POOLS["evening"]
    return NOTE_POOLS[category["name"]]


_next_id = [1000]


def new_id():
    _next_id[0] += 1
    return _next_id[0]


def make_entry(day, category, amount, member=None, account=None, note=SKIP, hh=None, mm=None,
               kind="NORMAL", source_id=None, occurred_time=True, beneficiary=SKIP):
    member = member or rng.choice(MEMBERS)
    account = account or rng.choice(ACCOUNTS)
    hour_is_random = hh is None
    hh = rng.randint(7, 22) if hour_is_random else hh
    mm = rng.randint(0, 59) if mm is None else mm
    if day == TODAY:
        # 今天的账目不能记在「现在」之后：截图是生成完几十分钟内拍的，截止到北京时间的上一个整点。
        # 固定时刻的工资、周期扣款也一样（别赶在今天 10:30，而截图是上午 9 点拍的）
        hh = min(hh, max(0, now_shanghai().hour - 1))
    # 给谁花的：固定项（房租是家庭公共支出）指定了就用指定的，其余随机
    beneficiary = (rng.choices([None, "HOME", "CHILD", "M:2"], weights=[6, 1, 2, 1])[0]
                   if beneficiary is SKIP else beneficiary)
    note_is_random = note is SKIP
    if note_is_random:
        pool = note_pool(category, hh)
        # 一天里不太会来两次的备注，同一天同一个分类里尽量不重复（别让两笔「给家里添了个小家电」挤在同一晚）
        used = _notes_of_day.setdefault((day, category["id"]), set())
        fresh = [n for n in pool if n is None or n not in OCCASIONAL_NOTES or n not in used]
        note = rng.choice(fresh or pool)
        used.add(note)
        # 金额跟着备注走：写了备注的账目按备注自己的范围重新抽（见 NOTE_AMOUNTS）
        span = NOTE_AMOUNTS.get(note)
        if span:
            amount = round(span[0] + (span[1] - span[0]) * (rng.random() ** 2.2), 2)
        # 电影院上午不开门：电影票不记在 9 点前（今天的账目上面已经按「现在」截过时刻，不再动）
        if note == "电影票两张 #约会" and hh < 9 and day != TODAY:
            hh = 21
    # 优惠券只给随手记的普通支出：固定项（房租 / 工资 / 基金收益）、退款、报销和 20 元以下的小额没有，
    # 优惠不超过金额的一半（以前工资也带着「优惠券 ¥0.50」，还有优惠比金额大的）。
    # 随机数照旧每一笔都取一次，取的位置不变
    coupon = None
    if rng.random() < 0.25 and note_is_random and category["type"] == "EXPENSE" and kind == "NORMAL" \
            and float(amount) >= 20:
        coupon = money(rng.choice([value for value in (0.5, 2, 5, 12.8) if value * 2 <= float(amount)]))
    item = {
        "id": new_id(),
        "type": category["type"],
        "amount": money(amount),
        "categoryId": category["id"],
        "categoryName": category["name"],
        "categoryIcon": category["icon"],
        "categoryColor": category["color"],
        "memberId": member["id"],
        "memberNickname": member["nickname"],
        "beneficiary": beneficiary,
        "accountId": account["id"],
        "accountName": account["name"],
        "occurredOn": dstr(day),
        "occurredTime": f"{hh:02d}:{mm:02d}:00" if occurred_time else None,
        "note": note,
        "createdBy": member["id"],
        "createdByNickname": member["nickname"],
        "updatedBy": member["id"],
        "updatedByNickname": member["nickname"],
        "createdAt": iso(day, hh, mm),
        "updatedAt": iso(day, hh, mm),
        "version": 1,
        "businessKind": kind,
        "sourceEntryId": source_id,
        "discountAmount": coupon,
        "budgetNotice": None,
        "anomalyNotice": None,
    }
    return item


_month_cache = {}


def month_entries(offset):
    """某个月的全部账目，按时间倒序。固定项：房租（1 日，家庭公共支出）、两份工资（10 日）、一笔理财收益、
    一笔退款、一笔报销到账，以及周期规则里已经到期的扣款（自动续费 / 健身卡 / #团购）。
    本月 / 上月还会并入应收款对应的两笔原账目；回款那天所在月份有一笔「代垫收回」；
    本月另外把最近的几笔普通支出挪进回收站。"""
    if offset in _month_cache:
        return _month_cache[offset]
    first, last = month_first(offset), month_last(offset)
    if offset == 0:
        last = min(last, TODAY)
    days = (last - first).days + 1
    items = []
    for n in range(days):
        day = first + datetime.timedelta(days=n)
        # 每天的笔数：0–5 笔，工作日多一点
        count = rng.choices([0, 1, 2, 3, 4, 5], weights=[1, 3, 4, 3, 2, 1])[0]
        for _ in range(count):
            name = rng.choices(
                ["餐饮", "买菜", "交通", "购物", "日用", "娱乐", "人情", "医疗", "其他", "居住"],
                weights=[5, 4, 4, 3, 2, 2, 1, 1, 1, 1])[0]
            seed = next(c for c in CATEGORY_SEEDS if c[0] == name)
            low, high = seed[4]
            # 金额偏小：多数是小额，偶尔大额（写了备注的账目在 make_entry 里按备注的范围重新抽）
            amount = round(low + (high - low) * (rng.random() ** 2.2), 2)
            items.append(make_entry(day, CAT_BY_NAME[name], max(amount, 0.5)))
    # 每月固定项：房租 / 两份工资 / 一笔理财收益
    # 房租记成家庭公共支出：以前「给谁花的」是随机的，房租落到「孩子」头上，「钱为谁花」里孩子占了七成
    items.append(make_entry(first, CAT_BY_NAME["居住"], RENT, MEMBERS[0], ACCOUNTS[0], "房租", 10, 2,
                            beneficiary="HOME"))
    pay_day = min(first + datetime.timedelta(days=SALARY_DAY - 1), last)
    items.append(make_entry(pay_day, CAT_BY_NAME["工资"], SALARY_HEL, MEMBERS[0], ACCOUNTS[0], "Hel 的工资", 9, 0))
    items.append(make_entry(pay_day, CAT_BY_NAME["工资"], SALARY_WIFE, MEMBERS[1], ACCOUNTS[1], "老婆的工资", 10, 30))
    if days >= 15:
        items.append(make_entry(first + datetime.timedelta(days=14), CAT_BY_NAME["理财"], 86.4, MEMBERS[0], ACCOUNTS[2],
                                "基金收益", 15, 0))
        normal = [e for e in items if e["type"] == "EXPENSE" and e["businessKind"] == "NORMAL"
                  and e["note"] not in FIXED_NOTES]

        def spent_before(day):
            # 退款 / 报销只能针对这一天之前（不含当天）记的账：以前从整月的支出里随机挑，
            # 有过 17 号退了 25 号买的东西；同一天的也分不清谁先谁后
            limit = dstr(day - datetime.timedelta(days=1))
            return [e for e in normal if e["occurredOn"] <= limit]

        # 退款退的是买来的东西：优先挑退款日之前的「衣服 / 鞋子」，没有再放宽到别的购物，最后才到任意普通支出
        refund_day = min(first + datetime.timedelta(days=16), last)
        level, pool = 2, [e for e in spent_before(refund_day) if e["note"] in ("衣服", "鞋子")]
        if not pool:
            level, pool = 1, [e for e in spent_before(refund_day)
                              if e["categoryId"] == CAT_BY_NAME["购物"]["id"]]
        if not pool:
            level, pool = 0, spent_before(refund_day)
        if pool:
            src = rng.choice(pool)
            # 退款记在原账目的人和原支付的账户名下（钱退回原来付款的地方；以前是随机的人和账户）
            items.append(make_entry(refund_day, REFUND_CAT, round(float(src["amount"]) * 0.6, 2),
                                    MEMBERS[src["memberId"] - 1], ACCOUNTS[src["accountId"] - 1],
                                    REFUND_NOTES[level], kind="REFUND", source_id=src["id"]))
        # 出差报销的是垫付的交通费（打车、停车这类，不是上下班通勤）：优先挑报销日之前 ¥10 以上的，
        # 没有再放宽到其它交通支出，最后才到任意普通支出
        reimburse_day = min(first + datetime.timedelta(days=20), last)
        transport = CAT_BY_NAME["交通"]["id"]
        before = spent_before(reimburse_day)
        commute = ("地铁通勤 #通勤", "公交", "共享单车")
        pool = [e for e in before if e["categoryId"] == transport and e["note"] not in commute
                and float(e["amount"]) >= 10]
        pool = pool or [e for e in before if e["categoryId"] == transport and e["note"] not in commute]
        pool = pool or [e for e in before if e["categoryId"] == transport]
        pool = pool or before
        if pool:
            src = rng.choice(pool)
            # 报销金额 = 来源账目金额，记在垫付人名下：冲减不会超过来源所在分类 / 成员的毛额，净额恒非负
            items.append(make_entry(reimburse_day, REIMBURSE_CAT, float(src["amount"]),
                                    MEMBERS[src["memberId"] - 1], ACCOUNTS[src["accountId"] - 1],
                                    "出差报销到账", kind="REIMBURSEMENT", source_id=src["id"]))
    # 周期规则里已经到期的扣款（自动续费 / 健身卡 / #团购）：哪个月到期就记在哪个月
    items.extend(recurring_entries(items[0], first, last))
    # 应收款对应的两笔原账目：落在哪个月就并进那个月的账单（只可能是本月或上月）
    if offset in (0, -1):
        items.extend(extra_entries_for(items[0], first, last))
    # 「朋友小王」那笔垫付收回的 ¥100：记在回款那天所在的月份
    return_day = TODAY - datetime.timedelta(days=ADVANCE_RETURN["daysAgo"])
    if first <= return_day <= last:
        items.append(advance_return_entry(items[0], return_day))
    if offset == 0:
        take_out_trash(items)
    items.sort(key=lambda e: (e["occurredOn"], e["occurredTime"] or ""), reverse=True)
    _month_cache[offset] = items
    return items


def totals_of(items):
    income = sum(float(e["amount"]) for e in items if e["type"] == "INCOME")
    expense = sum(float(e["amount"]) for e in items if e["type"] == "EXPENSE")
    refund = sum(float(e["amount"]) for e in items if e["businessKind"] == "REFUND")
    discount = sum(float(e["discountAmount"]) for e in items if e["discountAmount"])
    return {
        "income": money(income), "expense": money(expense), "balance": money(income - expense),
        "count": len(items), "ordinaryIncome": money(income - refund), "refundIncome": money(refund),
        "discountTotal": money(discount),
    }


def day_totals(items):
    out, seen = [], {}
    for e in items:
        bucket = seen.setdefault(e["occurredOn"], {"income": 0.0, "expense": 0.0})
        bucket["income" if e["type"] == "INCOME" else "expense"] += float(e["amount"])
    for date in sorted(seen, reverse=True):
        out.append({"date": date, "income": money(seen[date]["income"]), "expense": money(seen[date]["expense"])})
    return out


def entries_page(items):
    return {"items": items, "total": len(items), "page": 1, "size": max(len(items), 20),
            "totals": totals_of(items), "days": day_totals(items)}


def by_category(items, key="amount"):
    out = {}
    for e in items:
        if e["type"] != "EXPENSE":
            continue
        row = out.setdefault(e["categoryId"], {
            "categoryId": e["categoryId"], "name": e["categoryName"], "icon": e["categoryIcon"],
            "color": e["categoryColor"], "amount": 0.0, "count": 0})
        row["amount"] += float(e["amount"])
        row["count"] += 1
    rows = sorted(out.values(), key=lambda r: -r["amount"])
    for r in rows:
        r["amount"] = money(r["amount"])
    return rows


def by_member(items):
    out = {}
    for e in items:
        row = out.setdefault(e["memberId"], {"memberId": e["memberId"], "nickname": e["memberNickname"],
                                             "income": 0.0, "expense": 0.0})
        row["income" if e["type"] == "INCOME" else "expense"] += float(e["amount"])
    return [{"memberId": r["memberId"], "nickname": r["nickname"], "income": money(r["income"]),
             "expense": money(r["expense"])}
            for r in sorted(out.values(), key=lambda r: r["memberId"])]


def member_counts(items):
    """成员 → 笔数（年报成员行用；金额部分走 by_member）"""
    counts = {}
    for e in items:
        counts[e["memberId"]] = counts.get(e["memberId"], 0) + 1
    return counts


def month_offset_of(y, m):
    return (y - YEAR) * 12 + (m - MONTH)


def pick(items, member_id):
    """家庭视角要全部账目，「我」「老婆」视角只留这个成员的。"""
    return items if member_id is None else [e for e in items if e["memberId"] == member_id]


def entries_of_month(offset, member_id=None):
    """某个月（相对当月的偏移）的账目；给了成员就只留这个成员的。"""
    return pick(month_entries(offset), member_id)


def months_table(field_names, year=YEAR, member_id=None):
    """某一年的 1–12 月：已过的月份（往年算整年）用真实生成的账目，未来的月份为 0；给了成员就只算这个成员。"""
    rows = []
    for m in range(1, 13):
        offset = month_offset_of(year, m)
        if offset > 0:
            inc, exp = 0.0, 0.0
        else:
            t = totals_of(entries_of_month(max(offset, -11) if year == YEAR else offset, member_id))
            inc, exp = float(t["income"]), float(t["expense"])
        rows.append({"month": m, field_names[0]: money(exp), field_names[1]: money(inc)})
    return rows




_last_year_generated = []


def last_year_month(month):
    """去年 month 月的账目。12 个月在第一次用到时一次生成完，并且用自己的随机数序列（见 _IsolatedRNG）。"""
    if not _last_year_generated:
        with _IsolatedRNG(20261212):
            for m in range(1, 13):
                month_entries(month_offset_of(YEAR - 1, m))
        _last_year_generated.append(True)
    return month_entries(month_offset_of(YEAR - 1, month))


class _IsolatedRNG:
    """临时换掉全局随机数序列。往年的月份是新造的，要是在全局序列里接着取随机数，
    排在它后面生成的假数据（净资产走势、体重）都会跟着变；用自己的序列生成就不影响别人。"""

    def __init__(self, seed):
        self.seed = seed

    def __enter__(self):
        global rng
        self.outer = rng
        rng = random.Random(self.seed)

    def __exit__(self, *exc):
        global rng
        rng = self.outer


def net_reductions(items):
    """REFUND / REIMBURSEMENT 按「来源账目」归回冲减：(按分类, 按成员, 按对象, 总额)。
    报销金额 = 来源金额、退款 = 0.6 × 来源金额，都小于来源所在桶的毛额，净额不会为负；
    各桶毛额 − 冲减之和恒等于 summary 的 netExpense。"""
    sources = {e["id"]: e for e in items if e["type"] == "EXPENSE"}
    by_cat, by_member, by_benef = {}, {}, {}
    total = 0.0
    for e in items:
        if e["businessKind"] not in ("REFUND", "REIMBURSEMENT"):
            continue
        src = sources.get(e["sourceEntryId"])
        if src is None:
            continue
        amount = float(e["amount"])
        by_cat[src["categoryId"]] = by_cat.get(src["categoryId"], 0.0) + amount
        by_member[src["memberId"]] = by_member.get(src["memberId"], 0.0) + amount
        bkey = src["beneficiary"] or "HOME"
        by_benef[bkey] = by_benef.get(bkey, 0.0) + amount
        total += amount
    return by_cat, by_member, by_benef, total


def statistics(items, year=YEAR, month=MONTH, member_id=None, start=None, end=None, months=None):
    """一条 GET /statistics 的回答。items 是这个查询范围内的账目；year 决定 months 表是哪一年，
    member_id 给了时 months 表只算这个成员（按成员看统计时，柱状图和顶上的卡片才是同一个人）；
    start / end 是自定义区间（months 恒空，带 startDate / endDate）；
    months 直接给表（造「这个范围没有账目」的回答时传空表）。"""
    totals = totals_of(items)
    refund = float(totals["refundIncome"])
    reimburse = sum(float(e["amount"]) for e in items if e["businessKind"] == "REIMBURSEMENT")
    gross = float(totals["expense"])
    net_expense = gross - refund - reimburse
    cat_rows = by_category(items)
    red_by_cat, red_by_member, red_by_benef, red_total = net_reductions(items)
    member_rows = by_member(items)
    beneficiaries = {}
    for e in items:
        if e["type"] != "EXPENSE":
            continue
        key = e["beneficiary"] or "HOME"
        beneficiaries[key] = beneficiaries.get(key, 0.0) + float(e["amount"])
    # 各桶净额 = 毛额 − 该桶真实冲减：合计与 summary.netExpense 严格相等
    consumption_categories = [
        {"categoryId": r["categoryId"], "name": r["name"], "icon": r["icon"], "color": r["color"],
         "gross": r["amount"],
         "net": money(float(r["amount"]) - red_by_cat.get(r["categoryId"], 0.0))} for r in cat_rows]
    if months is None:
        months = months_table(("expense", "income"), year, member_id) if start is None else []
    consumption_months = []
    for row in months:
        month_offset = month_offset_of(year, row["month"])
        month_rows = entries_of_month(month_offset, member_id) if month_offset <= 0 else []
        month_gross = float(totals_of(month_rows)["expense"]) if month_rows else 0.0
        month_red = net_reductions(month_rows)[3] if month_rows else 0.0
        consumption_months.append({"month": row["month"], "gross": money(month_gross),
                                   "reduction": money(month_red), "net": money(month_gross - month_red)})
    return {
        "year": year, "month": month, "totals": totals,
        "categories": [{"categoryId": r["categoryId"], "name": r["name"], "icon": r["icon"], "color": r["color"],
                        "amount": r["amount"]} for r in cat_rows],
        "members": member_rows,
        "months": months,
        "beneficiaries": [{"key": k, "expense": money(v)} for k, v in beneficiaries.items()],
        "consumption": {
            "summary": {
                "grossExpense": money(gross), "refundReduction": money(refund),
                "reimbursementReduction": money(reimburse), "netExpense": money(net_expense),
                "ordinaryIncome": totals["ordinaryIncome"],
                "surplus": money(float(totals["ordinaryIncome"]) - net_expense),
            },
            "categories": consumption_categories,
            "members": [{"memberId": r["memberId"], "nickname": r["nickname"], "gross": r["expense"],
                         "net": money(float(r["expense"]) - red_by_member.get(r["memberId"], 0.0))}
                        for r in member_rows],
            "beneficiaries": [{"key": k, "gross": money(v),
                               "net": money(v - red_by_benef.get(k, 0.0))} for k, v in beneficiaries.items()],
            "months": consumption_months,
        },
        "startDate": start, "endDate": end,
    }


def empty_statistics(**kwargs):
    """「这个范围没有账目」的回答，各项都是 0。拿不准的查询（很早的月份、没造数据的自定义区间）回它——
    以前回的是当月的数据，页面标题写着别的月份，数字却是这个月的。"""
    return statistics([], months=[], **kwargs)


def month_items(year, month, member_id=None):
    """某一年的某个月的账目：今年、去年有，更早的年份没有造。"""
    if year == YEAR:
        offset = month_offset_of(YEAR, month)
        return entries_of_month(offset, member_id) if offset <= 0 else []
    if year == YEAR - 1:
        return pick(last_year_month(month), member_id)
    return []


def this_year_items(member_id=None):
    """今年 1 月到当月的全部账目。按月份从小到大取（第一次调用时就把前面几个月都生成出来，
    生成的先后顺序不变，随机数序列也不变）。"""
    out = []
    for month in range(1, MONTH + 1):
        out.extend(month_items(YEAR, month, member_id))
    return out


def last_year_items(member_id=None):
    return [e for m in range(1, 13) for e in pick(last_year_month(m), member_id)]


def items_of_year(year, member_id=None):
    if year == YEAR:
        return this_year_items(member_id)
    if year == YEAR - 1:
        return last_year_items(member_id)
    return []


def category_net(items):
    """各分类的净支出（毛支出 − 落在这个分类上的退款和报销）：分类走势、结构图、预算使用率都是这个口径。"""
    red_by_cat = net_reductions(items)[0]
    return {r["categoryId"]: money(float(r["amount"]) - red_by_cat.get(r["categoryId"], 0.0))
            for r in by_category(items)}


def features():
    return {
        "system": {"registrationOpen": True, "familyMaxMembers": 6, "inviteCodeRequired": False},
        "settlement": {"read": True, "createRefund": True, "createReimbursement": True, "createAdvance": True},
        "statement": {"read": True, "confirm": True},
        "minCookieLedgerWriteProtocol": 2,
    }


def net_expense_of(items):
    """(净支出, 支出笔数)：毛支出 − 退款 − 报销（列表行与详情快照共用，两处数字必须一致）"""
    t = totals_of(items)
    gross = float(t["expense"])
    refund = float(t["refundIncome"])
    reimburse = sum(float(e["amount"]) for e in items if e["businessKind"] == "REIMBURSEMENT")
    count = sum(1 for e in items if e["type"] == "EXPENSE")
    return money(gross - refund - reimburse), count


def statement_rows():
    """每个月一份对账单（数值取那个月的真实账目）：上个月那期还没确认，更早的都已确认。"""
    rows = []
    for index, offset in enumerate(STATEMENT_MONTHS):
        net, count = net_expense_of(month_entries(offset))
        is_open = index == 0
        rows.append({"id": 41 - index, "yearMonth": dstr(month_first(offset))[:7],
                     "version": 2 if is_open else 3, "status": "OPEN" if is_open else "CLOSED",
                     "netExpense": net, "expenseCount": count, "generatedAt": iso(month_last(offset), 4, 35),
                     "closedAt": None if is_open else iso(month_first(offset + 1), 21, 12),
                     "confirmedCount": 0 if is_open else 2, "memberCount": 2})
    return rows


def statement_detail(offset=-1):
    """某一期对账单的详情：数值取那个月的真实账目。没确认的那期只有一条「生成」事件；
    已确认的那期带着两个人的确认时间和一条「确认」事件。"""
    prev = month_entries(offset)
    t = totals_of(prev)
    cat_rows = by_category(prev)
    refund = float(t["refundIncome"])
    reimburse = sum(float(e["amount"]) for e in prev if e["businessKind"] == "REIMBURSEMENT")
    gross = float(t["expense"])
    net, count = net_expense_of(prev)
    month_id = dstr(month_first(offset))[:7]
    row = next(r for r in statement_rows() if r["yearMonth"] == month_id)
    confirmed_at = row["closedAt"]
    members = [{"memberId": 1, "nickname": "Hel", "confirmedAt": confirmed_at},
               {"memberId": 2, "nickname": "老婆", "confirmedAt": confirmed_at}]
    events = [{"id": 1, "action": "GENERATE", "actorId": 1, "actorNickname": "Hel", "entryId": None, "note": None,
               "createdAt": iso(month_last(offset), 4, 35)}]
    if confirmed_at:
        events.append({"id": 2, "action": "CONFIRM", "actorId": 1, "actorNickname": "Hel", "entryId": None,
                       "note": None, "createdAt": confirmed_at})
    return {
        "row": row,
        "snapshot": {
            "month": month_id, "familySize": 2,
            "totals": {
                "grossExpense": money(gross), "refundReduction": money(refund),
                "reimbursementReduction": money(reimburse), "netExpense": net,
                "income": t["income"], "surplus": money(float(t["income"]) - (gross - refund - reimburse)),
                "expenseCount": count,
            },
            "categories": [{"name": r["name"], "amount": r["amount"]} for r in cat_rows],
            "members": [{"memberId": r["memberId"], "nickname": r["nickname"], "income": r["income"], "expense": r["expense"]}
                        for r in by_member(prev)],
            "receivables": {"openCount": 0, "outstanding": "0.00", "overdueOutstanding": "0.00"},
            "budgetTotal": "8000.00",
            "changes": {"deleted": 0, "restored": 0},
            "reopenedDiff": None,
        },
        "members": members,
        "events": events,
    }


def budget_overview():
    return {
        "total": "8000.00", "carryIn": "320.00", "available": "8320.00",
        "categories": [
            {"categoryId": CAT_BY_NAME["餐饮"]["id"], "amount": "1500.00"},
            {"categoryId": CAT_BY_NAME["买菜"]["id"], "amount": "1000.00"},
            {"categoryId": CAT_BY_NAME["娱乐"]["id"], "amount": "300.00"},
            {"categoryId": CAT_BY_NAME["交通"]["id"], "amount": "400.00"},
        ],
    }


def budget_yearly():
    months = []
    for m in range(1, 13):
        offset = month_offset_of(YEAR, m)
        if offset > 0:
            months.append({"month": f"{YEAR}-{m:02d}", "netExpense": "0.00"})
        else:
            # 净支出和统计页是同一个口径（毛支出 − 退款 − 报销）。以前这里用的是毛支出，
            # 卡片副标题写着「净支出 · 消费口径」，数字却比统计页大一截
            months.append({"month": f"{YEAR}-{m:02d}", "netExpense": net_expense_of(month_entries(offset))[0]})
    spent = sum(float(r["netExpense"]) for r in months)
    return {"year": YEAR, "total": "120000.00", "spentYtd": money(spent), "months": months}


def category_trends():
    """各分类全年 12 个月的净支出，直接取每个月的真实账目。以前是随机数：居住（每月固定 6,900 的房租）
    的走势在 4 千到 1 万之间乱跳，分类走势弹层、结构图上的数字和统计页对不上。"""
    # 全部 10 个支出分类都给：App 的结构图取全年前 5 名、其余并成「其他」。少给一个分类，
    # 「其他」桶里就少那一块，12 月分类支出的合计和页面上的净支出对不上
    rows = by_category(this_year_items())
    out = []
    for r in rows:
        monthly = []
        for m in range(1, 13):
            offset = month_offset_of(YEAR, m)
            if offset > 0:
                monthly.append("0.00")
                continue
            monthly.append(category_net(month_entries(offset)).get(r["categoryId"], "0.00"))
        out.append({"categoryId": r["categoryId"], "name": r["name"], "icon": r["icon"], "color": r["color"],
                    "total": money(sum(float(x) for x in monthly)), "monthly": monthly})
    return {"year": YEAR, "categories": out}


def heatmap():
    days = []
    day = datetime.date(YEAR, 1, 1)
    while day <= TODAY:
        offset = month_offset_of(day.year, day.month)
        value = next((float(d["expense"]) for d in day_totals(month_entries(max(offset, -11))) if d["date"] == dstr(day)), 0.0)
        days.append({"date": dstr(day), "expense": money(value)})
        day += datetime.timedelta(days=1)
    return {"days": days, "totalExpense": money(sum(float(d["expense"]) for d in days))}


def fund_flow():
    """资金流向（全年）：左边的收入 → 中间的账户 → 右边的支出分类。数字都是今年的真实合计；
    以前用的是当月的分类，节点顺序和「钱花在哪里」的全年排名对不上。
    每个分类只有一条线：记在今年付这个分类付得最多的那个账户上（线太多图会打结）。"""
    items = this_year_items()
    t = totals_of(items)
    # 收入：分类 → 到账账户（合计 = totalIncome）
    income_links = {}
    for e in items:
        if e["type"] != "INCOME":
            continue
        key = (e["categoryName"], e["accountName"])
        income_links[key] = income_links.get(key, 0.0) + float(e["amount"])
    links = [{"source": cname, "target": aname, "value": money(value)}
             for (cname, aname), value in sorted(income_links.items(), key=lambda kv: -kv[1])]
    # 支出：账户 → 分类
    paid_by = {}
    for e in items:
        if e["type"] != "EXPENSE":
            continue
        by_account = paid_by.setdefault(e["categoryName"], {})
        by_account[e["accountName"]] = by_account.get(e["accountName"], 0.0) + float(e["amount"])
    for r in by_category(items):
        by_account = paid_by[r["name"]]
        links.append({"source": max(by_account, key=by_account.get), "target": r["name"], "value": r["amount"]})
    # 账户之间的转账
    for transfer in transfers_page()["items"]:
        links.append({"source": transfer["outAccountName"], "target": transfer["inAccountName"],
                      "value": transfer["amount"]})
    account_names = {a["name"] for a in ACCOUNTS}
    return {
        "incomeNodes": sorted({cname for cname, _ in income_links}),
        "accountNodes": sorted({end for link in links for end in (link["source"], link["target"]) if end in account_names}),
        "expenseNodes": [r["name"] for r in by_category(items)],
        "links": links,
        "totalIncome": t["income"], "totalExpense": t["expense"],
    }


def year_compare():
    """今年和去年的对比：去年每个月的数是真实的去年账目（以前是随机数）。"""
    rows = by_category(this_year_items())[:6]
    last_rows = {r["categoryId"]: r for r in by_category(last_year_items())}
    months = []
    for m in range(1, MONTH + 1):
        months.append({"month": m,
                       "thisYear": totals_of(month_items(YEAR, m))["expense"],
                       "lastYear": totals_of(month_items(YEAR - 1, m))["expense"]})
    categories = []
    for r in rows:
        last = last_rows.get(r["categoryId"])
        categories.append({"categoryId": r["categoryId"], "name": r["name"], "icon": r["icon"], "color": r["color"],
                           "thisYear": r["amount"], "lastYear": last["amount"] if last else "0.00"})
    return {
        "year": YEAR,
        "thisTotal": money(sum(float(row["thisYear"]) for row in months)),
        "lastTotal": money(sum(float(row["lastYear"]) for row in months)),
        "categories": categories,
        "months": months,
    }


# 各账户余额和信用卡账单见 account_balances() / credit_bill_numbers()：信用卡的余额和账单是从账目实算的


def credit_bill_numbers():
    """信用卡最新一期账单的四个数（口径同后端 AccountService.creditBills）：已出账 = 卡在（上个账单日, 这个账单日]
    的净消费（支出为正、退款冲抵），未出账 =（这个账单日, 今天] 的净消费，已还 = 出账日之后转入这张卡的转账，
    未还 = 已出账 − 已还。以前是写死的三个数，和信用卡账户实际的账目对不上。"""
    card = ACCOUNTS[3]["id"]
    issued = TODAY.replace(day=10)
    if issued > TODAY:
        issued = (issued.replace(day=1) - datetime.timedelta(days=1)).replace(day=10)
    period_start = (issued.replace(day=1) - datetime.timedelta(days=1)).replace(day=1) + datetime.timedelta(days=10)

    def net(start_exclusive, end_inclusive):
        # 账单期最多跨到前两个月（今天是 1–10 号的时候）
        total = 0.0
        for offset in (0, -1, -2):
            for e in month_entries(offset):
                if e["accountId"] == card and start_exclusive < e["occurredOn"] <= end_inclusive:
                    total += float(e["amount"]) if e["type"] == "EXPENSE" else -float(e["amount"])
        return total

    billed = net(dstr(period_start), dstr(issued))
    unbilled = net(dstr(issued), dstr(TODAY))
    repaid = sum(float(item["amount"]) for item in transfers_page()["items"]
                 if item["inAccountId"] == card and dstr(issued) <= item["occurredOn"] <= dstr(TODAY))
    return {"billed": money(billed), "repaid": money(repaid), "outstanding": money(billed - repaid),
            "unbilled": money(unbilled)}


def account_balances():
    """各账户的 (余额, 期初余额)。信用卡的余额 = −（本期未还 + 未出账）：账户页、净资产页、财务体检、账单页里
    是同一个实算的数（以前是写死的常量）。"""
    card = credit_bill_numbers()
    owed = float(card["outstanding"]) + float(card["unbilled"])
    return [("5236.18", "0.00"), ("318.66", "0.00"), ("1204.30", "500.00"),
            (money(0.0 if owed == 0 else -owed), "0.00")]


def accounts_full():
    out = []
    for a, (balance, initial) in zip(ACCOUNTS, account_balances()):
        out.append({
            "id": a["id"], "name": a["name"], "icon": a["icon"], "sortOrder": a["id"], "initialBalance": initial,
            "archived": False, "balance": balance, "type": a["type"],
            "statementDay": 10 if a["type"] == "CREDIT" else None,
            "dueDay": 28 if a["type"] == "CREDIT" else None,
            "lastReconciledAt": iso(TODAY - datetime.timedelta(days=20)) if a["id"] == 1 else None,
            "lastReconciledAdjustment": "12.30" if a["id"] == 1 else None,
        })
    return out


def credit_bills():
    """信用卡最新一期账单（账单日 10 号、还款日 28 号）：最近过去的一个 10 号出账，消费区间是上个月 11 号
    到这个月 10 号，还款日是出账当月的 28 号（今天已过 28 号就顺延到下个月 28 号）。
    以前出账日、消费区间、还款日各算各的，会出现「10-11 ~ 11-10 账单」配「12 月 28 日还款」。
    金额四个数从信用卡账户的账目实算（见 credit_bill_numbers）。"""
    issued = TODAY.replace(day=10)
    if issued > TODAY:
        issued = (issued.replace(day=1) - datetime.timedelta(days=1)).replace(day=10)
    period_start = (issued.replace(day=1) - datetime.timedelta(days=1)).replace(day=1) + datetime.timedelta(days=10)
    due = issued.replace(day=28)
    if due < TODAY:
        due = (issued.replace(day=1) + datetime.timedelta(days=32)).replace(day=1).replace(day=28)
    numbers = credit_bill_numbers()
    return [{
        "accountId": 4, "name": "信用卡", "icon": "credit-card", "statementDay": 10, "dueDay": 28,
        "statementDate": dstr(issued), "periodStart": dstr(period_start), "dueDate": dstr(due),
        "daysUntilDue": (due - TODAY).days, "billed": numbers["billed"], "repaid": numbers["repaid"],
        "outstanding": numbers["outstanding"], "unbilled": numbers["unbilled"],
        "balance": account_balances()[3][0],
    }]


def transfer_rows():
    """本月三笔账户间转账的原始清单（不管到没到日子；兜底路由 transfers/:n 拿第一笔当样本，所以永远有三笔）。
    信用卡还款记在出账日（10 号）之后的 12 日：账单页的「已还」只算出账日之后转入这张卡的转账，
    记在 3 日的话还的是上一期，和「本期已还」对不上。今天的转账，时刻不晚于「现在」的上一个整点。"""
    def day(n):
        return month_first(0) + datetime.timedelta(days=n)

    items = [
        {"id": 8, "outAccountId": 1, "outAccountName": "招商银行", "inAccountId": 2, "inAccountName": "微信钱包",
         "amount": "2000.00", "feeAmount": "2.00", "memberId": 2, "memberNickname": "老婆",
         "occurredOn": dstr(day(5)), "occurredTime": "12:00:00", "note": None,
         "createdBy": 2, "createdByNickname": "老婆", "createdAt": iso(day(5), 12, 0), "version": 1},
        {"id": 9, "outAccountId": 1, "outAccountName": "招商银行", "inAccountId": 3, "inAccountName": "支付宝",
         "amount": "1500.00", "feeAmount": None, "memberId": 1, "memberNickname": "Hel",
         "occurredOn": dstr(day(8)), "occurredTime": "09:30:00", "note": "转到支付宝",
         "createdBy": 1, "createdByNickname": "Hel", "createdAt": iso(day(8), 9, 30), "version": 1},
        {"id": 7, "outAccountId": 1, "outAccountName": "招商银行", "inAccountId": 4, "inAccountName": "信用卡",
         "amount": "1000.00", "feeAmount": None, "memberId": 1, "memberNickname": "Hel",
         "occurredOn": dstr(day(11)), "occurredTime": "20:15:00", "note": "信用卡还款",
         "createdBy": 1, "createdByNickname": "Hel", "createdAt": iso(day(11), 20, 15), "version": 1},
    ]
    for item in items:
        if item["occurredOn"] == dstr(TODAY):
            hh, mm = (int(part) for part in item["occurredTime"].split(":")[:2])
            hh = min(hh, max(0, now_shanghai().hour - 1))
            item["occurredTime"] = f"{hh:02d}:{mm:02d}:00"
            item["createdAt"] = iso(TODAY, hh, mm)
    return items


def transfers_page():
    """本月的账户间转账（和资金流向图里的账户间连线是同一份）。还没到日子的不列——月初几天截图时，
    以前会把本月 6 日、9 日的转账提前列出来。"""
    items = [item for item in transfer_rows() if item["occurredOn"] <= dstr(TODAY)]
    return {
        "items": items, "total": len(items), "page": 1, "size": 20,
        "totalAmount": money(sum(float(item["amount"]) for item in items)),
    }


def net_worth():
    # 当前点 = 各账户余额实算：资产 = ASSET 余额之和，负债 = CREDIT 余额的相反数
    balances = account_balances()
    assets_now = sum(float(balance) for a, (balance, _init) in zip(ACCOUNTS, balances) if a["type"] == "ASSET")
    liabilities_now = -sum(float(balance) for a, (balance, _init) in zip(ACCOUNTS, balances) if a["type"] == "CREDIT")
    points = [(assets_now, liabilities_now)]
    for _ in range(11):
        prev_assets = points[-1][0] - 320 - rng.uniform(-80, 80)
        prev_liabilities = max(points[-1][1] - rng.uniform(-100, 100), 200.0)
        points.append((prev_assets, prev_liabilities))
    points.reverse()
    history = []
    for k, (assets, liabilities) in enumerate(points):
        first = month_first(-11 + k)
        history.append({"month": first.strftime("%Y-%m"), "assets": money(assets), "liabilities": money(liabilities),
                        "net": money(assets - liabilities)})
    return {
        "assets": money(assets_now), "liabilities": money(liabilities_now),
        "net": money(assets_now - liabilities_now),
        "accounts": [{"id": a["id"], "name": a["name"], "icon": a["icon"], "type": a["type"], "balance": b}
                     for a, (b, _init) in zip(ACCOUNTS, balances)],
        "history": history,
    }


def weights():
    items = []
    for member, (start, delta) in zip(MEMBERS, [(89.6, -5.5), (54.2, 0.8)]):
        for n in range(12):
            day = TODAY - datetime.timedelta(days=11 - n)
            value = start + delta * n / 11 + rng.uniform(-0.25, 0.25)
            items.append({
                "id": new_id(), "memberId": member["id"], "nickname": member["nickname"], "recordedOn": dstr(day),
                "weightKg": money(value), "bodyFatPct": money(24.6 - 0.9 * n / 11) if member["id"] == 1 else None,
            })
    items.sort(key=lambda e: (e["recordedOn"], e["memberId"]), reverse=True)
    profiles = [
        {"memberId": 1, "heightCm": 175, "gender": "MALE", "age": 34},
        {"memberId": 2, "heightCm": 162, "gender": "FEMALE", "age": 32},
    ]
    return {"items": items, "profiles": profiles}


def history_page(entry):
    return {
        "items": [
            {"id": "h1", "action": "UPDATE", "actor": {"id": 1, "nickname": "Hel"}, "createdAt": entry["createdAt"],
             "labelsSource": None,
             "changes": [{"field": "note", "label": "备注", "before": "原来的备注", "after": entry["note"]}]},
            {"id": "h0", "action": "CREATE", "actor": {"id": entry["memberId"], "nickname": entry["memberNickname"]},
             "createdAt": entry["createdAt"], "labelsSource": None, "changes": []},
        ],
        "nextBeforeId": None, "hasMore": False,
    }


def settlement_view(entry):
    return {
        "sourceId": entry["id"], "sourceVersion": 1, "originalAmount": entry["amount"],
        "categoryName": entry["categoryName"], "categoryIcon": entry["categoryIcon"], "occurredOn": entry["occurredOn"],
        "note": entry["note"], "refundTotal": "0.00", "netExpense": entry["amount"],
        "availableRefund": entry["amount"], "refundCount": 0, "refunds": [], "receivable": None,
    }


def receivable_sources():
    """两笔应收款对应的原账目（已经并进了本月 / 上月的账单）。"""
    month_entries(0)
    if len(_extra_entries) < len(EXTRA_SPECS):
        month_entries(-1)
    return [_extra_entries[key] for key, *_ in EXTRA_SPECS]


def receivables_list():
    """应收款从对应的原账目推导（以前引用的是两笔不存在的账目：编号 3001 / 3002，点「查看原账目」找不到）。"""
    travel, dinner = receivable_sources()
    travel_day = datetime.date.fromisoformat(travel["occurredOn"])
    travel_due = travel_day + datetime.timedelta(days=14)
    rows = [
        {"id": 5, "version": 1, "sourceEntryId": travel["id"], "kind": "REIMBURSEMENT", "counterparty": "公司",
         "expectedAmount": travel["amount"], "receivedAmount": "0.00", "outstandingAmount": travel["amount"],
         "expectedOn": dstr(travel_due),
         "note": "出差垫付的酒店和高铁票", "active": True,
         "overdue": travel_due < TODAY, "progress": "PENDING", "createdAt": travel["createdAt"],
         "sourceAmount": travel["amount"], "sourceCategoryName": travel["categoryName"],
         "sourceOccurredOn": travel["occurredOn"],
         "sourceMemberId": travel["memberId"], "sourceMemberNickname": travel["memberNickname"]},
        {"id": 6, "version": 1, "sourceEntryId": dinner["id"], "kind": "ADVANCE", "counterparty": "朋友小王",
         "expectedAmount": dinner["amount"], "receivedAmount": "100.00",
         "outstandingAmount": money(float(dinner["amount"]) - 100.0),
         "expectedOn": dstr(TODAY + datetime.timedelta(days=9)),
         "note": "聚餐垫付", "active": True,
         "overdue": False, "progress": "PARTIAL", "createdAt": dinner["createdAt"],
         "sourceAmount": dinner["amount"], "sourceCategoryName": dinner["categoryName"],
         "sourceOccurredOn": dinner["occurredOn"],
         "sourceMemberId": dinner["memberId"], "sourceMemberNickname": dinner["memberNickname"]},
    ]
    return {
        "items": rows, "total": len(rows), "progressFilter": "open",
        "totals": {"count": len(rows),
                   "outstanding": money(sum(float(r["outstandingAmount"]) for r in rows)),
                   "overdueOutstanding": money(sum(float(r["outstandingAmount"]) for r in rows if r["overdue"]))},
        "nextCursor": None,
    }


def receivables_view(row=None):
    """按传入的列表行生成详情（缺省用列表第 2 行）：:n 路由按被点的 id 回答对应那条。原账目就是账单里的那一笔，
    回款记录就是账单里那笔「代垫收回」流水。"""
    row = row or receivables_list()["items"][1]
    sources = {entry["id"]: entry for entry in receivable_sources()}
    source_entry = sources[row["sourceEntryId"]]
    source = {
        "id": source_entry["id"], "amount": source_entry["amount"], "categoryName": source_entry["categoryName"],
        "categoryIcon": source_entry["categoryIcon"], "occurredOn": source_entry["occurredOn"],
        "note": source_entry["note"],
        "memberId": source_entry["memberId"], "memberNickname": source_entry["memberNickname"],
    }
    receipts = []
    if float(row["receivedAmount"]) > 0:
        entry = _advance_return["entry"]
        receipts.append({
            "id": entry["id"], "amount": entry["amount"], "occurredOn": entry["occurredOn"],
            "occurredTime": entry["occurredTime"], "memberId": entry["memberId"],
            "memberNickname": entry["memberNickname"], "accountId": entry["accountId"],
            "accountName": entry["accountName"], "note": entry["note"], "version": 1,
        })
    return {
        "id": row["id"], "version": 1, "sourceEntryId": row["sourceEntryId"], "sourceVersion": 1, "kind": row["kind"],
        "counterparty": row["counterparty"], "expectedAmount": row["expectedAmount"], "receivedAmount": row["receivedAmount"],
        "outstandingAmount": row["outstandingAmount"], "expectedOn": row["expectedOn"], "note": row["note"],
        "active": True, "overdue": row["overdue"], "progress": row["progress"], "createdAt": row["createdAt"],
        "source": source, "receipts": receipts,
    }


def deleted_time(entry):
    """回收站里的删除时间：记完账半小时后删的；今天的账目不晚于「现在」（以前直接用记帐时间）。"""
    created = datetime.datetime.strptime(entry["createdAt"], "%Y-%m-%dT%H:%M:%SZ")
    latest = datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None) - datetime.timedelta(minutes=10)
    deleted = min(created + datetime.timedelta(minutes=35), max(latest, created + datetime.timedelta(minutes=2)))
    return deleted.strftime("%Y-%m-%dT%H:%M:%SZ")


def take_out_trash(items):
    """把最近的几笔（最多三笔）普通支出挪进回收站：它们从账单里消失，只出现在回收站里。
    退款 / 报销引用的来源账目、应收款对应的原账目、房租工资和周期规则的扣款不能动（别处的数字靠它们算）。"""
    protected = {e["sourceEntryId"] for e in items if e["businessKind"] in ("REFUND", "REIMBURSEMENT")}
    protected.update(entry["id"] for entry in _extra_entries.values())
    yesterday = dstr(TODAY - datetime.timedelta(days=1))

    def removable(entry):
        return (entry["type"] == "EXPENSE" and entry["businessKind"] == "NORMAL"
                and entry["id"] not in protected and entry["note"] not in FIXED_NOTES)

    ordered = sorted([e for e in items if removable(e)],
                     key=lambda e: (e["occurredOn"], e["occurredTime"] or ""), reverse=True)
    # 优先拿昨天的（今天的还要留在账单里，账单首屏才有「今天」这一组），
    # 昨天不够三笔再往前找，最后才动今天的
    picked = ([e for e in ordered if e["occurredOn"] == yesterday]
              + [e for e in ordered if e["occurredOn"] < yesterday]
              + [e for e in ordered if e["occurredOn"] == dstr(TODAY)])[:3]
    for entry in picked:
        items.remove(entry)
        row = {k: v for k, v in entry.items() if k not in ("budgetNotice", "anomalyNotice")}
        row["deletedBy"] = 1
        row["deletedByNickname"] = "Hel"
        row["deletedAt"] = deleted_time(entry)
        _trashed.append(row)


def fixed_entry(template, day, category, amount, note, member, account, hh, mm, kind="NORMAL", source_id=None):
    """一笔不取随机数的账目：照一条现成账目抄出来再改字段（不打乱排在后面的假数据）。"""
    entry = dict(template)
    entry.update({
        "id": new_id(), "type": category["type"], "amount": amount,
        "categoryId": category["id"], "categoryName": category["name"],
        "categoryIcon": category["icon"], "categoryColor": category["color"],
        "memberId": member["id"], "memberNickname": member["nickname"], "beneficiary": None,
        "accountId": account["id"], "accountName": account["name"],
        "occurredOn": dstr(day), "occurredTime": f"{hh:02d}:{mm:02d}:00", "note": note,
        "createdBy": member["id"], "createdByNickname": member["nickname"],
        "updatedBy": member["id"], "updatedByNickname": member["nickname"],
        "createdAt": iso(day, hh, mm), "updatedAt": iso(day, hh, mm), "version": 1,
        "businessKind": kind, "sourceEntryId": source_id, "discountAmount": None,
        "budgetNotice": None, "anomalyNotice": None,
    })
    return entry


def recurring_entries(template, first, last):
    """这个月里已经到期的周期扣款（见 RECURRING_CHARGES）。今天到期的那几笔，时刻不晚于「现在」的上一个整点。"""
    out = []
    day = first
    while day <= last:
        for note, category, amount, account, hh, mm in RECURRING_CHARGES:
            due = ((note == "自动续费" and day.day == 15) or (note == "健身卡" and day.month == 3 and day.day == 3)
                   or (note == "#团购" and day.weekday() == 0))
            if not due:
                continue
            if day == TODAY:
                hh = min(hh, max(0, now_shanghai().hour - 1))
            out.append(fixed_entry(template, day, CAT_BY_NAME[category], amount, note, MEMBERS[0], account, hh, mm))
        day += datetime.timedelta(days=1)
    return out


def advance_return_entry(template, return_day):
    """「朋友小王」那笔垫付收回的 ¥100：应收详情里那条回款记录对应的账单流水。
    原账目（聚餐）可能还没生成（本月先于上月生成的时候），编号等它生成出来再补上（见 extra_entries_for）。"""
    spec = ADVANCE_RETURN
    dinner = _extra_entries.get("dinner")
    entry = fixed_entry(template, return_day, ADVANCE_RETURN_CAT, spec["amount"], spec["note"], spec["member"],
                        spec["account"], spec["hh"], spec["mm"], kind="ADVANCE_RETURN",
                        source_id=dinner["id"] if dinner else None)
    _advance_return["entry"] = entry
    return entry


def extra_entries_for(template, first, last):
    """应收款对应的两笔原账目：落在哪个月就并进那个月的账单。不取随机数（不打乱排在后面的假数据）。"""
    out = []
    for key, days_ago, category, amount, note, member, account, hh, mm in EXTRA_SPECS:
        day = TODAY - datetime.timedelta(days=days_ago)
        if not first <= day <= last or key in _extra_entries:
            continue
        entry = fixed_entry(template, day, CAT_BY_NAME[category], amount, note, member, account, hh, mm)
        _extra_entries[key] = entry
        if key == "dinner" and "entry" in _advance_return:
            # 「代垫收回」那笔流水先于这笔原账目生成的时候，关联编号在这里补上
            _advance_return["entry"]["sourceEntryId"] = entry["id"]
        out.append(entry)
    return out


def trash_page():
    month_entries(0)  # 回收站里的账目是在生成本月账目时挑出来的
    return {"items": _trashed, "total": len(_trashed), "nextCursor": None, "hasMore": False}


def next_due(rule):
    """按规则自己的周期算下一期扣款日（严格晚于今天），口径同 App 的 RecurringMath.nextDue：
    订阅页「即将扣款」的日期要和周期账单页的「下次」是同一天。"""
    freq = rule["frequency"]
    if freq == "MONTHLY":
        due = None
        for offset in (0, 1):
            first, last = month_first(offset), month_last(offset)
            candidate = first + datetime.timedelta(days=min(rule["dayOfMonth"], last.day) - 1)
            if candidate > TODAY:
                due = candidate
                break
    elif freq == "YEARLY":
        due = datetime.date(YEAR, rule["monthOfYear"], rule["dayOfMonth"])
        if due <= TODAY:
            due = datetime.date(YEAR + 1, rule["monthOfYear"], rule["dayOfMonth"])
    else:
        # 周几：周一 = 1 … 周日 = 7；Python 的 weekday() 周一是 0。正好是今天的算到下周
        step = (rule["dayOfWeek"] - 1 - TODAY.weekday()) % 7 or 7
        due = TODAY + datetime.timedelta(days=step)
    return due, (due - TODAY).days


def last_due(rule):
    """按规则自己的周期算最近一次已经发生的日子（不晚于今天）。"""
    freq = rule["frequency"]
    if freq == "MONTHLY":
        for offset in (0, -1, -2):
            first, last = month_first(offset), month_last(offset)
            candidate = first + datetime.timedelta(days=min(rule["dayOfMonth"], last.day) - 1)
            if candidate <= TODAY:
                return candidate
    if freq == "YEARLY":
        candidate = datetime.date(YEAR, rule["monthOfYear"], rule["dayOfMonth"])
        return candidate if candidate <= TODAY else datetime.date(YEAR - 1, rule["monthOfYear"], rule["dayOfMonth"])
    # 每周：本周（或最近一个）对应的周几，周一 = 1 … 周日 = 7，Python 的 weekday() 周一是 0
    return TODAY - datetime.timedelta(days=(TODAY.weekday() - (rule["dayOfWeek"] - 1)) % 7)


def recurring_list():
    # (备注, 所属分类, 类型, 频率, 金额, 每月几号, 谁)。周期账单页的标题取备注，订阅页显示「分类 · 备注」。
    # 分类要各归各位：以前拿规则名当分类名去查，没有一个查得到，四条规则全落到了「娱乐」。
    # 两份工资也登记成周期规则（每月 10 日）：账单里 10 日的那两笔工资就是它们生成的，
    # 订阅页「周期收入」= 两条工资规则的月化合计（后端就是这么算的）
    rows = []
    for note, category, kind, freq, amount, day, member in [
            ("房租", "居住", "EXPENSE", "MONTHLY", money(RENT), 1, MEMBERS[0]),
            ("自动续费", "娱乐", "EXPENSE", "MONTHLY", "25.00", 15, MEMBERS[0]),
            ("健身卡", "医疗", "EXPENSE", "YEARLY", "2400.00", 3, MEMBERS[0]),
            ("#团购", "买菜", "EXPENSE", "WEEKLY", "80.00", None, MEMBERS[0]),
            ("Hel 的工资", "工资", "INCOME", "MONTHLY", money(SALARY_HEL), SALARY_DAY, MEMBERS[0]),
            ("老婆的工资", "工资", "INCOME", "MONTHLY", money(SALARY_WIFE), SALARY_DAY, MEMBERS[1])]:
        c = CAT_BY_NAME[category]
        schedule = {"frequency": freq, "dayOfMonth": day, "dayOfWeek": 1 if freq == "WEEKLY" else None,
                    "monthOfYear": 3 if freq == "YEARLY" else None}
        rows.append({
            "id": new_id(), "type": kind, "amount": amount, "categoryId": c["id"], "categoryName": c["name"],
            "categoryIcon": c["icon"], "categoryColor": c["color"],
            "memberId": member["id"], "memberNickname": member["nickname"],
            "frequency": freq, "dayOfMonth": day, "dayOfWeek": schedule["dayOfWeek"],
            "monthOfYear": schedule["monthOfYear"], "intervalDays": None, "note": note, "active": True,
            "startDate": None, "endDate": None, "lastGeneratedOn": dstr(last_due(schedule)),
        })
    return rows


def goals():
    out = []
    for name, target, total, archived in [("应急备用金", "30000.00", "12000.00", False), ("旅行基金", "12000.00", "12000.00", False),
                                          ("换电脑", "9000.00", "3500.00", True)]:
        # 两笔缴存金额之和必须等于 contributedTotal：先按 2/3 拆，第二笔取差额
        first = money(float(total) * 2 / 3)
        second = money(float(total) - float(first))
        out.append({
            "id": new_id(), "name": name, "targetAmount": target, "targetOn": dstr(TODAY + datetime.timedelta(days=200)),
            "note": "每月发工资后存一点", "archived": archived, "version": 1, "contributedTotal": total,
            "contributions": [
                {"id": new_id(), "amount": first, "contributedOn": dstr(TODAY - datetime.timedelta(days=30)),
                 "note": None, "createdBy": 1, "createdByNickname": "Hel"},
                {"id": new_id(), "amount": second, "contributedOn": dstr(TODAY - datetime.timedelta(days=12)),
                 "note": "奖金", "createdBy": 2, "createdByNickname": "老婆"},
            ],
        })
    return out


def subscriptions_overview():
    """固定成本总览从周期规则推导：activeCount / 月度合计与「周期账单」列表一致（同一份真实数据）。
    月度支出、年合计只算支出规则；周期收入是收入规则的月化合计（以前取的是当月的全部收入）。"""
    rules = recurring_list()
    rows = []
    monthly_expense = 0.0
    monthly_income = 0.0
    for r in rules:
        amount = float(r["amount"])
        if r["frequency"] == "YEARLY":
            equivalent = amount / 12
        elif r["frequency"] == "WEEKLY":
            equivalent = amount * 30 / 7
        else:
            equivalent = amount
        if r["type"] == "INCOME":
            monthly_income += equivalent
        else:
            monthly_expense += equivalent
        due, days = next_due(r)
        rows.append({
            "id": r["id"], "type": r["type"], "amount": r["amount"], "frequency": r["frequency"],
            "categoryName": r["categoryName"], "categoryIcon": r["categoryIcon"],
            "categoryColor": r["categoryColor"], "note": r["note"],
            "nextDue": dstr(due), "daysUntil": days,
            "monthlyEquivalent": money(equivalent), "intervalDays": r["intervalDays"],
        })
    # 「即将扣款」按倒计时排（页面直接按这个顺序取前 8 条）
    rows.sort(key=lambda row: (row["daysUntil"], row["id"]))
    return {"monthlyExpense": money(monthly_expense), "monthlyIncome": money(monthly_income),
            "yearlyExpense": money(monthly_expense * 12), "activeCount": len(rows), "items": rows}


def budget_remark():
    """聊天里老婆提醒预算的那句话，按真实的预算使用率（净支出 / 分类上限）来说：哪个分类超了、快满了就说哪个。"""
    net = category_net(month_entries(0))
    limits = budget_overview()["categories"]
    if not limits:
        return "这个月预算还宽裕，周末吃点好的～"
    rates = []
    for limit in limits:
        name = next(c["name"] for c in CATEGORIES if c["id"] == limit["categoryId"])
        rates.append((name, float(net.get(limit["categoryId"], "0.00")) / float(limit["amount"])))
    name, ratio = max(rates, key=lambda item: item[1])
    if ratio > 1.0:
        return f"这个月{name}预算超了，注意一点～"
    if ratio >= 0.8:
        return f"这个月{name}预算快用完了，注意一点～"
    return "这个月预算还宽裕，周末吃点好的～"


def chat():
    yesterday = TODAY - datetime.timedelta(days=1)
    # 消息是昨晚的：无论截图在一天里的什么时候拍，它们都已经发生了
    messages = [
        {"seq": "1", "kind": "USER", "senderId": 2, "clientMessageId": "m1", "content": "今晚一起吃饭吗？",
         "createdAt": iso(yesterday, 20, 10), "attachments": None},
        {"seq": "2", "kind": "USER", "senderId": 1, "clientMessageId": "m2", "content": "好呀，我来记一笔 #聚会",
         "createdAt": iso(yesterday, 20, 14), "attachments": None},
        {"seq": "3", "kind": None, "senderId": 2, "clientMessageId": "m3", "content": budget_remark(),
         "createdAt": iso(yesterday, 20, 15), "attachments": None},
        {"seq": "4", "kind": "USER", "senderId": 2, "clientMessageId": "m4", "content": "票据拍给你了",
         "createdAt": iso(yesterday, 20, 40),
         "attachments": [{"id": "a1", "fileName": "receipt.jpg", "size": CHAT_ATTACHMENT_BYTES,
                          "contentType": "image/jpeg", "image": True}]},
    ]
    state = {
        "available": True, "peer": {"id": 2, "nickname": "老婆"}, "lastSeq": "4", "lastReadSeq": "3",
        "peerLastReadSeq": "2", "unreadCount": 1, "firstUnreadSeq": "4", "stateVersion": "4", "userId": 1,
        "familyId": 1,
    }
    return state, {"items": messages, "hasMore": False}, {"enabled": True, "maxFiles": 5, "maxBytes": 20971520}


AUTOMATION_TASKS = {
    # 任务清单照后端 AutomationAdminController.tasks() 的原样：键是任务 id（点「立即运行」时原样回传），值是说明文字。
    # 以前把说明写成了状态（「ok: 04:35」），页面上每行的标题就成了这个
    "review-push": "立即生成上月复盘并推送（GLM，10–30 秒）",
    "missed-entry": "立即检查今天是否缺卡并推送",
    "year-report": "立即推送上一年度报告（无账年跳过）",
    "backup-check": "立即检查备份心跳（断档告警）",
    "drill-check": "立即检查恢复演练结果",
}


def automation_routes():
    """点「立即运行」时 App 会 POST admin/automation/<任务 id>；后端回 {"task": id, "status": "triggered"}。"""
    return [("POST", ["admin", "automation", task], None, 200, "json", {"task": task, "status": "triggered"})
            for task in AUTOMATION_TASKS]


def last_backup_time():
    """最近一次每日备份成功的时刻：备份在服务器时间凌晨 3:30 跑，今天已经跑过就是今天，否则是昨天。
    按 UTC 写 03:32：页面上这一处按设备自己的时区显示，截图用的模拟器是 UTC——
    写成北京时间的 03:32（19:32Z）在截图里就成了「前一天 19:32」，和上面的「03:30 自动备份」对不上。"""
    now = datetime.datetime.now(datetime.timezone.utc)
    candidate = now.replace(hour=3, minute=32, second=0, microsecond=0)
    if candidate > now:
        candidate -= datetime.timedelta(days=1)
    return candidate.strftime("%Y-%m-%dT%H:%M:%SZ")


def last_sunday():
    """最近一个已经过去的周日（每周日的恢复演练）：今天是周日就取上周日。"""
    return TODAY - datetime.timedelta(days=(TODAY.weekday() + 1) % 7 or 7)


def admin_fixtures():
    # 用量总览里的数字从同一份假数据实算（以前是写死的：账目 312 笔，可今年一年就不止这个数）
    entry_total = len(this_year_items()) + len(last_year_items())
    since = dstr(TODAY - datetime.timedelta(days=30))
    recent = sum(1 for e in this_year_items() if e["occurredOn"] >= since)
    _, chat_page, _ = chat()
    attachments = sum(len(message["attachments"] or []) for message in chat_page["items"])
    # restoreDrillLast 是「JSON 字符串」（内容是 RestoreDrill），不是裸日期
    restore_drill = json.dumps({
        "date": last_sunday().strftime("%Y%m%d"), "status": "ok", "entries": entry_total, "error": None,
    }, separators=(",", ":"))
    settings = {
        "registrationOpen": True, "familyMaxMembers": 6, "inviteCode": None, "weeklyReportEnabled": True,
        "dueReminderEnabled": True, "automationEnabled": True,
        "backupLastDailyAt": last_backup_time(),
        "restoreDrillLast": restore_drill,
    }
    overview = {
        "families": 1, "users": 2, "entries": entry_total, "entriesLast30d": recent,
        "chatMessages": len(chat_page["items"]), "chatAttachments": attachments,
        "attachmentBytes": CHAT_ATTACHMENT_BYTES * attachments, "pushSubscriptions": 0,
        "statements": len(STATEMENT_MONTHS), "receivables": 2,
        "glm": {"maxPerFamilyPerWindow": 200, "activeWindows": 1, "usedTotal": 37},
        "generatedAt": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    }
    automation = {"tasks": AUTOMATION_TASKS}
    usage = [
        {"feature": "RECOGNIZE", "month": f"{YEAR}-{MONTH:02d}", "days": 12},
        {"feature": "CHAT_ATTACHMENT", "month": f"{YEAR}-{MONTH:02d}", "days": 5},
    ]
    return settings, overview, automation, usage


def report_data(year=YEAR):
    """年度报告（按年份算）。更早的年份没有造数据，回一份各项为 0 的。"""
    items = items_of_year(year)
    if items:
        months = [{"month": m, "expense": row["expense"], "income": row["income"]}
                  for m, row in enumerate(months_table(("expense", "income"), year), 1)]
    else:
        months = [{"month": m, "expense": "0.00", "income": "0.00"} for m in range(1, 13)]
    cats = by_category(items)
    expenses = [e for e in items if e["type"] == "EXPENSE"]
    # 最大的一笔取这一年里最早的那次（账目是按月份从小到大排的，max 取到的是第一个最大值）：
    # 房租每月都一样大，报「12 月 1 日」不如报第一次
    biggest_src = max(expenses, key=lambda e: float(e["amount"])) if expenses else None
    biggest = ({"note": biggest_src["note"], "amount": biggest_src["amount"], "occurredOn": biggest_src["occurredOn"]}
               if biggest_src else None)
    t = totals_of(items)
    # 成员行从同一年度账目实算：成员支出之和恒等于 totals.expense
    member_rows = by_member(items)
    counts = member_counts(items)
    active_days = len({e["occurredOn"] for e in expenses})
    return {
        "year": year,
        "totals": {"income": t["income"], "expense": t["expense"], "balance": t["balance"], "count": t["count"]},
        "months": months,
        "topCategories": [{"categoryId": r["categoryId"], "name": r["name"], "icon": r["icon"], "color": r["color"],
                           "amount": r["amount"], "count": r["count"]} for r in cats[:5]],
        "members": [{"nickname": r["nickname"], "expense": r["expense"], "income": r["income"],
                     "entryCount": counts[r["memberId"]]} for r in member_rows],
        "biggest": biggest, "activeDays": active_days, "entryCount": t["count"],
        "avgDailyExpense": money(float(t["expense"]) / max(active_days, 1)),
    }


def category_by_id(cat_id):
    return next(c for c in CATEGORIES if c["id"] == cat_id)


def review_data():
    cur = month_entries(0)
    prev = month_entries(-1)
    t, tp = totals_of(cur), totals_of(prev)
    # 分类异动卡片上写的是「本月 vs 上月 · 净支出」：两个月的数都按净支出算（以前用毛支出，被报销冲减过的分类
    # 在这里是涨、在统计页「钱花在哪里」是跌）。按本月净支出从高到低取前三名
    net_cur, net_prev = category_net(cur), category_net(prev)
    movers = []
    for cat_id, current_text in sorted(net_cur.items(), key=lambda kv: -float(kv[1]))[:3]:
        category = category_by_id(cat_id)
        current, previous = float(current_text), float(net_prev.get(cat_id, "0.00"))
        pct = round((current - previous) / previous * 100) if previous > 0 else 100
        # 「异常」标给涨跌超过一半、且上月有支出的分类。以前写死给排第一的分类：
        # 房租每月固定，于是「持平」挂着「异常」
        movers.append({"categoryId": cat_id, "name": category["name"], "icon": category["icon"],
                       "color": category["color"], "current": money(current), "previous": money(previous),
                       "pct": pct, "anomaly": previous > 0 and abs(pct) >= 50})
    # 摘要按真实生成的数字写：环比、涨跌最大的那个分类、花得最多的分类
    cat_rows = by_category(cur)
    cur_expense, prev_expense = float(t["expense"]), float(tp["expense"])
    if prev_expense > 0:
        pct = round(abs(cur_expense - prev_expense) / prev_expense * 100)
        direction = "下降" if cur_expense < prev_expense else "上升"
        change_text = f"这个月支出比上月{direction} {pct}%"
    else:
        change_text = "上个月没有支出记录"
    reason = review_reason(net_cur, net_prev, cur_expense, prev_expense)
    top = cat_rows[0]["name"] if cat_rows else "餐饮"
    summary = f"{change_text}，{reason}。{top}是本月花得最多的分类。"
    return {
        "month": f"{YEAR}-{MONTH:02d}",
        "statistics": {"totals": {key: t[key] for key in ("income", "expense", "balance", "count", "refundIncome")},
                       "months": months_table(("expense", "income"))},
        "budget": {"total": "8000.00", "carryIn": "320.00", "available": "8320.00"},
        "movers": movers,
        "goals": [{"id": 901, "name": "应急备用金", "targetAmount": "30000.00", "contributedTotal": "12000.00",
                   "targetOn": dstr(TODAY + datetime.timedelta(days=200)), "pct": 40}],
        "statementStatus": "OPEN",
        "summary": summary,
        # 摘要是昨晚生成的：以前写今天 16:00，上午截图时它还没到
        "summaryCached": True, "summaryGeneratedAt": iso(TODAY - datetime.timedelta(days=1), 23, 30),
        "summaryError": None, "summaryStale": False,
    }


def review_reason(net_cur, net_prev, cur_expense, prev_expense):
    """复盘摘要里「主要原因是哪个分类」那半句，按各分类净支出的变化写。
    在全部分类里找金额变化最大、而且涨跌方向和总支出一致的那个——以前只在本月支出前三名里找，
    前三名都涨、其余分类大跌时找不到，就说出「各分类和上月差不多」，和紧挨着的「+765% 异常」矛盾。
    同向的变化都不算大（不到上月支出的 5%）时：别的分类有大涨大跌就说「有涨有跌」，都很小才说「差不多」。
    只看幅度百分比会说出「支出下降，主要是交通多花了 435%」这种自相矛盾的话，所以方向必须和总支出一致。"""
    if prev_expense <= 0:
        return "上个月各分类都没有支出"
    sign = -1 if cur_expense < prev_expense else (1 if cur_expense > prev_expense else 0)
    material = 0.05 * prev_expense
    changes = [(cat_id, float(net_cur.get(cat_id, "0.00")), float(net_prev.get(cat_id, "0.00")))
               for cat_id in set(net_cur) | set(net_prev)]
    same_way = [(cat_id, current, previous) for cat_id, current, previous in changes
                if previous > 0 and (current - previous) * sign > 0]
    if same_way:
        cat_id, current, previous = max(same_way, key=lambda change: abs(change[1] - change[2]))
        if abs(current - previous) >= material:
            pct = round(abs(current - previous) / previous * 100)
            return f"主要是{category_by_id(cat_id)['name']}{'多花了' if sign > 0 else '少花了'} {pct}%"
    if any(abs(current - previous) >= material for _cat_id, current, previous in changes):
        return "各分类有涨有跌"
    return "各分类和上月差不多"


def story_problems():
    """账目之间、账目和别的页面之间对应关系的硬性检查：违反任何一条，生成器就以退出码 1 结束
    （CI 的截图任务会直接报错），不再靠人眼看截图才发现。查的是今年（账单覆盖的月份）和去年已经生成的全部账目。"""
    for offset in range(-(MONTH - 1), 1):
        month_entries(offset)
    for m in range(1, 13):
        last_year_month(m)
    months = [month_entries(offset) for offset in range(-(MONTH - 1), 1)]
    months += [last_year_month(m) for m in range(1, 13)]
    all_entries = [e for items in months for e in items]
    by_id = {e["id"]: e for e in all_entries}
    today = dstr(TODAY)
    latest_hour = max(0, now_shanghai().hour - 1)
    transport = CAT_BY_NAME["交通"]["id"]
    problems = []
    for e in all_entries:
        note = e.get("note")
        where = "账目 #%s（%s %s %s ¥%s）" % (e["id"], e["occurredOn"], e["categoryName"], note, e["amount"])
        amount = float(e["amount"])
        hour = int((e["occurredTime"] or "00:00:00")[:2])
        if e["occurredOn"] > today:
            problems.append(where + "：记在今天之后")
        if e["occurredOn"] == today and hour > latest_hour:
            problems.append(where + "：记在今天，时刻却晚于现在")
        if e["businessKind"] == "NORMAL" and note in NOTE_AMOUNTS:
            low, high = NOTE_AMOUNTS[note]
            if not low - 0.01 <= amount <= high + 0.01:
                problems.append(where + "：金额不在备注自己的范围 %s~%s 里" % (low, high))
        discount = e.get("discountAmount")
        if discount is not None and (e["businessKind"] != "NORMAL" or e["type"] != "EXPENSE"
                                     or amount < 20 or float(discount) * 2 > amount):
            problems.append(where + "：带着不该有的优惠券 ¥%s" % discount)
        if e["businessKind"] == "NORMAL" and e["type"] == "EXPENSE" and e["occurredOn"] != today:
            if note in ("早餐", "包子豆浆") and hour >= 10:
                problems.append(where + "：%d 点才吃早餐" % hour)
            if note == "午饭" and not 10 <= hour < 14:
                problems.append(where + "：%d 点吃午饭" % hour)
            if note in ("晚饭", "火锅") and hour < 16:
                problems.append(where + "：%d 点吃晚饭" % hour)
            if note == "电影票两张 #约会" and hour < 9:
                problems.append(where + "：%d 点看电影" % hour)
        if e["businessKind"] in ("REFUND", "REIMBURSEMENT", "ADVANCE_RETURN"):
            src = by_id.get(e["sourceEntryId"])
            if src is None:
                problems.append(where + "：关联的支出 #%s 不存在" % e["sourceEntryId"])
            elif src["type"] != "EXPENSE" or src["businessKind"] != "NORMAL":
                problems.append(where + "：关联的 #%s 不是一笔普通支出" % src["id"])
            elif src["occurredOn"] >= e["occurredOn"]:
                problems.append(where + "：日期不早于它关联的支出 #%s（%s）" % (src["id"], src["occurredOn"]))
            elif src["memberId"] != e["memberId"] or src["accountId"] != e["accountId"]:
                problems.append(where + "：记在 %s · %s 名下，关联的支出 #%s 是 %s · %s 付的" % (
                    e["memberNickname"], e.get("accountName"), src["id"], src["memberNickname"], src.get("accountName")))
            elif e["businessKind"] == "REFUND" and note.startswith("尺码") and src["note"] not in ("衣服", "鞋子"):
                problems.append(where + "：退的不是衣服鞋子，是「%s」" % src["note"])
            elif e["businessKind"] == "REIMBURSEMENT" and src["categoryId"] != transport:
                problems.append(where + "：报销的不是交通费，是「%s」" % src["categoryName"])
            elif e["businessKind"] == "REFUND" and abs(amount - round(float(src["amount"]) * 0.6, 2)) > 0.005:
                problems.append(where + "：不等于来源账目 #%s 的六成" % src["id"])
    # 周期规则「到期自动记」：账单覆盖的范围里，每个到期日都有且只有那一笔
    by_day = {}
    for e in all_entries:
        by_day.setdefault(e["occurredOn"], []).append(e)
    day = month_first(-(MONTH - 1))
    while day <= TODAY:
        expected = []
        if day.day == 15:
            expected.append(("自动续费", "25.00"))
        if day.month == 3 and day.day == 3:
            expected.append(("健身卡", "2400.00"))
        if day.weekday() == 0:
            expected.append(("#团购", "80.00"))
        for note, amount in expected:
            hits = [e for e in by_day.get(dstr(day), []) if e.get("note") == note and e["amount"] == amount]
            if len(hits) != 1:
                problems.append("%s 应该有且只有一笔「%s」¥%s，实际 %d 笔" % (dstr(day), note, amount, len(hits)))
        day += datetime.timedelta(days=1)
    # 应收款的「已收」= 账单里关联那笔原账目的回款合计
    for row in receivables_list()["items"]:
        got = sum(float(e["amount"]) for e in all_entries
                  if e["sourceEntryId"] == row["sourceEntryId"]
                  and e["businessKind"] in ("REIMBURSEMENT", "ADVANCE_RETURN"))
        if abs(got - float(row["receivedAmount"])) > 0.005:
            problems.append("应收款 #%s 已收 ¥%s，账单里对应的回款合计却是 ¥%.2f"
                            % (row["id"], row["receivedAmount"], got))
    # 转账不晚于今天
    for item in transfers_page()["items"]:
        if item["occurredOn"] > today:
            problems.append("转账 #%s（%s → %s）记在今天之后" % (item["id"], item["outAccountName"], item["inAccountName"]))
        elif item["occurredOn"] == today and int(item["occurredTime"][:2]) > latest_hour:
            problems.append("转账 #%s（%s → %s）记在今天，时刻却晚于现在" % (item["id"], item["outAccountName"], item["inAccountName"]))
    # 信用卡账单的四个数 = 信用卡账户账目的实算；卡的余额 = −（未还 + 未出账）
    card = ACCOUNTS[3]["id"]
    bill = credit_bills()[0]

    def card_net(start_exclusive, end_inclusive):
        return sum((1 if e["type"] == "EXPENSE" else -1) * float(e["amount"]) for e in all_entries
                   if e.get("accountId") == card and start_exclusive < e["occurredOn"] <= end_inclusive)

    if abs(card_net(bill["periodStart"], bill["statementDate"]) - float(bill["billed"])) > 0.005:
        problems.append("信用卡账单的已出账 ¥%s 和信用卡账户在账单期里的净消费对不上" % bill["billed"])
    if abs(card_net(bill["statementDate"], today) - float(bill["unbilled"])) > 0.005:
        problems.append("信用卡账单的未出账 ¥%s 和信用卡账户在出账日之后的净消费对不上" % bill["unbilled"])
    if abs(float(bill["billed"]) - float(bill["repaid"]) - float(bill["outstanding"])) > 0.005:
        problems.append("信用卡账单的未还 ¥%s 不等于已出账 − 已还" % bill["outstanding"])
    if abs(float(account_balances()[3][0]) + float(bill["outstanding"]) + float(bill["unbilled"])) > 0.005:
        problems.append("信用卡余额 ¥%s 不等于 −（未还 + 未出账）" % account_balances()[3][0])
    return problems


def health_report():
    """财务体检：三个指标从同一份假数据实算，和页脚写的规则、净资产页、统计页对得上——
    应急金 = 资产账户余额之和（净资产页的「资产」），信用卡欠款 = 信用卡账户的欠款，月支出取近 6 个月的平均，
    储蓄率逐月按 (收入 − 支出) / 收入 算。level 只认 good / warn / bad / unknown
    （以前写的 WARN / OK 不在其中，圆点全是灰的；12.5 个月支出还写「使用率健康」也对不上页脚的规则）。"""
    t = totals_of(month_entries(0))
    expense = float(t["expense"])
    # 本函数已经不用随机数了，但还要照原样取掉这么多次：排在本函数后面生成的净资产走势、体重
    # 用的是同一条随机数序列，少取几次它们就全变了
    for _ in range(MONTH):
        rng.uniform(0.8, 1.2)
    recent = [totals_of(month_entries(-k)) for k in range(min(6, MONTH))]
    # 最近几个月一笔支出都没有（年初月初）时按 1 算，别除零
    avg_expense = (sum(float(r["expense"]) for r in recent) / len(recent)) or 1.0
    balances = [(a["type"], float(balance)) for a, (balance, _initial) in zip(ACCOUNTS, account_balances())]
    emergency_fund = sum(b for kind, b in balances if kind == "ASSET")
    credit_debt = -sum(b for kind, b in balances if kind == "CREDIT")
    emergency_months = emergency_fund / avg_expense
    credit_months = credit_debt / avg_expense
    savings = []
    for k in range(MONTH - 1, -1, -1):
        row = totals_of(month_entries(-k))
        income, spend = float(row["income"]), float(row["expense"])
        savings.append({"month": f"{YEAR}-{MONTH - k:02d}", "income": row["income"], "expense": row["expense"],
                        "ratePct": round((income - spend) / income * 100) if income > 0 else 0})
    return {
        "emergency": {
            "level": "good" if emergency_months >= 3 else "warn" if emergency_months >= 1 else "bad",
            "value": f"{emergency_months:.1f}",
            "hint": "应急备用金已覆盖 3 个月以上支出" if emergency_months >= 3 else "应急备用金建议覆盖 3–6 个月支出",
        },
        "credit": {
            "level": "good" if credit_months <= 1 else "warn" if credit_months <= 3 else "bad",
            "value": f"{credit_months:.1f}",
            "hint": ("无信用卡欠款" if credit_debt <= 0 else "信用卡使用率健康" if credit_months <= 1
                     else "信用卡欠款超过 1 个月支出" if credit_months <= 3 else "信用卡欠款超过 3 个月支出"),
        },
        "savings": savings,
        "avgMonthlyExpense": money(avg_expense),
    }


def invitation_preview():
    return {"familyName": "我们的家", "inviterNickname": "Hel", "expiresAt": iso(TODAY + datetime.timedelta(days=7))}


def make_png(width=360, height=270):
    """纯 Python 生成一张渐变 PNG（票据 / 聊天图片的占位）。"""
    rows = []
    for y in range(height):
        row = bytearray([0])
        for x in range(width):
            row += bytes((int(14 + 200 * x / width), int(122 + 100 * y / height), int(94 + 40 * x / width)))
        rows.append(bytes(row))

    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)

    png = (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
           + chunk(b"IDAT", zlib.compress(b"".join(rows), 9)) + chunk(b"IEND", b""))
    return base64.b64encode(png).decode("ascii")


def statistics_routes(cur):
    """GET /statistics 按查询条件各回各的数据。stub 只核对路由里列出的那几个查询参数，越具体的越要排前面：
    年 + 月（今年和去年各 12 个月）→ 自定义区间 → 整年，每一档里「我」「老婆」排在「家庭」前面；
    然后是三条查询参数值为 "*" 的兜底（带 year / month、只带 year、带 start / end 的请求），回「没有账目」；
    最后一条不带查询条件。以前年 / 月两种请求拿到同一份数据：按年模式的顶部卡片显示的是 12 月，
    「与去年同期」永远是持平；更早的月份、自定义区间回的也是当月。"""
    this_year, last_year, cur_month = str(YEAR), str(YEAR - 1), str(MONTH)
    scopes = [(m["id"], {"memberId": str(m["id"])}) for m in MEMBERS] + [(None, {})]
    routes = []
    for year, number in ((this_year, YEAR), (last_year, YEAR - 1)):
        for month in range(1, 13):
            for member_id, scope in scopes:
                routes.append(("GET", ["statistics"], {"year": year, "month": str(month), **scope}, 200, "json",
                               statistics(month_items(number, month, member_id), year=number, month=month,
                                          member_id=member_id)))
    # 自定义区间：统计页切到「自定义」时默认是最近 30 天；它的「环比上一区间」取紧挨着的前 30 天
    end, start = TODAY, TODAY - datetime.timedelta(days=29)
    prev_end, prev_start = start - datetime.timedelta(days=1), start - datetime.timedelta(days=30)
    for range_start, range_end in ((start, end), (prev_start, prev_end)):
        for member_id, scope in scopes:
            routes.append(("GET", ["statistics"],
                           {"start": dstr(range_start), "end": dstr(range_end), **scope}, 200, "json",
                           statistics(entries_between(dstr(range_start), dstr(range_end), member_id),
                                      year=YEAR, month=None, member_id=member_id,
                                      start=dstr(range_start), end=dstr(range_end))))
    for year, number in ((last_year, YEAR - 1), (this_year, YEAR)):
        for member_id, scope in scopes:
            routes.append(("GET", ["statistics"], {"year": year, **scope}, 200, "json",
                           statistics(pick(items_of_year(number), member_id), year=number, month=None,
                                      member_id=member_id)))
    routes.append(("GET", ["statistics"], {"year": "*", "month": "*"}, 200, "json",
                   empty_statistics(year=YEAR, month=None)))
    routes.append(("GET", ["statistics"], {"year": "*"}, 200, "json", empty_statistics(year=YEAR, month=None)))
    routes.append(("GET", ["statistics"], {"start": "*", "end": "*"}, 200, "json",
                   empty_statistics(year=YEAR, month=None, start="", end="")))
    routes.append(("GET", ["statistics"], None, 200, "json", empty_statistics(year=YEAR, month=None)))
    return routes


def entries_between(start, end, member_id=None):
    """start..end（含）之间的账目：今年已过的月份，加上跨年时的去年 12 月。"""
    picked = this_year_items(member_id)
    if start < f"{YEAR - 1}-12-11":
        picked = picked + pick(last_year_month(12), member_id)
    return [e for e in picked if start <= e["occurredOn"] <= end]


def report_routes():
    """GET /report 按年份回答。以前只有一条不带条件的路由，「较 2025 年」拿到的还是今年的数据，三项同比全是 0。"""
    routes = [("GET", ["report"], {"year": str(year)}, 200, "json", report_data(year))
              for year in (YEAR - 1, YEAR)]
    routes.append(("GET", ["report"], {"year": "*"}, 200, "json", report_data(YEAR - 2)))
    routes.append(("GET", ["report"], None, 200, "json", report_data()))
    return routes


def build_routes():
    """返回 [(method, pattern, query, status, content_type, body)]；body 是文本（JSON、base64 或 SSE 帧）。
    同一个路径有多条路由时，查询条件多的排在前面：stub 取第一条「列出的查询参数都满足」的路由，
    查询参数的值是 "*" 表示「请求里带这个参数就行」，只给兜底路由用。"""
    png = make_png()
    cur = month_entries(0)
    first_entry = next((e for e in cur if e["type"] == "EXPENSE" and e["note"]), cur[0])
    settings, overview, automation, usage = admin_fixtures()
    # 具体编号的路由（:n 按真实 id 回答对应那条数据），稍后插到各自的 :n 兜底路由之前
    specific_entry, specific_history, specific_settlement = [], [], []
    for e in cur:
        specific_entry.append(("GET", ["entries", str(e["id"])], None, 200, "json", e))
        specific_history.append(("GET", ["entries", str(e["id"]), "history"], None, 200, "json", history_page(e)))
        if e["type"] == "EXPENSE":
            specific_settlement.append(("GET", ["entries", str(e["id"]), "settlement"], None, 200, "json",
                                        settlement_view(e)))
    specific_transfer = [("GET", ["transfers", str(tr["id"])], None, 200, "json", tr)
                         for tr in transfers_page()["items"]]
    specific_receivable = [("GET", ["receivables", str(rv["id"])], None, 200, "json", receivables_view(rv))
                           for rv in receivables_list()["items"]]
    chat_state, chat_page, chat_config = chat()
    routes = [
        ("GET", ["auth", "me"], None, 200, "json", {"user": MEMBERS[0] | {"admin": True}, "family": {"id": 1, "name": "我们的家", "ownerId": 1, "members": MEMBERS}}),
        ("POST", ["auth", "login"], None, 200, "json", {"user": MEMBERS[0] | {"admin": True}, "family": {"id": 1, "name": "我们的家", "ownerId": 1, "members": MEMBERS}}),
        ("GET", ["features"], None, 200, "json", features()),
        ("GET", ["categories"], None, 200, "json", CATEGORIES),
        ("GET", ["budget"], None, 200, "json", budget_overview()),
        ("GET", ["budget", "yearly"], None, 200, "json", budget_yearly()),
        ("GET", ["statements"], None, 200, "json", statement_rows()),
        # 每期对账单的详情按编号回答（:n 兜底排在后面）
        *[("GET", ["statements", str(statement_detail(offset)["row"]["id"])], None, 200, "json", statement_detail(offset))
          for offset in STATEMENT_MONTHS],
        ("GET", ["statements", ":n"], None, 200, "json", statement_detail()),
        *statistics_routes(cur),
        ("GET", ["statistics", "category-trends"], None, 200, "json", category_trends()),
        ("GET", ["statistics", "heatmap"], None, 200, "json", heatmap()),
        ("GET", ["statistics", "flow"], None, 200, "json", fund_flow()),
        ("GET", ["statistics", "compare"], None, 200, "json", year_compare()),
        *report_routes(),
        ("GET", ["review"], None, 200, "json", review_data()),
        ("GET", ["health-check"], None, 200, "json", health_report()),
        ("GET", ["accounts"], None, 200, "json", accounts_full()),
        ("GET", ["accounts", "options"], None, 200, "json", [
            {"id": a["id"], "name": a["name"], "icon": a["icon"], "type": a["type"], "archived": False} for a in ACCOUNTS]),
        ("GET", ["accounts", "credit-bills"], None, 200, "json", credit_bills()),
        ("GET", ["transfers"], None, 200, "json", transfers_page()),
        ("GET", ["transfers", ":n"], None, 200, "json", transfer_rows()[0]),
        ("GET", ["networth"], None, 200, "json", net_worth()),
        ("GET", ["weights"], None, 200, "json", weights()),
        ("GET", ["tags"], None, 200, "json", tags_list()),
        ("GET", ["recurring"], None, 200, "json", recurring_list()),
        ("GET", ["goals"], None, 200, "json", goals()),
        ("GET", ["receivables"], None, 200, "json", receivables_list()),
        ("GET", ["receivables", ":n"], None, 200, "json", receivables_view()),
        ("GET", ["trash", "entries"], None, 200, "json", trash_page()),
        ("GET", ["subscriptions", "overview"], None, 200, "json", subscriptions_overview()),
        ("GET", ["entries", ":n", "history"], None, 200, "json", history_page(first_entry)),
        ("GET", ["entries", ":n", "attachments"], None, 200, "json", []),
        ("GET", ["entries", ":n", "settlement"], None, 200, "json", settlement_view(first_entry)),
        ("GET", ["entries", "link-candidates"], None, 200, "json", {"items": [e for e in cur if e["type"] == "INCOME"][:5], "total": 5}),
        ("GET", ["webauthn", "credentials"], None, 200, "json", []),
        ("GET", ["tokens"], None, 200, "json", [
            {"id": 3, "tokenPrefix": "fl_uitest", "createdAt": iso(TODAY - datetime.timedelta(days=40)), "lastUsedAt": iso(TODAY - datetime.timedelta(days=2))}]),
        ("GET", ["chat", "state"], None, 200, "json", chat_state),
        ("GET", ["chat", "messages"], None, 200, "json", chat_page),
        ("GET", ["chat", "attachments", "config"], None, 200, "json", chat_config),
        # 聊天的 SSE 长连接：发一帧 chat.ready，连接挂着不结束（见 UITestSupport.swift）。
        # body 里的 \n 是两个字符（反斜杠 + n）：生成的 Swift 字面量里不能出现真正的换行
        ("GET", ["chat", "events"], None, 200, "event-stream", "event: chat.ready\\n\\n"),
        ("GET", ["admin", "settings"], None, 200, "json", settings),
        ("GET", ["admin", "overview"], None, 200, "json", overview),
        # 自动化任务清单。上一轮改写这个函数时把这一条漏掉了（只剩「立即运行」的 POST 路由），
        # 系统管理页显示「自动化任务清单加载失败」
        ("GET", ["admin", "automation"], None, 200, "json", automation),
        *automation_routes(),
        ("GET", ["admin", "usage"], None, 200, "json", usage),
        ("GET", ["invitations", ":s"], None, 200, "json", invitation_preview()),
        # 图片：票据缩略图 / 聊天图片
        ("GET", ["attachments", ":n", "content"], None, 200, "png", png),
        ("GET", ["chat", "attachments", ":s", "content"], None, 200, "png", png),
        ("GET", ["entries", ":n"], None, 200, "json", first_entry),
    ]
    # 按月份区分账单列表（账单页按 start / end 查询某一个月）：往前 12 个月
    month_routes = []
    # 按账户筛选的列表（「账户流水」页看的是某一个账户）：查询条件更多，必须排在同月的月份路由前面
    #（上一版排在后面，先被月份路由命中，「账户流水」里还是全家的账目和合计）
    for account in ACCOUNTS:
        month_routes.append(("GET", ["entries"],
                            {"start": dstr(month_first(0)), "end": dstr(month_last(0)), "accountId": str(account["id"])},
                            200, "json", entries_page([e for e in cur if e["accountId"] == account["id"]])))
    # 其它月份的按账户查询没有造数据：回「没有账目」，不能回不带账户条件的整月账目
    month_routes.append(("GET", ["entries"], {"start": "*", "end": "*", "accountId": "*"}, 200, "json", entries_page([])))
    for offset in range(0, -12, -1):
        month_routes.append(("GET", ["entries"], {"start": dstr(month_first(offset)), "end": dstr(month_last(offset))},
                                    200, "json", entries_page(month_entries(offset))))
    everything = [e for k in range(0, -12, -1) for e in month_entries(k)]
    everything.sort(key=lambda e: (e["occurredOn"], e["occurredTime"] or ""), reverse=True)
    month_routes.append(("GET", ["entries"], {"start": "1900-01-01"}, 200, "json", entries_page(everything[:200])))
    # 更早的月份（和带别的日期区间的查询）回「没有账目」：以前回的是当月的数据
    month_routes.append(("GET", ["entries"], None, 200, "json", entries_page([])))
    # 更靠前的规则先匹配：月份路由放在无条件的 entries 路由之前
    tail = [r for r in routes if r[1] == ["entries"]]
    routes = [r for r in routes if r[1] != ["entries"]] + tail + month_routes
    # 具体编号的路由插到各自的 :n 兜底之前：stub 按顺序取第一个命中的路由，兜底在后
    for pattern, items in ((["entries", ":n", "history"], specific_history),
                           (["entries", ":n", "settlement"], specific_settlement),
                           (["entries", ":n"], specific_entry),
                           (["transfers", ":n"], specific_transfer),
                           (["receivables", ":n"], specific_receivable)):
        idx = next(i for i, r in enumerate(routes) if r[1] == pattern)
        routes[idx:idx] = items
    return routes


def tags_list():
    """标签和使用次数：次数是今年账目的备注里真的出现这个 #标签 的次数（以前是写死的 6、5、4、3、2、1）。"""
    items = this_year_items()
    return [{"id": i + 1, "name": tag,
             "usage": sum(1 for e in items if "#" + tag in (e["note"] or ""))} for i, tag in enumerate(TAGS)]


# 路由 → 根类型：对象 body 查 ROUTE_TYPES，数组 body 的元素类型查 LIST_ROUTE_TYPES。
# 校验（validate_all）和 Decimal 数字化（numericize_routes）共用同一张表。
ROUTE_TYPES = {
    ("auth", "me"): "Session", ("auth", "login"): "Session", ("statements", ":n"): "StatementDetail",
    ("entries", ":n"): "Entry", ("entries", ":n", "history"): "HistoryPage",
    ("entries", ":n", "settlement"): "SettlementView", ("entries", "link-candidates"): "LinkCandidatePage",
    ("receivables", ":n"): "ReceivableView", ("transfers", ":n"): "Transfer",
    ("entries",): "EntriesPage", ("accounts", "options"): None, ("admin", "automation"): "AutomationTasksResponse", ("features",): "Features", ("categories",): None, ("budget",): "BudgetOverview",
    ("budget", "yearly"): "BudgetYearly", ("statements",): None, ("statistics",): "Statistics",
    ("statistics", "category-trends"): "CategoryTrends", ("statistics", "heatmap"): "HeatmapResponse",
    ("statistics", "flow"): "FundFlowResponse", ("statistics", "compare"): "YearCompare", ("report",): "ReportData",
    ("review",): "ReviewData", ("health-check",): "HealthReport", ("accounts",): None, ("networth",): "NetWorth",
    ("weights",): "WeightResponse", ("recurring",): None, ("goals",): None, ("receivables",): "ReceivableList",
    ("trash", "entries"): "TrashPage", ("subscriptions", "overview"): "SubscriptionsOverview",
    ("admin", "settings"): "AdminSettings", ("admin", "overview"): "UsageOverview", ("chat", "state"): "ChatState",
    ("chat", "messages"): "ChatPage", ("chat", "attachments", "config"): "ChatAttachmentConfig",
    ("transfers",): "TransferPage", ("invitations", ":s"): "InvitationPreview",
}
LIST_ROUTE_TYPES = {
    ("categories",): "Category", ("statements",): "StatementRow", ("accounts",): "Account",
    ("recurring",): "Recurring", ("goals",): "SavingsGoal", ("accounts", "credit-bills"): "CreditBill",
    ("tags",): "TagOption", ("webauthn", "credentials"): "PasskeyCredential", ("tokens",): "TokenRow",
    ("admin", "usage"): "FeatureUsageRow",
    ("accounts", "options"): "AccountOption", ("entries", ":n", "attachments"): "EntryAttachment",
}


def lookup_key(pattern):
    """具体编号的路由（entries/1001）按通配键查类型表：纯数字段视同 ":n" """
    return tuple(":n" if segment.isdigit() else segment for segment in pattern)


def validate_all(routes, types):
    """每条 JSON 路由对照模型定义校验：必填字段齐全、没有未知字段、嵌套类型递归校验。"""
    problems = []

    def resolve(tname, owner):
        if tname in types:
            return tname
        parent = owner
        while parent:
            if f"{parent}.{tname}" in types:
                return f"{parent}.{tname}"
            parent = parent.rsplit(".", 1)[0] if "." in parent else ""
        return None

    def check_value(tname, value, where):
        info = types.get(tname)
        if info is None:
            problems.append(f"{where}: 找不到类型 {tname}")
            return
        if info.kind == "enum":
            valid = {raw if raw is not None else case for case, raw in info.cases}
            if valid and value not in valid:
                problems.append(f"{where}: {tname} 的取值 {value!r} 不在 {sorted(valid)} 里")
            return
        if not isinstance(value, dict):
            problems.append(f"{where}: {tname} 应为对象，实际是 {type(value).__name__}")
            return
        names = {f.name for f in info.fields}
        for key in value:
            if key not in names:
                problems.append(f"{where}: {tname} 没有字段 {key}")
        for f in info.fields:
            if f.name not in value:
                if not f.type.rstrip().endswith("?"):
                    problems.append(f"{where}: {tname} 缺少必填字段 {f.name}")
                continue
            check_field(tname, f, value[f.name], f"{where}.{f.name}")

    def check_field(owner, f, value, where):
        typ = f.type.strip()
        optional = typ.endswith("?")
        if optional:
            typ = typ[:-1].strip()
            if value is None:
                return
        if typ.startswith("[") and ":" in typ:
            vtype = typ[1:-1].split(":", 1)[1].strip()
            if not isinstance(value, dict):
                problems.append(f"{where}: 应为字典 {typ}")
                return
            for key, item in value.items():
                check_field(owner, Field(str(key), vtype, None), item, f"{where}.{key}")
            return
        if typ.startswith("["):
            inner = typ[1:-1].strip()
            if not isinstance(value, list):
                problems.append(f"{where}: 应为数组 [{inner}]")
                return
            for i, item in enumerate(value):
                check_field(owner, Field(str(i), inner, None), item, f"{where}[{i}]")
            return
        if typ in ("Int", "Int64"):
            if not isinstance(value, int) or isinstance(value, bool):
                problems.append(f"{where}: 应为整数，实际 {value!r}")
        elif typ in ("Double", "CGFloat"):
            if isinstance(value, bool) or not isinstance(value, (int, float)):
                problems.append(f"{where}: 应为数字，实际 {value!r}")
        elif typ == "Bool":
            if not isinstance(value, bool):
                problems.append(f"{where}: 应为布尔，实际 {value!r}")
        elif typ == "Decimal":
            if isinstance(value, bool) or not isinstance(value, (int, float)):
                problems.append(f"{where}: Decimal 应为数字，实际 {value!r}")
        elif typ in ("String", "Date"):
            if not isinstance(value, str):
                problems.append(f"{where}: {typ} 应为字符串，实际 {value!r}")
        else:
            full = resolve(typ, owner)
            if full is None:
                problems.append(f"{where}: 无法解析类型 {typ}")
            else:
                check_value(full, value, where)

    by_path = ROUTE_TYPES
    for method, pattern, query, status, ctype, body in routes:
        if ctype != "json":
            continue
        path = "/".join(p.lstrip(":") for p in pattern)
        tname = by_path.get(lookup_key(pattern))
        if tname and status == 200:
            check_value(tname, body, path)

    # 数组形式的路由
    list_routes = LIST_ROUTE_TYPES
    for method, pattern, query, status, ctype, body in routes:
        elem = list_routes.get(lookup_key(pattern))
        if elem and ctype == "json" and status == 200 and isinstance(body, list):
            for i, item in enumerate(body):
                check_value(elem, item, "/".join(pattern) + f"[{i}]")
    return problems


def numericize_routes(routes, types):
    """按模型定义把 body 里 Decimal 字段的值从字符串转成 JSON 数字（真实后端的金额是数字）。
    按字段类型判断，不按字段名猜；根类型未知或非 JSON 的 body 原样返回。"""

    def resolve(tname, owner):
        if tname in types:
            return tname
        parent = owner
        while parent:
            if f"{parent}.{tname}" in types:
                return f"{parent}.{tname}"
            parent = parent.rsplit(".", 1)[0] if "." in parent else ""
        return None

    def fix_field(owner, f, value):
        typ = f.type.strip()
        if typ.endswith("?"):
            typ = typ[:-1].strip()
            if value is None:
                return value
        if typ.startswith("[") and ":" in typ:
            if not isinstance(value, dict):
                return value
            vtype = typ[1:-1].split(":", 1)[1].strip()
            return {key: fix_field(owner, Field(str(key), vtype, None), item) for key, item in value.items()}
        if typ.startswith("["):
            if not isinstance(value, list):
                return value
            inner = typ[1:-1].strip()
            return [fix_field(owner, Field("", inner, None), item) for item in value]
        if typ == "Decimal":
            if isinstance(value, str):
                try:
                    # 十进制量化到分再转浮点：round(float, 2) 先过二进制浮点会有 318.66000000000003 这类尾数
                    return float(Decimal(value).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP))
                except (ValueError, InvalidOperation):
                    return value
            return value
        full = resolve(typ, owner)
        if full is None:
            return value
        info = types[full]
        if info.kind == "enum" or not isinstance(value, dict):
            return value
        fields = {x.name: x for x in info.fields}
        out = {}
        for key, item in value.items():
            f = fields.get(key)
            out[key] = fix_field(full, f, item) if f is not None else item
        return out

    def fix_value(tname, value):
        info = types.get(tname)
        if info is None or info.kind == "enum" or not isinstance(value, dict):
            return value
        fields = {x.name: x for x in info.fields}
        out = {}
        for key, item in value.items():
            f = fields.get(key)
            out[key] = fix_field(tname, f, item) if f is not None else item
        return out

    fixed = []
    for method, pattern, query, status, ctype, body in routes:
        if ctype == "json" and status == 200:
            key = lookup_key(pattern)
            elem = LIST_ROUTE_TYPES.get(key)
            root = ROUTE_TYPES.get(key)
            if isinstance(body, list) and elem:
                body = [fix_value(elem, item) for item in body]
            elif isinstance(body, dict) and root:
                body = fix_value(root, body)
        fixed.append((method, pattern, query, status, ctype, body))
    return fixed


def swift_literals(text, indent="            "):
    """把一段文本写成若干行 Swift 字符串字面量，用 + 连接。
    在任意位置切断都不改变内容；只避免切在反斜杠转义中间。"""
    pieces, i = [], 0
    while i < len(text):
        end = min(i + 1800, len(text))
        piece = text[i:end]
        while piece.endswith("\\") and end < len(text):
            end += 1
            piece = text[i:end]
        pieces.append(piece)
        i = end
    if not pieces:
        return indent + '""'
    lines = []
    quote, backslash = chr(34), chr(92)
    for n, piece in enumerate(pieces):
        # JSON 文本里的反斜杠和双引号按 Swift 字面量规则再转义一层
        escaped = piece.replace(backslash, backslash * 2).replace(quote, backslash + quote)
        tail = " +" if n < len(pieces) - 1 else ""
        lines.append(f'{indent}"{escaped}"{tail}')
    return chr(10).join(lines)


def swift_routes(routes):
    out = []
    backslash = chr(92)
    for method, pattern, query, status, ctype, body in routes:
        text = body if isinstance(body, str) else json.dumps(body, ensure_ascii=False, separators=(",", ":"))
        if backslash + "u" in text or "##" in text or chr(10) in text or chr(13) in text:
            raise SystemExit("假数据里出现了 Swift 字面量不便处理的转义：" + text[:80])
        head = "        Route(method: %s, pattern: [%s], query: [%s], status: %d, contentType: %s, body: " % (
            json.dumps(method), ", ".join(json.dumps(p) for p in pattern),
            ", ".join(f'("{k}", "{v}")' for k, v in (query or {}).items()),
            status, json.dumps(ctype))
        out.append(head + swift_literals(text).lstrip() + "),")
    return chr(10).join(out)


HEADER = """#if DEBUG
// 由 tools/gen_uitest_fixtures.py 生成，不要手改；改脚本后重新运行它（CI 截图前也会自动重新生成）。
// 只在带 -uitest 启动参数的 DEBUG 构建里使用：所有接口请求由 UITestStub 用这些数据回答，不访问网络。
// 金额、日期相对「生成当天」计算，所以数据永远落在当月。

enum UITestFixtures {
    struct Route: Sendable {
        let method: String
        /// 路径分段；":n" 匹配纯数字的一段，":s" 匹配任意一段
        let pattern: [String]
        /// 必须满足的查询参数：值要相等；值是 "*" 表示请求里带这个参数就行（给兜底路由用）
        /// 全部满足才算命中
        let query: [(String, String)]
        let status: Int
        /// "json"（body 是 JSON 文本）、"png"（body 是 base64）或
        /// "event-stream"（SSE 长连接，body 里的 \\n 是转义写法，发出去之前换成真正的换行）
        let contentType: String
        let body: String
    }

    /// 排在前面的先匹配
    static let routes: [Route] = [
%s
    ]
}
#endif
"""


def main():
    types = collect()
    if "--list" in sys.argv:
        out = []
        for info in types.values():
            if info.kind == "enum":
                out.append(f"enum {info.name}: " + ", ".join(c + (f"={r!r}" if r else "") for c, r in info.cases))
            else:
                flag = "D" if info.decodable else "-"
                out.append(f"{info.kind} {info.name} [{flag}]: " + ", ".join(repr(f) for f in info.fields))
        sys.stdout.buffer.write(("\n".join(out) + "\n").encode("utf-8"))
        return 0
    routes = build_routes()
    routes = numericize_routes(routes, types)
    problems = validate_all(routes, types) + story_problems()
    if problems:
        sys.stdout.buffer.write(("校验失败：\n" + "\n".join(problems) + "\n").encode("utf-8"))
        return 1
    text = HEADER % swift_routes(routes)
    with open(OUT, "w", encoding="utf-8", newline="\n") as handle:
        handle.write(text)
    total = sum(len(r[5]) if isinstance(r[5], str) else len(json.dumps(r[5], ensure_ascii=False)) for r in routes)
    sys.stdout.buffer.write(f"已生成 {OUT}：{len(routes)} 条路由，约 {total // 1024} KB\n".encode("utf-8"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
