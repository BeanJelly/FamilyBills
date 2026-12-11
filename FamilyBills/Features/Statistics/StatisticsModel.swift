import Foundation

// 任务 B4 · 统计页全部状态与逻辑（移植 StatisticsView.vue 的 <script setup>）。
// 模式：按月 / 按年 / 自定义区间（默认最近 30 天含今天）；维度：家庭 / 各成员。
// 每个请求用代数（generation）丢弃过期响应；统计与走势写离线缓存降级（键见 01b §4.2）。
// 性能：热力图网格 / 色阶、排行、归属分段、结构序列等派生集合都在数据到达时重建一次
// （缓存进存储属性），body 渲染不再逐次排序、过滤、做 Decimal 除法。

/// 统计周期模式
enum StatisticsMode: Hashable, Sendable { case month, year, custom }

/// 统计维度：家庭 / 某位成员
enum StatisticsScope: Hashable, Sendable { case family, member(Int) }

/// 趋势面板视图：总量（收支双柱）/ 结构（分类净支出堆叠）
enum TrendViewMode: Hashable, Sendable { case total, structure }

/// 摘要行的涨跌：持平显示「持平」，不误导方向
struct StatDelta: Hashable, Sendable {
    let flat: Bool
    let pct: Int
    let up: Bool
}

/// 排行行的环比小字：本月 vs 上月净支出差值
struct TrendDelta: Hashable, Sendable {
    let delta: Int
    let up: Bool
}

/// 「钱为谁花」分段（占比条 + 图例 + 明细抽屉共用）
struct BeneficiarySegment: Hashable, Sendable, Identifiable {
    let key: String
    let label: String
    let amount: Decimal
    let pct: Double
    let tone: BeneficiaryTone

    var id: String { key }
}

/// 当前统计区间（明细抽屉与账单页跳转用）
struct StatisticsRange: Hashable, Sendable {
    let start: String
    let end: String
    let label: String
}

/// 结构视图的堆叠序列（TOP5 分类 + 「其他」聚合）
struct StructureSeries: Identifiable, Hashable, Sendable {
    let name: String
    /// nil = 「其他」，用 Theme.textMuted
    let color: String?
    let monthly: [Decimal]

    var id: String { name }
}

/// 热力图网格单元（level = 色阶 0–4，建网格时算好，渲染零 Decimal 除法）
struct HeatCell: Identifiable, Hashable, Sendable {
    let date: String
    let expense: Decimal
    let inYear: Bool
    let level: Int

    var id: String { date }
}

@MainActor
@Observable
final class StatisticsModel {
    // —— 周期与维度 ——
    var mode: StatisticsMode = .month
    /// yyyy-MM（按年模式取年份部分）
    var period = LedgerDate.currentMonth()
    /// yyyy-MM-dd（自定义区间：默认最近 30 天含今天）
    var customStart = LedgerDate.shiftDays(LedgerDate.today(), -29)
    var customEnd = LedgerDate.today()
    var scope: StatisticsScope = .family
    var trendView: TrendViewMode = .total
    var showAllCategories = false

    // —— 主统计 ——
    private(set) var data: Statistics?
    private(set) var loadedKey = ""
    private(set) var isLoading = false
    private(set) var error = ""
    /// 离线降级数据时间；nil = 当前展示在线数据
    private(set) var offlineSince: Date?

    // —— 数据洞察 / 年模式附加 ——
    private(set) var trends: [CategoryTrend] = []
    private(set) var compare: YearCompare?
    private(set) var yearlyBudget: BudgetYearly?
    private(set) var heat: HeatmapResponse?
    private(set) var flow: FundFlowResponse?
    private(set) var lastYearExpense: Decimal?
    private(set) var previousRangeExpense: Decimal?

