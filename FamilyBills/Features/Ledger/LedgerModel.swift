import Foundation

// 任务 B1 · 账单页全部状态与逻辑（移植 LedgerView.vue 的 <script setup> 列表与工具部分；
// 详情弹层 / 结算 / 退款归 B3）。查询条件即改即生效（queryKey 变化 → 重载），日期 / 金额区间
// 与搜索走「草稿 → 校验 → 生效」；离线降级只对「无筛选 + 默认排序 + 首页」生效。

/// 自定义日期区间（yyyy-MM-dd 两端）
struct LedgerRange: Hashable, Sendable {
    let start: String
    let end: String
}

/// 按日分组（默认排序）；income / expense 为服务端 `days` 小计（nil = 该日无小计）
struct LedgerDayGroup: Identifiable, Hashable, Sendable {
    let date: String
    /// 预计算的日头文案（LedgerDate.dayLabel），避免列表滚动时每个 Section 反复解析
    let dayLabel: String
    let items: [Entry]
    let income: Decimal?
    let expense: Decimal?

    var id: String { date }
}

/// 导出完成的文件（写入临时目录后供 ShareLink 分享）
struct ExportedFileItem: Identifiable, Hashable {
    let fileName: String
    let url: URL

    var id: String { fileName }
}

/// 列表渲染上限：达到后停用无限滚动并提示缩小范围（数据不丢，仅不再追加）
private let ledgerMaxLoaded = 1000

@MainActor
@Observable
final class LedgerModel {
    // —— 月份与筛选条件（Pickers 直接绑定这些生效值）——
    var month: String {
        didSet {
            // 翻月：清自定义区间与「全部日期」，日期草稿回到该月整月（同 Web 端 month watcher）
            guard LedgerDate.isValidMonth(month) else { return }
            let full = LedgerRange(start: LedgerDate.monthRange(month).start,
                                   end: LedgerDate.monthRange(month).end)
            appliedRange = nil
            dateStartDraft = full.start
            dateEndDraft = full.end
            searchAllDates = false
        }
    }
    var type: EntryType?
    var categoryID: Int?
    var memberID: Int?
    var beneficiary: String?
    var accountID: Int?
    var tagID: Int?

    // —— 日期区间：草稿与生效值分离 ——
    var dateStartDraft: String
    var dateEndDraft: String
    var appliedRange: LedgerRange?

    // —— 金额区间：草稿与生效值分离 ——
    var amountMinDraft = ""
    var amountMaxDraft = ""
    var appliedAmountMin = ""
    var appliedAmountMax = ""

    // —— 搜索：输入草稿与已生效关键词分离 ——
    var searchDraft = ""
    var appliedKeyword = ""
    var searchAllDates = false

    var sort: EntrySort = .dateDesc {
        didSet { rebuildDayGroups() }
    }

    // —— 列表数据 ——
    // setter 开放 internal：仅测试可播种数据（App 内统一走 applyPage / 离线降级写入）
    var result: EntriesPage? {
        didSet {
            if !isApplyingPage { rebuildDayGroups() }
        }
    }
    var items: [Entry] = [] {
        didSet {
            if !isApplyingPage { rebuildDayGroups() }
        }
    }
    /// 缓存的按日分组：items / result / sort 变化即重建，滚动列表不再每次求值重算
    private(set) var dayGroups: [LedgerDayGroup] = []
    private(set) var loadedKey = ""
    private(set) var isLoading = false
    private(set) var isLoadingMore = false
    private(set) var hasAttemptedLoad = false
    private(set) var loadError: String?
    /// 离线降级数据的时间；nil = 当前展示在线数据
    private(set) var offlineSince: Date?
    private(set) var lastUpdatedAt = ""

    // —— 批量管理 ——
    var isManageMode = false
    private(set) var selectedIDs: Set<Int> = []
    private(set) var isBatchBusy = false

    // —— 筛选选项（首次展开筛选面板时懒加载）——
    private(set) var accountOptions: [AccountOption] = []
    private(set) var tagOptions: [TagOption] = []

    // —— 搜索历史（最近 8 条，含 #标签）——
    private(set) var searchHistory: [String] = []

    // —— 月度对账单 ——
    private(set) var statementRows: [StatementRow] = []
    private(set) var statementEnabled = false

    // —— 导出 ——
    private(set) var isExporting = false
    private(set) var exportedFile: ExportedFileItem?

