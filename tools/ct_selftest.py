#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""check_types.py 的回归自测：把一段「故意写错」的探针源码交给检查器，核对它报出的正是这些错误、且没有别的。

用法（仓库根目录）：python -I tools/ct_selftest.py
退出码：与预期不一致 → 1。
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import check_types as ct  # noqa: E402
from ct_index import Index  # noqa: E402
from ct_lex import lex, match_brackets  # noqa: E402
from ct_walk import Walker  # noqa: E402

PROBE = r'''
import SwiftUI

@MainActor struct ProbeView: View {
    @Environment(AppModel.self) private var app
    @State private var model = LedgerModel()

    var body: some View {
        List {
            ForEach(app.session.members) { member in
                Text(member.nicknamee)
                Text(member.nickname)
            }
            if model.showsBudgetBar(app.session.budgetTotal) {
                Text("x")
            }
        }
        .onChange(of: app.revision) { _, _ in
            Task { await model.load(app) }
        }
    }

    func probe(_ transfer: Transfer, entry: Entry, app: AppModel) async {
        let note = transfer.noteText
        let n2 = transfer.note ?? ""
        let title = entry.categoryName
        let x = entry.categoryNamee
        _ = LedgerDate.monthNumber(ofx: "2026-01")
        _ = LedgerDate.monthNumber(of: "2026-01")
        let amount = Money.format(entry.amount)
        let theme = Theme.primaryy
        let ok = try? await app.services.entries.entry(id: entry.id)
        let bad = try? await app.services.entries.entry(IDD: entry.id)
        app.toast.success("x")
        if LedgerDate.isValidMonth("2026-01") {
            app.toast.show("y")
        }
        let page = try? await app.services.entries.list(EntryListQuery(start: "a", end: "b", page: 1, size: 20))
        let color = Color.white
        var dict: [AppTab: [Route]] = [:]
        if let last = dict[AppTab.ledger]?.last {
            Text(Route.review.title)
        }
        for item in app.session.categories {
            let a = item.name
            let b = item.namee
        }
        let names = app.session.categories.map { $0.name }
        let badNames = app.session.categories.filter { $0.namee.isEmpty }
        _ = LedgerDate.timeLabel(entry)
        _ = ChatSeq.compare("1", app.session.categories.last)
        _ = ChatSeq.compare("1", app.session.categories.first?.name)
        app.demo = true
        _ = model.listQuery(page: 1)
        switch entry.type {
        case .expense:
            break
        case .income:
            break
        }
        switch app.settings.appearance {
        case .system:
            break
        }
        switch app.settings.appearance {
        case .system:
            break
        default:
            break
        }
        self.testAssign(message, mode: entry.type == .income ? .income : .expense)
        _ = [note, n2, title, x, amount, theme, ok, bad, page, color, names, badNames]
    }

    func testAssign(_ message: ChatMessage, mode: EditorFormType) {
        name = message
        name = message.seq
        let tone: BeneficiaryTone = mode == .income ? .owner : .partner
        var kind: EditorFormType = .expense
        kind = mode == .transfer
        kind = mode == .transfer ? .transfer : .expense
        self.name = message.content
        self.name = message.content
            .uppercased()
        _ = [tone, kind]
    }

    var name = ""
}

final class ProbeModel {
    let app: AppModel
    let name: String
    var title = ""
    @FocusState private var focused: Bool

    init(app: AppModel) {
        fill()
        self.app = app
        let upper = name.uppercased()
        self.name = upper
    }

    func fill() {}
}

final class ProbeMissing {
    let value: Int
    var title = ""

    init() {
        if title.isEmpty {
            title = "x"
        }
    }
}

final class ProbeReadEarly {
    let value: Int
    var title = ""

    init() {
        if value > 0 {
            title = "x"
        }
        value = 1
    }
}
'''

