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

    private var statsRevisionKey: String {
        String(app.revisions.entries) + ":"
            + String(app.revisions.accounts) + ":"
            + String(app.revisions.budget) + ":"
            + String(app.revisions.categories) + ":"
            + String(app.revisions.receivables) + ":"
            + String(app.revisions.tags)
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
            .onChange(of: model.queryKey) { _, _ in
                model.prepareForQueryChange(app)
                Task { await model.reloadForQueryChange(app) }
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
                    AsyncStateView(kind: .error, title: "统计暂时没加载出来", message: model.error,
                                   actionTitle: "重新加载",
                                   action: { Task { await model.reloadAll(app) } })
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
                let sign = delta.pct > 0 ? "+" : ""
                Text((delta.up ? "↑ " : "↓ ") + label + " " + sign + String(delta.pct) + "%")
                    .fontWeight(.semibold)
                    .foregroundColor(delta.up ? Theme.danger : Theme.income)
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

    private func budgetSpent(_ current: Statistics) -> Decimal {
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
            trendPanel
        }
        if model.mode == .year {
            yearlyBudgetPanel
            comparePanel
            heatmapPanel
            fundFlowPanel
        }
        rankingPanel
        memberPanel
    }

    // MARK: - 趋势面板（月 / 年）

    private var trendPanel: some View {
        PanelCard(
            title: "\(String(model.trendYear)) 年收支趋势",
            caption: model.trendView == .structure ? "净支出 · 消费口径" : "资金流口径",
            action: trendSegment
        ) {
            trendPanelContent
        }
    }

    private var trendSegment: some View {
        StatSegmentControl(items: ["总量", "结构"], selection: trendViewIndexBinding)
    }

    private var trendViewIndexBinding: Binding<Int> {
        let all: [TrendViewMode] = [.total, .structure]
        return Binding(
            get: { all.firstIndex(of: model.trendView) ?? 0 },
            set: { index in
                if all.indices.contains(index) {
                    model.trendView = all[index]
                }
            }
        )
    }

    @ViewBuilder
    private var trendPanelContent: some View {
        if model.pending {
            SkeletonListView(rows: 4)
        } else if let current = model.current,
                  current.totals.expense == 0 && current.totals.income == 0 {
            AsyncStateView(kind: .empty,
                           title: "这段日子还没有收支",
                           message: "记录一笔后，这里会出现全年的收支趋势。",
                           actionTitle: "记一笔",
                           action: { app.sheets.present(.editor(.newEntry)) })
        } else if model.trendView == .structure && model.trends.isEmpty {
            AsyncStateView(kind: .empty,
                           title: "这一年还没有分类走势数据",
                           message: "记几笔支出后，这里会显示各分类的净支出构成。",
                           actionTitle: "记一笔",
                           action: { app.sheets.present(.editor(.newEntry)) })
        } else if let current = model.current {
            if model.trendView == .total {
                TrendChartView(months: current.months,
                               year: model.trendYear,
                               highlightMonth: highlightMonthNumber,
                               selectedMonth: $model.selectedMonth)
            } else {
                StructureChartView(series: model.structureSeries,
                                   year: model.trendYear,
                                   highlightMonth: highlightMonthNumber)
            }
            monthlyTable(current)
        }
    }

    /// 月模式高亮当前查看月（0 = 不高亮）
    private var highlightMonthNumber: Int {
        model.mode == .month ? LedgerDate.monthNumber(of: model.period) : 0
    }

    /// 「查看完整月度数据」表格
    private func monthlyTable(_ current: Statistics) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    tableCell("月份", alignment: .leading, isHeader: true)
                    tableCell("收入", alignment: .trailing, isHeader: true)
                    tableCell("支出", alignment: .trailing, isHeader: true)
                }
                .padding(.vertical, 6)
                ForEach(Array(current.months.enumerated()), id: \.element.month) { index, item in
                    HStack {
                        tableCell("\(String(item.month)) 月", alignment: .leading, isHeader: false)
                        tableCell("¥" + Money.format(item.income), alignment: .trailing, isHeader: false,
                                  redacted: true)
                        tableCell("¥" + Money.format(item.expense), alignment: .trailing, isHeader: false,
                                  redacted: true)
                    }
                    .padding(.vertical, 6)
                    .overlay(alignment: .top) {
                        // 行间细分隔线：只在非首行画，末行不再拖一条孤线
                        if index > 0 {
                            Rectangle()
                                .fill(Theme.borderLight)
                                .frame(height: 1)
                        }
                    }
                }
            }
            .padding(.top, 6)
        } label: {
            Text("查看完整月度数据")
                .font(.subheadline.weight(.medium))
                .foregroundColor(Theme.textSecondary)
        }
        .font(.subheadline)
    }

    private func tableCell(_ text: String, alignment: Alignment, isHeader: Bool,
                           redacted: Bool = false) -> some View {
        let cell = Text(text)
            .font(.caption)
            .monospacedDigit()
            .foregroundColor(isHeader ? Theme.textMuted : Theme.textSecondary)
        return Group {
            if redacted {
                cell.privacyRedacted()
            } else {
                cell
            }
        }
        .frame(maxWidth: .infinity, alignment: alignment)
    }

    // MARK: - 年预算进度

    @ViewBuilder
    private var yearlyBudgetPanel: some View {
        if let yearly = model.yearlyBudget, let total = yearly.total, total > 0 {
            PanelCard(title: "\(String(model.trendYear)) 年预算进度",
                      caption: "年初至今净支出 · 消费口径") {
                VStack(alignment: .leading, spacing: 10) {
                    Text(yearlyMeta(yearly, total: total))
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundColor(Theme.textMuted)
                        .privacyRedacted()
                    ProgressBar(
                        progress: Double(model.yearPct ?? 0) / 100,
                        tint: (model.yearPct ?? 0) >= 100 ? Theme.danger : Theme.primary,
                        height: 10
                    )
                    miniMonthBars(yearly)
                }
            }
        }
    }

    private func yearlyMeta(_ yearly: BudgetYearly, total: Decimal) -> String {
        var text = "年预算 ¥" + Money.format(total) + " · 已用 ¥" + Money.format(yearly.spentYtd)
        if let pct = model.yearPct {
            text += "（\(String(pct))%）"
        }
        return text
    }

    /// 月度迷你柱（纯 SwiftUI，与 TrendChartView 共享圆角顶端与品牌绿渐变）
    private func miniMonthBars(_ yearly: BudgetYearly) -> some View {
        let values = (1...12).map { month -> Decimal in
            yearly.months.first(where: { LedgerDate.monthNumber(of: $0.month) == month })?.netExpense ?? 0
        }
        let peak = values.reduce(Decimal(0)) { Swift.max($0, $1) }
        return HStack(alignment: .bottom, spacing: 5) {
            ForEach(1...12, id: \.self) { month in
                let value = values[month - 1]
                let fraction = peak > 0 ? (value / peak).doubleValue : 0
                VStack(spacing: 4) {
                    Spacer(minLength: 0)
                    UnevenRoundedRectangle(
                        topLeadingRadius: 3,
                        bottomLeadingRadius: 0,
                        bottomTrailingRadius: 0,
                        topTrailingRadius: 3,
                        style: .continuous
                    )
                    .fill(value > 0
                          ? AnyShapeStyle(ChartStyle.primaryBarGradient(opacity: 0.88))
                          : AnyShapeStyle(Theme.subtleBackground))
                    .frame(height: max(CGFloat(fraction) * 42, 2))
                    Text("\(String(month))")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundColor(Theme.textMuted)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 60)
    }

    // MARK: - 两年对比

    @ViewBuilder
    private var comparePanel: some View {
        if !model.compareVisible.isEmpty {
            PanelCard(
                title: "\(String(model.trendYear)) 对比 \(String(model.trendYear - 1))",
                caption: "分类支出 · 资金流口径",
                action: compareDeltaChip
            ) {
                compareTable
            }
        }
    }

    @ViewBuilder
    private var compareDeltaChip: some View {
        if let pct = model.compareTotalPct {
            Text((pct > 0 ? "↑ +" : "↓ ") + String(pct) + "%")
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundColor(pct > 0 ? Theme.danger : Theme.income)
        }
    }

    private var compareTable: some View {
        VStack(alignment: .leading, spacing: 0) {
            if dynamicTypeSize.isAccessibilitySize {
                // 辅助功能字号：四列挤不下，逐行改纵向（分类名一行，两年金额 + 增减一行）
                ForEach(Array(model.compareVisible.enumerated()), id: \.element.id) { index, category in
                    compareRowStacked(category, index: index)
                }
            } else {
                HStack(spacing: 6) {
                    compareCell("分类", alignment: .leading, color: Theme.textMuted)
                    compareCell(String(model.trendYear - 1), alignment: .trailing, color: Theme.textMuted)
                    compareCell(String(model.trendYear), alignment: .trailing, color: Theme.textMuted)
                    compareCell("增减", alignment: .trailing, color: Theme.textMuted)
                        .frame(width: 64, alignment: .trailing)
                }
                .padding(.vertical, 7)
                ForEach(Array(model.compareVisible.enumerated()), id: \.element.id) { index, category in
                    compareRow(category, index: index)
                }
            }
        }
    }

    /// 常规字号：名称占余宽，两年金额 + 增减右对齐固定列
    private func compareRow(_ category: YearCompareCategory, index: Int) -> some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                Circle()
                    .fill(Theme.categoryColor(category.color))
                    .frame(width: 8, height: 8)
                Text(category.name)
                    .font(.caption)
                    .foregroundColor(Theme.textHeading)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            compareCell("¥" + Money.format(category.lastYear), alignment: .trailing,
                        color: Theme.textSecondary)
                .privacyRedacted()
            compareCell("¥" + Money.format(category.thisYear), alignment: .trailing,
                        color: Theme.textSecondary)
                .privacyRedacted()
            compareDeltaCell(category)
        }
        .padding(.vertical, 10)
        .overlay(alignment: .top) {
            // 行间细分隔线：只在非首行画，末行不再拖一条孤线
            if index > 0 {
                Rectangle()
                    .fill(Theme.borderLight)
                    .frame(height: 1)
            }
        }
    }

    /// 辅助功能字号：分类名独占一行，金额与增减另起一行，不再互相挤压
    private func compareRowStacked(_ category: YearCompareCategory, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle()
                    .fill(Theme.categoryColor(category.color))
                    .frame(width: 8, height: 8)
                Text(category.name)
                    .font(.caption)
                    .foregroundColor(Theme.textHeading)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            HStack(spacing: 12) {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(String(model.trendYear - 1))
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundColor(Theme.textMuted)
                    Text("¥" + Money.format(category.lastYear))
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundColor(Theme.textSecondary)
                        .privacyRedacted()
                }
                VStack(alignment: .trailing, spacing: 2) {
                    Text(String(model.trendYear))
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundColor(Theme.textMuted)
                    Text("¥" + Money.format(category.thisYear))
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundColor(Theme.textSecondary)
                        .privacyRedacted()
                }
                Spacer(minLength: 0)
                compareDeltaCell(category)
            }
        }
        .padding(.vertical, 10)
        .overlay(alignment: .top) {
            if index > 0 {
                Rectangle()
                    .fill(Theme.borderLight)
                    .frame(height: 1)
            }
        }
    }

    @ViewBuilder
    private func compareDeltaCell(_ category: YearCompareCategory) -> some View {
        if category.lastYear > 0 {
            let pct = Int(((category.thisYear - category.lastYear) / category.lastYear * 100)
                .rounded(toPlaces: 0).doubleValue)
            let sign = pct > 0 ? "+" : ""
            Text(sign + String(pct) + "%")
                .font(.caption)
                .monospacedDigit()
                .foregroundColor(pct > 0 ? Theme.danger : Theme.income)
                .frame(width: dynamicTypeSize.isAccessibilitySize ? nil : 64, alignment: .trailing)
                .privacyRedacted()
        } else {
            Text("新增")
                .font(.caption2)
                .foregroundColor(Theme.income)
                .frame(width: dynamicTypeSize.isAccessibilitySize ? nil : 64, alignment: .trailing)
        }
    }

    private func compareCell(_ text: String, alignment: Alignment,
                             color: Color) -> some View {
        Text(text)
            .font(.caption)
            .monospacedDigit()
            .foregroundColor(color)
            .lineLimit(1)
            .minimumScaleFactor(0.78)
            .frame(maxWidth: .infinity, alignment: alignment)
    }

    // MARK: - 热力图

    private var heatmapPanel: some View {
        PanelCard(title: "全年记账热力图",
                  caption: "按日支出深浅") {
            if model.heatGrid.isEmpty {
                Text("这一年还没有支出记录。")
                    .font(.subheadline)
                    .foregroundColor(Theme.textMuted)
            } else {
                HeatmapView(grid: model.heatGrid,
                            year: model.trendYear,
                            totalExpense: model.heatTotal)
            }
        }
    }

    // MARK: - 资金流向

    @ViewBuilder
    private var fundFlowPanel: some View {
        if let flow = model.flow, !flow.links.isEmpty {
            PanelCard(title: "资金流向",
                      caption: "收入分类 → 账户 → 支出分类 · 全年") {
                FundFlowView(flow: flow, year: model.trendYear)
            }
        }
    }

    // MARK: - 分类排行

    private var rankingPanel: some View {
        PanelCard(title: "钱花在哪里", caption: rankingCaption) {
            rankingContent
        }
    }

    private var rankingCaption: String? {
        guard let current = model.current else { return nil }
        let scopeText = model.consumptionCategories != nil
            ? "净支出（退款报销已抵）/ 占比"
            : "支出金额 / 占比"
        return "\(String(current.categories.count)) 个分类 · " + scopeText
    }

    @ViewBuilder
    private var rankingContent: some View {
        if model.pending {
            SkeletonListView(rows: 4)
        } else if let current = model.current, !current.categories.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(model.visibleCategories.enumerated()), id: \.element.id) { index, category in
                    rankingRow(index, category)
                }
                if model.rankedCategories.count > 5 {
                    toggleCategoriesButton
                }
            }
        } else {
            AsyncStateView(kind: .empty,
                           title: "这段日子还没有支出",
                           message: "记录一笔后，就能看见钱花在哪里。",
                           actionTitle: "记一笔",
                           action: { app.sheets.present(.editor(.newEntry)) })
        }
    }

    private func rankingRow(_ index: Int, _ category: CategoryTotal) -> some View {
        // 派生值各算一次，行内三处使用不再重复计算
        let figure = model.categoryFigure(category)
        let pct = model.categoryPct(category)
        let delta = model.trendDelta(categoryID: category.categoryId)
        let budgetPct = model.categoryBudgetPct(categoryID: category.categoryId)
        return Button {
            if let trend = model.trendByID[category.categoryId] {
                model.trendSelection = trend
            } else {
                // 没有全年走势矩阵时不再静默无效点击，给出提示反馈
                app.toast.show("该分类暂无走势明细")
            }
        } label: {
            HStack(alignment: .center, spacing: 12) {
                CategoryIconView(name: category.icon, color: category.color, size: 17)
                VStack(alignment: .leading, spacing: 7) {
                    // 第一行：序号 + 名称 …… 金额 | 占比。金额和占比是两列右对齐的固定位置，各行对齐
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(String(index + 1))
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(Theme.textMuted)
                        Text(category.name)
                            .font(.subheadline)
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 8)
                        MoneyText(figure, font: .subheadline.weight(.semibold))
                            .lineLimit(1)
                        Text(String(format: "%.1f", pct) + "%")
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(Theme.textMuted)
                            .frame(width: 46, alignment: .trailing)
                            .privacyRedacted()
                    }
                    // 第二行：占满整行的占比条
                    ProgressBar(
                        progress: pct / 100,
                        tint: Theme.categoryColor(category.color),
                        height: 6
                    )
                    // 第三行：环比 / 预算进度，有才出现
                    if delta != nil || budgetPct != nil {
                        HStack(spacing: 8) {
                            rankingDelta(delta)
                            rankingBudgetChip(budgetPct)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 12)
            .overlay(alignment: .top) {
                // 非首行加细分隔线，缩进与文字对齐
                if index > 0 {
                    Rectangle()
                        .fill(Theme.borderLight)
                        .frame(height: 1)
                        .padding(.leading, 29)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 环比小字：「较上月 +¥x / −¥x」（消费口径，1 月或无数据不显示）
    @ViewBuilder
    private func rankingDelta(_ delta: TrendDelta?) -> some View {
        if let delta {
            Text("较上月 " + (delta.up ? "+¥" : "−¥") + Money.format(Decimal(delta.delta).absolute))
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(delta.up ? Theme.danger : Theme.income)
                .lineLimit(1)
                .fixedSize()
                .privacyRedacted()
        }
    }

    /// 预算 chip「已用 n%」；≥100% 用危险色
    @ViewBuilder
    private func rankingBudgetChip(_ pct: Double?) -> some View {
        if let pct {
            let rounded = Int(pct.rounded())
            StatusChip(
                "已用 \(String(rounded))%",
                background: rounded >= 100 ? Theme.dangerBackground : Theme.subtleBackground,
                foreground: rounded >= 100 ? Theme.danger : Theme.textMuted
            )
            .privacyRedacted()
        }
    }

    private var toggleCategoriesButton: some View {
        Button {
            withAnimation(.snappy) {
                model.showAllCategories.toggle()
            }
        } label: {
            Text(model.showAllCategories
                    ? "收起分类"
                    : "查看全部 \(String(model.rankedCategories.count)) 个分类")
                .font(.footnote.weight(.medium))
                .foregroundColor(Theme.primary)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 6)
    }

    // MARK: - 成员面板

    private var memberPanel: some View {
        PanelCard(title: "谁付的钱", caption: "按收付款人统计") {
            memberPanelContent
        }
    }

    @ViewBuilder
    private var memberPanelContent: some View {
        if model.pending {
            SkeletonListView(rows: 2)
        } else if let current = model.current {
            VStack(alignment: .leading, spacing: 0) {
                if current.members.isEmpty {
                    Text("当前范围没有成员收支记录。")
                        .font(.subheadline)
                        .foregroundColor(Theme.textMuted)
                        .padding(.vertical, 16)
                } else {
                    ForEach(Array(current.members.enumerated()), id: \.element.id) { index, member in
                        memberRow(member, index: index)
                    }
                }
                beneficiarySection
            }
        }
    }

    private func memberRow(_ member: MemberTotal, index: Int) -> some View {
        HStack(alignment: .center, spacing: 12) {
            AvatarView(
                name: member.nickname,
                tone: app.session.memberIndex(id: member.memberId) == 0 ? .owner : .partner,
                size: 34
            )
            VStack(alignment: .leading, spacing: 3) {
                Text(member.nickname)
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(Theme.textHeading)
                    .lineLimit(1)
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text("收入")
                        .font(.caption)
                        .foregroundColor(Theme.textMuted)
                    MoneyText(member.income, font: .caption)
                        .foregroundColor(Theme.textMuted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text("支出")
                    .font(.caption)
                    .foregroundColor(Theme.textMuted)
                MoneyText(member.expense, font: .subheadline.weight(.semibold))
            }
        }
        .padding(.vertical, 13)
        .overlay(alignment: .top) {
            // 行间细分隔线：只在非首行画，末行不再拖一条孤线
            if index > 0 {
                Rectangle()
                    .fill(Theme.borderLight)
                    .frame(height: 1)
            }
        }
    }

    // MARK: - 钱为谁花

    @ViewBuilder
    private var beneficiarySection: some View {
        if !model.beneficiarySegmentList.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    // 成员行与「钱为谁花」之间拉开层级：小标题用次级标题字重
                    Text("钱为谁花")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(Theme.textHeading)
                    Text("点击查看明细")
                        .font(.caption2)
                        .foregroundColor(Theme.textMuted)
                    Spacer(minLength: 0)
                }
                .padding(.top, 16)
                BeneficiaryTrackView(segments: model.beneficiarySegmentList) { segment in
                    model.beneficiarySelection = segment
                }
                // minimum 148：390pt 宽的 iPhone 上图例稳定排成两列（168 会把第二列挤得只剩一条）
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 148), spacing: 6)], spacing: 6) {
                    // 图例按金额降序，先看到大头（数据到达时已排好，渲染不再排序）
                    ForEach(model.beneficiaryLegendList) { segment in
                        beneficiaryLegendItem(segment)
                    }
                }
            }
            .padding(.top, 4)
        }
    }

    private func beneficiaryLegendItem(_ segment: BeneficiarySegment) -> some View {
        Button {
            model.beneficiarySelection = segment
        } label: {
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(segment.tone.color)
                    .frame(width: 9, height: 9)
                Text(segment.label)
                    .font(.caption)
                    .foregroundColor(Theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 6)
                MoneyText(segment.amount, font: .caption.weight(.semibold))
                Text("\(String(Int(segment.pct.rounded())))%")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundColor(Theme.textMuted)
                    .frame(minWidth: 30, alignment: .trailing)
                    .privacyRedacted()
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundColor(Theme.textMuted)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 10)
            .frame(minHeight: 44)
            .background(
                RoundedRectangle(cornerRadius: Theme.chipRadius)
                    .fill(Theme.subtleBackground)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // 隐私模式只保留入口语义，金额 / 占比不进读屏
        .accessibilityLabel(legendA11yLabel(segment))
    }

    private func legendA11yLabel(_ segment: BeneficiarySegment) -> String {
        if app.settings.privacyOn {
            return "查看\(segment.label)支出明细"
        }
        return "查看\(segment.label)支出明细，¥\(Money.format(segment.amount))，占 \(String(Int(segment.pct.rounded())))%"
    }

    // MARK: - 其他

    private var scopeMemberID: Int? {
        if case let .member(id) = model.scope { return id }
        return nil
    }
}