    // —— 反馈 ——
    var successTick = 0
    var errorTick = 0
    private(set) var isSyncing = false

    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var exportTask: Task<Void, Never>?
    @ObservationIgnored private var lastLoadedAt = Date.distantPast
    /// 在途整页加载对应的条件键：同键并发触发（onAppear 首载 + queryKey onChange）合并为一次请求
    @ObservationIgnored private var loadingKey = ""
    /// 服务端翻页异常兜底：空页 / 净增长为零 / 已翻过 total 时置 true，
    /// 停住「items.count 永远追不上 total」的无限续拉；整页重载成功后复位
    @ObservationIgnored private var reachedEnd = false
    /// 批量写入 items + result 期间暂缓 didSet，避免每次加载重建两次 dayGroups
    @ObservationIgnored private var isApplyingPage = false
    @ObservationIgnored private var accountOptionsRevision = -1
    @ObservationIgnored private var tagOptionsRevision = -1

    init() {
        let current = LedgerDate.currentMonth()
        month = current
        dateStartDraft = LedgerDate.monthRange(current).start
        dateEndDraft = LedgerDate.monthRange(current).end
    }

    // MARK: - 派生：区间 / 查询

    /// 全部日期 = 1900-01-01…今天；否则自定义区间 ?? 当月
    var range: LedgerRange {
        if searchAllDates {
            return LedgerRange(start: "1900-01-01", end: LedgerDate.today())
        }
        if let appliedRange {
            return appliedRange
        }
        let full = LedgerDate.monthRange(month)
        return LedgerRange(start: full.start, end: full.end)
    }

    /// 与 Web 端 filterQuery/queryString 同口径的缓存键（date_desc 省略 sort）
    var queryKey: String {
        var parts: [String] = ["start=\(range.start)", "end=\(range.end)"]
        if let type { parts.append("type=\(type.rawValue)") }
        if let categoryID { parts.append("categoryId=\(String(categoryID))") }
        if let memberID { parts.append("memberId=\(String(memberID))") }
        if let beneficiary, !beneficiary.isEmpty { parts.append("beneficiary=\(beneficiary)") }
        if let accountID { parts.append("accountId=\(String(accountID))") }
        if let tagID { parts.append("tagId=\(String(tagID))") }
        if !appliedAmountMin.isEmpty { parts.append("amountMin=\(appliedAmountMin)") }
        if !appliedAmountMax.isEmpty { parts.append("amountMax=\(appliedAmountMax)") }
        if !appliedKeyword.isEmpty { parts.append("q=\(appliedKeyword)") }
        if sort != .dateDesc { parts.append("sort=\(sort.rawValue)") }
        return parts.joined(separator: "&")
    }

    private func listQuery(page: Int) -> EntryListQuery {
        EntryListQuery(
            start: range.start,
            end: range.end,
            type: type,
            categoryId: categoryID,
            memberId: memberID,
            beneficiary: (beneficiary?.isEmpty == false) ? beneficiary : nil,
            accountId: accountID,
            amountMin: appliedAmountMin.isEmpty ? nil : appliedAmountMin,
            amountMax: appliedAmountMax.isEmpty ? nil : appliedAmountMax,
            tagId: tagID,
            keyword: appliedKeyword.isEmpty ? nil : appliedKeyword,
            sort: sort == .dateDesc ? nil : sort,
            page: page,
            size: 20
        )
    }

    /// loadedKey 与当前条件一致（结果可信任展示）
    var matchesResult: Bool { loadedKey == queryKey }

    /// 服务端当期汇总（条件变化期间的旧结果视为无）
    var current: EntriesPage? { matchesResult ? result : nil }

    var isAmountSort: Bool { sort == .amountDesc || sort == .amountAsc }

    var hasNext: Bool {
        guard let result else { return false }
        return !reachedEnd && items.count < result.total && items.count < ledgerMaxLoaded
    }

    /// 已到列表渲染上限（提示缩小范围）
    var reachedRenderCap: Bool { items.count >= ledgerMaxLoaded }

    /// 已加载完当前条件的全部结果
    var reachedTotal: Bool {
        guard let result else { return false }
        return items.count >= result.total
    }

    /// 切回前台超过 30 秒且持有旧数据时静默刷新（Web 端 resumeTick watcher）
    func isStaleForResume(seconds: TimeInterval = 30) -> Bool {
        matchesResult && !items.isEmpty && Date().timeIntervalSince(lastLoadedAt) > seconds
    }

    // MARK: - 派生：筛选态 / 文案

    var isFiltered: Bool {
        type != nil || categoryID != nil || memberID != nil || beneficiary != nil
            || accountID != nil || tagID != nil || appliedRange != nil
            || !appliedAmountMin.isEmpty || !appliedAmountMax.isEmpty
            || !appliedKeyword.isEmpty || searchAllDates
    }

