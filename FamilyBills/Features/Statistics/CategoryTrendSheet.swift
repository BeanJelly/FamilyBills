import SwiftUI
import Charts

// 任务 B4 · 分类走势抽屉（Apple 健康风卡片 + 统一 ChartStyle）：
// 顶部联动大字摘要 + 12 个月面积折线（含月均虚线、点按/划动标线与胶囊月份刻度）+ 三格统计卡 + 逐月明细卡。

/// 折线图数据点（month 为 1...12，与 TrendChartView 统一）
private struct TrendPoint: Identifiable {
    let month: Int
    let value: Decimal

    var id: Int { month }
}

@MainActor struct CategoryTrendSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(AppModel.self) private var app
    let trend: CategoryTrend
    let year: Int

    @State private var detailExpanded = false
    @State private var selectedMonth: Double?
    @State private var pinnedMonth: Int?

    var body: some View {
        let chartPoints = points
        let peak = peakValue
        let avg = averageValue
        let active = activeMonth
        let ticks = yAxisTicks(chartPoints)
        let extremes = peakCell

        return NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.spacing) {
                    chartCard(
                        chartPoints: chartPoints,
                        activeMonth: active,
                        averageValue: avg,
                        yTicks: ticks
                    )
                    summaryCard(averageValue: avg, extremes: extremes)
                    monthlyDetailCard(chartPoints, peak: peak)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .background(Theme.pageBackground)
            .navigationTitle("\(trend.name) · \(String(year)) 年")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .medium))
                    }
                    .accessibilityLabel("关闭分类走势")
                }
            }
        }
        .onChange(of: selectedMonth) { _, next in
            if let next {
                pinnedMonth = clampMonth(next)
            }
        }
        .sensoryFeedback(.selection, trigger: active)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    // MARK: - 主趋势卡

    private func chartCard(
        chartPoints: [TrendPoint],
        activeMonth: Int?,
        averageValue: Decimal,
        yTicks: [Double]
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            highlightHeader(
                chartPoints: chartPoints,
                activeMonth: activeMonth,
                averageValue: averageValue
            )
            lineChart(
                chartPoints,
                activeMonth: activeMonth,
                averageValue: averageValue,
                yTicks: yTicks
            )
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }

    private func highlightHeader(
        chartPoints: [TrendPoint],
        activeMonth: Int?,
        averageValue: Decimal
    ) -> some View {
        let defaultMonth: Int? = activeCurrentMonth > 0 ? activeCurrentMonth : nil
        let showReset = pinnedMonth != nil && pinnedMonth != defaultMonth
        let accent = Theme.categoryColor(trend.color)

        let kicker: String
        let heroAmount: Decimal
        let subline: String

        if let month = activeMonth,
           let point = chartPoints.first(where: { $0.month == month }) {
            kicker = "\(String(month)) 月净支出"
            heroAmount = point.value
            if averageValue > 0 && point.value > 0 {
                let diff = point.value - averageValue
                let pct = Int(((diff / averageValue) * 100).rounded(toPlaces: 0).doubleValue)
                if pct == 0 {
                    subline = "与有账月均持平（" + Money.signed(averageValue) + "）"
                } else {
                    let sign = pct > 0 ? "高" : "低"
                    subline = "较有账月均\(sign) \(String(abs(pct)))% · 均 " + Money.signed(averageValue)
                }
            } else {
                subline = point.value > 0 ? "划动图表切换月份" : "本月无该分类净支出"
            }
        } else {
            kicker = "\(String(year)) 年累计净支出"
            heroAmount = totalValue
            subline = "有账 \(String(activeMonths)) 个月 · 月均 " + Money.signed(averageValue)
        }

        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(accent)
                        .frame(width: 8, height: 8)
                    Text(kicker)
                        .font(.caption.weight(.semibold))
                        .foregroundColor(Theme.textSecondary)
                }
                Spacer(minLength: 8)
                if showReset {
                    Button {
                        withAnimation(.snappy) {
                            pinnedMonth = nil
                            selectedMonth = nil
                        }
                    } label: {
                        Text(activeCurrentMonth > 0 ? "回 \(String(activeCurrentMonth)) 月" : "看全年")
                            .font(.caption2.weight(.medium))
                            .foregroundColor(Theme.primary)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    // 命中面扩到 44pt，负内边距收回视觉空隙，卡片高度不变
                    .padding(.vertical, -14)
                    .padding(.horizontal, -8)
                } else {
                    Text("净支出 · 消费口径")
                        .font(.caption2)
                        .foregroundColor(Theme.textMuted)
                }
            }

            Text(Money.signed(heroAmount))
                .font(.title2.weight(.bold))
                .monospacedDigit()
                .foregroundColor(Theme.textHeading)
                .contentTransition(.numericText())
                .lineLimit(1)
                .minimumScaleFactor(0.78)
                .privacyRedacted()

            Text(subline)
                .font(.caption)
                .monospacedDigit()
                .foregroundColor(Theme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .privacyRedacted()
        }
    }

    // MARK: - 折线图（Chart 闭包内零 if / switch）

    private func lineChart(
        _ chartPoints: [TrendPoint],
        activeMonth: Int?,
        averageValue: Decimal,
        yTicks: [Double]
    ) -> some View {
        let privacyOn = app.settings.privacyOn
        let accent = Theme.categoryColor(trend.color)
        let focusMarks: [Double] = activeMonth.map { [Double($0)] } ?? []
        let avgDouble = averageValue.doubleValue
        let avgMarks: [Double] = avgDouble > 0 ? [avgDouble] : []
        // 数据含负净支出时 Y 轴下探到 0 以下（刻度已含负数段）
        let yLow = yTicks.first ?? 0
        let yHigh = Swift.max(yTicks.last ?? 1, yLow + 1)
        let zeroMarks: [Double] = yLow < 0 ? [0] : []

        return Chart {
            // 选中月份竖向轻细标线
            ForEach(focusMarks, id: \.self) { selected in
                RuleMark(x: .value("选中", selected))
                    .foregroundStyle(Theme.chartSelectionLine)
                    .lineStyle(ChartStyle.selectionLineStyle)
            }

            // 负值区间的零基线
            ForEach(zeroMarks, id: \.self) { zero in
                RuleMark(y: .value("零", zero))
                    .foregroundStyle(Theme.chartGrid)
                    .lineStyle(ChartStyle.referenceLineStyle)
            }

            // 有账月均参考虚线
            ForEach(avgMarks, id: \.self) { avg in
                RuleMark(y: .value("月均", avg))
                    .foregroundStyle(Theme.textSecondary.opacity(0.6))
                    .lineStyle(ChartStyle.referenceLineStyle)
                    .annotation(position: .top, alignment: .trailing, spacing: 2) {
                        ChartReferenceTag(text: "月均 " + ChartStyle.compactAxisAmount(avg))
                    }
            }

            ForEach(chartPoints) { point in
                AreaMark(
                    x: .value("月", Double(point.month)),
                    y: .value("金额", point.value.doubleValue)
                )
                .interpolationMethod(.catmullRom)
                .foregroundStyle(ChartStyle.areaGradient(tint: accent))

                LineMark(
                    x: .value("月", Double(point.month)),
                    y: .value("金额", point.value.doubleValue)
                )
                .interpolationMethod(.catmullRom)
                .lineStyle(StrokeStyle(lineWidth: ChartStyle.lineWidth, lineCap: .round, lineJoin: .round))
                .foregroundStyle(accent)

                let isFocused = activeMonth == point.month
                PointMark(
                    x: .value("月", Double(point.month)),
                    y: .value("金额", point.value.doubleValue)
                )
                .foregroundStyle(isFocused ? accent : accent.opacity(0.85))
                .symbolSize(isFocused ? 64 : 24)
            }
        }
        .chartXScale(domain: 0.45...12.55)
        .chartYScale(domain: yLow...yHigh)
        .chartXAxis {
            AxisMarks(values: Array(1...12).map { Double($0) }) { value in
                AxisValueLabel {
                    if let raw = value.as(Double.self) {
                        let month = Int(raw)
                        if activeMonth == month {
                            ChartMonthCapsule(month: month)
                        } else {
                            Text(String(month))
                                .font(.caption2)
                                .monospacedDigit()
                                .foregroundStyle(Theme.textMuted)
                        }
                    }
                }
            }
        }
        .chartYAxis {
            // 隐私模式下金额刻度打码
            AxisMarks(position: .leading, values: yTicks) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: ChartStyle.gridLineWidth))
                    .foregroundStyle(Theme.chartGrid)
                AxisValueLabel {
                    if let amount = value.as(Double.self) {
                        Text(ChartStyle.compactAxisAmount(amount))
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(Theme.textMuted)
                            .redacted(reason: privacyOn ? .placeholder : [])
                    }
                }
            }
        }
        .chartXSelection(value: $selectedMonth)
        .chartLegend(.hidden)
        .frame(height: 196)
        .frame(maxWidth: .infinity)
    }

    // MARK: - 三格摘要卡

    @ViewBuilder
    private func summaryCard(averageValue: Decimal,
                             extremes: (title: String, value: Decimal)?) -> some View {
        let cells = summaryCells(averageValue: averageValue, extremes: extremes)
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                // 辅助功能字号纵向堆叠，三格不再互相挤压
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(cells.enumerated()), id: \.offset) { _, cell in
                        summaryCell(title: cell.title, value: cell.value)
                    }
                }
            } else {
                HStack(alignment: .center, spacing: 0) {
                    ForEach(Array(cells.enumerated()), id: \.offset) { index, cell in
                        if index > 0 {
                            summaryDivider
                        }
                        summaryCell(title: cell.title, value: cell.value)
                    }
                }
            }
        }
        .padding(.vertical, 14)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
        .cardSurface()
    }

    private func summaryCells(averageValue: Decimal,
                              extremes: (title: String, value: Decimal)?) -> [(title: String, value: Decimal)] {
        var cells: [(title: String, value: Decimal)] = [
            ("全年累计", totalValue),
            ("有账月均", averageValue),
        ]
        if let extremes {
            cells.append(extremes)
        }
        return cells
    }

    private var summaryDivider: some View {
        Rectangle()
            .fill(Theme.borderLight)
            .frame(width: 1, height: 28)
            .padding(.horizontal, 8)
    }

    private func summaryCell(title: String, value: Decimal) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption2)
                .foregroundColor(Theme.textMuted)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(Money.signed(value))
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundColor(Theme.text)
                .privacyRedacted()
                .lineLimit(1)
                .minimumScaleFactor(0.72)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 逐月明细卡

    private func monthlyDetailCard(_ chartPoints: [TrendPoint], peak: Decimal) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            DisclosureGroup(isExpanded: $detailExpanded) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(chartPoints.enumerated()), id: \.element.id) { index, point in
                        row(point, peak: peak, index: index)
                    }
                }
                .padding(.top, 8)
                Text("净支出按消费口径：退款、报销已抵扣，与分类预算同口径。")
                    .font(.caption2)
                    .foregroundColor(Theme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
            } label: {
                Text("逐月明细")
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(Theme.textHeading)
            }
            .font(.subheadline)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }

    private func row(_ point: TrendPoint, peak: Decimal, index: Int) -> some View {
        // 负净支出（退款反超）不画负长度进度条，数值列直接展示负数
        let fraction = peak > 0 ? Swift.max((point.value / peak).doubleValue, 0) : 0
        return HStack(alignment: .center, spacing: 12) {
            Text("\(String(point.month)) 月")
                .font(.caption)
                .monospacedDigit()
                .foregroundColor(Theme.textSecondary)
                .frame(width: 38, alignment: .leading)
            ProgressBar(progress: fraction, tint: Theme.categoryColor(trend.color), height: 6)
            Spacer(minLength: 8)
            Text(point.value != 0 ? Money.signed(point.value) : "—")
                .font(.caption)
                .monospacedDigit()
                .foregroundColor(point.value != 0 ? Theme.text : Theme.textMuted)
                .privacyRedacted()
        }
        .padding(.vertical, 8)
        .overlay(alignment: .top) {
            if index > 0 {
                Rectangle()
                    .fill(Theme.borderLight)
                    .frame(height: 1)
            }
        }
    }

    // MARK: - 数据

    private var activeMonth: Int? {
        if let selectedMonth {
            return clampMonth(selectedMonth)
        }
        if let pinnedMonth {
            return pinnedMonth
        }
        return activeCurrentMonth > 0 ? activeCurrentMonth : nil
    }

    private func clampMonth(_ value: Double) -> Int {
        min(max(Int(value.rounded()), 1), 12)
    }

    private var points: [TrendPoint] {
        trend.monthly.enumerated().map { index, value in
            TrendPoint(month: index + 1, value: value)
        }
    }

    private var totalValue: Decimal {
        trend.monthly.reduce(Decimal(0)) { $0 + $1 }
    }

    /// 有账月：净支出非 0 即算（净负的月份也是「有账」）
    private var activeMonths: Int {
        trend.monthly.filter { $0 != 0 }.count
    }

    private var averageValue: Decimal {
        activeMonths > 0 ? totalValue / Decimal(activeMonths) : 0
    }

    private var peakIndex: Int {
        var best = 0
        for (index, value) in trend.monthly.enumerated() {
            if value > (trend.monthly.indices.contains(best) ? trend.monthly[best] : 0) {
                best = index
            }
        }
        return best
    }

    private var peakMonth: Int { peakIndex + 1 }

    private var peakValue: Decimal {
        trend.monthly.indices.contains(peakIndex) ? trend.monthly[peakIndex] : 0
    }

    private var lowIndex: Int {
        var best = 0
        for (index, value) in trend.monthly.enumerated() {
            if value < (trend.monthly.indices.contains(best) ? trend.monthly[best] : 0) {
                best = index
            }
        }
        return best
    }

    private var lowMonth: Int { lowIndex + 1 }

    private var lowValue: Decimal {
        trend.monthly.indices.contains(lowIndex) ? trend.monthly[lowIndex] : 0
    }

    /// 第三格：有正峰显示「最高 N 月」；无正峰但有净负月显示「最低 N 月」；全 0 不再展示「最高 1 月 ¥0.00」
    private var peakCell: (title: String, value: Decimal)? {
        if peakValue > 0 {
            return ("最高 " + String(peakMonth) + " 月", peakValue)
        }
        if lowValue < 0 {
            return ("最低 " + String(lowMonth) + " 月", lowValue)
        }
        return nil
    }

    private var currentMonthNumber: Int {
        LedgerDate.monthNumber(of: LedgerDate.currentMonth())
    }

    /// 当前查看年就是今年时默认聚焦「本月」（0 = 无当前月）
    private var activeCurrentMonth: Int {
        year == LedgerDate.currentYear() ? currentMonthNumber : 0
    }

    /// Y 轴刻度：正负区间都取整留白（含负净支出时下探到 0 以下）
    private func yAxisTicks(_ chartPoints: [TrendPoint]) -> [Double] {
        var low = 0.0
        var high = 0.0
        for point in chartPoints {
            low = Swift.min(low, point.value.doubleValue)
            high = Swift.max(high, point.value.doubleValue)
        }
        let hasNegative = low < -0.005
        return ChartStyle.niceRangeTicks(min: low, max: high, maxIntervals: 2, floorAtZero: !hasNegative)
    }
}