    // —— 派生缓存（数据到达时重建一次，渲染零排序 / 零重复查找）——
    /// 排行（按消费口径 net，缺失回退 amount，降序）
    private(set) var rankedCategories: [CategoryTotal] = []
    /// 消费口径净支出（categoryId → net），排行金额 / 预算进度共用
    private(set) var consumptionNet: [Int: Decimal] = [:]
    /// 排行占比分母（消费口径 netExpense，缺省 totals.expense）
    private(set) var categoryDenominator: Decimal = 0
    /// 分类走势（categoryId → trend），环比小字与下钻抽屉 O(1) 查找
    private(set) var trendByID: [Int: CategoryTrend] = [:]
    /// 月份支出（month → expense），环比 / 同比 O(1) 查找
    private(set) var monthExpenseLookup: [Int: Decimal] = [:]
    /// 「钱为谁花」分段（接口顺序，占比条用）
    private(set) var beneficiarySegmentList: [BeneficiarySegment] = []
    /// 「钱为谁花」按金额降序（图例先看到大头）
    private(set) var beneficiaryLegendList: [BeneficiarySegment] = []
    /// 结构视图序列：总额 TOP5 + 「其他」聚合；trends 更新时重建
    private(set) var structureSeries: [StructureSeries] = []
    /// 两年对比行：金额 > 0 的前 10 个分类；compare 更新时重建
    private(set) var compareVisible: [YearCompareCategory] = []
    /// 全年周历网格（周一起始的周列）；heat 更新时一次重建
    private(set) var heatGrid: [[HeatCell]] = []
    /// 全年单日支出峰值（色阶分母）
    private(set) var heatMax: Decimal = 0

    // —— 下钻抽屉与图表选中 ——
    var trendSelection: CategoryTrend?
    var beneficiarySelection: BeneficiarySegment?
    /// 总量趋势图选中的月份（Double，与 chartXSelection 对接）
    var selectedMonth: Double?

    // —— 代数（丢弃过期响应）——
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var trendsGeneration = 0
    @ObservationIgnored private var yoyGeneration = 0
    @ObservationIgnored private var rangeGeneration = 0
    @ObservationIgnored private var extrasGeneration = 0
    @ObservationIgnored private var visualsGeneration = 0
    @ObservationIgnored private var trendsLoadedKey = ""
    @ObservationIgnored private var extrasLoadedKey = ""
    @ObservationIgnored private var visualsLoadedKey = ""

    init() {
        #if DEBUG
        if UITestSupport.isActive {
            switch UITestSupport.argument("stats-mode") {
            case "year": mode = .year
            case "custom": mode = .custom
            default: break
            }
            if UITestSupport.argument("stats-trend") == "structure" {
                trendView = .structure
            }
        }
        #endif
    }

    // MARK: - 派生：周期 / 维度

    /// 走势与年模式附加面板的年份
    var trendYear: Int { LedgerDate.year(of: period) }

    /// 与 Web 端 queryString 同口径的查询键（月 year+month；年 year；自定义 start+end；都带 memberId）
    var queryKey: String {
        var parts: [String] = []
        switch mode {
        case .custom:
            parts.append("start=\(customStart)")
            parts.append("end=\(customEnd)")
        case .month:
            parts.append("year=\(String(trendYear))")
            parts.append("month=\(String(LedgerDate.monthNumber(of: period)))")
        case .year:
            parts.append("year=\(String(trendYear))")
        }
        if case let .member(id) = scope {
            parts.append("memberId=\(String(id))")
        }
        return parts.joined(separator: "&")
    }

    /// 走势 / 年面板的加载键（年 + 维度）
    var trendScopeKey: String {
        String(trendYear) + ":" + scopeKey
    }

    var scopeKey: String {
        if case let .member(id) = scope { return String(id) }
        return "family"
    }

    /// 维度分段：家庭 + 各成员（自己显示「我」）
    func memberTabs(_ app: AppModel) -> [(key: StatisticsScope, label: String)] {
        var tabs: [(key: StatisticsScope, label: String)] = [(key: .family, label: "家庭")]
        for member in app.session.members {
            let label = member.id == app.session.user?.id ? "我" : member.nickname
            tabs.append((key: .member(member.id), label: label))
        }
        return tabs
    }

    func scopeLabel(_ app: AppModel) -> String {
        memberTabs(app).first { $0.key == scope }?.label ?? ""
    }