    var filterCount: Int {
        var count = 0
        if type != nil { count += 1 }
        if categoryID != nil { count += 1 }
        if memberID != nil { count += 1 }
        if beneficiary != nil { count += 1 }
        if accountID != nil { count += 1 }
        if tagID != nil { count += 1 }
        if appliedRange != nil { count += 1 }
        if !appliedAmountMin.isEmpty || !appliedAmountMax.isEmpty { count += 1 }
        if !appliedKeyword.isEmpty { count += 1 }
        if searchAllDates { count += 1 }
        return count
    }

    var periodLabel: String {
        if searchAllDates { return "全部日期" }
        if let appliedRange { return "\(appliedRange.start) 至 \(appliedRange.end)" }
        return LedgerDate.monthLabel(month)
    }

    /// 英雄区标签三态：默认月视图 / 自定义区间 / 筛选结果
    var heroLabel: String {
        if !appliedKeyword.isEmpty || searchAllDates {
            if let current { return "筛选结果 · \(String(current.total)) 笔" }
            return "筛选结果"
        }
        if let appliedRange {
            let short: (String) -> String = { value in
                let tail = value.suffix(5)
                return tail.replacingOccurrences(of: "-", with: ".")
            }
            return "\(short(appliedRange.start)) – \(short(appliedRange.end)) 支出"
        }
        if month == LedgerDate.currentMonth() { return "本月支出" }
        return "\(String(LedgerDate.monthNumber(of: month))) 月支出"
    }

    /// 预算条已用 = max(expense − refundIncome, 0)
    var budgetSpent: Decimal {
        guard let totals = current?.totals else { return 0 }
        let net = totals.expense - (totals.refundIncome ?? 0)
        return net < 0 ? 0 : net
    }

    /// 一次性更新 items + result，仅重建一次按日分组（避免 items / result 两个 didSet 重复分组）
    private func applyPage(items nextItems: [Entry], result nextResult: EntriesPage) {
        isApplyingPage = true
        items = nextItems
        result = nextResult
        isApplyingPage = false
        // 页面内容变化后修剪选择集：即使条件没变（同 key 重载），已不在当前页的 id
        // （被删除 / 被并发改动）也不该继续参与批量操作
        selectedIDs.formIntersection(Set(nextItems.map(\.id)))
        rebuildDayGroups()
    }

    /// 按日分组（金额排序时为空，列表平铺）：随 items / result / sort 的 didSet 重建
    private func rebuildDayGroups() {
        dayGroups = Self.buildDayGroups(items, days: result?.days ?? [],
                                        amountSort: isAmountSort)
    }

    /// 纯函数分组：按出现顺序聚合 occurredOn，日小计取服务端 days（金额排序返回空）
    nonisolated static func buildDayGroups(
        _ items: [Entry], days: [DayTotal], amountSort: Bool
    ) -> [LedgerDayGroup] {
        guard !amountSort else { return [] }
        var order: [String] = []
        var buckets: [String: [Entry]] = [:]
        for entry in items {
            if buckets[entry.occurredOn] == nil { order.append(entry.occurredOn) }
            buckets[entry.occurredOn, default: []].append(entry)
        }
        var totals: [String: DayTotal] = [:]
        for day in days { totals[day.date] = day }
        // 今天只读一次时钟：dayLabel 每组内部各查一次「今天」在长列表里是无谓的重复开销
        let today = LedgerDate.today()
        return order.map { date in
            let day = totals[date]
            return LedgerDayGroup(date: date,
                                  dayLabel: LedgerDate.dayLabel(date, today: today),
                                  items: buckets[date] ?? [],
                                  income: day?.income, expense: day?.expense)
        }
    }

    /// 尚未拿回当前条件的数据且处于加载中/首轮未完成：避免首帧闪空态，同时防止取消后卡死骨架
    var isInitialPending: Bool {
        current == nil && loadError == nil && (isLoading || !hasAttemptedLoad)
    }

    /// 纯新账本空态（未筛选、加载完成、无记录）：仅此态附「查看使用帮助」
    @MainActor func isVirginEmpty(_ app: AppModel) -> Bool {
        !isFiltered && !isInitialPending && loadError == nil && items.isEmpty && !app.demo
    }

    @MainActor func guideVisible(_ app: AppModel) -> Bool {
        !app.demo && app.session.family?.fresh == true && !app.settings.onboardingSkipped
    }

