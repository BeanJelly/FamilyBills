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
    var data: Statistics?
    var loadedKey = ""
    var isLoading = false
    var hasAttemptedLoad = false
    var error = ""
    /// 离线降级数据时间；nil = 当前展示在线数据
    var offlineSince: Date?

    // —— 数据洞察 / 年模式附加 ——
    var trends: [CategoryTrend] = []
    var compare: YearCompare?
    var yearlyBudget: BudgetYearly?
    var heat: HeatmapResponse?
    var flow: FundFlowResponse?
    var lastYearExpense: Decimal?
    var previousRangeExpense: Decimal?
    /// 年模式附加面板在途 / 错误标志：面板据此显示骨架与错误态，不再闪「没有记录」假空态或静默消失
    var isLoadingExtras = false
    var compareError = ""
    var isLoadingVisuals = false
    var heatError = ""
    var flowError = ""

    // —— 派生缓存（数据到达时重建一次，渲染零排序 / 零重复查找）——
    /// 排行（按消费口径 net，缺失回退 amount，降序）
    var rankedCategories: [CategoryTotal] = []
    /// 消费口径净支出（categoryId → net），排行金额 / 预算进度共用
    var consumptionNet: [Int: Decimal] = [:]
    /// 排行占比分母（消费口径 netExpense，缺省 totals.expense）
    var categoryDenominator: Decimal = 0
    /// 分类走势（categoryId → trend），环比小字与下钻抽屉 O(1) 查找
    var trendByID: [Int: CategoryTrend] = [:]
    /// 月份支出（month → expense），环比 / 同比 O(1) 查找
    var monthExpenseLookup: [Int: Decimal] = [:]
    /// 「钱为谁花」分段（接口顺序，占比条用）
    var beneficiarySegmentList: [BeneficiarySegment] = []
    /// 「钱为谁花」按金额降序（图例先看到大头）
    var beneficiaryLegendList: [BeneficiarySegment] = []
    /// 结构视图序列：总额 TOP5 + 「其他」聚合；trends 更新时重建
    var structureSeries: [StructureSeries] = []
    /// 两年对比行：金额 > 0 的前 10 个分类；compare 更新时重建
    var compareVisible: [YearCompareCategory] = []
    /// 全年周历网格（周一起始的周列）；heat 更新时一次重建
    var heatGrid: [[HeatCell]] = []
    /// 排行行预算 chip（categoryId → 百分比）：数据 / 预算到达时统一重建，渲染零线性查找
    var budgetPctByID: [Int: Double] = [:]

    // —— 下钻抽屉 ——
    var trendSelection: CategoryTrend?
    var beneficiarySelection: BeneficiarySegment?

    // —— 代数（丢弃过期响应；供同模块 Loading 扩展共享）——
    @ObservationIgnored var generation = 0
    @ObservationIgnored var trendsGeneration = 0
    @ObservationIgnored var yoyGeneration = 0
    @ObservationIgnored var rangeGeneration = 0
    @ObservationIgnored var extrasGeneration = 0
    @ObservationIgnored var visualsGeneration = 0
    @ObservationIgnored var lastLoadedAt = Date.distantPast
    @ObservationIgnored var trendsLoadedKey = ""
    @ObservationIgnored var extrasLoadedKey = ""
    @ObservationIgnored var visualsLoadedKey = ""
    /// 本周期已从缓存预填过的键（与 *LoadedKey 分离：避免重复读盘解码，同时不阻断后台刷新）
    @ObservationIgnored var trendsHydratedKey = ""
    @ObservationIgnored var extrasHydratedKey = ""
    @ObservationIgnored var visualsHydratedKey = ""
    /// 年预算按年预填过的键（年预算是家庭维度全量数据，与维度无关，单独追踪）
    @ObservationIgnored var yearlyBudgetHydratedKey = ""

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

    var pending: Bool { current == nil && error.isEmpty && (isLoading || !hasAttemptedLoad) }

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

    /// 排行行的预算 chip（0-100+）；仅 月 + 家庭 模式有预算时返回（结果缓存于 budgetPctByID）
    func categoryBudgetPct(categoryID: Int) -> Double? {
        budgetPctByID[categoryID]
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
        guard mode == .month, current != nil else { return nil }
        let month = LedgerDate.monthNumber(of: period)
        guard month > 1 else { return nil }
        let now = monthExpenseLookup[month] ?? 0
        let before = monthExpenseLookup[month - 1] ?? 0
        guard before > 0 else { return nil }
        if now == before { return StatDelta(flat: true, pct: 0, up: false) }
        let pct = safeInt((now - before) / before * 100)
        // 舍入后 0% 也按持平显示：0.4% 的实际变动渲染成「↑ 0%」自相矛盾
        if pct == 0 { return StatDelta(flat: true, pct: 0, up: false) }
        return StatDelta(flat: false, pct: pct, up: now > before)
    }

    /// 同比（月模式）：去年同月支出（独立轻量请求）；去年无数据不显示
    var yearDelta: StatDelta? {
        guard mode == .month, current != nil, let lastYearExpense else { return nil }
        let month = LedgerDate.monthNumber(of: period)
        let now = monthExpenseLookup[month] ?? 0
        guard lastYearExpense > 0 else { return nil }
        if now == lastYearExpense { return StatDelta(flat: true, pct: 0, up: false) }
        let pct = safeInt((now - lastYearExpense) / lastYearExpense * 100)
        if pct == 0 { return StatDelta(flat: true, pct: 0, up: false) }
        return StatDelta(flat: false, pct: pct, up: now > lastYearExpense)
    }

    /// 自定义区间对比：等长紧邻上一区间支出；上区间无数据不显示
    var customDelta: StatDelta? {
        guard mode == .custom, let current, let previousRangeExpense else { return nil }
        let now = current.totals.expense
        guard previousRangeExpense > 0 else { return nil }
        if now == previousRangeExpense { return StatDelta(flat: true, pct: 0, up: false) }
        let pct = safeInt((now - previousRangeExpense) / previousRangeExpense * 100)
        if pct == 0 { return StatDelta(flat: true, pct: 0, up: false) }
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

    // MARK: - 翻页

    /// 前后翻页：月模式按月翻（下界 1900-01，不允许翻到未来月）；
    /// 年模式按年翻（目标年须在 1900…当前年），切年时 period 月份若已越过当前月则收敛到当前月
    func shift(_ offset: Int) {
        if mode == .year {
            let nextYear = trendYear + offset
            guard nextYear >= 1900, nextYear <= LedgerDate.currentYear() else { return }
            setYear(nextYear)
            return
        }
        let next = LedgerDate.shiftMonth(period, offset)
        guard next >= "1900-01", next <= LedgerDate.currentMonth() else { return }
        period = next
    }

    func canShift(_ offset: Int) -> Bool {
        if mode == .year {
            let nextYear = trendYear + offset
            return nextYear >= 1900 && nextYear <= LedgerDate.currentYear()
        }
        let next = LedgerDate.shiftMonth(period, offset)
        return next >= "1900-01" && next <= LedgerDate.currentMonth()
    }

    /// 年模式年份下拉（含按年翻页）：切年后 period 超过当前月则收敛到当前月，避免指向未来
    func setYear(_ year: Int) {
        let number = LedgerDate.monthNumber(of: period)
        let monthText = number < 10 ? "0" + String(number) : String(number)
        var next = String(year) + "-" + monthText
        if next > LedgerDate.currentMonth() {
            next = LedgerDate.currentMonth()
        }
        period = next
    }

    /// 当前年 - 10 … 当前年（下界不早于 1900，避免极端时钟下越界崩溃）；
    /// 选中的年不在范围内时追加（保证 Picker 能显示当前选择）
    var yearOptions: [Int] {
        let current = LedgerDate.currentYear()
        let bottom = max(current - 10, MonthPickerMath.lowerYear)
        var years = Array(bottom...max(bottom, current))
        let selected = trendYear
        if !years.contains(selected) {
            years.append(selected)
        }
        return years.sorted { $0 > $1 }
    }

    // MARK: - 查询变化

    /// queryKey 变化：收起全部分类、关闭归属明细抽屉、丢弃旧周期的预算 chip 缓存。
    /// 同时作废在途的同比 / 区间对比请求并清掉旧值：新查询秒出时不能挂着旧周期的 delta
    func queryDidChange() {
        showAllCategories = false
        beneficiarySelection = nil
        budgetPctByID = [:]
        yoyGeneration += 1
        rangeGeneration += 1
        lastYearExpense = nil
        previousRangeExpense = nil
    }

    // MARK: - 内部工具

    func monthValue(_ values: [Decimal], index: Int) -> Decimal {
        guard values.indices.contains(index) else { return 0 }
        return values[index]
    }

    /// Decimal → Int 安全取整：NaN / 无穷 / 越界返回 fallback（Int(Double) 遇 NaN 或超范围直接崩溃）
    func safeInt(_ value: Decimal, fallback: Int = 0) -> Int {
        let double = value.doubleValue
        guard double.isFinite, double.magnitude <= 2_000_000_000 else { return fallback }
        return Int(double.rounded())
    }
}