    /// 当前区间（明细抽屉与账单页跳转用）
    var activeRange: StatisticsRange {
        switch mode {
        case .custom:
            return StatisticsRange(start: customStart, end: customEnd,
                                   label: "\(customStart) 至 \(customEnd)")
        case .year:
            return StatisticsRange(start: String(trendYear) + "-01-01",
                                   end: String(trendYear) + "-12-31",
                                   label: String(trendYear) + " 年")
        case .month:
            return StatisticsRange(start: LedgerDate.monthRange(period).start,
                                   end: LedgerDate.monthRange(period).end,
                                   label: LedgerDate.monthLabel(period))
        }
    }

    // MARK: - 派生：主统计

    /// loadedKey 与当前条件一致（结果可信任展示）
    var current: Statistics? { loadedKey == queryKey ? data : nil }

    var pending: Bool { isLoading && current == nil }

    /// 消费口径分类（缺失时排行回退资金流 amount，文案同步降级）
    var consumptionCategories: [ConsumptionCategory]? {
        current?.consumption?.categories
    }

    /// 排行金额：消费口径 net（缺失回退 amount）
    func categoryFigure(_ category: CategoryTotal) -> Decimal {
        if let net = consumptionNet[category.categoryId] {
            return net
        }
        return category.amount
    }

    /// 排行占比：分母 = netExpense（消费口径）或 totals.expense（资金流）
    func categoryPct(_ category: CategoryTotal) -> Double {
        guard categoryDenominator > 0 else { return 0 }
        let pct = categoryFigure(category) / categoryDenominator * 100
        return min(max(pct.doubleValue, 0), 100)
    }

    var visibleCategories: [CategoryTotal] {
        showAllCategories ? rankedCategories : Array(rankedCategories.prefix(5))
    }

    /// 排行行的预算 chip（0-100+）；仅 月 + 家庭 模式有预算时返回
    func categoryBudgetPct(_ app: AppModel, categoryID: Int) -> Double? {
        guard mode == .month, case .family = scope else { return nil }
        guard let budget = app.session.budgetCategories.first(where: { $0.categoryId == categoryID }) else { return nil }
        guard budget.amount > 0, let current else { return nil }
        let spent = consumptionNet[categoryID]
            ?? current.categories.first(where: { $0.categoryId == categoryID })?.amount
            ?? 0
        let value = max(spent, 0) / budget.amount * 100
        return value.doubleValue
    }

    /// 排行行的环比小字：本月 vs 上月净支出差；1 月或无数据显示
    func trendDelta(categoryID: Int) -> TrendDelta? {
        guard mode == .month, let trend = trendByID[categoryID] else { return nil }
        let month = LedgerDate.monthNumber(of: period)
        guard month > 1 else { return nil }
        let now = monthValue(trend.monthly, index: month - 1)
        let before = monthValue(trend.monthly, index: month - 2)
        guard now > 0, before > 0 else { return nil }
        let delta = Int((now - before).rounded(toPlaces: 0).doubleValue)
        if delta == 0 { return nil }
        return TrendDelta(delta: delta, up: delta > 0)
    }

    /// 月环比（月模式）：选中月支出 vs 上月支出；1 月无上月不显示
    var monthDelta: StatDelta? {
        guard mode == .month, let current else { return nil }
        let month = LedgerDate.monthNumber(of: period)
        guard month > 1 else { return nil }
        let now = monthExpenseLookup[month] ?? 0
        let before = monthExpenseLookup[month - 1] ?? 0
        guard before > 0 else { return nil }
        if now == before { return StatDelta(flat: true, pct: 0, up: false) }
        let pct = Int(((now - before) / before * 100).rounded(toPlaces: 0).doubleValue)
        return StatDelta(flat: false, pct: pct, up: now > before)
    }

    /// 同比（月模式）：去年同月支出（独立轻量请求）；去年无数据不显示
    var yearDelta: StatDelta? {
        guard mode == .month, let current, let lastYearExpense else { return nil }
        let month = LedgerDate.monthNumber(of: period)
        let now = monthExpenseLookup[month] ?? 0
        guard lastYearExpense > 0 else { return nil }
        if now == lastYearExpense { return StatDelta(flat: true, pct: 0, up: false) }
        let pct = Int(((now - lastYearExpense) / lastYearExpense * 100).rounded(toPlaces: 0).doubleValue)
        return StatDelta(flat: false, pct: pct, up: now > lastYearExpense)
    }