    @MainActor func statementStripVisible(_ app: AppModel) -> Bool {
        statementEnabled && !app.demo && !searchAllDates && month < LedgerDate.currentMonth()
    }

    var monthStatement: StatementRow? {
        statementRows.first { $0.yearMonth == month }
    }

    /// 预算条出现条件：有总预算 + 服务端当期汇总 + 无筛选 + 当月
    func showsBudgetBar(_ budgetTotal: Decimal) -> Bool {
        budgetTotal > 0 && current != nil && !isFiltered
            && month == LedgerDate.currentMonth()
    }

    // MARK: - 加载

    /// 从本地离线缓存同步预填当月默认列表（SWR：冷启动与翻月立即出数，后台继续拉取最新）
    @MainActor func hydrateFromCache(_ app: AppModel) {
        guard app.router.ledgerFilterRequest == nil else { return }
        let key = queryKey
        guard loadedKey != key else { return }
        guard !isFiltered, sort == .dateDesc, let familyId = app.session.family?.id else { return }
        guard let cached = app.offlineCache.load(EntriesPage.self, key: "ledger:\(String(familyId)):\(month)") else {
            return
        }
        applyPage(items: cached.data.items, result: cached.data)
        loadedKey = key
        offlineSince = nil
        loadError = nil
        // 缓存是旧快照：清空「更新于 HH:mm」，避免把上次联网刷新的时间错标在缓存数据上
        lastUpdatedAt = ""
    }

    /// 查询条件变化时同步预填缓存；未命中则同步置 isLoading = true，消除 Task 启动前的 1 帧空态闪烁
    @MainActor func prepareForQueryChange(_ app: AppModel) {
        hydrateFromCache(app)
        if loadedKey != queryKey {
            isLoading = true
            loadError = nil
        }
    }

    @MainActor func load(_ app: AppModel, more: Bool = false, force: Bool = false) async {
        var page = 1
        if more {
            guard !isLoading, !isLoadingMore, let result, !reachedEnd,
                  items.count < result.total, items.count < ledgerMaxLoaded else { return }
            page = result.page + 1
        }
        let pendingKey = queryKey
        if !more, !force, isLoading, loadingKey == pendingKey {
            // 非强制的同条件重复触发（如 applyFilterRequest 与 onAppear 首载并发）合并；
            // 写后 revision / 下拉刷新传 force: true 必须强制递增代数重拉，防止吞掉新写入数据
            return
        }
        generation += 1
        let request = generation
        let key = queryKey
        loadingKey = key
        // 条件变化（含首次）即清空批量选择集
        if key != loadedKey { selectedIDs = [] }
        if !more {
            hydrateFromCache(app)
        }
        if more {
            isLoadingMore = true
        } else {
            isLoading = true
            isLoadingMore = false
        }
        loadError = nil
        defer {
            if request == generation {
                isLoading = false
                isLoadingMore = false
                loadingKey = ""
            }
        }
        do {
            let data = try await app.services.entries.list(listQuery(page: page))
            guard request == generation else { return }
            let growthBase = items.count
            let combined = more ? OrderedPageMerger.merge(existing: items, incoming: data.items) : data.items
            let clipped = combined.count > ledgerMaxLoaded ? Array(combined.prefix(ledgerMaxLoaded)) : combined
            applyPage(items: clipped, result: data)
            // 服务端翻页异常兜底：空页、或「已翻过 total 却没有净增长」时标记到头，
            // 防止 hasNext 永远为真形成死循环续拉；整页重载成功后复位。
            // 单纯的一页重复项（删除后条目前移补页）不算到头，翻页还能继续
            if more {
                if data.items.isEmpty
                    || (data.page * data.size >= data.total && clipped.count <= growthBase) {
                    reachedEnd = true
                }
            } else {
                reachedEnd = false
            }
            hasAttemptedLoad = true
            loadedKey = key
            lastLoadedAt = Date()
            offlineSince = nil
            lastUpdatedAt = LedgerDate.clockTime(Date())
            // 离线只读缓存：只存无筛选默认排序的当月首页快照（保留最近 12 个查看过的月份）
            if let familyId = app.session.family?.id, !isFiltered, sort == .dateDesc, !more {
                app.offlineCache.save(data, key: "ledger:\(String(familyId)):\(month)",
                                      group: "ledger:\(String(familyId)):", maxGroupEntries: 12)
            }
        } catch {
            guard request == generation else { return }
            if (error as? APIError)?.isCancelled == true { return }
            let message = APIError.message(error)
            // 断网降级：无筛选默认排序月视图存在缓存时替代错误态展示（仅首页）。
            // 只认真正的网络故障（断网 / 超时）：在线时拿到 5xx / 403 等服务端错误
            // 不能谎称「当前为离线数据」，照常显示错误提示
            if (error as? APIError)?.isNetworkError == true,
               let familyId = app.session.family?.id, !isFiltered, sort == .dateDesc, !more,
               let cached = app.offlineCache.load(EntriesPage.self, key: "ledger:\(String(familyId)):\(month)") {
                applyPage(items: cached.data.items, result: cached.data)
                reachedEnd = false
                hasAttemptedLoad = true
                loadedKey = key
                offlineSince = cached.savedAt
                loadError = nil
                return
            }
            loadError = message
            // 取消不算「已尝试加载」：初始加载被打断后仍显示待加载态，不再闪一帧假空态
            if !more, !Task.isCancelled {
                hasAttemptedLoad = true
            }
            errorTick += 1
        }
    }

