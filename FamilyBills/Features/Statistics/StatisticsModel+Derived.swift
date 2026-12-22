import Foundation

// StatisticsModel 派生缓存重建扩展（排行 / 预算进度 / 结构序列 / 两年对比 / 热力图网格）

extension StatisticsModel {
    // MARK: - 派生缓存重建

    /// data 更新后重建排行、占比分母、月份支出与「钱为谁花」分段（一次遍历，不再逐帧排序）
    func rebuildDerived(members: [Member], budgets: [CategoryBudget]) {
        let statistics = data
        let consumption = statistics?.consumption
        var netLookup: [Int: Decimal] = [:]
        for category in consumption?.categories ?? [] {
            netLookup[category.categoryId] = category.net
        }
        consumptionNet = netLookup
        if consumption != nil {
            categoryDenominator = consumption?.summary.netExpense ?? 0
        } else {
            categoryDenominator = statistics?.totals.expense ?? 0
        }
        let categories = statistics?.categories ?? []
        rankedCategories = categories.sorted { categoryFigure($0) > categoryFigure($1) }
        var months: [Int: Decimal] = [:]
        for month in statistics?.months ?? [] {
            months[month.month] = month.expense
        }
        monthExpenseLookup = months

        // 「钱为谁花」：无支出不渲染；图例按金额降序（占比条保持接口顺序）。
        // 分母只取正数支出和：个别成员带负数（退款冲抵）会把总和算小，
        // 正数成员的占比条就会超过 100%；负数成员自身按 0 占比渲染
        let beneficiaries = statistics?.beneficiaries ?? []
        let total = beneficiaries.reduce(Decimal(0)) { $0 + max($1.expense, 0) }
        if total > 0 {
            let segments = beneficiaries.map { item in
                BeneficiarySegment(
                    key: item.key,
                    label: Beneficiary.label(item.key, members: members),
                    amount: item.expense,
                    pct: (max(item.expense, 0) / total * 100).doubleValue,
                    tone: Beneficiary.tone(item.key, members: members)
                )
            }
            beneficiarySegmentList = segments
            beneficiaryLegendList = segments.sorted { $0.amount > $1.amount }
        } else {
            beneficiarySegmentList = []
            beneficiaryLegendList = []
        }
        rebuildBudgetPct(budgets)
    }

    /// 排行行预算 chip 缓存（仅 月 + 家庭 + 当月 维度有值）：预算或数据到达后重建，避免逐行线性查找
    func rebuildBudgetPct(_ budgets: [CategoryBudget]) {
        var budgetPct: [Int: Double] = [:]
        // 预算只配当月：历史月份的排行挂着当月预算百分比会误导（摘要 BudgetBar 同规则隐藏）；
        // 数据必须与当前查询键一致（current），避免切换周期瞬间用旧周期的支出算出错误进度
        if mode == .month, case .family = scope, period == LedgerDate.currentMonth(),
           let statistics = current {
            var budgetByID: [Int: Decimal] = [:]
            for budget in budgets where budget.amount > 0 {
                budgetByID[budget.categoryId] = budget.amount
            }
            for category in statistics.categories {
                guard let amount = budgetByID[category.categoryId] else { continue }
                let spent = consumptionNet[category.categoryId] ?? category.amount
                budgetPct[category.categoryId] = (max(spent, 0) / amount * 100).doubleValue
            }
        }
        budgetPctByID = budgetPct
    }

    /// trends 更新后重建分类走势索引（环比 / 下钻 O(1) 查找）与结构视图序列（总额 TOP5 + 「其他」聚合）
    func rebuildStructureSeries() {
        var lookup: [Int: CategoryTrend] = [:]
        for trend in trends {
            lookup[trend.categoryId] = trend
        }
        trendByID = lookup

        let sorted = trends.sorted { $0.total > $1.total }
        var series = sorted.prefix(5).map { trend in
            StructureSeries(name: trend.name, color: trend.color, monthly: trend.monthly)
        }
        let rest = sorted.dropFirst(5)
        if !rest.isEmpty {
            var monthly = Array(repeating: Decimal(0), count: 12)
            for trend in rest {
                for index in 0..<12 {
                    monthly[index] += monthValue(trend.monthly, index: index)
                }
            }
            series.append(StructureSeries(name: "其他", color: nil, monthly: monthly))
        }
        structureSeries = series

        #if DEBUG
        if UITestSupport.isActive,
           UITestSupport.argument("stats-trend-sheet") == "1",
           trendSelection == nil,
           let top = sorted.first {
            trendSelection = top
        }
        #endif
    }

    /// compare 更新后重建两年对比行
    func rebuildCompareVisible() {
        let categories = compare?.categories ?? []
        compareVisible = categories.filter { $0.thisYear > 0 || $0.lastYear > 0 }.prefix(10).map { $0 }
    }

    /// heat 更新后重建全年周历网格与峰值：本地 Calendar 逐日步进（不再 371 次 shiftDays 解析重建日历），
    /// 并顺手预计算每格色阶，HeatmapView 渲染零 Decimal 除法
    func rebuildHeatGrid() {
        guard let heat else {
            heatGrid = []
            return
        }
        let year = trendYear
        var byDate: [String: Decimal] = [:]
        // 同一天出现多条（接口分页 / 修正重发）按求和处理，不再后写覆盖前写
        for day in heat.days {
            byDate[day.date, default: 0] += day.expense
        }
        let startBound = String(year) + "-01-01"
        let endBound = String(year) + "-12-31"
        guard let first = LedgerDate.parse(startBound),
              let last = LedgerDate.parse(endBound) else {
            heatGrid = []
            return
        }
        // 峰值只统计请求年份的日期：接口若夹带相邻年份的天数，色阶不会被别年极值压浅
        var peak = Decimal(0)
        for day in heat.days where day.date >= startBound && day.date <= endBound && day.expense > peak {
            peak = day.expense
        }
        let quarter = Swift.max(peak / 4, Decimal(string: "0.01") ?? 0)
        let gregorian = LedgerDate.shanghaiCalendar

        // 回退到周一（weekday：周日 = 1）
        let weekday = gregorian.component(.weekday, from: first)
        let back = (weekday + 5) % 7
        guard var cursor = gregorian.date(byAdding: .day, value: -back, to: first) else {
            heatGrid = []
            return
        }
        var weeks: [[HeatCell]] = []
        var steps = 0
        while cursor <= last, steps < 400 {
            var days: [HeatCell] = []
            for _ in 0..<7 {
                let key = LedgerDate.string(from: cursor)
                let expense = byDate[key] ?? 0
                let inYear = key >= startBound && key <= endBound
                days.append(HeatCell(date: key, expense: expense, inYear: inYear,
                                     level: Self.heatLevel(expense, quarter: quarter)))
                cursor = gregorian.date(byAdding: .day, value: 1, to: cursor) ?? cursor
            }
            weeks.append(days)
            steps += 1
        }
        heatGrid = weeks
    }

    /// 色阶 0–4：支出 ÷（峰值 1/4）四舍五入封顶 4；先按 Double 预判封顶，避免超界转换。
    /// 有支出就至少 1 级（0.1 元 ÷ 大峰值四舍五入会得 0，有花销的日子不能和没花一样白）
    private static func heatLevel(_ expense: Decimal, quarter: Decimal) -> Int {
        guard expense > 0 else { return 0 }
        guard quarter > 0 else { return 4 }
        let ratio = (expense / quarter).doubleValue
        if ratio >= 4 {
            return 4
        }
        return max(1, Int(ratio.rounded()))
    }
}
