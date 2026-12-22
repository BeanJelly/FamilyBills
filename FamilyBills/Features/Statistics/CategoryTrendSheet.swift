import SwiftUI
import Charts

// 任务 B4 · 分类走势抽屉（Apple 健康风卡片 + 统一 ChartStyle）：
// 顶部联动大字摘要 + 12 个月面积折线（含月均虚线、点按/划动标线与胶囊月份刻度）+ 三格统计卡 + 逐月明细卡。

/// 折线图数据点（month 为 1...12，预计算 doubleValue 避免拖动时重复桥接 NSDecimalNumber）
private struct TrendPoint: Identifiable {
    let month: Int
    let value: Decimal
    let amountDouble: Double

    var id: Int { month }
}

/// 抽屉静态派生摘要（trend 与 year 不可变，init 一次性算好，120Hz 图表划动零扫描零日历查找）
private struct CategoryTrendSummary {
    let points: [TrendPoint]
    let totalValue: Decimal
    let activeMonths: Int
    let averageValue: Decimal
    let peakValue: Decimal
    let extremes: (title: String, value: Decimal)?
    let yTicks: [Double]
    let activeCurrentMonth: Int

    init(trend: CategoryTrend, year: Int) {
        var builtPoints: [TrendPoint] = []
        builtPoints.reserveCapacity(trend.monthly.count)
        var sum = Decimal(0)
        var nonZero = 0
        var bestPeakIndex = 0
        var bestLowIndex = 0
        // 区间从首个数据点出发：严格为正的序列不再被 0 钉住下界，自适应缩放真正贴住数据
        //（全部为 0 / 空序列时保持 0，不塌缩）
        var low = trend.monthly.first?.doubleValue ?? 0.0
        var high = trend.monthly.first?.doubleValue ?? 0.0

        for (index, value) in trend.monthly.enumerated() {
            let dbl = value.doubleValue
            builtPoints.append(TrendPoint(month: index + 1, value: value, amountDouble: dbl))
            sum += value
            if value != 0 { nonZero += 1 }
            if value > (trend.monthly.indices.contains(bestPeakIndex) ? trend.monthly[bestPeakIndex] : 0) {
                bestPeakIndex = index
            }
            if value < (trend.monthly.indices.contains(bestLowIndex) ? trend.monthly[bestLowIndex] : 0) {
                bestLowIndex = index
            }
            low = Swift.min(low, dbl)
            high = Swift.max(high, dbl)
        }

        points = builtPoints
        totalValue = sum
        activeMonths = nonZero
        averageValue = nonZero > 0 ? sum / Decimal(nonZero) : 0
        let peakVal = trend.monthly.indices.contains(bestPeakIndex) ? trend.monthly[bestPeakIndex] : 0
        let lowVal = trend.monthly.indices.contains(bestLowIndex) ? trend.monthly[bestLowIndex] : 0
        peakValue = peakVal
        if peakVal > 0 {
            extremes = ("最高 " + String(bestPeakIndex + 1) + " 月", peakVal)
        } else if lowVal < 0 {
            extremes = ("最低 " + String(bestLowIndex + 1) + " 月", lowVal)
        } else {
            extremes = nil
        }
        // 自适应 Y 轴：贴着数据区间留白，有负净支出时下探到 0 以下
        yTicks = ChartStyle.amountTicks(min: low, max: high, baselineAtZero: false)
        activeCurrentMonth = year == LedgerDate.currentYear()
            ? LedgerDate.monthNumber(of: LedgerDate.currentMonth())
            : 0
    }
}

@MainActor struct CategoryTrendSheet: View {
    private static let xAxisMonths = Array(1...12).map { Double($0) }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(AppModel.self) private var app
    let trend: CategoryTrend
    let year: Int
    private let summary: CategoryTrendSummary

    @State private var detailExpanded = false
    @State private var selectedMonth: Double?
    @State private var pinnedMonth: Int?

    init(trend: CategoryTrend, year: Int) {
        self.trend = trend
        self.year = year
        self.summary = CategoryTrendSummary(trend: trend, year: year)
    }

