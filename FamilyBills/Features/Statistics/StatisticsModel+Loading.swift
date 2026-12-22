import Foundation

// StatisticsModel 缓存预填与并发网络加载扩展（从 StatisticsModel.swift 拆分，逻辑保持完全一致）

/// 年模式附加面板离线缓存（两年对比）：年预算是家庭维度全量数据，
/// 不再混进按 维度+年 寻址的对比缓存，单独走按年寻址的 stats-year-budget 键
private struct YearExtrasCacheFile: Codable {
    let compare: YearCompare?
}

/// 年模式视觉面板离线缓存（记账热力图 + 资金流向）
private struct YearVisualsCacheFile: Codable {
    let heat: HeatmapResponse?
    let flow: FundFlowResponse?
}

extension StatisticsModel {
    // MARK: - 加载

    /// 从本地离线缓存同步预填主统计、分类走势及年模式附加面板（SWR：秒出，后台静默刷新）
    func hydrateFromCache(_ app: AppModel) {
        guard let familyId = app.session.family?.id else { return }
        hydrateMainFromCache(app, familyId: familyId)
        hydrateTrendsFromCache(app, familyId: familyId)
        if mode == .year {
            hydrateYearExtrasFromCache(app, familyId: familyId)
            hydrateVisualsFromCache(app, familyId: familyId)
            hydrateYearlyBudgetFromCache(app, familyId: familyId)
        }
    }

    /// 维度 / 周期变化时同步预填缓存；未命中则同步置 isLoading = true，消除 Task 启动前的 1 帧空态闪烁
    func prepareForQueryChange(_ app: AppModel) {
        queryDidChange()
        hydrateFromCache(app)
        if loadedKey != queryKey && !(mode == .custom && customStart > customEnd) {
            isLoading = true
            error = ""
        }
    }

    private func hydrateMainFromCache(_ app: AppModel, familyId: Int) {
        let key = queryKey
        guard loadedKey != key else { return }
        if mode == .custom && customStart > customEnd { return }
        guard let cached = app.offlineCache.load(
            Statistics.self,
            key: "stats:\(String(familyId)):\(key)"
        ) else { return }
        data = cached.data
        loadedKey = key
        offlineSince = nil
        error = ""
        rebuildDerived(members: app.session.members, budgets: app.session.budgetCategories)
    }

    private func hydrateTrendsFromCache(_ app: AppModel, familyId: Int, force: Bool = false) {
        let key = trendScopeKey
        // force：切回已加载键时强制回填（A→B→A 快速切换后内存走势可能已被 B 的预填覆盖）
        if !force {
            guard trendsLoadedKey != key, trendsHydratedKey != key else { return }
        }
        trendsHydratedKey = key
        if let cached = app.offlineCache.load(
            [CategoryTrend].self,
            key: "stats-trends:\(String(familyId)):\(key)"
        ) {
            trends = cached.data
        } else if !trends.isEmpty {
            // 切到未缓存年份/成员时清掉旧周期走势，避免旧年图表错配到新年标题下
            trends = []
        }
        rebuildStructureSeries()
    }

    private func hydrateYearExtrasFromCache(_ app: AppModel, familyId: Int, force: Bool = false) {
        let key = trendScopeKey
        if !force {
            guard extrasLoadedKey != key, extrasHydratedKey != key else { return }
        }
        extrasHydratedKey = key
        if let cached = app.offlineCache.load(
            YearExtrasCacheFile.self,
            key: "stats-year-extras:\(String(familyId)):\(key)"
        ) {
            compare = cached.data.compare
            rebuildCompareVisible()
        } else if compare != nil || yearlyBudget != nil {
            compare = nil
            compareVisible = []
            yearlyBudget = nil
        }
    }

    /// 年预算离线缓存键（家庭维度全量数据）：按年寻址，成员维度切换不再借用 / 覆写家庭年预算
    private func yearlyBudgetCacheKey(_ familyId: Int) -> String {
        "stats-year-budget:\(String(familyId)):\(String(trendYear))"
    }

    /// 按年预填家庭年预算（仅家庭维度；成员维度的年预算面板同规则隐藏，不读家庭数据）
    private func hydrateYearlyBudgetFromCache(_ app: AppModel, familyId: Int, force: Bool = false) {
        guard case .family = scope else { return }
        let key = String(trendYear) + ":" + String(familyId)
        if !force {
            guard yearlyBudgetHydratedKey != key else { return }
        }
        yearlyBudgetHydratedKey = key
        if let cached = app.offlineCache.load(BudgetYearly.self, key: yearlyBudgetCacheKey(familyId)) {
            yearlyBudget = cached.data
        }
    }