    /// 刷新 = 账单重载 + 会话刷新（吞错）+ 分类强刷 + 预算强刷 + 对账单并发执行（支持取消传播）
    @MainActor func refresh(_ app: AppModel) async {
        let entriesTask = Task { await load(app, force: true) }
        let sessionTask = Task {
            do {
                try await app.session.refresh()
            } catch {
                // 会话刷新失败不打断账单页
            }
        }
        let categoriesTask = Task { await app.session.loadCategories(force: true) }
        let budgetTask = Task { await app.session.loadBudget(force: true) }
        let statementsTask = Task { await loadStatements(app) }
        defer {
            entriesTask.cancel()
            sessionTask.cancel()
            categoriesTask.cancel()
            budgetTask.cancel()
            statementsTask.cancel()
        }
        await entriesTask.value
        await sessionTask.value
        await categoriesTask.value
        await budgetTask.value
        await statementsTask.value
    }

    /// 账单页首次出现：同步预填缓存后并发拉取账单与功能开关，不再串行阻塞首屏
    @MainActor func onAppear(_ app: AppModel) async {
        loadSearchHistory(app)
        applyFilterRequest(app)
        hydrateFromCache(app)
        let featuresTask = Task {
            if let features = try? await app.features.get() {
                statementEnabled = features.statement.read
            }
            await consumeStatementRequest(app)
            if statementEnabled, !app.demo, statementRows.isEmpty {
                await loadStatements(app)
            }
        }
        defer { featuresTask.cancel() }
        await load(app)
        await featuresTask.value
    }

    // MARK: - 日期 / 金额区间（草稿 → 校验 → 生效）

    /// 两端齐全且 start ≤ end 才生效；与整月完全一致不算筛选；清空两端回到当月。
    /// 返回错误文案（nil = 已生效）：筛选 Sheet 嵌在浮层里，主窗口 Toast 看不见，错误须行内展示。
    @discardableResult
    @MainActor func applyDateDraft(_ app: AppModel) -> String? {
        let start = dateStartDraft.trimmingCharacters(in: .whitespaces)
        let end = dateEndDraft.trimmingCharacters(in: .whitespaces)
        if start.isEmpty && end.isEmpty {
            appliedRange = nil
            searchAllDates = false
            return nil
        }
        guard LedgerDate.isValidDate(start), LedgerDate.isValidDate(end) else {
            return "日期格式不正确"
        }
        if start > end {
            errorTick += 1
            return "开始日期不能晚于结束日期"
        }
        // 与所选月整月完全一致 → 不算自定义筛选（否则仅翻月也进入筛选态）
        let full = LedgerDate.monthRange(month)
        if start == full.start && end == full.end {
            appliedRange = nil
            searchAllDates = false
            return nil
        }
        appliedRange = LedgerRange(start: start, end: end)
        searchAllDates = false
        return nil
    }

    /// 金额区间即改即校验：最多两位小数、下限 ≤ 上限（服务端仍有兜底）。
    /// 返回错误文案（nil = 已生效），由调用方行内展示。
    @discardableResult
    @MainActor func applyAmountDraft(_ app: AppModel) -> String? {
        let min = amountMinDraft.trimmingCharacters(in: .whitespaces)
        let max = amountMaxDraft.trimmingCharacters(in: .whitespaces)
        func valid(_ value: String) -> Bool {
            value.isEmpty || (!value.hasPrefix("-") && Money.isDecimalText(value))
        }
        if !valid(min) || !valid(max) {
            errorTick += 1
            return "金额区间最多两位小数"
        }
        if let minValue = Money.parse(min), let maxValue = Money.parse(max), minValue > maxValue {
            errorTick += 1
            return "金额下限不能大于上限"
        }
        appliedAmountMin = min
        appliedAmountMax = max
        return nil
    }