    /// 自定义区间对比：等长紧邻上一区间支出；上区间无数据不显示
    var customDelta: StatDelta? {
        guard mode == .custom, let current, let previousRangeExpense else { return nil }
        let now = current.totals.expense
        guard previousRangeExpense > 0 else { return nil }
        if now == previousRangeExpense { return StatDelta(flat: true, pct: 0, up: false) }
        let pct = Int(((now - previousRangeExpense) / previousRangeExpense * 100).rounded(toPlaces: 0).doubleValue)
        return StatDelta(flat: false, pct: pct, up: now > previousRangeExpense)
    }

    /// 日均支出（月 / 自定义模式）：当期按已过天数折算，历史期按全期天数
    var dailyAvg: Decimal? {
        guard let current, mode == .month || mode == .custom else { return nil }
        let expense = current.totals.expense
        guard expense > 0 else { return nil }
        let today = LedgerDate.today()
        let days: Int
        if mode == .custom {
            let end = customEnd < today ? customEnd : today
            if let startDay = LedgerDate.parse(customStart), let endDay = LedgerDate.parse(end) {
                days = Int((endDay.timeIntervalSince(startDay) / 86_400).rounded()) + 1
            } else {
                days = 0
            }
        } else if today.prefix(7) == period {
            days = Int(today.suffix(2)) ?? 0
        } else {
            days = LedgerDate.daysInMonth(period)
        }
        guard days > 0 else { return nil }
        return expense / Decimal(days)
    }

    // MARK: - 派生：年模式附加

    /// 两年对比总数增减；去年无数据不显示
    var compareTotalPct: Int? {
        guard let compare else { return nil }
        let last = compare.lastTotal
        guard last > 0 else { return nil }
        let pct = ((compare.thisTotal - last) / last * 100).rounded(toPlaces: 0)
        return pct.intValue
    }

    /// 年预算使用百分比（0-100+）；无年预算返回 nil
    var yearPct: Int? {
        guard let yearlyBudget, let total = yearlyBudget.total, total > 0 else { return nil }
        let pct = (yearlyBudget.spentYtd / total * 100).rounded(toPlaces: 0)
        return pct.intValue
    }

    // MARK: - 派生：热力图

    var heatTotal: Decimal { heat?.totalExpense ?? 0 }

    // MARK: - 派生缓存重建

    /// data 更新后重建排行、占比分母、月份支出与「钱为谁花」分段（一次遍历，不再逐帧排序）
    private func rebuildDerived(members: [Member]) {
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

        // 「钱为谁花」：无支出不渲染；图例按金额降序（占比条保持接口顺序）
        let beneficiaries = statistics?.beneficiaries ?? []
        let total = beneficiaries.reduce(Decimal(0)) { $0 + $1.expense }
        if total > 0 {
            let segments = beneficiaries.map { item in
                BeneficiarySegment(
                    key: item.key,
                    label: Beneficiary.label(item.key, members: members),
                    amount: item.expense,
                    pct: (item.expense / total * 100).doubleValue,
                    tone: Beneficiary.tone(item.key, members: members)
                )
            }
            beneficiarySegmentList = segments
            beneficiaryLegendList = segments.sorted { $0.amount > $1.amount }
        } else {
            beneficiarySegmentList = []
            beneficiaryLegendList = []
        }
    }

