import Foundation

// 任务 A7 · 示例账本数据（移植 Web 端 lib/demoData.ts，方案 §2.2 决策 B：前端 mock 不落库）。
// 只供 DemoLedgerView / DemoStatsView 只读渲染：两位成员各自付款、预算超支、一笔退款，
// 金额符合业务规则（>0、两位小数）。日期相对「今天」回看，保证示例永远新鲜。不发任何网络请求。

/// 示例账目行
struct DemoEntry: Identifiable, Hashable, Sendable {
    /// date = "yyyy-MM-dd"；time = "HH:mm"；kind 非空表示退款
    var id: String { date + "-" + time }
    let date: String
    let time: String
    let categoryName: String
    /// Web 端 lucide 图标名（经 CategorySymbols 映射为 SF Symbol）
    let icon: String
    let amount: Decimal
    let payer: String
    let note: String
    let kind: String?

    var isRefund: Bool { kind != nil }
}

/// 示例汇总（与 Web 端 demoTotals 一致）
struct DemoTotals: Hashable, Sendable {
    let expense: Decimal
    let income: Decimal
    let surplus: Decimal
    let count: Int
}

/// 月度节奏示意（近 12 个月）
struct DemoMonth: Hashable, Sendable {
    let label: String
    let income: Decimal
    let expense: Decimal
    /// 是否当月（描边标记）
    let isCurrent: Bool
}

/// 分类排行（本月 TOP）
struct DemoCategoryRank: Hashable, Sendable {
    let name: String
    let amount: Decimal
    let icon: String
    /// "#rrggbb" 颜色串
    let color: String
    /// 环比变化（%）；0 不显示
    let delta: Int
}

/// 示例数据（enum 兼作命名空间；数值照搬 demoData.ts）。
/// entries / totals / months 相对「今天」生成且互相派生，按天缓存整份快照：
/// 同一天内多次渲染只构建一次，不再每张卡各建一遍数组。
@MainActor
enum DemoData {
    static let familyName = "示例家庭"
    static let budgetTotal = Decimal(800)

    /// 按收付款人聚合的成员收支（直接从 entries 派生，永不与列表数据打架）
    struct DemoMemberTotals: Hashable, Sendable {
        let name: String
        let income: Decimal
        let expense: Decimal
    }

    /// 预算使用率：从当月 entries 派生（旧实现硬编码 108%，列表一改就自相矛盾）
    static var budgetSpentPercent: Int {
        let spent = snapshotForToday().totals.expense
        guard budgetTotal > 0 else { return 0 }
        return Int((spent / budgetTotal * 100).doubleValue.rounded())
    }

    /// 谁付的钱：支出只算非退款行，收入只算退款行（¥9,000 工资是家庭收入，不归属到成员）
    static var memberTotals: [DemoMemberTotals] {
        let list = snapshotForToday().entries
        var order: [String] = []
        var byPayer: [String: (income: Decimal, expense: Decimal)] = [:]
        for entry in list {
            if byPayer[entry.payer] == nil { order.append(entry.payer) }
            var bucket = byPayer[entry.payer] ?? (Decimal(0), Decimal(0))
            if entry.isRefund {
                bucket.income += entry.amount
            } else {
                bucket.expense += entry.amount
            }
            byPayer[entry.payer] = bucket
        }
        return order.map { member in
            DemoMemberTotals(name: member,
                             income: byPayer[member]?.income ?? Decimal(0),
                             expense: byPayer[member]?.expense ?? Decimal(0))
        }
    }

    /// 当日快照（entries + 派生的 totals / months）
    private struct DaySnapshot {
        let entries: [DemoEntry]
        let totals: DemoTotals
        let months: [DemoMonth]
    }

    private static var cachedDay = ""
    private static var cachedSnapshot: DaySnapshot?

    private static func snapshotForToday() -> DaySnapshot {
        let today = LedgerDate.today()
        if let cachedSnapshot, cachedDay == today {
            return cachedSnapshot
        }
        let next = buildSnapshot(today: today)
        cachedDay = today
        cachedSnapshot = next
        return next
    }

    static var entries: [DemoEntry] { snapshotForToday().entries }
    static var totals: DemoTotals { snapshotForToday().totals }
    /// 月度节奏（近 12 个月示意）：数值是静态示意，不参与任何真实统计
    static var months: [DemoMonth] { snapshotForToday().months }