    // MARK: - 搜索

    @MainActor func applySearch(_ app: AppModel) {
        let trimmed = searchDraft.trimmingCharacters(in: .whitespaces)
        if trimmed == appliedKeyword { return }
        if trimmed.count > 50 {
            app.toast.show("搜索关键词最多 50 个字符")
            return
        }
        appliedKeyword = trimmed
        saveSearchHistory(app, trimmed)
    }

    func clearSearch() {
        searchDraft = ""
        appliedKeyword = ""
    }

    /// 「扩大到全部日期」：标签天然跨月
    func expandToAllDates() {
        searchAllDates = true
    }

    // MARK: - 搜索历史

    @MainActor func loadSearchHistory(_ app: AppModel) {
        guard let familyId = app.session.family?.id else { return }
        searchHistory = KeyValueStore.load([String].self, key: "jz-search-history:\(String(familyId))") ?? []
    }

    @MainActor private func saveSearchHistory(_ app: AppModel, _ keyword: String) {
        guard !keyword.isEmpty, let familyId = app.session.family?.id else { return }
        var next = searchHistory.filter { $0 != keyword }
        next.insert(keyword, at: 0)
        searchHistory = Array(next.prefix(8))
        KeyValueStore.save(searchHistory, key: "jz-search-history:\(String(familyId))")
    }

    @MainActor func clearSearchHistory(_ app: AppModel) {
        searchHistory = []
        guard let familyId = app.session.family?.id else { return }
        KeyValueStore.remove(key: "jz-search-history:\(String(familyId))")
    }

    // MARK: - 筛选复位

    func resetFilters() {
        type = nil
        categoryID = nil
        memberID = nil
        beneficiary = nil
        accountID = nil
        tagID = nil
        appliedRange = nil
        dateStartDraft = LedgerDate.monthRange(month).start
        dateEndDraft = LedgerDate.monthRange(month).end
        amountMinDraft = ""
        amountMaxDraft = ""
        appliedAmountMin = ""
        appliedAmountMax = ""
        searchDraft = ""
        appliedKeyword = ""
        searchAllDates = false
    }

    // MARK: - 批量管理

    func toggleManage() {
        isManageMode.toggle()
        selectedIDs = []
    }

    func toggleSelect(_ entry: Entry) {
        if selectedIDs.contains(entry.id) {
            selectedIDs.remove(entry.id)
        } else {
            selectedIDs.insert(entry.id)
        }
    }

    func selectAllPage() {
        for entry in items { selectedIDs.insert(entry.id) }
    }

    /// 改分类：类型不匹配或有关联结算的账目由服务端自动跳过
    @MainActor func batchChangeCategory(_ app: AppModel, to categoryID: Int) async {
        guard !isBatchBusy, !selectedIDs.isEmpty else { return }
        let list = items.filter { selectedIDs.contains($0.id) }
            .map { VersionedID(id: $0.id, version: $0.version) }
        // 选择集可能残留已不在当前页的 id：空列表不发请求
        guard !list.isEmpty else { return }
        isBatchBusy = true
        defer { isBatchBusy = false }
        do {
            let outcome = try await app.services.entries.batchChangeCategory(list, to: categoryID)
            isManageMode = false
            selectedIDs = []
            if outcome.deleted == 0, !outcome.failed.isEmpty {
                // 一笔都没改成：这不是成功——按错误提示并暴露服务端给的第一条原因
                app.toast.error(outcome.failed.first?.reason ?? "所选账目全部被跳过，未改分类")
                errorTick += 1
            } else {
                if outcome.failed.isEmpty {
                    app.toast.success("已改 \(String(outcome.deleted)) 笔分类")
                } else {
                    app.toast.success("已改 \(String(outcome.deleted)) 笔，\(String(outcome.failed.count)) 笔因类型或变动跳过")
                }
                successTick += 1
            }
            // 由领域变更驱动列表刷新，避免再手工 load(app) 触发双重请求
            app.dataChanged(domains: .entriesAndAccounts)
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            app.toast.error(APIError.message(error))
            errorTick += 1
        }
    }