    /// trends 更新后重建分类走势索引（环比 / 下钻 O(1) 查找）与结构视图序列（总额 TOP5 + 「其他」聚合）
    private func rebuildStructureSeries() {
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
    private func rebuildCompareVisible() {
        let categories = compare?.categories ?? []
        compareVisible = categories.filter { $0.thisYear > 0 || $0.lastYear > 0 }.prefix(10).map { $0 }
    }

    /// heat 更新后重建全年周历网格与峰值：本地 Calendar 逐日步进（不再 371 次 shiftDays 解析重建日历），
    /// 并顺手预计算每格色阶，HeatmapView 渲染零 Decimal 除法
    private func rebuildHeatGrid() {
        guard let heat else {
            heatGrid = []
            heatMax = 0
            return
        }
        let year = trendYear
        var byDate: [String: Decimal] = [:]
        for day in heat.days {
            byDate[day.date] = day.expense
        }
        guard let first = LedgerDate.parse(String(year) + "-01-01"),
              let last = LedgerDate.parse(String(year) + "-12-31") else {
            heatGrid = []
            heatMax = 0
            return
        }
        var peak = Decimal(0)
        for day in heat.days where day.expense > peak {
            peak = day.expense
        }
        let quarter = Swift.max(peak / 4, Decimal(string: "0.01") ?? 0)

        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = LedgerDate.shanghai

        // 回退到周一（weekday：周日 = 1）
        let weekday = gregorian.component(.weekday, from: first)
        let back = (weekday + 5) % 7
        guard var cursor = gregorian.date(byAdding: .day, value: -back, to: first) else {
            heatGrid = []
            heatMax = 0
            return
        }
        let startBound = String(year) + "-01-01"
        let endBound = String(year) + "-12-31"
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
        heatMax = peak
    }

    /// 色阶 0–4：支出 ÷（峰值 1/4）四舍五入封顶 4；先按 Double 预判封顶，避免超界转换
    private static func heatLevel(_ expense: Decimal, quarter: Decimal) -> Int {
        guard expense > 0 else { return 0 }
        guard quarter > 0 else { return 4 }
        let ratio = (expense / quarter).doubleValue
        if ratio >= 4 {
            return 4
        }
        return Int(ratio.rounded())
    }

    // MARK: - 翻页

    /// 前后翻页：按年翻 12 个月；下界 1900-01；不允许翻到未来月
    func shift(_ offset: Int) {
        let next = LedgerDate.shiftMonth(period, offset * (mode == .year ? 12 : 1))
        guard next >= "1900-01", next <= LedgerDate.currentMonth() else { return }
        period = next
    }

    func canShift(_ offset: Int) -> Bool {
        let next = LedgerDate.shiftMonth(period, offset * (mode == .year ? 12 : 1))
        return next >= "1900-01" && next <= LedgerDate.currentMonth()
    }

    /// 年模式年份下拉
    func setYear(_ year: Int) {
        let number = LedgerDate.monthNumber(of: period)
        let monthText = number < 10 ? "0" + String(number) : String(number)
        period = String(year) + "-" + monthText
    }

    /// 当前年 - 10 … 当前年；选中的年不在范围内时追加（保证 Picker 能显示当前选择）
    var yearOptions: [Int] {
        let current = LedgerDate.currentYear()
        var years = Array((current - 10)...current)
        let selected = trendYear
        if !years.contains(selected) {
            years.append(selected)
        }
        return years.sorted { $0 > $1 }
    }

    // MARK: - 查询变化

    /// queryKey 变化：收起全部分类、关闭归属明细抽屉
    func queryDidChange() {
        showAllCategories = false
        beneficiarySelection = nil
    }

    // MARK: - 加载

    /// 页面首次出现：预算缓存 + 主统计 + 同比 + 走势 + 年面板。
    /// 相互独立的请求并发发起（Task { } 继承主线程隔离，挂起在网络 await 上时互相让位），
    /// 各段 @Observable 状态改动聚成更少的渲染批次。
    func onAppear(_ app: AppModel) async {
        await app.session.loadBudget()
        await load(app)
        let yoyTask = Task { await loadYoY(app) }
        let trendsTask = Task { await loadTrends(app) }
        let extrasTask = Task { await loadYearExtras(app) }
        let visualsTask = Task { await loadVisuals(app) }
        await yoyTask.value
        await trendsTask.value
        await extrasTask.value
        await visualsTask.value
    }

    /// queryKey / revision 变化后的全量重载
    func reloadAll(_ app: AppModel) async {
        let customDeltaTask = Task { await loadCustomDelta(app) }
        await load(app)
        trendsLoadedKey = ""
        extrasLoadedKey = ""
        visualsLoadedKey = ""
        let yoyTask = Task { await loadYoY(app) }
        let trendsTask = Task { await loadTrends(app) }
        let extrasTask = Task { await loadYearExtras(app) }
        let visualsTask = Task { await loadVisuals(app) }
        await customDeltaTask.value
        await yoyTask.value
        await trendsTask.value
        await extrasTask.value
        await visualsTask.value
    }

    /// 主统计（离线降级：失败且有缓存 → 缓存 + offlineSince）
    func load(_ app: AppModel) async {
        generation += 1
        let request = generation
        let key = queryKey
        if mode == .custom && customStart > customEnd {
            error = "开始日期不能晚于结束日期"
            isLoading = false
            return
        }
        isLoading = true
        error = ""
        defer {
            if request == generation {
                isLoading = false
            }
        }
        do {
            let next = try await app.services.statistics.statistics(statisticsQuery)
            guard request == generation else { return }
            data = next
            loadedKey = key
            offlineSince = nil
            rebuildDerived(members: app.session.members)
            if let familyId = app.session.family?.id {
                app.offlineCache.save(next, key: "stats:\(String(familyId)):\(key)",
                                      group: "stats:\(String(familyId)):", maxGroupEntries: 6)
            }
        } catch {
            guard request == generation else { return }
            if (error as? APIError)?.isCancelled == true { return }
            if let familyId = app.session.family?.id,
               let cached = app.offlineCache.load(Statistics.self, key: "stats:\(String(familyId)):\(key)") {
                data = cached.data
                loadedKey = key
                offlineSince = cached.savedAt
                self.error = ""
                rebuildDerived(members: app.session.members)
            } else {
                offlineSince = nil
                self.error = APIError.message(error)
            }
        }
    }

    /// 同比（月模式）：去年同月支出，独立轻量请求；去年无数据不显示
    func loadYoY(_ app: AppModel) async {
        guard mode == .month else {
            lastYearExpense = nil
            return
        }
        let year = trendYear
        let month = LedgerDate.monthNumber(of: period)
        guard year > 1900 else {
            lastYearExpense = nil
            return
        }
        yoyGeneration += 1
        let request = yoyGeneration
        do {
            let last = try await app.services.statistics.statistics(StatisticsQuery(
                year: year - 1, month: month, start: nil, end: nil, memberID: scopeMemberID))
            guard request == yoyGeneration else { return }
            lastYearExpense = last.months.first(where: { $0.month == month })?.expense ?? 0
        } catch {
            guard request == yoyGeneration else { return }
            if (error as? APIError)?.isCancelled == true { return }
            lastYearExpense = nil
        }
    }

    /// 自定义区间对比：等长紧邻上一区间支出，独立轻量请求
    func loadCustomDelta(_ app: AppModel) async {
        guard mode == .custom else {
            previousRangeExpense = nil
            return
        }
        guard let startDay = LedgerDate.parse(customStart),
              let endDay = LedgerDate.parse(customEnd) else {
            previousRangeExpense = nil
            return
        }
        let length = Int((endDay.timeIntervalSince(startDay) / 86_400).rounded()) + 1
        let prevEnd = LedgerDate.shiftDays(customStart, -1)
        let prevStart = LedgerDate.shiftDays(prevEnd, -(length - 1))
        rangeGeneration += 1
        let request = rangeGeneration
        do {
            let previous = try await app.services.statistics.statistics(StatisticsQuery(
                year: nil, month: nil, start: prevStart, end: prevEnd, memberID: scopeMemberID))
            guard request == rangeGeneration else { return }
            previousRangeExpense = previous.totals.expense
        } catch {
            guard request == rangeGeneration else { return }
            if (error as? APIError)?.isCancelled == true { return }
            previousRangeExpense = nil
        }
    }

    /// 数据洞察：分类全年走势（消费口径矩阵），排行环比与下钻共用；scope/year 变化重拉
    func loadTrends(_ app: AppModel) async {
        let key = trendScopeKey
        if key == trendsLoadedKey { return }
        trendsGeneration += 1
        let request = trendsGeneration
        let familyId = app.session.family?.id
        let cacheKey = familyId.map { "stats-trends:\(String($0)):\(key)" }
        do {
            let next = try await app.services.statistics.categoryTrends(year: trendYear, memberID: scopeMemberID)
            guard request == trendsGeneration else { return }
            trends = next
            trendsLoadedKey = key
            rebuildStructureSeries()
            if let familyId, let cacheKey {
                app.offlineCache.save(next, key: cacheKey,
                                      group: "stats-trends:\(String(familyId)):", maxGroupEntries: 4)
            }
        } catch {
            guard request == trendsGeneration else { return }
            if (error as? APIError)?.isCancelled == true { return }
            if let familyId, let cacheKey,
               let cached = app.offlineCache.load([CategoryTrend].self, key: cacheKey) {
                trends = cached.data
            } else {
                trends = []
            }
            trendsLoadedKey = key
            rebuildStructureSeries()
        }
    }

    /// 年模式附加：两年对比 + 年预算进度（yearlyBudget 失败不阻塞对比）
    func loadYearExtras(_ app: AppModel) async {
        guard mode == .year else {
            compare = nil
            compareVisible = []
            yearlyBudget = nil
            return
        }
        let key = trendScopeKey
        if key == extrasLoadedKey { return }
        extrasGeneration += 1
        let request = extrasGeneration
        do {
            let cmp = try await app.services.statistics.yearCompare(year: trendYear, memberID: scopeMemberID)
            guard request == extrasGeneration else { return }
            compare = cmp
            rebuildCompareVisible()
        } catch {
            guard request == extrasGeneration else { return }
            if (error as? APIError)?.isCancelled == true { return }
            compare = nil
            rebuildCompareVisible()
        }
        do {
            let yearly = try await app.services.budgets.yearly(year: trendYear)
            guard request == extrasGeneration else { return }
            yearlyBudget = yearly
        } catch {
            guard request == extrasGeneration else { return }
            if (error as? APIError)?.isCancelled == true { return }
            yearlyBudget = nil
        }
        extrasLoadedKey = key
    }

    /// 年模式附加：记账热力图 + 资金流向（失败降级为空态面板）
    func loadVisuals(_ app: AppModel) async {
        guard mode == .year else {
            heat = nil
            flow = nil
            rebuildHeatGrid()
            return
        }
        let key = trendScopeKey
        if key == visualsLoadedKey { return }
        visualsGeneration += 1
        let request = visualsGeneration
        do {
            let nextHeat = try await app.services.statistics.heatmap(year: trendYear, memberID: scopeMemberID)
            guard request == visualsGeneration else { return }
            heat = nextHeat
            rebuildHeatGrid()
        } catch {
            guard request == visualsGeneration else { return }
            if (error as? APIError)?.isCancelled == true { return }
            heat = nil
            rebuildHeatGrid()
        }
        do {
            let nextFlow = try await app.services.statistics.fundFlow(year: trendYear, memberID: scopeMemberID)
            guard request == visualsGeneration else { return }
            flow = nextFlow
        } catch {
            guard request == visualsGeneration else { return }
            if (error as? APIError)?.isCancelled == true { return }
            flow = nil
        }
        visualsLoadedKey = key
    }

    /// 刷新统计（导航栏「刷新统计」/ 下拉刷新）
    func refresh(_ app: AppModel) async {
        await load(app)
    }

    // MARK: - 内部

    private var statisticsQuery: StatisticsQuery {
        switch mode {
        case .custom:
            return StatisticsQuery(year: nil, month: nil, start: customStart, end: customEnd,
                                   memberID: scopeMemberID)
        case .month:
            return StatisticsQuery(year: trendYear, month: LedgerDate.monthNumber(of: period),
                                   start: nil, end: nil, memberID: scopeMemberID)
        case .year:
            return StatisticsQuery(year: trendYear, month: nil, start: nil, end: nil,
                                   memberID: scopeMemberID)
        }
    }

    private var scopeMemberID: Int? {
        if case let .member(id) = scope { return id }
        return nil
    }

    private func monthValue(_ values: [Decimal], index: Int) -> Decimal {
        guard values.indices.contains(index) else { return 0 }
        return values[index]
    }
}
