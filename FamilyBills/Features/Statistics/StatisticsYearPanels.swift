import SwiftUI

// StatisticsView 趋势与年模式附加面板（收支趋势 / 年预算进度 / 两年对比 / 热力图 / 资金流向）

/// 收支趋势面板（月 / 年模式共用：总量双柱 / 分类结构堆叠 + 月度数据明细表）
@MainActor struct StatisticsTrendPanel: View {
    @Environment(AppModel.self) private var app
    let model: StatisticsModel

    var body: some View {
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
                               highlightMonth: highlightMonthNumber)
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
}

/// 年预算进度面板（年模式）
@MainActor struct StatisticsYearlyBudgetPanel: View {
    @Environment(AppModel.self) private var app
    let model: StatisticsModel
    let yearly: BudgetYearly
    let total: Decimal

    var body: some View {
        PanelCard(title: "\(String(model.trendYear)) 年预算进度",
                  caption: "年初至今净支出 · 消费口径") {
            VStack(alignment: .leading, spacing: 10) {
                Text(yearlyMeta)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundColor(Theme.textMuted)
                    .privacyRedacted()
                // 隐私模式下进度比例与超支预警色都算敏感信息：条画成中性无进度，VoiceOver 一并跳过（同 BudgetBar）
                let privacyOn = app.settings.privacyOn
                let pct = model.yearPct ?? 0
                ProgressBar(
                    progress: privacyOn ? 0 : Double(pct) / 100,
                    tint: privacyOn ? Theme.textMuted : (pct >= 100 ? Theme.danger : Theme.primary),
                    height: 10
                )
                .accessibilityHidden(privacyOn)
                miniMonthBars
            }
        }
    }

    private var yearlyMeta: String {
        var text = "年预算 ¥" + Money.format(total) + " · 已用 ¥" + Money.format(yearly.spentYtd)
        if let pct = model.yearPct {
            text += "（\(String(pct))%）"
        }
        return text
    }

    /// 月度迷你柱（纯 SwiftUI，与 TrendChartView 共享圆角顶端与品牌绿渐变）
    private var miniMonthBars: some View {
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
}

/// 两年分类支出对比面板（年模式）
@MainActor struct StatisticsComparePanel: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let model: StatisticsModel

    var body: some View {
        PanelCard(
            title: "\(String(model.trendYear)) 对比 \(String(model.trendYear - 1))",
            caption: "分类支出 · 资金流口径",
            action: compareDeltaChip
        ) {
            if !model.compareVisible.isEmpty {
                compareTable
            } else if model.isLoadingExtras {
                SkeletonListView(rows: 3)
            } else if !model.compareError.isEmpty {
                AsyncStateView(kind: .error, title: "两年对比暂时没加载出来", message: model.compareError,
                               actionTitle: "重新加载",
                               action: { Task { await model.retryYearExtras(app) } })
            } else {
                Text("这两年还没有可比的分类支出。")
                    .font(.subheadline)
                    .foregroundColor(Theme.textMuted)
            }
        }
    }

    @ViewBuilder
    private var compareDeltaChip: some View {
        if let pct = model.compareTotalPct {
            // 舍入后 0% 按持平显示：红色「↑ 0%」/ 绿色「↓ 0%」都自相矛盾
            if pct == 0 {
                Text("持平")
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundColor(Theme.textMuted)
            } else {
                // 箭头已表达方向，百分比取绝对值：不再出现「↓ -15%」的双重负号；涨幅占比也是敏感信息
                Text((pct > 0 ? "↑ +" : "↓ ") + String(abs(pct)) + "%")
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundColor(pct > 0 ? Theme.danger : Theme.income)
                    .privacyRedacted()
            }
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
            let pct = safePctInt((category.thisYear - category.lastYear) / category.lastYear * 100)
            if pct == 0 {
                // 舍入后 0%：显示「持平」，不渲染「↑ 0%」这种自相矛盾的涨跌
                Text("持平")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundColor(Theme.textMuted)
                    .frame(width: dynamicTypeSize.isAccessibilitySize ? nil : 64, alignment: .trailing)
                    .privacyRedacted()
            } else {
                let sign = pct > 0 ? "+" : ""
                Text(sign + String(pct) + "%")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundColor(pct > 0 ? Theme.danger : Theme.income)
                    .frame(width: dynamicTypeSize.isAccessibilitySize ? nil : 64, alignment: .trailing)
                    .privacyRedacted()
            }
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

    /// Decimal 占比 → Int 安全取整：NaN / 无穷 / 越界按 0 处理（Int(Double) 遇 NaN 直接崩溃）
    private func safePctInt(_ value: Decimal) -> Int {
        let double = value.doubleValue
        guard double.isFinite, double.magnitude <= 2_000_000_000 else { return 0 }
        return Int(double.rounded())
    }
}

/// 全年记账热力图面板（年模式）
@MainActor struct StatisticsHeatmapPanel: View {
    @Environment(AppModel.self) private var app
    let model: StatisticsModel

    var body: some View {
        PanelCard(title: "全年记账热力图",
                  caption: "按日支出深浅") {
            if !model.heatGrid.isEmpty {
                HeatmapView(grid: model.heatGrid,
                            year: model.trendYear,
                            totalExpense: model.heatTotal)
            } else if model.isLoadingVisuals {
                // 在途显示骨架：不再闪「这一年还没有支出记录」的假空态
                SkeletonListView(rows: 3)
            } else if !model.heatError.isEmpty {
                AsyncStateView(kind: .error, title: "热力图暂时没加载出来", message: model.heatError,
                               actionTitle: "重新加载",
                               action: { Task { await model.retryVisuals(app) } })
            } else {
                Text("这一年还没有支出记录。")
                    .font(.subheadline)
                    .foregroundColor(Theme.textMuted)
            }
        }
    }
}

/// 资金流向面板（年模式）：自行按模型状态选择内容，加载 / 失败不再静默消失
@MainActor struct StatisticsFundFlowPanel: View {
    @Environment(AppModel.self) private var app
    let model: StatisticsModel

    var body: some View {
        PanelCard(title: "资金流向",
                  caption: "收入分类 → 账户 → 支出分类 · 全年") {
            if let flow = model.flow, !flow.links.isEmpty {
                FundFlowView(flow: flow, year: model.trendYear)
            } else if model.isLoadingVisuals {
                SkeletonListView(rows: 3)
            } else if !model.flowError.isEmpty {
                AsyncStateView(kind: .error, title: "资金流向暂时没加载出来", message: model.flowError,
                               actionTitle: "重新加载",
                               action: { Task { await model.retryVisuals(app) } })
            } else {
                Text("这一年还没有收支流水。")
                    .font(.subheadline)
                    .foregroundColor(Theme.textMuted)
            }
        }
    }
}
