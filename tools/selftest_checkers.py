#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""check_swift.py / check_usage.py 的回归自测（协调者维护；改过检查规则后运行）。

用法（仓库根目录）：python -I tools/selftest_checkers.py
退出码：有失败用例 → 1。
"""
import importlib.util
import os
import sys

try:
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
except Exception:
    pass

TOOLS = os.path.dirname(os.path.abspath(__file__)) + os.sep


def load(name):
    spec = importlib.util.spec_from_file_location(name, TOOLS + name + ".py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


sw = load("check_swift")
us = load("check_usage")
fails = []


def eq(label, got, want):
    if got != want:
        fails.append(f"{label}\n    got  {got}\n    want {want}")


# ---- check_usage.parse_params ----
eq("AsyncStateView.init",
   us.parse_params("kind: Kind = .empty, title: String, message: String? = nil,\n         actionTitle: String? = nil, busy: Bool = false, action: (() -> Void)? = nil) {"),
   (["kind", "title", "message", "actionTitle", "busy", "action"], {"kind", "message", "actionTitle", "busy", "action"}, {"action"}))
eq("DateField.init（关键字外部标签）",
   us.parse_params("_ title: String, date: Binding<Date>, in range: ClosedRange<Date>? = nil) {"),
   (["_", "date", "in"], {"in"}, set()))
eq("TaggedNoteText.init",
   us.parse_params("_ note: String, font: Font = .subheadline, onTapTag: ((String) -> Void)? = nil) {"),
   (["_", "font", "onTapTag"], {"font", "onTapTag"}, {"onTapTag"}))
eq("PanelCard.init",
   us.parse_params("_ title: String, caption: String? = nil, systemImage: String? = nil,\n                        action: (() -> Void)? = nil, @ViewBuilder content: () -> Content) {"),
   (["_", "caption", "systemImage", "action", "content"], {"caption", "systemImage", "action"}, {"action", "content"}))
eq("中间的闭包参数",
   us.parse_params("a: Int, onTap: (Int) -> Void, c: String)"),
   (["a", "onTap", "c"], set(), {"onTap"}))
eq("泛型里的逗号",
   us.parse_params("dict: Dictionary<String, Int>, x: Int = 3)"),
   (["dict", "x"], {"x"}, set()))
eq("比较运算符",
   us.parse_params("a: Int = 1 < 2, b: Int = 3)"),
   (["a", "b"], {"a", "b"}, set()))
eq("async 闭包",
   us.parse_params("_ app: AppModel, completion: @MainActor (Int) async throws -> Void)"),
   (["_", "completion"], set(), {"completion"}))

# ---- 尾随闭包 ----
sig = (["_", "caption", "systemImage", "action", "content"], {"caption", "systemImage", "action"}, {"action", "content"})
code = us.blank_code('PanelCard("本月", caption: "x") {\n    Text("a")\n}\nText("b")\n')
eq("trailing_labels 无标签", us.trailing_labels(code, code.find(")")), [""])
eq("尾随闭包匹配 content", us.signature_accepts(*sig, ["_", "caption"], [""]), True)
code2 = us.blank_code('PanelCard("本月") { content in\n    Text("a")\n}\n')
eq("尾随闭包（content in）", us.signature_accepts(*sig, ["_"], us.trailing_labels(code2, code2.find(")"))), True)
code3 = us.blank_code('Foo(a: 1)\nif x {\n    y()\n}\n')
eq("不是尾随闭包", us.trailing_labels(code3, code3.find(")")), [])
eq("缺必填闭包 → 不匹配", us.signature_accepts(*sig, ["_", "caption"], []), False)

# ---- check_swift.check_isolation ----
iso = {"FooModel": True, "FooView": True}


def iso_check(src):
    return sw.check_isolation(sw.blank_code(src), "t.swift", iso)


eq("两行写法的 @MainActor View 不报错", iso_check(
    "@MainActor\nstruct FooView: View {\n    private func load(_ app: AppModel) async {}\n}\n"), [])
eq("没标 @MainActor 的 View 报 ERROR", len(iso_check(
    "struct BarView: View {\n    var body: some View { Text(\"x\") }\n}\n")), 1)
eq("@MainActor 类里的方法不报 WARN", iso_check(
    "@MainActor\n@Observable\nfinal class FooModel {\n    func load(_ app: AppModel) async {}\n    static func go(_ m: FooModel) {}\n}\n"), [])
eq("一行写法的 @MainActor 类", iso_check(
    "@MainActor final class BazModel {\n    func load(_ app: AppModel) async {}\n}\n"), [])
eq("@MainActor 类的 extension 不报 WARN", iso_check(
    "extension FooModel {\n    func save(_ app: AppModel) async {}\n}\n"), [])
eq("自由函数带 AppModel 报 WARN", len(iso_check("func helper(_ app: AppModel) {}\n")), 1)
eq("非隔离类型里的方法报 WARN", len(iso_check("struct Thing {\n    func go(_ model: BarModel) {}\n}\n")), 1)
eq("标了 @MainActor 的自由函数不报", iso_check("@MainActor func helper(_ app: AppModel) {}\n"), [])
eq("UIViewControllerRepresentable 不算 View", iso_check(
    "struct CameraPicker: UIViewControllerRepresentable {\n    func makeUIViewController(context: Context) -> UIViewController { UIViewController() }\n}\n"), [])
eq("private struct View 也要 @MainActor", len(iso_check(
    "@MainActor struct Outer: View {\n    private struct Inner: View {\n        var body: some View { Text(\"x\") }\n    }\n}\n")), 1)
eq("带闭包参数（含括号）的方法", len(iso_check(
    "struct Thing2 {\n    func run(_ block: @MainActor () -> Void, app: AppModel) {}\n}\n")), 1)

# ---- check_swift.check_chart_content（iOS 27 SDK：Chart 内容里的条件语句有崩溃风险）----


def chart_check(src):
    return sw.check_chart_content(sw.blank_code(src), "t.swift")


eq("Chart 内容里直接写 if → 报错", len(chart_check(
    "Chart {\n    BarMark(x: 1)\n    if let s = sel {\n        RuleMark(x: s)\n    }\n}\n")), 1)
eq("Chart(data) 内容里写 if → 报错", len(chart_check(
    "Chart(points) { point in\n    PointMark(x: point.x)\n    if point.cur {\n        PointMark(x: point.x)\n    }\n}\n")), 1)
eq("ForEach 内容闭包里的 if 也报错", len(chart_check(
    "Chart {\n    ForEach(items) { item in\n        BarMark(x: item.x)\n        if item.sel {\n            BarMark(x: 1)\n        }\n    }\n}\n")), 1)
eq("条件写进三元 / ForEach 数组 → 不报", chart_check(
    "Chart {\n    ForEach(sel.map { [$0] } ?? [], id: \\.self) { s in\n        RuleMark(x: .value(\"选中\", s))\n    }\n"
    "    ForEach(points) { p in\n        let cur = p.i == 1\n        PointMark(x: .value(\"x\", p.i))\n            .symbolSize(cur ? 60 : 30)\n    }\n}\n"), [])
eq("Chart 内容里的 ViewBuilder 闭包（.annotation）里的 if 不算", chart_check(
    "Chart {\n    BarMark(x: 1)\n        .annotation(position: .top) {\n            if show {\n                Text(\"a\")\n            }\n        }\n}\n"), [])
eq("Chart 外面的 AxisValueLabel 里的 if 不算", chart_check(
    "Chart {\n    BarMark(x: 1)\n}\n.chartXAxis {\n    AxisMarks { value in\n        AxisValueLabel {\n            if let v = value.as(Double.self) {\n                Text(\"a\")\n            }\n        }\n    }\n}\n"), [])
eq("注释和字符串里的 if 不算", chart_check(
    "Chart {\n    BarMark(x: 1) // if selected\n    BarMark(x: 2)\n}\n"), [])

# ---- check_swift.scan_file：首次真实编译报过的错（排他性访问、常量名、Task 的 Void? 返回）----


def scan(src):
    problems, _code = sw.scan_file("t.swift", src, {})
    return [p for p in problems if "[ERROR]" in p]


eq("可选链同语句读写 → 报错", len(scan(
    "func f(_ c: URLComponents?) {\n    c?.path = (c?.path ?? \"\") + \"/x\"\n}\n")), 1)
eq("先读局部变量再写 → 不报", scan("func f(_ c: URLComponents?) {\n    let base = c?.path ?? \"\"\n    c?.path = base + \"/x\"\n}\n"), [])
eq("不同属性 / 不同变量的可选链 → 不报", scan("func f(_ a: URLComponents?, _ b: URLComponents?) {\n    a?.path = (b?.path ?? \"\") + \"/x\"\n    a?.path = (a?.query ?? \"\")\n}\n"), [])
eq("ImageIO 常量名写错（原始写法）→ 报错", len(scan("let w = props[kCGImageSourcePixelWidth]\n")), 1)
eq("ImageIO 常量名写错（多写 Property）→ 报错", len(scan("let w = props[kCGImageSourcePropertyPixelWidth]\n")), 1)
eq("ImageIO 常量名正确（kCGImagePropertyPixelWidth）→ 不报", scan("let w = props[kCGImagePropertyPixelWidth]\n"), [])
eq("缩略图选项的 kCGImageSource* 常量 → 不报", scan("let o = [kCGImageSourceThumbnailMaxPixelSize: 1080]\n"), [])
eq("let t = Task { [weak self] in await self?.x() } → 报错", len(scan(
    "func f() {\n    let task = Task { [weak self] in\n        await self?.run()\n    }\n    handle = task\n}\n")), 1)
eq("闭包里丢弃返回值 → 不报", scan(
    "func f() {\n    let task = Task { [weak self] in\n        _ = await self?.run()\n    }\n}\n"), [])
eq("闭包有多条语句 / 直接赋给属性 → 不报", scan(
    "func f() {\n    streamTask = Task { [weak self] in\n        await self?.run()\n    }\n"
    "    let task = Task { [weak self] in\n        await self?.run()\n        self?.clear()\n    }\n}\n"), [])

# ---- check_swift.check_int_interp（字符串里直接插值整数会带千分位：「我们的 2,026」）----


def interp(src):
    return sw.check_int_interp("t.swift", src)


eq("Text 插值年份 → 报", len(interp('Text("我们的 \\(model.year)")\n')), 1)
eq("较去年（表达式）→ 报", len(interp('Text("较 \\(model.year - 1) 年：")\n')), 1)
eq("包了 String → 不报", interp('Text("我们的 \\(String(model.year))")\n'), [])
eq(".count → 报", len(interp('Text("\\(items.count) 条")\n')), 1)
eq("同一行两处 → 报两条", len(interp('Text("\\(count) / \\(model.maxMembers) 位成员")\n')), 2)
eq("Int(…) → 报", len(interp('Text("\\(Int(x * 100))%")\n')), 1)
eq("camelCase 里的 total / max… → 报", len(interp('f("\\(usage.usedTotal) · \\(usage.glm.maxPerFamilyPerWindow)")\n')), 2)
eq("金额 / 日期 / 已格式化 → 不报", interp('Text("¥\\(Money.format(x)) \\(date.formatted()) \\(LedgerDate.today()) \\(String(n))")\n'), [])
eq("纯字符串表达式 → 不报", interp('Text("\\(entry.name) · \\(sort.rawValue)")\n'), [])
eq("注释里的不算", interp('// Text("\\(year)")\n'), [])
eq("字符串外面的括号不算", interp("f(year, count)\n"), [])
eq("插值里带括号的表达式", len(interp('Text("\\(model.importableRows.count - 50) 条")\n')), 1)
eq("多行字符串里的也算", len(interp('Text("""\n共 \\(total) 条\n""")\n')), 1)

# ---- check_swift.check_string_literal_newlines（单行字符串字面量含插值不能跨行：
#      SwiftDriver 解析阶段直接报 Unterminated string literal，2026-12-13 云端编译栽的坑）----


def snewline(src):
    return sw.check_string_literal_newlines("t.swift", src)


eq("单行字符串跨行 → 报错", len(snewline('let a = "hello\nworld"\n')), 1)
eq("插值内部跨行 → 报错（ReceivablesView 栽的坑）", len(snewline(
    'Text("\\(Text("约定 ¥" + expected\n        + " · 待收 ").foregroundColor(c))")\n')), 1)
eq("插值内部转义续行 → 也报", len(snewline('let a = "abc\\\ndef"\n')), 1)
eq("同一字面量只报一次", len(snewline('let a = "\\(x +\n y +\n z)"\n')), 1)
eq("合法单行插值 → 不报", snewline(
    'Text("\\(Text("约定 ¥" + expected + " · 待收 ").foregroundColor(c))")\n'), [])
eq("代码里的普通换行 → 不报", snewline('let x = "a" + expected\n    + "b"\n'), [])
eq("调用实参间的换行 → 不报", snewline('foo("a",\n  "b",\n  "\\(c)")\n'), [])
eq("多行字符串 \"\"\" → 不报", snewline('let s = """\n共 \\(total) 条\n更多 \\(name)\n"""\n'), [])
eq("多行字符串里的多行插值 → 不报", snewline('let s = """\n共 \\(a +\n b) 条\n"""\n'), [])
eq("注释里的引号与换行 → 不报", snewline('// "未闭合的字符串\nlet b = 1 /* " 还是注释\n*/ let c = "x"\n'), [])
eq("转义引号 / \\n 转义 → 不报", snewline('let a = "他说：\\"你好\\"\\n再见"\n'), [])
eq("嵌套插值都合法 → 不报", snewline('let a = "x \\(f("y \\(z) w") ) v"\n'), [])

# ---- check_swift.check_axis_ticks（金额图表误用体重图的 niceRangeTicks，2026-12-15 真机截图）----


def ticks_check(rel, src):
    return sw.check_axis_ticks(sw.blank_code(src), rel)


eq("金额图表用 niceRangeTicks → 报错", len(ticks_check(
    "Features/Statistics/CategoryTrendSheet.swift", "let t = ChartStyle.niceRangeTicks(min: low, max: high)\n")), 1)
eq("体重图用 niceRangeTicks → 不报", ticks_check(
    "Features/Weights/WeightTrendCard.swift", "let t = ChartStyle.niceRangeTicks(min: a, max: b)\n"), [])
eq("ChartStyle 里的定义 → 不报", ticks_check(
    "DesignSystem/Components/ChartStyle.swift", "static func niceRangeTicks(min a: Double) -> [Double] { [] }\n"), [])
eq("路径带反斜杠：体重图 → 不报", ticks_check(
    "Features\\Weights\\WeightTrendCard.swift", "ChartStyle.niceRangeTicks(1, 2)\n"), [])
eq("路径带反斜杠：金额图表 → 报错", len(ticks_check(
    "Features\\Statistics\\CategoryTrendSheet.swift", "ChartStyle.niceRangeTicks(1, 2)\n")), 1)
eq("金额图表用 amountTicks、注释里提到 niceRangeTicks → 不报", ticks_check(
    "Features/Statistics/TrendChartView.swift",
    "// 不要用 niceRangeTicks(\nlet t = ChartStyle.amountTicks(min: 0, max: 1, baselineAtZero: true)\n"), [])
eq("同一文件两处（含空格写法）→ 每个文件只报一条", len(ticks_check(
    "Features/Statistics/CategoryTrendSheet.swift",
    "ChartStyle.niceRangeTicks(1, 2)\nChartStyle.niceRangeTicks (3, 4)\n")), 1)

# ---- check_swift.check_duplicate_top_level_types（同目标重复顶层类型声明，如 a7784d3 单测重名）----


def dup_check(files_map, only=""):
    blanked = {k: sw.blank_code(v) for k, v in files_map.items()}
    return sw.check_duplicate_top_level_types(blanked, only)


eq("同测试目标两个文件声明同名非 private 顶层 struct → 报错", len(dup_check({
    "FamilyBillsTests/ATests.swift": "struct SameTests {\n    func a() {}\n}\n",
    "FamilyBillsTests/BTests.swift": "struct SameTests {\n    func b() {}\n}\n",
})), 1)
eq("同目标两个文件各自声明同名 private struct → 不报", dup_check({
    "FamilyBillsTests/ATests.swift": "private struct MockBox { let id: Int }\n",
    "FamilyBillsTests/BTests.swift": "private struct MockBox { let name: String }\n",
}), [])
eq("不同目标（主工程 vs 单测）同名不报", dup_check({
    "FamilyBills/App/Foo.swift": "struct HelperBox {}\n",
    "FamilyBillsTests/FooTests.swift": "struct HelperBox {}\n",
}), [])
eq("多文件 extension 同名类型 → 不报", dup_check({
    "FamilyBills/Features/Chat/ChatStore.swift": "final class ChatStore {}\n",
    "FamilyBills/Features/Chat/ChatStore+Transport.swift": "extension ChatStore {}\n",
}), [])
eq("不同外层类型内的同名嵌套类型 → 不报", dup_check({
    "FamilyBills/A.swift": "struct OuterA {\n    struct Row {}\n}\n",
    "FamilyBills/B.swift": "struct OuterB {\n    struct Row {}\n}\n",
}), [])
eq("扩展多行字符串 #\"\"\"...\"\"\"# 括号配对正常",
   sw.check_brackets("t.swift", sw.blank_code(
       'struct S {\n    let s = #"""\n    "a""b"""\n    """#\n}\n')), [])
eq("check_usage 识别 convenience init",
   us.TypeIndex({"a.swift": us.blank_code(
       "final class Foo {\n    init(a: Int) {}\n    convenience init(b: String, c: Int = 1) { self.init(a: c) }\n}\n"
   )}).init_signatures("Foo"),
   [(["a"], set(), set()), (["b", "c"], {"c"}, set())])

# ---- check_usage.is_layout_call（Layout 协议的类型用尾随闭包传内容，2026-12-23 FlowLayout）----
layout_idx = us.TypeIndex({
    "a.swift": us.blank_code("struct WrapFlow: Layout {\n    var spacing: CGFloat = 8\n}\n"),
    "b.swift": us.blank_code("struct PlainCard: View {\n    var title: String\n}\n"),
})
eq("Layout 类型带不带标签的尾随闭包 → 算 callAsFunction", us.is_layout_call(layout_idx, "WrapFlow", [""]), True)
eq("Layout 类型只传 init 参数 → 不算", us.is_layout_call(layout_idx, "WrapFlow", []), False)
eq("带标签的尾随闭包不算 callAsFunction", us.is_layout_call(layout_idx, "WrapFlow", ["content"]), False)
eq("不是 Layout 的类型 → 不算", us.is_layout_call(layout_idx, "PlainCard", [""]), False)
eq("不认识的类型 → 不算", us.is_layout_call(layout_idx, "NoSuchFlow", [""]), False)
eq("Layout 类型的 init 标签照常核对",
   us.signature_accepts(*layout_idx.init_signatures("WrapFlow")[0], ["spacing"], []), True)

# ---- check_swift.check_expect_try（#expect(try …) 所在的测试函数必须 throws，2026-12-20 运行 #57）----


def expect_try(src):
    return sw.check_expect_try(sw.blank_code(src), "t.swift")


eq("#expect(try …) 在没有 throws 的函数里 → 报错", len(expect_try(
    '@Test("x")\nfunc f() {\n    #expect(try g() == 1)\n}\n')), 1)
eq("函数声明了 throws → 不报", expect_try(
    "func f() throws {\n    #expect(try g() == 1)\n    #require(try g())\n}\n"), [])
eq("签名跨行且带 throws → 不报", expect_try(
    "func f(\n    a: Int\n) async throws -> Void {\n    #expect(try g(a) == 1)\n}\n"), [])
eq("#expect(throws:) { try … } 的闭包写法 → 不报", expect_try(
    "func f() {\n    #expect(throws: E.self) { try g() }\n}\n"), [])
eq("try? / try! → 不报", expect_try("func f() {\n    #expect((try? g()) == 1)\n}\n"), [])
eq("同一函数里两处 → 只报一条", len(expect_try(
    "func f() {\n    #expect(try g() == 1)\n    #expect(try g() == 2)\n}\n")), 1)

# ---- 2026-12-22 整改新增：块注释后的行号、Chart 嵌套括号 / Group、跨行与嵌套 try、do-catch ----

eq("多行块注释后的行号不翻倍", sw.string_interpolations(
    '/* c1\n c2\n c3 */\nlet a = "\\(count)"\n')[0][0], 4)
eq("块注释后紧跟的插值行号正确", sw.string_interpolations(
    '/* 一\n二 */\nlet x = 1\nf("\\(total)")\n')[0][0], 4)


def chart_check2(src):
    return sw.check_chart_content(sw.blank_code(src), "t.swift")


eq("Chart(Array(items)) { 嵌套括号的头也进内容检查", len(chart_check2(
    "Chart(Array(items)) { item in\n    if item.x > 0 {\n        BarMark(x: item.x)\n    }\n}\n")), 1)
eq("Chart { Group { if … } } 里的条件也报", len(chart_check2(
    "Chart {\n    Group {\n        if ok {\n            BarMark(x: 1)\n        }\n    }\n}\n")), 1)
eq("Chart { Group(alignment:) { switch … } } 同样往里扫", len(chart_check2(
    "Chart {\n    Group(alignment: .leading) {\n        switch mode {\n        default: BarMark(x: 1)\n        }\n    }\n}\n")), 1)
eq("Group 里的干净内容不误报", chart_check2(
    "Chart {\n    Group {\n        BarMark(x: 1)\n    }\n}\n"), [])
eq("ForEach + Group 嵌套都干净 → 不报", chart_check2(
    "Chart {\n    ForEach(items) { item in\n        Group {\n            BarMark(x: item.x)\n        }\n    }\n}\n"), [])

eq("#expect( 跨行接 try 没标 throws → 报错", len(expect_try(
    "@Test\nfunc f() {\n    #expect(\n        try g() == 1\n    )\n}\n")), 1)
eq("#expect( 跨行 + throws → 不报", expect_try(
    "func f() throws {\n    #expect(\n        try g() == 1\n    )\n}\n"), [])
eq("#expect( 里嵌套的 try 也报", len(expect_try(
    "func f() {\n    #expect(try outer(try inner()) == 1)\n}\n")), 1)
eq("do-catch 里的 #expect(try …) → 不报", expect_try(
    'func f() {\n    do {\n        #expect(try g() == 1)\n    } catch {\n        Issue.record("x")\n    }\n}\n'), [])
eq("do 块之后的 #expect(try …) 仍要报（别被兄弟 do 带偏）", len(expect_try(
    'func f() {\n    do {\n        let y = try g()\n        #expect(y)\n    } catch {\n        Issue.record("x")\n    }\n'
    "    #expect(try g() == 2)\n}\n")), 1)

eq("extension 里的 init 不 suppress memberwise init",
   us.TypeIndex({"a.swift": us.blank_code(
       'struct Bar {\n    var a: Int\n    var b: String = "x"\n}\n'
       "extension Bar {\n    init(c: Int) { self.a = c }\n}\n"
   )}).init_signatures("Bar"),
   [(["a", "b"], {"b"}, set())])
eq("类型体里的 init 仍然 suppress memberwise init",
   us.TypeIndex({"a.swift": us.blank_code(
       "struct Baz {\n    var a: Int\n    init(a: Int, b: Int = 2) { self.a = a }\n}\n"
   )}).init_signatures("Baz"),
   [(["a", "b"], {"b"}, set())])
eq("extension 的成员仍算类型成员",
   "extCalc" in us.TypeIndex({"a.swift": us.blank_code(
       "struct Qux {\n    var a: Int\n}\nextension Qux {\n    func extCalc() -> Int { a }\n}\n"
   )}).members("Qux"),
   True)

for f in fails:
    print("FAIL", f)
print(f"自测完成：{len(fails)} 个失败")
sys.exit(1 if fails else 0)
