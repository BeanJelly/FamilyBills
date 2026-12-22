import SwiftUI
import Charts

// 任务 B4 · 趋势面板图表（Apple 健康风摘要卡）：
// 1. TrendChartView：总量（Swift Charts 品牌绿渐变支出柱 + 低饱和石板灰收入柱 + 月均虚线 + 顶部大字摘要）
// 2. StructureChartView：结构（纯 SwiftUI 2pt 表面缝隙堆叠柱 + 紧凑 Y 轴 + 顶部大字摘要 + 选中月明细）

/// 结构柱与明细行的单一数据点（序列 + 该月金额）
private struct SegmentValue: Identifiable {
    let series: StructureSeries
    let value: Decimal

    var id: String { series.id }
}

private struct TrendMonthsSummary {
    let totalIncome: Decimal
    let totalExpense: Decimal
    let averageExpense: Decimal
    let yTicks: [Double]

    init(months: [MonthTotal]) {
        var incomeSum = Decimal(0)
        var expenseSum = Decimal(0)
        var activeCount = 0
        var peak = 0.0
        for item in months {
            incomeSum += item.income
            expenseSum += item.expense
            if item.expense > 0 { activeCount += 1 }
            peak = Swift.max(peak, Swift.max(item.income.doubleValue, item.expense.doubleValue))
        }
        totalIncome = incomeSum
        totalExpense = expenseSum
        averageExpense = activeCount > 0 ? expenseSum / Decimal(activeCount) : 0
        yTicks = ChartStyle.amountTicks(min: 0, max: peak, baselineAtZero: true)
    }
}

/// 总量视图：全年 12 个月收支双柱（支出主系列品牌绿渐变，收入辅系列淡灰蓝）；
/// 顶部健康风大字摘要随点按/划动联动，无 0.45 压灰，含月均支出参考虚线。
@MainActor struct TrendChartView: View {
    private static let xAxisMonths = Array(1...12).map { Double($0) }

    let months: [MonthTotal]
    let year: Int
    /// 月模式下默认聚焦当前查看月（0 = 年模式总览）
    let highlightMonth: Int
    @Environment(AppModel.self) private var app

    /// 本地持有图表点按/拖动状态，避免 120Hz 划动传播到整页 StatisticsModel
    @State private var selectedMonth: Double?
    /// 抬手后保持上次点选的月份，方便从容读数；换年或换月时自动清除
    @State private var pinnedMonth: Int?

    var body: some View {
        let active = activeMonth
        let summary = TrendMonthsSummary(months: months)
        let privacyOn = app.settings.privacyOn
        return VStack(alignment: .leading, spacing: 10) {
            highlightHeader(activeMonth: active, summary: summary)
            legendRow(hasAverage: summary.averageExpense > 0)
            chart(activeMonth: active, averageExpense: summary.averageExpense,
                  yTicks: summary.yTicks, privacyOn: privacyOn)
        }
        .onChange(of: selectedMonth) { _, next in
            if let next {
                pinnedMonth = clampMonth(next)
            }
        }
        .onChange(of: highlightMonth) { _, _ in
            pinnedMonth = nil
            selectedMonth = nil
        }
        .onChange(of: year) { _, _ in
            pinnedMonth = nil
            selectedMonth = nil
        }
        .sensoryFeedback(.selection, trigger: active)
    }

    // MARK: - 顶部健康风大字摘要

    private func highlightHeader(activeMonth: Int?, summary: TrendMonthsSummary) -> some View {
        let kicker: String
        let heroExpense: Decimal
        let subIncome: Decimal
        let subBalance: Decimal
        let subPrefix: String

        if let month = activeMonth {
            let item = months.first(where: { $0.month == month })
            kicker = "\(String(month)) 月支出"
            heroExpense = item?.expense ?? 0
            subIncome = item?.income ?? 0
            subBalance = subIncome - heroExpense
            subPrefix = ""
        } else {
            kicker = "\(String(year)) 年月均支出"
            heroExpense = summary.averageExpense
            subIncome = summary.totalIncome
            subBalance = summary.totalIncome - summary.totalExpense
            subPrefix = "全年"
        }

        let defaultMonth: Int? = highlightMonth > 0 ? highlightMonth : nil
        let showReset = pinnedMonth != nil && pinnedMonth != defaultMonth
        let balanceSign = subBalance < 0 ? "−¥" : "+¥"

        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(kicker)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(Theme.textSecondary)
                Spacer(minLength: 8)
                if showReset {
                    Button {
                        withAnimation(.snappy) {
                            pinnedMonth = nil
                            selectedMonth = nil
                        }
                    } label: {
                        Text(highlightMonth > 0 ? "回 \(String(highlightMonth)) 月" : "看全年")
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
                    Text("单位：元")
                        .font(.caption2)
                        .foregroundColor(Theme.textMuted)
                }
            }

            Text("¥" + Money.format(heroExpense))
                .font(.title2.weight(.bold))
                .monospacedDigit()
                .foregroundColor(Theme.primary)
                .contentTransition(.numericText())
                .lineLimit(1)
                .minimumScaleFactor(0.78)
                .privacyRedacted()

            Text("\(subPrefix)收入 ¥" + Money.format(subIncome)
                 + " · 结余 " + balanceSign + Money.format(subBalance.absolute))
                .font(.caption)
                .monospacedDigit()
                .foregroundColor(Theme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .privacyRedacted()
        }
    }