    /// 批量删除（移入回收站）
    @MainActor func batchRemove(_ app: AppModel) async {
        guard !isBatchBusy, !selectedIDs.isEmpty else { return }
        let list = items.filter { selectedIDs.contains($0.id) }
            .map { VersionedID(id: $0.id, version: $0.version) }
        // 选择集可能残留已不在当前页的 id：空列表不发请求
        guard !list.isEmpty else { return }
        isBatchBusy = true
        defer { isBatchBusy = false }
        do {
            let outcome = try await app.services.entries.batchDelete(list)
            isManageMode = false
            selectedIDs = []
            if outcome.deleted == 0, !outcome.failed.isEmpty {
                // 一笔都没删掉：这不是成功——按错误提示并暴露服务端给的第一条原因
                app.toast.error(outcome.failed.first?.reason ?? "所选账目全部被跳过，未删除")
                errorTick += 1
            } else {
                if outcome.failed.isEmpty {
                    app.toast.success("已删除 \(String(outcome.deleted)) 笔")
                } else {
                    app.toast.success("已删除 \(String(outcome.deleted)) 笔，\(String(outcome.failed.count)) 笔因变动跳过")
                }
                successTick += 1
            }
            // 由领域变更驱动列表刷新，避免再手工 load(app) 触发双重请求
            app.dataChanged(domains: .entriesAndAccounts)
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            app.toast.error(APIError.message(error))
            errorTick += 1
        }
    }

    // MARK: - 导出

    /// 格式确认后的下载；进行中可取消（取消 = 不展示文件）
    @MainActor func export(_ app: AppModel, format: EntryExportFormat) async {
        guard !isExporting else { return }
        isExporting = true
        defer { isExporting = false }
        do {
            let file = try await app.services.entries.export(listQuery(page: 1), format: format)
            let url = try await file.writeToTempInBackground()
            if Task.isCancelled {
                StorageProtection.removeTemporaryFile(url)
                app.toast.show("已取消导出")
                return
            }
            if let oldURL = exportedFile?.url, oldURL != url {
                StorageProtection.removeTemporaryFile(oldURL)
            }
            exportedFile = ExportedFileItem(fileName: file.fileName, url: url)
            app.usage.track(.exportFile)
        } catch {
            if (error as? APIError)?.isCancelled == true {
                app.toast.show("已取消导出")
                return
            }
            app.toast.error(APIError.message(error))
            errorTick += 1
        }
    }

    /// 「取消导出」：中断在途下载
    func cancelExport() {
        exportTask?.cancel()
    }

    /// 视图在确认弹层确认后调用：包一层可取消的 Task
    @MainActor func startExport(_ app: AppModel, format: EntryExportFormat) {
        exportTask = Task { await export(app, format: format) }
    }

    /// 关闭导出面板：同时清理临时目录里的导出文件，避免 tmp 残留累积
    func closeExportedFile() {
        StorageProtection.removeTemporaryFile(exportedFile?.url)
        exportedFile = nil
    }

    /// 导出确认弹层里的条件摘要（类型 · 分类 · 成员 · 归属 · 账户 · 标签 · 金额区间 · 关键词）。
    /// 系统弹窗不吃 .privacyRedacted()：隐私模式下金额区间不再回显具体数字
    @MainActor func exportSummary(_ app: AppModel) -> String {
        var pieces: [String] = []
        if let type { pieces.append(type.label) }
        if let categoryID, let category = app.session.category(id: categoryID) {
            pieces.append(category.name)
        }
        if let memberID, let member = app.session.member(id: memberID) {
            pieces.append(member.nickname)
        }
        if let beneficiary, !beneficiary.isEmpty {
            pieces.append(Beneficiary.label(beneficiary, members: app.session.members))
        }
        if let accountID, let account = accountOptions.first(where: { $0.id == accountID }) {
            pieces.append(account.name)
        }
        if let tagID, let tag = tagOptions.first(where: { $0.id == tagID }) {
            pieces.append("#" + tag.name)
        }
        if !appliedAmountMin.isEmpty || !appliedAmountMax.isEmpty {
            if app.settings.privacyOn {
                pieces.append("金额区间（已隐藏）")
            } else {
                pieces.append("¥" + (appliedAmountMin.isEmpty ? "0" : appliedAmountMin)
                    + "–¥" + (appliedAmountMax.isEmpty ? "∞" : appliedAmountMax))
            }
        }
        if !appliedKeyword.isEmpty {
            pieces.append("“" + appliedKeyword + "”")
        }
        return pieces.joined(separator: " · ")
    }

    // MARK: - 待同步条