    private static func buildSnapshot(today: String) -> DaySnapshot {
        let list = buildEntries(today: today)
        let expense = list.filter { !$0.isRefund }.reduce(Decimal(0)) { $0 + $1.amount }
        let income = list.filter { $0.kind == "退款" }.reduce(Decimal(0)) { $0 + $1.amount } + amount("9000")
        let totals = DemoTotals(expense: expense.rounded(toPlaces: 2),
                                income: income,
                                surplus: (income - expense).rounded(toPlaces: 2),
                                count: list.count)
        // 近 12 个月动态生成（相对当前月回看 11 个月）：「本月」永远在列且用真实汇总；
        // 往月标签跟随系统月份（1 月打开看到 2月…12月，而不是写死的 12月 打头）
        let historicalExpenses = ["5200", "6100", "4800", "5600", "4900", "6300",
                                  "5800", "6600", "5400", "6900", "6150"]
        let currentMonth = LedgerDate.currentMonth()
        var months: [DemoMonth] = []
        for offset in -11...0 {
            if offset == 0 {
                months.append(DemoMonth(label: "本月", income: totals.income,
                                        expense: totals.expense, isCurrent: true))
            } else {
                let month = LedgerDate.shiftMonth(currentMonth, offset)
                let label = String(LedgerDate.monthNumber(of: month)) + "月"
                months.append(DemoMonth(label: label, income: amount("9000"),
                                        expense: amount(historicalExpenses[offset + 11]),
                                        isCurrent: false))
            }
        }
        return DaySnapshot(entries: list, totals: totals, months: months)
    }

    /// "n 天前" 的日期（Asia/Shanghai 口径，同 Web 端 daysAgo）
    private static func daysAgo(_ n: Int, today: String) -> String {
        LedgerDate.shiftDays(today, -n)
    }

    private static func amount(_ text: String) -> Decimal {
        Decimal(string: text) ?? 0
    }

    private static func buildEntries(today: String) -> [DemoEntry] {
        [
            DemoEntry(date: daysAgo(0, today: today), time: "08:20", categoryName: "餐饮", icon: "utensils",
                      amount: amount("12"), payer: "小林", note: "早餐豆浆油条", kind: nil),
            DemoEntry(date: daysAgo(0, today: today), time: "12:30", categoryName: "餐饮", icon: "utensils",
                      amount: amount("32"), payer: "小夏", note: "两个人的午餐", kind: nil),
            DemoEntry(date: daysAgo(1, today: today), time: "18:05", categoryName: "买菜", icon: "carrot",
                      amount: amount("86.5"), payer: "小夏", note: "周末买菜", kind: nil),
            DemoEntry(date: daysAgo(2, today: today), time: "09:10", categoryName: "交通", icon: "train",
                      amount: amount("5.4"), payer: "小林", note: "地铁上班", kind: nil),
            DemoEntry(date: daysAgo(2, today: today), time: "19:40", categoryName: "日用", icon: "coffee",
                      amount: amount("45"), payer: "小林", note: "洗衣液纸巾", kind: nil),
            DemoEntry(date: daysAgo(3, today: today), time: "12:00", categoryName: "餐饮", icon: "utensils",
                      amount: amount("128"), payer: "小夏", note: "和朋友聚餐", kind: nil),
            DemoEntry(date: daysAgo(4, today: today), time: "20:15", categoryName: "娱乐", icon: "gamepad",
                      amount: amount("79.9"), payer: "小林", note: "两张电影票", kind: nil),
            DemoEntry(date: daysAgo(5, today: today), time: "11:00", categoryName: "日用", icon: "coffee",
                      amount: amount("230"), payer: "小夏", note: "给家里添了个小家电", kind: nil),
            DemoEntry(date: daysAgo(6, today: today), time: "15:30", categoryName: "购物", icon: "shopping-bag",
                      amount: amount("245"), payer: "小林", note: "换季外套", kind: nil),
            DemoEntry(date: daysAgo(6, today: today), time: "16:00", categoryName: "退款", icon: "rotate-ccw",
                      amount: amount("59"), payer: "小林", note: "尺码不合适，退货退款", kind: "退款"),
            DemoEntry(date: daysAgo(6, today: today), time: "21:00", categoryName: "医疗", icon: "heart-pulse",
                      amount: amount("35.6"), payer: "小夏", note: "感冒药", kind: nil),
        ]
    }

    static let categories: [DemoCategoryRank] = [
        DemoCategoryRank(name: "日用", amount: amount("275"), icon: "coffee", color: "#c4a16d", delta: 45),
        DemoCategoryRank(name: "购物", amount: amount("245"), icon: "shopping-bag", color: "#be92a8", delta: -30),
        DemoCategoryRank(name: "餐饮", amount: amount("172"), icon: "utensils", color: "#cd956a", delta: 12),
        DemoCategoryRank(name: "买菜", amount: amount("86.5"), icon: "carrot", color: "#80a17e", delta: -8),
        DemoCategoryRank(name: "娱乐", amount: amount("79.9"), icon: "gamepad", color: "#89aab0", delta: 0),
    ]
}