    // MARK: - 极简图例

    private func legendRow(hasAverage: Bool) -> some View {
        HStack(alignment: .center, spacing: 12) {
            ChartLegendDot(color: Theme.primary, label: "支出")
            ChartLegendDot(color: Theme.chartSecondaryBar, label: "收入")
            if hasAverage {
                ChartLegendDashed(color: Theme.textSecondary, label: "月均支出")
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: - 双柱图（Chart 闭包内零 if / switch）

    private func chart(activeMonth: Int?, averageExpense: Decimal, yTicks: [Double], privacyOn: Bool) -> some View {
        let focusMarks: [Double] = activeMonth.map { [Double($0)] } ?? []
        let avgDouble = averageExpense.doubleValue
        let avgMarks: [Double] = avgDouble > 0 ? [avgDouble] : []
        let yMax = Swift.max(yTicks.last ?? 1, 1)
        let yStep = ChartStyle.tickStep(yTicks)

        return Chart {
            // 选中月份竖向轻细标线（画在柱子底层，不抢主体）
            ForEach(focusMarks, id: \.self) { selected in
                RuleMark(x: .value("选中", selected))
                    .foregroundStyle(Theme.chartSelectionLine)
                    .lineStyle(ChartStyle.selectionLineStyle)
            }

            ForEach(months, id: \.month) { item in
                let isFocused = activeMonth == nil || item.month == activeMonth
                let incomeColor = (activeMonth == item.month
                                   ? Theme.chartSecondaryBarSelected
                                   : Theme.chartSecondaryBar)
                    .opacity(isFocused ? 1 : 0.72)
                let expenseAlpha = isFocused ? 1.0 : 0.84

                BarMark(x: .value("月", Double(item.month) - 0.185),
                        y: .value("收入", item.income.doubleValue),
                        width: .fixed(7))
                    .foregroundStyle(incomeColor)
                    .cornerRadius(ChartStyle.barCornerRadius, style: .continuous)

                BarMark(x: .value("月", Double(item.month) + 0.185),
                        y: .value("支出", item.expense.doubleValue),
                        width: .fixed(7))
                    .foregroundStyle(ChartStyle.primaryBarGradient(opacity: expenseAlpha))
                    .cornerRadius(ChartStyle.barCornerRadius, style: .continuous)
            }

            // 月均支出参考虚线（右端附轻量注释，方便一眼对照各月高低）
            ForEach(avgMarks, id: \.self) { avg in
                RuleMark(y: .value("月均", avg))
                    .foregroundStyle(Theme.textSecondary.opacity(0.65))
                    .lineStyle(ChartStyle.referenceLineStyle)
                    .annotation(position: .top, alignment: .trailing, spacing: 2) {
                        ChartReferenceTag(text: "月均 " + ChartStyle.compactAxisAmount(avg))
                    }
            }

            // X 轴月份标签：挂透明标线的底部注释上，按标线水平居中，正好落在每组柱子下面
            //（原因见 ChartMonthLabel 的说明）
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
        .chartXScale(domain: 0.3...12.7)
        .chartYScale(domain: 0...yMax)
        // X 轴标签由 Chart 里透明标线的底部注释画（见上）：系统轴标签收掉，
        // 绘图区底部留出标签行的高度，注释正好落在这段留白里
        .chartXAxis(.hidden)
        .chartPlotStyle { plotArea in
            plotArea.padding(.bottom, ChartStyle.xLabelAreaHeight)
        }
        .chartYAxis {
            // 仅保留极浅横向细线 + 紧凑中文刻度，去掉竖向网格噪点；隐私模式下金额刻度打码且不进读屏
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
        // 最上面那个刻度紧贴标题小字，读起来像小字折了行：和标题留出一段空隙（同分类走势抽屉）
        .padding(.top, 10)
        .frame(height: 214)
        .frame(maxWidth: .infinity)
    }

    // MARK: - 派生数据

    private var activeMonth: Int? {
        if let selectedMonth {
            return clampMonth(selectedMonth)
        }
        if let pinnedMonth {
            return pinnedMonth
        }
        return highlightMonth > 0 ? highlightMonth : nil
    }

    private func clampMonth(_ value: Double) -> Int {
        min(max(Int(value.rounded()), 1), 12)
    }
}

/// 结构视图：TOP5 分类 + 「其他」按月堆叠（纯 SwiftUI，2pt 表面缝隙 + 紧凑 Y 轴 + 顶部健康风摘要）
@MainActor struct StructureChartView: View {
    let series: [StructureSeries]
    let year: Int
    /// 月模式下默认聚焦当前查看月（0 = 年模式总览）
    let highlightMonth: Int
    @Environment(AppModel.self) private var app

    @State private var selectedMonthNumber: Int?

    private let chartHeight: CGFloat = 186

    var body: some View {
        let focus = focusedMonth
        let ticks = yAxisTicks
        let ceiling = Swift.max(ticks.last ?? 0, 1)
        // 选中月的明细只过滤 + 排序一次，头部摘要与明细卡共用（原来各算一遍）
        let breakdown = focus.map { monthBreakdownValues($0) }
        return VStack(alignment: .leading, spacing: 10) {
            highlightHeader(focusMonth: focus, breakdown: breakdown)
            legend
            plotArea(focusMonth: focus, yTicks: ticks, ceiling: ceiling)
            if let focus, let breakdown {
                monthBreakdown(focus, values: breakdown)
            }
        }
        .onChange(of: highlightMonth) { _, _ in
            selectedMonthNumber = nil
        }
        .onChange(of: year) { _, _ in
            selectedMonthNumber = nil
        }
        .sensoryFeedback(.selection, trigger: selectedMonthNumber)
    }

    // MARK: - 顶部健康风摘要

    private func highlightHeader(focusMonth: Int?, breakdown: [SegmentValue]?) -> some View {
        let defaultMonth: Int? = highlightMonth > 0 ? highlightMonth : nil
        let showReset = selectedMonthNumber != nil && selectedMonthNumber != defaultMonth

        let kicker: String
        let headlineAmount: Decimal
        let subline: String

        if let month = focusMonth {
            let values = breakdown ?? []
            // 明细只有正数段（柱子同口径）：标题按「分类支出」口径播报，
            // 不再写「净支出」误导（退款反超的月份净额与画出来的柱子对不上）
            let sum = values.reduce(Decimal(0)) { $0 + $1.value }
            kicker = "\(String(month)) 月分类支出"
            headlineAmount = sum
            subline = topBreakdownText(values, total: sum)
        } else {
            // 全年小计同样只取正数月份（柱子画什么，合计就是什么），退款反超的月份不再把构成压小
            let totals = series.map { item -> (name: String, total: Decimal) in
                (item.name, item.monthly.reduce(Decimal(0)) { $0 + Swift.max($1, 0) })
            }.filter { $0.total > 0 }.sorted { $0.total > $1.total }
            let sum = totals.reduce(Decimal(0)) { $0 + $1.total }
            kicker = "\(String(year)) 年分类构成"
            headlineAmount = sum
            if let top = totals.first, sum > 0 {
                let pct = Int(((top.total / sum) * 100).rounded(toPlaces: 0).doubleValue)
                subline = "最大项：\(top.name)（占 \(String(pct))%）· 点按柱子查看单月明细"
            } else {
                subline = "点按柱子查看单月明细"
            }
        }

        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(kicker)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(Theme.textSecondary)
                Spacer(minLength: 8)
                if showReset {
                    Button {
                        withAnimation(.snappy) {
                            selectedMonthNumber = nil
                        }
                    } label: {
                        Text(highlightMonth > 0 ? "回 \(String(highlightMonth)) 月" : "看全年")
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
                    Text("TOP 5 + 其他")
                        .font(.caption2)
                        .foregroundColor(Theme.textMuted)
                }
            }

            Text("¥" + Money.format(headlineAmount))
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

    private func topBreakdownText(_ sorted: [SegmentValue], total: Decimal) -> String {
        guard let first = sorted.first, total > 0 else { return "本月无分类支出" }
        let firstPct = Int(((first.value / total) * 100).rounded(toPlaces: 0).doubleValue)
        var text = "最大项：\(first.series.name) ¥\(Money.format(first.value))（\(String(firstPct))%）"
        if sorted.count > 1 {
            let second = sorted[1]
            text += " · \(second.series.name) ¥\(Money.format(second.value))"
        }
        return text
    }

    // MARK: - 图例

    private var legend: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(series) { item in
                    ChartLegendDot(color: seriesColor(item), label: item.name)
                }
            }
        }
    }

    // MARK: - 堆叠柱主体（左 Y 轴 + 极浅横线 + 12 根柱 + 月份胶囊）

    private func plotArea(focusMonth: Int?, yTicks: [Double], ceiling: Double) -> some View {
        let privacyOn = app.settings.privacyOn
        let step = ChartStyle.tickStep(yTicks)
        return HStack(alignment: .top, spacing: 6) {
            // 左侧紧凑 Y 轴刻度（自顶向下排布）；刻度是纯金额，隐私模式下打码且不进读屏
            //（分类名在图例与明细卡，不受影响）；宽度放宽到 40 并允许缩字，四位数千位标签不再折行
            VStack(alignment: .trailing, spacing: 0) {
                ForEach(Array(yTicks.reversed().enumerated()), id: \.offset) { index, tick in
                    if index > 0 {
                        Spacer(minLength: 0)
                    }
                    Text(ChartStyle.axisAmountLabel(tick, step: step))
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundColor(Theme.textMuted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .redacted(reason: privacyOn ? .placeholder : [])
                        .accessibilityHidden(privacyOn)
                }
            }
            .frame(width: 40, height: chartHeight, alignment: .trailing)

            VStack(alignment: .leading, spacing: 6) {
                ZStack(alignment: .bottom) {
                    // 极浅横向网格线
                    VStack(spacing: 0) {
                        ForEach(yTicks.indices, id: \.self) { index in
                            if index > 0 {
                                Spacer(minLength: 0)
                            }
                            Rectangle()
                                .fill(Theme.chartGrid)
                                .frame(height: ChartStyle.gridLineWidth)
                        }
                    }
                    .frame(height: chartHeight)

                    // 12 根堆叠柱
                    HStack(alignment: .bottom, spacing: 5) {
                        ForEach(1...12, id: \.self) { month in
                            column(month, ceiling: ceiling, focusMonth: focusMonth)
                        }
                    }
                    .frame(height: chartHeight)
                }

                // 底部月份刻度（选中/聚焦月用高对比胶囊）
                HStack(spacing: 5) {
                    ForEach(1...12, id: \.self) { month in
                        monthTick(month, isFocused: focusMonth == month)
                            .frame(maxWidth: .infinity)
                    }
                }
                .frame(height: 18)
            }
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private func column(_ month: Int, ceiling: Double, focusMonth: Int?) -> some View {
        let values = segmentValues(month)
        let nonZero = values.filter { $0.value > 0 }
        // 合计 / 读屏播报 / 占位判断都按画出来的正数小计走，负数（退款反超）不混进来
        let total = nonZero.reduce(Decimal(0)) { $0 + $1.value }
        let isFocused = focusMonth == nil || focusMonth == month
        let gapTotal = CGFloat(Swift.max(nonZero.count - 1, 0)) * ChartStyle.stackedSegmentGap
        // 不再预留顶部 6pt：满格柱的顶端与最上面的横向网格线对齐
        let usableHeight = Swift.max(chartHeight - gapTotal, 10)
        // 各段比例之和可能超过 1（堆叠总和超过 Y 轴天花板，ceiling 只保证与均值等可比）：
        // 超出时按总和再归一化一次，柱子整体绝不溢出可用高度
        let rawFractionSum = ceiling > 0
            ? nonZero.reduce(0.0) { $0 + Swift.max($1.value.doubleValue, 0) / ceiling }
            : 0.0
        let rescale = rawFractionSum > 1 ? 1 / rawFractionSum : 1

        VStack(spacing: ChartStyle.stackedSegmentGap) {
            Spacer(minLength: 0)
            ForEach(Array(nonZero.enumerated()), id: \.element.id) { index, entry in
                let fraction = ceiling > 0
                    ? Swift.max(entry.value.doubleValue, 0) / ceiling * rescale
                    : 0
                let isTop = index == 0
                let isBottom = index == nonZero.count - 1
                let topRadius = isTop ? ChartStyle.stackedTopCornerRadius : ChartStyle.stackedSegmentCornerRadius
                let bottomRadius: CGFloat = isBottom ? 0 : ChartStyle.stackedSegmentCornerRadius
                UnevenRoundedRectangle(
                    topLeadingRadius: topRadius,
                    bottomLeadingRadius: bottomRadius,
                    bottomTrailingRadius: bottomRadius,
                    topTrailingRadius: topRadius,
                    style: .continuous
                )
                .fill(seriesColor(entry.series))
                .frame(height: max(CGFloat(fraction) * usableHeight, 2.5))
            }
            if nonZero.isEmpty {
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(Theme.subtleBackground)
                    .frame(height: 2)
            }
        }
        .opacity(isFocused ? 1 : 0.65)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.snappy) {
                if selectedMonthNumber == month {
                    selectedMonthNumber = nil
                } else {
                    selectedMonthNumber = month
                }
            }
        }
        .accessibilityLabel(monthColumnA11yLabel(month, total: total))
    }

    /// 隐私模式下读屏不播报合计金额
    private func monthColumnA11yLabel(_ month: Int, total: Decimal) -> String {
        if app.settings.privacyOn {
            return String(month) + "月"
        }
        return String(month) + "月，合计 ¥" + Money.format(total)
    }

    @ViewBuilder
    private func monthTick(_ month: Int, isFocused: Bool) -> some View {
        if isFocused {
            ChartMonthCapsule(month: month)
        } else {
            Text(String(month))
                .font(.caption2)
                .monospacedDigit()
                .foregroundColor(Theme.textMuted)
        }
    }

    // MARK: - 选中月明细卡

    @ViewBuilder
    private func monthBreakdown(_ month: Int, values: [SegmentValue]) -> some View {
        let total = values.reduce(Decimal(0)) { $0 + $1.value }
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("\(String(month)) 月分类明细")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(Theme.textHeading)
                Spacer(minLength: 8)
                Text("¥" + Money.format(total))
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundColor(Theme.textHeading)
                    .privacyRedacted()
            }
            .padding(.bottom, 8)

            ForEach(Array(values.enumerated()), id: \.element.id) { index, entry in
                let share = total > 0
                    ? Int(((entry.value / total) * 100).rounded(toPlaces: 0).doubleValue)
                    : 0
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Circle()
                        .fill(seriesColor(entry.series))
                        .frame(width: 7, height: 7)
                    Text(entry.series.name)
                        .font(.caption)
                        .foregroundColor(Theme.textSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text("¥" + Money.format(entry.value))
                        .font(.caption.weight(.medium))
                        .monospacedDigit()
                        .foregroundColor(Theme.text)
                        .privacyRedacted()
                    Text("\(String(share))%")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundColor(Theme.textMuted)
                        .frame(width: 32, alignment: .trailing)
                        .privacyRedacted()
                }
                .padding(.vertical, 6)
                .overlay(alignment: .top) {
                    if index > 0 {
                        Rectangle()
                            .fill(Theme.borderLight)
                            .frame(height: 1)
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.chipRadius, style: .continuous)
                .fill(Theme.insetBackground)
        )
        .padding(.top, 2)
    }

    // MARK: - 颜色与量程

    private var focusedMonth: Int? {
        if let selectedMonthNumber {
            return selectedMonthNumber
        }
        return highlightMonth > 0 ? highlightMonth : nil
    }

    private func segmentValues(_ month: Int) -> [SegmentValue] {
        series.compactMap { segment in
            guard month <= segment.monthly.count else { return nil }
            return SegmentValue(series: segment, value: segment.monthly[month - 1])
        }
    }

    /// 选中月明细：过滤 0 值并按金额降序（头部摘要与明细卡共用一次结果）
    private func monthBreakdownValues(_ month: Int) -> [SegmentValue] {
        segmentValues(month).filter { $0.value > 0 }.sorted { $0.value > $1.value }
    }

    private func seriesColor(_ segment: StructureSeries) -> Color {
        segment.color.map { Theme.categoryColor($0) } ?? Theme.textMuted
    }

    private var yAxisTicks: [Double] {
        // 峰值按「画出来的正数段」取：柱子是各系列正数段的堆叠，天花板应该是
        // 单月各系列正数段的总和——只取单段最大值会低估峰值（三段各 4000 的月份
        // 实际叠到 12000，Y 轴只给 4000 就截断了）；负数段不画，也不参与求和
        var peak = Decimal(0)
        for month in 1...12 {
            var total = Decimal(0)
            for segment in series where month <= segment.monthly.count {
                total += Swift.max(segment.monthly[month - 1], Decimal(0))
            }
            peak = Swift.max(peak, total)
        }
        return ChartStyle.amountTicks(min: 0, max: peak.doubleValue, baselineAtZero: true)
    }
}