    /// 「立即同步」：统一复用 AppModel.replayPending()（含 usage 埋点与领域广播）。
    /// 当前作用域没有待同步项而队列里还压着别的账号 / 家庭 / 服务器暂存的账目时，提示换回去同步
    @MainActor func syncNow(_ app: AppModel) async {
        guard !isSyncing else { return }
        guard app.offlineQueue.pendingCount > 0 else {
            if !app.offlineQueue.items.isEmpty {
                app.toast.show("队列由另一账号暂存，请换回该账号后同步")
            }
            return
        }
        isSyncing = true
        defer { isSyncing = false }
        let before = app.offlineQueue.pendingCount
        await app.replayPending()
        let after = app.offlineQueue.pendingCount
        if after < before {
            successTick += 1
        }
    }

    @MainActor func dismissQueueFailure(_ app: AppModel, id: String) {
        app.offlineQueue.dismissFailure(id: id)
    }

    // MARK: - 月度对账单入口

    @MainActor func loadStatements(_ app: AppModel) async {
        do {
            statementRows = try await app.services.statements.list()
        } catch {
            // 入口条是非关键增强，失败不打断账单页
            statementRows = []
        }
    }

    /// 打开或生成该月对账单（生成幂等：已有单时服务端直接返回既有单）
    @MainActor func openOrCreateStatement(_ app: AppModel, month target: String) async {
        if let existing = statementRows.first(where: { $0.yearMonth == target }) {
            app.sheets.present(.statement(id: existing.id))
            return
        }
        do {
            let detail = try await app.services.statements.generate(month: target)
            await loadStatements(app)
            app.sheets.present(.statement(id: detail.row.id))
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            app.toast.error(APIError.message(error))
            errorTick += 1
        }
    }

    /// 深链 / 复盘页跳转：切到该月并直接打开对账单
    @MainActor func consumeStatementRequest(_ app: AppModel) async {
        guard let target = app.router.ledgerStatementMonth, LedgerDate.isValidMonth(target) else { return }
        guard statementEnabled else { return }
        app.router.consumeStatementRequest()
        if month != target { month = target }
        await loadStatements(app)
        await openOrCreateStatement(app, month: target)
    }

    // MARK: - 跨页筛选请求（详情点 #标签、统计页「在账单页查看与筛选」）

    /// 写入条件后由视图的 queryKey 变化监听触发重载（同 Web 端 watcher 语义）
    @MainActor func applyFilterRequest(_ app: AppModel) {
        guard let request = app.router.ledgerFilterRequest else { return }
        app.router.consumeFilterRequest()
        // 跨页请求携带的是完整条件组合：先清空本页旧筛选再应用，避免新旧条件叠加出意外交集
        resetFilters()
        if let requestType = request.type { type = requestType }
        if let beneficiary = request.beneficiary, !beneficiary.isEmpty {
            self.beneficiary = beneficiary
        }
        if let memberID = request.memberID { self.memberID = memberID }
        if let keyword = request.keyword {
            appliedKeyword = keyword
            searchDraft = keyword
            saveSearchHistory(app, keyword)
        }
        if let sort = request.sort { self.sort = sort }
        if let start = request.start, let end = request.end,
           LedgerDate.isValidDate(start), LedgerDate.isValidDate(end), start <= end {
            let startMonth = String(start.prefix(7))
            let full = LedgerDate.monthRange(startMonth)
            if start == full.start && end == full.end {
                month = startMonth
            } else {
                appliedRange = LedgerRange(start: start, end: end)
                dateStartDraft = start
                dateEndDraft = end
                searchAllDates = false
            }
        }
        if request.allDates {
            searchAllDates = true
        }
    }

    // MARK: - 筛选选项懒加载（筛选面板首次展开时）

    @MainActor func loadFilterOptions(_ app: AppModel) async {
        let needAccounts = accountOptions.isEmpty || accountOptionsRevision != app.revisions.accounts
        let needTags = tagOptions.isEmpty || tagOptionsRevision != app.revisions.tags
        guard needAccounts || needTags else { return }

        let targetAccountRev = app.revisions.accounts
        let targetTagRev = app.revisions.tags
        let accountsTask: Task<[AccountOption]?, Never>? = needAccounts
            ? Task { try? await app.services.accounts.options() }
            : nil
        let tagsTask: Task<[TagOption]?, Never>? = needTags
            ? Task { try? await app.services.entries.tags() }
            : nil
        defer {
            accountsTask?.cancel()
            tagsTask?.cancel()
        }
        if let accountsTask, let options = await accountsTask.value {
            accountOptions = options.filter { !$0.archived }
            accountOptionsRevision = targetAccountRev
        }
        if let tagsTask, let tags = await tagsTask.value {
            tagOptions = tags
            tagOptionsRevision = targetTagRev
        }
    }
}