// MARK: - 分段控件

/// 统计页分段（周期 / 维度 / 趋势视图）：inset 底 + 选中白底胶囊（同 Web statistics-seg）
@MainActor struct StatSegmentControl: View {
    let items: [String]
    /// true：每一段等分、撑满整行（维度卡）；false：按文字宽度排（趋势卡的「总量 / 结构」）
    var fillsWidth = false
    @Binding var selection: Int
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// 成员多（>3 段）或辅助功能字号时改横向滚动：等分挤压会把昵称截断到不可读
    private var usesScroll: Bool {
        fillsWidth && (items.count > 3 || dynamicTypeSize.isAccessibilitySize)
    }

    var body: some View {
        Group {
            if usesScroll {
                ScrollView(.horizontal, showsIndicators: false) {
                    row(fills: false)
                }
            } else {
                row(fills: fillsWidth)
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: Theme.chipRadius)
                .fill(Theme.insetBackground)
        )
    }

    private func row(fills: Bool) -> some View {
        HStack(spacing: 3) {
            ForEach(items.indices, id: \.self) { index in
                let isSelected = selection == index
                Button {
                    withAnimation(.snappy) {
                        selection = index
                    }
                } label: {
                    Text(items[index])
                        .font(.caption)
                        .fontWeight(isSelected ? .semibold : .regular)
                        .foregroundColor(isSelected ? Theme.textHeading : Theme.textMuted)
                        .lineLimit(1)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        // frame 在 background 之前：白底胶囊撑满整段，而不是只包住文字宽度；
                        // 阴影挂在胶囊上，未选中段不再各自付一次阴影合成
                        .frame(maxWidth: fills ? .infinity : nil, minHeight: 34)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(isSelected ? Theme.panel : Color.clear)
                                .shadow(color: Color.black.opacity(isSelected ? 0.06 : 0), radius: 2, x: 0, y: 1)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: - 钱为谁花占比条（Canvas 自绘 + 命中测试）

@MainActor struct BeneficiaryTrackView: View {
    let segments: [BeneficiarySegment]
    var onSelect: (BeneficiarySegment) -> Void

    /// 渲染时缓存的分段横向区间（命中测试用）
    private final class HitBox {
        var bounds: [(start: CGFloat, end: CGFloat, segment: BeneficiarySegment)] = []
    }

    @State private var hitBox = HitBox()

    var body: some View {
        Canvas { context, size in
            var bounds: [(start: CGFloat, end: CGFloat, segment: BeneficiarySegment)] = []
            let track = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: size.height / 2)
            context.clip(to: track)
            context.fill(track, with: .color(Theme.subtleBackground))
            let visible = segments.filter { $0.pct > 0 }
            let gap: CGFloat = visible.count > 1 ? 2 : 0
            let totalGap = gap * CGFloat(Swift.max(visible.count - 1, 0))
            let usableWidth = Swift.max(size.width - totalGap, 0)
            var x: CGFloat = 0
            for (index, segment) in visible.enumerated() {
                let width = usableWidth * CGFloat(segment.pct) / 100
                if width > 0 {
                    let rect = CGRect(x: x, y: 0, width: width, height: size.height)
                    context.fill(Path(rect), with: .color(segment.tone.color))
                }
                bounds.append((start: x, end: x + width, segment: segment))
                x += width
                if index < visible.count - 1 {
                    let separator = CGRect(x: x, y: 0, width: gap, height: size.height)
                    context.fill(Path(separator), with: .color(Theme.panel))
                    x += gap
                }
            }
            hitBox.bounds = bounds
        }
        .frame(height: 10)
        .frame(maxWidth: .infinity)
        // 上下各扩 17pt 命中余量：整条 44pt 可点（视觉仍是 10pt 细条）
        .padding(.vertical, 17)
        .contentShape(Rectangle())
        .gesture(
            SpatialTapGesture().onEnded { value in
                selectSegment(at: value.location.x)
            }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("钱为谁花占比条")
        .accessibilityHint("双击查看分段明细，也可以直接点下方图例")
    }

    /// 命中优先取覆盖 x 的分段；落在 2pt 分隔缝上时取最近分段，避免缝隙点击无响应
    private func selectSegment(at x: CGFloat) {
        if let hit = hitBox.bounds.first(where: { x >= $0.start && x <= $0.end }) {
            onSelect(hit.segment)
            return
        }
        guard let nearest = hitBox.bounds.min(by: { segmentDistance($0, x) < segmentDistance($1, x) })
        else { return }
        onSelect(nearest.segment)
    }

    private func segmentDistance(_ bound: (start: CGFloat, end: CGFloat, segment: BeneficiarySegment),
                                 _ x: CGFloat) -> CGFloat {
        if x < bound.start { return bound.start - x }
        if x > bound.end { return x - bound.end }
        return 0
    }
}
