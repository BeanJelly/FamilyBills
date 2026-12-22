import SwiftUI

// 任务 B4 · 统计 Tab 首页（移植 StatisticsView.vue）。
// 导航栏：principal = MonthPicker（月）/ 年份翻页（年）/「自定义区间」；trailing =「…」菜单。
// 页面：维度卡 + 摘要（优惠券 / 环比同比 / 预算条 / 消费口径明细）+ 趋势 + 年模式附加面板
// （年预算 / 两年对比 / 热力图 / 资金流向）+ 分类排行 + 成员（谁付的钱 / 钱为谁花）。

@MainActor struct StatisticsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var model = StatisticsModel()
    /// 后台 Tab 收到领域变更或回前台信号时仅记脏，切回统计 Tab 时再发 4-6 路并发请求
    @State private var needsRefreshWhenVisible = false
    /// 首挂载的 task(id:) 跳过标志 + 最近见过的查询键：初始加载由 .task { onAppear } 负责；
    /// task(id:) 在同 key 重新出现时也会重跑，用 lastSeenQueryKey 区分「重新出现」与「真的换了查询」，
    /// 回前台 / 从抽屉返回不再白打一轮 4-6 路请求
    @State private var hasLoadedInitial = false
    @State private var lastSeenQueryKey = ""

    private var statsRevisionKey: String {
        String(app.revisions.entries) + ":"
            + String(app.revisions.accounts) + ":"
            + String(app.revisions.budget) + ":"
            + String(app.revisions.categories) + ":"
            + String(app.revisions.receivables)
    }

    var body: some View {
        @Bindable var model = model
        scrollContent
            .background(Theme.pageBackground)
            .navigationTitle("收支统计")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // 放中间（principal）：左上角位置太窄，胶囊里的文字会被挤成空白
                ToolbarItem(placement: .principal) { principalPicker }

                ToolbarItem(placement: .topBarTrailing) {
                    // 更多、聊天、记一笔：导航栏右上角一组，不再用挡内容的悬浮按钮
                    HStack(spacing: 0) {
                        overflowMenu
                        ChatToolbarButton()
                        AddEntryToolbarButton()
                    }
                }
            }
            .onAppear {
                model.hydrateFromCache(app)
                if needsRefreshWhenVisible {
                    needsRefreshWhenVisible = false
                    Task { await model.refresh(app) }
                }
            }
            .task { await model.onAppear(app) }
            .refreshable { await model.refresh(app) }
            // task(id:) 随 queryKey 变化自动取消上一轮重载：快速连切周期 / 成员不再有旧请求回写。
            // 首次挂载直接跳过（初始加载已由上面 .task { onAppear } 发起）；
            // 同 key 的重新出现（离开页面再回来）也不再重复整轮重载
            .task(id: model.queryKey) {
                let key = model.queryKey
                guard hasLoadedInitial else {
                    hasLoadedInitial = true
                    lastSeenQueryKey = key
                    return
                }
                guard key != lastSeenQueryKey else { return }
                lastSeenQueryKey = key
                model.prepareForQueryChange(app)
                await model.reloadForQueryChange(app)
            }
            .onChange(of: statsRevisionKey) { _, _ in
                if app.router.selectedTab == .statistics {
                    Task { await model.refresh(app) }
                } else {
                    needsRefreshWhenVisible = true
                }
            }
            .onChange(of: app.router.selectedTab) { _, tab in
                if tab == .statistics, needsRefreshWhenVisible {
                    needsRefreshWhenVisible = false
                    Task { await model.refresh(app) }
                }
            }
            .onChange(of: app.resumeTick) { _, _ in
                guard model.isStaleForResume() else { return }
                if app.router.selectedTab == .statistics {
                    Task { await model.refresh(app) }
                } else {
                    needsRefreshWhenVisible = true
                }
            }
            .sheet(item: $model.trendSelection) { trend in
                CategoryTrendSheet(trend: trend, year: model.trendYear)
            }
            .sheet(item: $model.beneficiarySelection) { selection in
                BeneficiaryDetailSheet(
                    selection: selection,
                    start: model.activeRange.start,
                    end: model.activeRange.end,
                    periodLabel: model.activeRange.label,
                    memberID: scopeMemberID
                )
            }
            .sensoryFeedback(.selection, trigger: model.mode)
            .sensoryFeedback(.selection, trigger: model.scope)
            .sensoryFeedback(.selection, trigger: model.trendView)
            .sensoryFeedback(.selection, trigger: model.trendYear)
            .sensoryFeedback(.selection, trigger: model.showAllCategories)
    }

    // MARK: - 页面骨架

    private var scrollContent: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.spacing) {
                dimensionCard
                summarySection
                if model.error != "" && model.current == nil {
                    if model.mode == .custom && model.customStart > model.customEnd {
                        // 倒挂区间：重试按钮点了只会原样再报一次错，给调整指引而不是无意义的「重新加载」
                        AsyncStateView(kind: .error, title: "统计暂时没加载出来",
                                       message: "开始日期不能晚于结束日期，调整上方日期后会自动重新统计。")
                    } else {
                        AsyncStateView(kind: .error, title: "统计暂时没加载出来", message: model.error,
                                       actionTitle: "重新加载",
                                       action: { Task { await model.reloadAll(app) } })
                    }
                } else {
                    noticeBanners
                    panels
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
        // 底部避让：内容不再被 TabBar / 下滑折叠的 TabBar 挡住
        .contentMargins(.bottom, 96, for: .scrollContent)
    }

    // MARK: - 导航栏

    @ViewBuilder
    private var principalPicker: some View {
        switch model.mode {
        case .month:
            MonthPicker(month: $model.period, allowFuture: false)
        case .year:
            yearNavigator
        case .custom:
            Text("自定义区间")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 10)
                .frame(minHeight: 32)
                .glassPill()
                .layoutPriority(1)
        }
    }

    private var yearNavigator: some View {
        HStack(spacing: 0) {
            Button {
                model.shift(-1)
            } label: {
                Image(systemName: "chevron.left")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(model.canShift(-1) ? Theme.text : Theme.textFaint)
                    .frame(width: 28, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!model.canShift(-1))
            .accessibilityLabel("上个统计年份")

            Menu {
                Picker("年份", selection: yearBinding) {
                    ForEach(model.yearOptions, id: \.self) { year in
                        Text("\(String(year)) 年").tag(year)
                    }
                }
            } label: {
                HStack(spacing: 2) {
                    Text("\(String(model.trendYear)) 年")
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                }
                .padding(.horizontal, 4)
                .frame(minHeight: 34)
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .layoutPriority(1)
            .accessibilityLabel("选择年份")

            Button {
                model.shift(1)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(model.canShift(1) ? Theme.text : Theme.textFaint)
                    .frame(width: 28, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!model.canShift(1))
            .accessibilityLabel("下个统计年份")
        }
        .glassPill()
    }

    private var yearBinding: Binding<Int> {
        Binding(
            get: { model.trendYear },
            set: { model.setYear($0) }
        )
    }

    private var overflowMenu: some View {
        Menu {
            Button {
                Task { await model.refresh(app) }
            } label: {
                Label("刷新统计", systemImage: "arrow.clockwise")
            }
            Button {
                app.router.open(.netWorth)
            } label: {
                Label("净资产", systemImage: "building.columns")
            }
            Button {
                app.router.open(.review(initialMonth: nil))
            } label: {
                Label("月度复盘", systemImage: "doc.text.magnifyingglass")
            }
            Button {
                app.router.open(.report(year: model.trendYear))
            } label: {
                Label("年度报告", systemImage: "chart.bar.doc.horizontal")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(Theme.text)
                .frame(width: 32, height: 36)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("更多操作")
    }

    // MARK: - 维度卡

    private var dimensionCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            StatSegmentControl(items: ["按月", "按年", "自定义"], fillsWidth: true, selection: modeIndexBinding)
            StatSegmentControl(items: scopeLabels, fillsWidth: true, selection: scopeIndexBinding)
            if model.mode == .custom {
                DateField("开始", date: customStartBinding, in: customStartRange)
                DateField("结束", date: customEndBinding, in: customEndRange)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }

    private var scopeLabels: [String] {
        model.memberTabs(app).map { $0.label }
    }

    private var modeIndexBinding: Binding<Int> {
        let all: [StatisticsMode] = [.month, .year, .custom]
        return Binding(
            get: { all.firstIndex(of: model.mode) ?? 0 },
            set: { index in
                if all.indices.contains(index) {
                    model.mode = all[index]
                }
            }
        )
    }

    private var scopeIndexBinding: Binding<Int> {
        let tabs = model.memberTabs(app)
        return Binding(
            get: { tabs.firstIndex { $0.key == model.scope } ?? 0 },
            set: { index in
                if tabs.indices.contains(index) {
                    model.scope = tabs[index].key
                }
            }
        )
    }

    private var customStartBinding: Binding<Date> {
        Binding(
            get: { LedgerDate.parse(model.customStart) ?? Date() },
            set: { model.customStart = LedgerDate.string(from: $0) }
        )
    }

    private var customEndBinding: Binding<Date> {
        Binding(
            get: { LedgerDate.parse(model.customEnd) ?? Date() },
            set: { model.customEnd = LedgerDate.string(from: $0) }
        )
    }

    /// 区间下界 1900-01-01；开始不超过结束、结束不超过今天
    private var customStartRange: ClosedRange<Date>? {
        guard let lower = LedgerDate.parse("1900-01-01"),
              let upper = LedgerDate.parse(model.customEnd) else { return nil }
        // max 防止结束日在下界之前（极端时钟 / 未来日期账目）时 ClosedRange 崩溃
        return lower...max(lower, upper)
    }

    private var customEndRange: ClosedRange<Date>? {
        guard let lower = LedgerDate.parse(model.customStart) else { return nil }
        let today = LedgerDate.parse(LedgerDate.today()) ?? Date()
        return lower...max(today, lower)
    }

    // MARK: - 摘要

    private var summarySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SummaryCards(
                totals: model.current?.totals,
                pending: model.pending,
                expenseLabel: model.scopeLabel(app) + "支出"
            )
            if model.current != nil && !model.pending {
                metaCard
            }
            budgetBar
            consumptionDetail
        }
    }

    /// 摘要卡下方：第一行环比 / 同比变化，第二行优惠券抵扣胶囊（独占一行不再挤缩），第三行笔数 + 日均
    @ViewBuilder
    private var metaCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            if model.monthDelta != nil || model.yearDelta != nil || model.customDelta != nil {
                // 大字号（辅助功能字号）纵向堆叠，避免三段挤在一行互相截断
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 6) {
                        deltaText(model.monthDelta, flatText: "与上月持平", label: "环比上月")
                        deltaText(model.yearDelta, flatText: "与去年同期持平", label: "同比去年")
                        deltaText(model.customDelta, flatText: "与上一区间持平", label: "较上一区间")
                    }
                } else {
                    HStack(spacing: 14) {
                        deltaText(model.monthDelta, flatText: "与上月持平", label: "环比上月")
                        deltaText(model.yearDelta, flatText: "与去年同期持平", label: "同比去年")
                        deltaText(model.customDelta, flatText: "与上一区间持平", label: "较上一区间")
                    }
                }
            }
            // 抵扣胶囊文字长，窄屏放一行会把笔数 / 日均挤到截断：胶囊独占一行
            if let discount = model.current?.totals.discountTotal, discount > 0 {
                HStack(spacing: 10) {
                    Text("本期优惠券抵扣 ¥" + Money.format(discount))
                        .privacyRedacted()
                        .font(.caption)
                        .monospacedDigit()
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Theme.insetBackground))
                        .foregroundColor(Theme.income)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
            }
            HStack(spacing: 10) {
                if let count = model.current?.totals.count, count > 0 {
                    Text("\(String(count)) 笔")
                }
                if let dailyAvg = model.dailyAvg {
                    Text("日均 ¥" + Money.format(dailyAvg)).privacyRedacted()
                }
                Spacer(minLength: 0)
            }
        }
        .font(.caption)
        .monospacedDigit()
        .foregroundColor(Theme.textMuted)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .cardSurface(radius: Theme.cardRadius)
    }

    @ViewBuilder
    private func deltaText(_ delta: StatDelta?, flatText: String, label: String) -> some View {
        if let delta {
            if delta.flat {
                Text(flatText)
                    .foregroundColor(Theme.textMuted)
            } else {
                // 箭头已表达方向，百分比取绝对值：不再出现「↓ 环比上月 -15%」的双重负号
                Text((delta.up ? "↑ " : "↓ ") + label + " " + String(abs(delta.pct)) + "%")
                    .fontWeight(.semibold)
                    .foregroundColor(delta.up ? Theme.danger : Theme.income)
                    .privacyRedacted()
            }
        }
    }

    /// 预算条：仅 月 + 家庭 + 当月
    private var budgetBar: some View {
        Group {
            if let current = model.current, app.session.budgetTotal > 0,
               model.mode == .month, case .family = model.scope,
               model.period == LedgerDate.currentMonth() {
                BudgetBar(
                    budget: app.session.budgetTotal,
                    spent: budgetSpent(current),
                    carry: app.session.budgetCarry,
                    onAdjust: { app.router.open(.budget) }
                )
            }
        }
    }

    /// 预算条进度与消费口径明细 / 排行预算 chip 同口径：优先消费口径净支出（退款报销已抵），
    /// 接口未给消费口径时回退资金流支出 − 退款收入
    private func budgetSpent(_ current: Statistics) -> Decimal {
        if let consumption = current.consumption {
            return max(consumption.summary.netExpense, 0)
        }
        let net = current.totals.expense - (current.totals.refundIncome ?? 0)
        return net < 0 ? 0 : net
    }

    /// 消费口径抵扣明细（有退款 / 报销抵扣时可展开）
    @ViewBuilder
    private var consumptionDetail: some View {
        if let consumption = model.current?.consumption,
           consumption.summary.refundReduction > 0 || consumption.summary.reimbursementReduction > 0 {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 10) {
                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 10) {
                            consumptionCell(title: "原始消费",
                                            value: "¥" + Money.format(consumption.summary.grossExpense))
                            consumptionCell(title: "退款已抵",
                                            value: "−¥" + Money.format(consumption.summary.refundReduction))
                            if consumption.summary.reimbursementReduction > 0 {
                                consumptionCell(title: "报销已抵",
                                                value: "−¥" + Money.format(consumption.summary.reimbursementReduction))
                            }
                        }
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 24) {
                            consumptionCell(title: "原始消费",
                                            value: "¥" + Money.format(consumption.summary.grossExpense))
                            consumptionCell(title: "退款已抵",
                                            value: "−¥" + Money.format(consumption.summary.refundReduction))
                            if consumption.summary.reimbursementReduction > 0 {
                                consumptionCell(title: "报销已抵",
                                                value: "−¥" + Money.format(consumption.summary.reimbursementReduction))
                            }
                        }
                    }
                    Text("净支出按消费口径计算，退款、报销按到账期间抵扣；上方收支摘要按资金流统计。")
                        .font(.caption)
                        .foregroundColor(Theme.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 6)
            } label: {
                HStack(spacing: 12) {
                    Text("净支出 ¥" + Money.format(consumption.summary.netExpense))
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundColor(Theme.textMuted)
                        .privacyRedacted()
                    Text("退款与报销抵扣明细")
                        .font(.caption)
                        .foregroundColor(Theme.primary)
                }
            }
            .font(.caption)
            .padding(.top, 6)
        }
    }

    private func consumptionCell(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundColor(Theme.textMuted)
            Text(value)
                .font(.footnote)
                .monospacedDigit()
                .foregroundColor(Theme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .privacyRedacted()
        }
    }

    // MARK: - 离线 / 行内错误

    @ViewBuilder
    private var noticeBanners: some View {
        if let offlineSince = model.offlineSince, model.current != nil {
            ErrorBanner(
                message: "当前为离线数据 · 缓存于 " + LedgerDate.clockTime(offlineSince) + "，可能不是最新。",
                actionTitle: "重新加载",
                action: { Task { await model.reloadAll(app) } }
            )
        } else if model.error != "" && model.current != nil {
            ErrorBanner(
                message: model.error + " 当前展示上次结果。",
                actionTitle: "重试",
                action: { Task { await model.reloadAll(app) } }
            )
        }
    }

    // MARK: - 面板流

    /// 直接作为外层 LazyVStack 的子节点：真正的懒加载滚动，year 模式下重面板不进屏不构建
    @ViewBuilder
    private var panels: some View {
        if model.mode != .custom {
            StatisticsTrendPanel(model: model)
        }
        if model.mode == .year {
            // 年预算是家庭维度的全量数据：成员维度同规则隐藏，不再借用到个人视图
            if case .family = model.scope,
               let yearly = model.yearlyBudget, let total = yearly.total, total > 0 {
                StatisticsYearlyBudgetPanel(model: model, yearly: yearly, total: total)
            }
            StatisticsComparePanel(model: model)
            StatisticsHeatmapPanel(model: model)
            StatisticsFundFlowPanel(model: model)
        }
        StatisticsRankingPanel(model: model)
        StatisticsMemberPanel(model: model)
    }

    // MARK: - 其他

    private var scopeMemberID: Int? {
        if case let .member(id) = model.scope { return id }
        return nil
    }
}