    private func hydrateVisualsFromCache(_ app: AppModel, familyId: Int, force: Bool = false) {
        let key = trendScopeKey
        if !force {
            guard visualsLoadedKey != key, visualsHydratedKey != key else { return }
        }
        visualsHydratedKey = key
        if let cached = app.offlineCache.load(
            YearVisualsCacheFile.self,
            key: "stats-year-visuals:\(String(familyId)):\(key)"
        ) {
            heat = cached.data.heat
            flow = cached.data.flow
            rebuildHeatGrid()
        } else if heat != nil || flow != nil {
            heat = nil
            flow = nil
            rebuildHeatGrid()
        }
    }

    /// 页面首次出现：同步预填缓存后并发发起自定义对比 / 预算 / 主统计 / 同比 / 走势 / 年面板，支持取消传播
    func onAppear(_ app: AppModel) async {
        hydrateFromCache(app)
        let customDeltaTask = Task { await loadCustomDelta(app) }
        let budgetTask = Task { await app.session.loadBudget() }
        let mainTask = Task { await load(app) }
        let yoyTask = Task { await loadYoY(app) }
        let trendsTask = Task { await loadTrends(app) }
        let extrasTask = Task { await loadYearExtras(app) }
        let visualsTask = Task { await loadVisuals(app) }
        // 父任务被取消（页面消失 / 上级刷新）时立刻取消全部子请求，不再等它们各自跑完
        await withTaskCancellationHandler {
            await customDeltaTask.value
            await budgetTask.value
            rebuildBudgetPct(app.session.budgetCategories)
            await mainTask.value
            await yoyTask.value
            await trendsTask.value
            await extrasTask.value
            await visualsTask.value
        } onCancel: {
            customDeltaTask.cancel()
            budgetTask.cancel()
            mainTask.cancel()
            yoyTask.cancel()
            trendsTask.cancel()
            extrasTask.cancel()
            visualsTask.cancel()
        }
    }

    /// 仅筛选/翻月变化时调用：保留 trendsLoadedKey / extrasLoadedKey / visualsLoadedKey，
    /// 同年翻月直接复用全年 12 月趋势矩阵缓存，避免无谓击穿
    func reloadForQueryChange(_ app: AppModel) async {
        hydrateFromCache(app)
        let customDeltaTask = Task { await loadCustomDelta(app) }
        let mainTask = Task { await load(app) }
        let yoyTask = Task { await loadYoY(app) }
        let trendsTask = Task { await loadTrends(app) }
        let extrasTask = Task { await loadYearExtras(app) }
        let visualsTask = Task { await loadVisuals(app) }
        // 取消传播同 onAppear：父任务一取消，六路在途请求立刻停
        await withTaskCancellationHandler {
            await customDeltaTask.value
            await mainTask.value
            await yoyTask.value
            await trendsTask.value
            await extrasTask.value
            await visualsTask.value
        } onCancel: {
            customDeltaTask.cancel()
            mainTask.cancel()
            yoyTask.cancel()
            trendsTask.cancel()
            extrasTask.cancel()
            visualsTask.cancel()
        }
    }

    /// 切回前台是否需要静默刷新（避免刚刷完就拉 5~7 路请求）
    func isStaleForResume(seconds: TimeInterval = 30) -> Bool {
        current != nil && Date().timeIntervalSince(lastLoadedAt) > seconds
    }

    /// 领域变更 / 手动刷新后的全量重载（清空年/趋势缓存键强制重拉）
    func reloadAll(_ app: AppModel) async {
        trendsLoadedKey = ""
        extrasLoadedKey = ""
        visualsLoadedKey = ""
        await reloadForQueryChange(app)
    }