EXPECTED = [
    "'member'（Member）没有成员 'nicknamee'",
    "'transfer'（Transfer）没有成员 'noteText'",
    "'entry'（Entry）没有成员 'categoryNamee'",
    "LedgerDate 没有方法 'monthNumber(ofx:)'",
    "'Theme'（Theme）没有成员 'primaryy'",
    "EntryService 没有方法 'entry(IDD:)'",
    "'item'（Category）没有成员 'namee'",
    "'$0'（Category）没有成员 'namee'",
    "'timeLabel' 的参数 '_' 的实参类型是 Entry，声明却是 String",
    "'compare' 的参数 '_' 的实参类型是 Category，声明却是 String",
    "AppModel 的 'demo' 是 private(set)，不能在别的文件里赋值",
    "LedgerModel 的方法 'listQuery' 是 private，不能在别的文件里调用",
    "switch 没有穷举 'AppearanceSetting' 的 case：light、dark（也没有 default）",
    "赋值给 'name' 的右边类型是 ChatMessage，目标却是 String",
    "赋值给 'kind' 的右边类型是 Bool，目标却是 EditorFormType",
    "init 在存储属性（app、name）初始化之前调用了实例方法 'fill'",
    "init 在给存储属性 'name' 赋初值之前就读到了它",
    "init 在给存储属性 'value' 赋初值之前就读到了它",
]
assert ct.SRC  # 探针里 ProbeMissing 的 init 什么都没赋值：结束时应报 value 没赋初值
EXPECTED.append("init 结束时存储属性还没赋初值：value")


def main() -> int:
    try:
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    except Exception:
        pass
    sources = ct.load_sources()
    toks = lex(PROBE)
    sources["TEST/probe.swift"] = (toks, match_brackets(toks))
    index = Index(sources)
    walker = Walker(index)
    walker.run_file("TEST/probe.swift", toks, sources["TEST/probe.swift"][1], index.consts)
    reports = [r for r in walker.reports if r.startswith("[TYPES] TEST/")]
    fails = []
    for want in EXPECTED:
        hit = [r for r in reports if want in r]
        if len(hit) != 1:
            fails.append(f"预期恰好 1 条：{want}\n    实际：{hit or '无'}")
    for r in reports:
        if not any(want in r for want in EXPECTED):
            fails.append(f"多报了：{r}")

    # ---- ct_index：可失败构造器（init?( / init!(）与跨文件 private 同名类型（2026-12-22 整改）----
    def mini_index(*files):
        srcs = {}
        for path, text in files:
            toks = lex(text)
            srcs[path] = (toks, match_brackets(toks))
        return Index(srcs)

    box_idx = mini_index(("A/Box.swift", "struct Box {\n    init?(id: Int) {}\n    init!(raw: String) {}\n"
                                  "    init(a: Int, b: Int = 1) {}\n}\n"))
    got = sorted(tuple(f.labels) for f in box_idx.types["Box"].inits)
    if got != [("a", "b"), ("id",), ("raw",)]:
        fails.append(f"init?( / init!( 没有被索引进构造器列表：{got}")

    priv_idx = mini_index(("PRIV/A.swift", "private struct Mock { let a: Int }\n"),
                          ("PRIV/B.swift", "private struct Mock { let b: String }\n"))
    for path, member in (("PRIV/A.swift", "a"), ("PRIV/B.swift", "b")):
        info = priv_idx.privates.get(path, {}).get("Mock")
        if info is None or member not in info.props:
            fails.append(f"{path} 的 private Mock 没有进 per-file 私有索引")

    # 端到端：B 文件里的 Mock(b:) 必须对到 B 自己的 Mock（修复前会撞到 A 文件的同名 private 桩）
    for path, probe_src, good_label, bad_member in (
            ("PRIV/A.swift", "private struct Mock { let a: Int }\n"
                             "func useA() {\n    let m = Mock(a: 1)\n    let x = m.a\n    let y = m.b\n    _ = [x, y]\n}\n",
             "a", "b"),
            ("PRIV/B.swift", 'private struct Mock { let b: String }\n'
                             'func useB() {\n    let m = Mock(b: "s")\n    let y = m.b\n    let x = m.a\n    _ = [x, y]\n}\n',
             "b", "a")):
        toks = lex(probe_src)
        mtch = match_brackets(toks)
        probe_index = Index({path: (toks, mtch)})
        probe_walker = Walker(probe_index)
        probe_walker.run_file(path, toks, mtch, probe_index.consts)
        found = [r for r in probe_walker.reports if r.startswith("[TYPES]")]
        want = [f"没有成员 '{bad_member}'"]
        if not any(w in r for r in found for w in want):
            fails.append(f"{path}：没报出 {want}（实际：{found}）")
        if any(good_label in r for r in found):
            fails.append(f"{path}：本文件自己的 Mock 成员 '{good_label}' 被误报（实际：{found}）")

    for f in fails:
        print("FAIL", f)
    print(f"check_types 自测：探针 {len(EXPECTED)} 个预期问题，实际报出 {len(reports)} 条，失败 {len(fails)} 项")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