    var body: some View {
        let active = activeMonth

        return NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.spacing) {
                    chartCard(
                        chartPoints: summary.points,
                        activeMonth: active,
                        averageValue: summary.averageValue,
                        yTicks: summary.yTicks
                    )
                    summaryCard(averageValue: summary.averageValue, extremes: summary.extremes)
                    monthlyDetailCard(summary.points, peak: summary.peakValue)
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
        let defaultMonth: Int? = summary.activeCurrentMonth > 0 ? summary.activeCurrentMonth : nil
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
            } else if point.value < 0 {
                // 负净支出 = 当月退款 / 报销反超支出，与「无支出」区分开
                subline = "本月退款/报销高于支出"
            } else {
                subline = "本月无该分类净支出"
            }
        } else {
            kicker = "\(String(year)) 年累计净支出"
            heroAmount = summary.totalValue
            subline = "有账 \(String(summary.activeMonths)) 个月 · 月均 " + Money.signed(averageValue)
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
                        Text(summary.activeCurrentMonth > 0 ? "回 \(String(summary.activeCurrentMonth)) 月" : "看全年")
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
        let yStep = ChartStyle.tickStep(yTicks)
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

            ForEach(chartPoints) { point in
                AreaMark(
                    x: .value("月", Double(point.month)),
                    y: .value("金额", point.amountDouble)
                )
                .interpolationMethod(.catmullRom)
                .foregroundStyle(ChartStyle.areaGradient(tint: accent))

                LineMark(
                    x: .value("月", Double(point.month)),
                    y: .value("金额", point.amountDouble)
                )
                .interpolationMethod(.catmullRom)
                .lineStyle(StrokeStyle(lineWidth: ChartStyle.lineWidth, lineCap: .round, lineJoin: .round))
                .foregroundStyle(accent)

                let isFocused = activeMonth == point.month
                PointMark(
                    x: .value("月", Double(point.month)),
                    y: .value("金额", point.amountDouble)
                )
                .foregroundStyle(isFocused ? accent : accent.opacity(0.85))
                .symbolSize(isFocused ? 64 : 24)
            }

            // 有账月均参考虚线放在曲线之后：实底 ChartReferenceTag 盖在曲线上方，
            // 注释标签不被曲线从中间穿过（与 TrendChartView 同序）
            ForEach(avgMarks, id: \.self) { avg in
                RuleMark(y: .value("月均", avg))
                    .foregroundStyle(Theme.textSecondary.opacity(0.6))
                    .lineStyle(ChartStyle.referenceLineStyle)
                    .annotation(position: .top, alignment: .trailing, spacing: 2) {
                        ChartReferenceTag(text: "月均 " + ChartStyle.compactAxisAmount(avg))
                    }
            }

            // X 轴月份标签：挂透明标线的底部注释上，按标线水平居中（原因见 ChartMonthLabel 的说明）
            ForEach(Self.xAxisMonths, id: \.self) { month in
                let index = Int(month)
                RuleMark(x: .value("月份标签", month))
                    .foregroundStyle(Color.clear)
                    .annotation(
                        position: .bottom,
                        alignment: .center,
                        spacing: ChartStyle.xLabelSpacing,
                        overflowResolution: .init(x: .disabled, y: .disabled)
                    ) {
                        ChartMonthLabel(month: index, isActive: activeMonth == index)
                    }
            }
        }
        .chartXScale(domain: 0.45...12.55)
        .chartYScale(domain: yLow...yHigh)
        // X 轴标签由 Chart 里透明标线的底部注释画（见上）：系统轴标签收掉，
        // 绘图区底部留出标签行的高度，注释正好落在这段留白里
        .chartXAxis(.hidden)
        .chartPlotStyle { plotArea in
            plotArea.padding(.bottom, ChartStyle.xLabelAreaHeight)
        }
        .chartYAxis {
            // 隐私模式下金额刻度打码且不进读屏
            AxisMarks(position: .leading, values: yTicks) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: ChartStyle.gridLineWidth))
                    .foregroundStyle(Theme.chartGrid)
                AxisValueLabel {
                    if let amount = value.as(Double.self) {
                        Text(ChartStyle.axisAmountLabel(amount, step: yStep))
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(Theme.textMuted)
                            .redacted(reason: privacyOn ? .placeholder : [])
                            .accessibilityHidden(privacyOn)
                    }
                }
            }
        }
        .chartXSelection(value: $selectedMonth)
        .chartLegend(.hidden)
        // 隐私模式下图表金额（刻度 / 月均注释）不进读屏
        .accessibilityHidden(privacyOn)
        // 最上面那个刻度紧贴标题小字，读起来像小字折了行（2026-12-21 看截图发现的）：和标题留出一段空隙
        .padding(.top, 10)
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
            ("全年累计", summary.totalValue),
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
        return summary.activeCurrentMonth > 0 ? summary.activeCurrentMonth : nil
    }

    private func clampMonth(_ value: Double) -> Int {
        min(max(Int(value.rounded()), 1), 12)
    }
}