    /// 主统计（SWR：先读缓存秒出，失败回退缓存并标 offlineSince）
    func load(_ app: AppModel) async {
        generation += 1
        let request = generation
        let key = queryKey
        if mode == .custom && customStart > customEnd {
            error = "开始日期不能晚于结束日期"
            isLoading = false
            hasAttemptedLoad = true
            return
        }
        if let familyId = app.session.family?.id {
            hydrateMainFromCache(app, familyId: familyId)
        }
        isLoading = true
        error = ""
        defer {
            if request == generation {
                isLoading = false
                // 初挂载即被取消（快速切周期）不算「已尝试」：pending 骨架态保持到真正跑完一轮
                if !Task.isCancelled {
                    hasAttemptedLoad = true
                }
            }
        }
        do {
            let next = try await app.services.statistics.statistics(statisticsQuery)
            guard request == generation else { return }
            data = next
            loadedKey = key
            offlineSince = nil
            lastLoadedAt = Date()
            rebuildDerived(members: app.session.members, budgets: app.session.budgetCategories)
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
                rebuildDerived(members: app.session.members, budgets: app.session.budgetCategories)
            } else {
                offlineSince = nil
                self.error = APIError.message(error)
            }
        }
    }

    /// 同比（月模式）：去年同月支出，独立轻量请求；去年无数据不显示。
    /// 早退也涨代数：把仍在途的旧请求作废，免得它回来把清空的 lastYearExpense 又写上
    func loadYoY(_ app: AppModel) async {
        guard mode == .month else {
            yoyGeneration += 1
            lastYearExpense = nil
            return
        }
        let year = trendYear
        let month = LedgerDate.monthNumber(of: period)
        guard year > 1900 else {
            yoyGeneration += 1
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

    /// 自定义区间对比：等长紧邻上一区间支出，独立轻量请求（拦截倒挂区间）。
    /// 早退也涨代数：把仍在途的旧请求作废，免得它回来把清空的 previousRangeExpense 又写上
    func loadCustomDelta(_ app: AppModel) async {
        guard mode == .custom, customStart <= customEnd else {
            rangeGeneration += 1
            previousRangeExpense = nil
            return
        }
        // 极端时钟 / 越界日期（1900 年以前、跨度异常大）不发起对比请求，避免拿无意义的区间打接口
        guard let startDay = LedgerDate.parse(customStart),
              let endDay = LedgerDate.parse(customEnd),
              Int(customStart.prefix(4)) ?? 0 > 1900,
              Int(customEnd.prefix(4)) ?? 0 > 1900 else {
            rangeGeneration += 1
            previousRangeExpense = nil
            return
        }
        let length = Int((endDay.timeIntervalSince(startDay) / 86_400).rounded()) + 1
        guard length >= 1, length <= 40_000 else {
            rangeGeneration += 1
            previousRangeExpense = nil
            return
        }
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
        if key == trendsLoadedKey {
            // A→B→A 快速切回：先涨代数，把仍在途的 B 请求作废（否则它的响应会覆盖 A 的走势）；
            // B 的缓存预填可能已覆盖内存走势（trendsHydratedKey != key），强制从缓存回填 A
            trendsGeneration += 1
            if trendsHydratedKey != key, let familyId = app.session.family?.id {
                hydrateTrendsFromCache(app, familyId: familyId, force: true)
            }
            return
        }
        trendsGeneration += 1
        let request = trendsGeneration
        let familyId = app.session.family?.id
        let cacheKey = familyId.map { "stats-trends:\(String($0)):\(key)" }
        if let familyId {
            hydrateTrendsFromCache(app, familyId: familyId)
        }
        do {
            let next = try await app.services.statistics.categoryTrends(year: trendYear, memberID: scopeMemberID)
            guard request == trendsGeneration else { return }
            trends = next
            trendsLoadedKey = key
            trendsHydratedKey = key
            rebuildStructureSeries()
            if let familyId, let cacheKey {
                app.offlineCache.save(next, key: cacheKey,
                                      group: "stats-trends:\(String(familyId)):", maxGroupEntries: 4)
            }
        } catch {
            guard request == trendsGeneration else { return }
            if (error as? APIError)?.isCancelled == true { return }
            // 失败只做缓存回退，不写 trendsLoadedKey：下次进入同键会自动重试
            if familyId != nil, let cacheKey,
               let cached = app.offlineCache.load([CategoryTrend].self, key: cacheKey) {
                trends = cached.data
            } else {
                trends = []
            }
            rebuildStructureSeries()
        }
    }

    /// 年模式附加：两年对比（各维度）+ 年预算（仅家庭维度）并发拉取，支持 SWR 缓存与离线回退。
    /// 年预算是家庭维度的全量数据：成员维度不再拉取 / 缓存家庭年预算（面板同规则隐藏），
    /// 缓存按年单独寻址（stats-year-budget:<family>:<year>），不再混进按 维度+年 寻址的对比缓存
    func loadYearExtras(_ app: AppModel) async {
        guard mode == .year else { return }
        let key = trendScopeKey
        if key == extrasLoadedKey {
            // A→B→A 快速切回：作废在途的 B 请求；B 的预填覆盖过内存数据时强制回填 A（同 loadTrends）
            extrasGeneration += 1
            if extrasHydratedKey != key, let familyId = app.session.family?.id {
                hydrateYearExtrasFromCache(app, familyId: familyId, force: true)
                hydrateYearlyBudgetFromCache(app, familyId: familyId, force: true)
            }
            return
        }
        extrasGeneration += 1
        let request = extrasGeneration
        isLoadingExtras = true
        compareError = ""
        defer {
            if request == extrasGeneration {
                isLoadingExtras = false
            }
        }
        let familyId = app.session.family?.id
        let cacheKey = familyId.map { "stats-year-extras:\(String($0)):\(key)" }
        if let familyId {
            hydrateYearExtrasFromCache(app, familyId: familyId)
            hydrateYearlyBudgetFromCache(app, familyId: familyId)
        }
        var familyScope = false
        if case .family = scope {
            familyScope = true
        }
        let year = trendYear
        let memberID = scopeMemberID
        let compareTask = Task { () -> Result<YearCompare, any Error> in
            do {
                return .success(try await app.services.statistics.yearCompare(year: year, memberID: memberID))
            } catch {
                return .failure(error)
            }
        }
        let yearlyTask: Task<Result<BudgetYearly, any Error>, Never>? = familyScope
            ? Task { () -> Result<BudgetYearly, any Error> in
                do {
                    return .success(try await app.services.budgets.yearly(year: year))
                } catch {
                    return .failure(error)
                }
            }
            : nil
        // 取消传播：父任务被取消时两路请求立刻停（成员维度只有对比一路）
        var compareOutcome: Result<YearCompare, any Error>?
        var yearlyOutcome: Result<BudgetYearly, any Error>?
        await withTaskCancellationHandler {
            compareOutcome = await compareTask.value
            if let yearlyTask {
                yearlyOutcome = await yearlyTask.value
            }
        } onCancel: {
            compareTask.cancel()
            yearlyTask?.cancel()
        }
        guard request == extrasGeneration, let compareOutcome else { return }

        let cachedFallback = cacheKey.flatMap { app.offlineCache.load(YearExtrasCacheFile.self, key: $0)?.data }
        var compareSucceeded = false
        var yearlySucceeded = false

        switch compareOutcome {
        case let .success(cmp):
            compare = cmp
            rebuildCompareVisible()
            compareSucceeded = true
        case let .failure(err):
            if (err as? APIError)?.isCancelled != true {
                compare = cachedFallback?.compare
                rebuildCompareVisible()
                // 无缓存兜底才算失败：面板给出错误态与重试口径，而不是消失
                if compare == nil {
                    compareError = APIError.message(err)
                }
            }
        }

        if let yearlyOutcome {
            switch yearlyOutcome {
            case let .success(yearly):
                yearlyBudget = yearly
                yearlySucceeded = true
                if let familyId {
                    app.offlineCache.save(yearly, key: yearlyBudgetCacheKey(familyId),
                                          group: "stats-year-budget:\(String(familyId)):",
                                          maxGroupEntries: 6)
                }
            case let .failure(err):
                if (err as? APIError)?.isCancelled != true, let familyId,
                   let cached = app.offlineCache.load(BudgetYearly.self, key: yearlyBudgetCacheKey(familyId)) {
                    yearlyBudget = cached.data
                }
            }
        } else {
            // 成员维度不拉家庭年预算：内存值一并清掉，杜绝家庭数值被成员视图复用（面板同维度隐藏）
            yearlyBudget = nil
            yearlySucceeded = true
        }

        // 仅在两路全部成功时锁定 extrasLoadedKey，半失败保留下次自动重试机会
        if compareSucceeded && yearlySucceeded {
            extrasLoadedKey = key
            extrasHydratedKey = key
        }
        // 写盘：对比缓存只含对比字段，半成功时不动旧盘（另一路的历史缓存不再有覆写风险）
        if compareSucceeded, let familyId, let cacheKey {
            app.offlineCache.save(
                YearExtrasCacheFile(compare: compare),
                key: cacheKey,
                group: "stats-year-extras:\(String(familyId)):",
                maxGroupEntries: 6
            )
        }
    }

    /// 年模式附加：记账热力图 + 资金流向并发拉取，支持 SWR 缓存与离线回退
    func loadVisuals(_ app: AppModel) async {
        guard mode == .year else { return }
        let key = trendScopeKey
        if key == visualsLoadedKey {
            // A→B→A 快速切回：作废在途的 B 请求；B 的预填覆盖过内存数据时强制回填 A（同 loadTrends）
            visualsGeneration += 1
            if visualsHydratedKey != key, let familyId = app.session.family?.id {
                hydrateVisualsFromCache(app, familyId: familyId, force: true)
            }
            return
        }
        visualsGeneration += 1
        let request = visualsGeneration
        isLoadingVisuals = true
        heatError = ""
        flowError = ""
        defer {
            if request == visualsGeneration {
                isLoadingVisuals = false
            }
        }
        let familyId = app.session.family?.id
        let cacheKey = familyId.map { "stats-year-visuals:\(String($0)):\(key)" }
        if let familyId {
            hydrateVisualsFromCache(app, familyId: familyId)
        }
        let year = trendYear
        let memberID = scopeMemberID
        let heatTask = Task { () -> Result<HeatmapResponse, any Error> in
            do {
                return .success(try await app.services.statistics.heatmap(year: year, memberID: memberID))
            } catch {
                return .failure(error)
            }
        }
        let flowTask = Task { () -> Result<FundFlowResponse, any Error> in
            do {
                return .success(try await app.services.statistics.fundFlow(year: year, memberID: memberID))
            } catch {
                return .failure(error)
            }
        }
        // 取消传播：父任务被取消时两路请求立刻停
        var heatOutcome: Result<HeatmapResponse, any Error>?
        var flowOutcome: Result<FundFlowResponse, any Error>?
        await withTaskCancellationHandler {
            heatOutcome = await heatTask.value
            flowOutcome = await flowTask.value
        } onCancel: {
            heatTask.cancel()
            flowTask.cancel()
        }
        guard request == visualsGeneration, let heatOutcome, let flowOutcome else { return }

        let cachedFallback = cacheKey.flatMap { app.offlineCache.load(YearVisualsCacheFile.self, key: $0)?.data }
        var heatSucceeded = false
        var flowSucceeded = false

        switch heatOutcome {
        case let .success(nextHeat):
            heat = nextHeat
            rebuildHeatGrid()
            heatSucceeded = true
        case let .failure(err):
            if (err as? APIError)?.isCancelled != true {
                heat = cachedFallback?.heat
                rebuildHeatGrid()
                // 无缓存兜底才算失败：面板给出错误态，而不是「没有记录」假空态
                if heat == nil {
                    heatError = APIError.message(err)
                }
            }
        }

        switch flowOutcome {
        case let .success(nextFlow):
            flow = nextFlow
            flowSucceeded = true
        case let .failure(err):
            if (err as? APIError)?.isCancelled != true {
                flow = cachedFallback?.flow
                if flow == nil {
                    flowError = APIError.message(err)
                }
            }
        }

        // 仅两路均成功时锁定 visualsLoadedKey；半失败合并缓存并不锁死后续重试
        if heatSucceeded && flowSucceeded {
            visualsLoadedKey = key
            visualsHydratedKey = key
        }
        if (heatSucceeded || flowSucceeded), let familyId, let cacheKey {
            let mergedHeat = heatSucceeded ? heat : cachedFallback?.heat
            let mergedFlow = flowSucceeded ? flow : cachedFallback?.flow
            app.offlineCache.save(
                YearVisualsCacheFile(heat: mergedHeat, flow: mergedFlow),
                key: cacheKey,
                group: "stats-year-visuals:\(String(familyId)):",
                maxGroupEntries: 2
            )
        }
    }

    /// 两年对比加载失败后的手动重试入口（面板错误态的「重新加载」按钮）
    func retryYearExtras(_ app: AppModel) async {
        extrasLoadedKey = ""
        compareError = ""
        await loadYearExtras(app)
    }

    /// 热力图 / 资金流向加载失败后的手动重试入口（面板错误态的「重新加载」按钮）
    func retryVisuals(_ app: AppModel) async {
        visualsLoadedKey = ""
        heatError = ""
        flowError = ""
        await loadVisuals(app)
    }

    /// 刷新统计（导航栏「刷新统计」/ 下拉刷新）：预算 + 主统计 + 走势 + 年面板并发强刷
    func refresh(_ app: AppModel) async {
        let budgetTask = Task { await app.session.loadBudget(force: true) }
        let reloadTask = Task { await reloadAll(app) }
        // 取消传播同 onAppear：刷新被取消时两路立刻停
        await withTaskCancellationHandler {
            await budgetTask.value
            await reloadTask.value
            rebuildBudgetPct(app.session.budgetCategories)
        } onCancel: {
            budgetTask.cancel()
            reloadTask.cancel()
        }
    }

    // MARK: - 查询构建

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
}
