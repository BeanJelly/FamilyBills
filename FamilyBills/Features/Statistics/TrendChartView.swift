import SwiftUI
import Charts

// 任务 B4 · 趋势面板图表：总量（Swift Charts 配方 (a)：分组双柱 + RuleMark 选中线）
// 与结构（纯 SwiftUI 堆叠柱：TOP5 分类 + 「其他」，点某月显示各分类金额与合计）。

/// 结构柱与明细行的单一数据点（序列 + 该月金额）
private struct SegmentValue: Identifiable {
    let series: StructureSeries
    let value: Decimal

    var id: String { series.id }
}

/// 总量视图：全年 12 个月收支双柱，选中月高亮；图上方图例、图下方选中月摘要卡
@MainActor struct TrendChartView: View {
    let months: [MonthTotal]
    /// 月模式下高亮当前查看月（0 = 不高亮）
    let highlightMonth: Int
    @Binding var selectedMonth: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            legendRow
            chart
            summaryLine
        }
        .sensoryFeedback(.selection, trigger: selectedMonth)
    }

    // MARK: - 图例（自定义：Charts 默认图例没有收支双色的可读性）

    private var legendRow: some View {
        HStack(alignment: .center, spacing: 12) {
            HStack(spacing: 4) {
                Circle()
                    .fill(Theme.income)
                    .frame(width: 8, height: 8)
                Text("收入")
                    .font(.caption2)
                    .foregroundColor(Theme.textSecondary)
            }
            HStack(spacing: 4) {
                Circle()
                    .fill(Theme.primary)
                    .frame(width: 8, height: 8)
                Text("支出")
                    .font(.caption2)
                    .foregroundColor(Theme.textSecondary)
            }
            Spacer(minLength: 8)
            Text("点按柱子查看月明细")
                .font(.caption2)
                .foregroundColor(Theme.textMuted)
        }
    }

    // MARK: - 双柱图

    private var chart: some View {
        Chart {
            ForEach(months, id: \.month) { item in
                // x 用月序号 ±0.16 的数值 + 固定柱宽 7 实现并排双柱
                // （ClosedRange 不符合 Plottable，不能直接当 x 的值；12 个月每月约 23pt，柱 7pt 才不相压）
                BarMark(x: .value("月", Double(item.month) - 0.16),
                        y: .value("收入", item.income.doubleValue),
                        width: .fixed(7))
                    .foregroundStyle(barColor(item.month, base: Theme.income))
                    .cornerRadius(2.5, style: .continuous)
                BarMark(x: .value("月", Double(item.month) + 0.16),
                        y: .value("支出", item.expense.doubleValue),
                        width: .fixed(7))
                    .foregroundStyle(barColor(item.month, base: Theme.primary))
                    .cornerRadius(2.5, style: .continuous)
            }
            // 选中线用 ForEach 而不用 if：Chart 内容里的条件语句在部署目标低于 iOS 27 时有运行时崩溃风险
            // （iOS 27 Release Notes「Swift Charts」）；数组为空时什么都不画。
            ForEach(selectedMonth.map { [$0] } ?? [], id: \.self) { selected in
                RuleMark(x: .value("选中", selected))
                    .foregroundStyle(Theme.textSecondary)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4]))
            }
        }
        // 左右各留 0.4 个月宽的呼吸边距：1 月与 12 月的柱子不再贴边
        .chartXScale(domain: 0.4...12.6)
        .chartXAxis {
            // 首尾刻度齐全：1 月到 12 月，共 6 个刻度不重叠
            AxisMarks(values: [1, 3, 5, 7, 9, 12].map { Double($0) }) { value in
                AxisGridLine().foregroundStyle(Theme.borderLight)
                AxisValueLabel {
                    if let m = value.as(Double.self) {
                        Text("\(String(Int(m)))月")
                            .font(.caption2)
                            .foregroundStyle(Theme.textMuted)
                    }
                }
            }
        }
        .chartYAxis {
            // 数值标在左边；放右边会压到最右一根柱子
            AxisMarks(position: .leading) {
                AxisGridLine().foregroundStyle(Theme.borderLight)
                AxisValueLabel()
                    .font(.caption2)
                    .foregroundStyle(Theme.textMuted)
            }
        }
        .chartXSelection(value: $selectedMonth)
        .chartLegend(.hidden)
        .frame(height: 230)
        .frame(maxWidth: .infinity)
    }

    /// 高亮月保持原色（100% 饱和），其余月降透明度；收支双色对比始终保留
    private func barColor(_ month: Int, base: Color) -> Color {
        if highlightMonth <= 0 {
            return base
        }
        return month == highlightMonth ? base : base.opacity(0.45)
    }

    // MARK: - 选中月摘要卡（月份胶囊 + 支出 / 收入 / 结余 三等分）

    private var summaryLine: some View {
        // 选中值四舍五入再夹到 1…12：点在双柱中缝（x = 月序号）左侧时不能截断成上一个月
        let raw = selectedMonth ?? (highlightMonth > 0 ? Double(highlightMonth) : 1)
        let month = min(max(Int(raw.rounded()), 1), 12)
        let item = months.first(where: { $0.month == month })
        let income = item?.income ?? 0
        let expense = item?.expense ?? 0
        let balance = income - expense
        return HStack(alignment: .center, spacing: 10) {
            Text(String(month) + "月")
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundColor(Theme.primary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Capsule().fill(Theme.primarySoft))
            HStack(alignment: .center, spacing: 0) {
                summaryCell("支出", "¥" + Money.format(expense), color: Theme.textHeading)
                summaryCell("收入", "¥" + Money.format(income), color: Theme.income)
                summaryCell(
                    "结余",
                    (balance < 0 ? "−¥" : "+¥") + Money.format(balance.absolute),
                    color: balance < 0 ? Theme.danger : Theme.income
                )
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.chipRadius)
                .fill(Theme.insetBackground)
        )
    }

    private func summaryCell(_ title: String, _ value: String, color: Color) -> some View {
        VStack(alignment: .center, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundColor(Theme.textMuted)
            Text(value)
                .privacyRedacted()
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundColor(color)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
    }
}

/// 结构视图：TOP5 分类 + 「其他」按月堆叠（纯 SwiftUI，颜色 = 分类色，其他 = textMuted）
@MainActor struct StructureChartView: View {
    let series: [StructureSeries]
    /// 月模式下高亮当前查看月（0 = 不高亮）
    let highlightMonth: Int

    @State private var selectedMonthNumber: Int?

    private let chartHeight: CGFloat = 200

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            legend
            bars
            monthLabels
            if let selected = selectedMonthNumber {
                monthBreakdown(selected)
            }
        }
    }

    // MARK: - 图例

    private var legend: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(series) { item in
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(seriesColor(item))
                            .frame(width: 8, height: 8)
                        Text(item.name)
                            .font(.caption2)
                            .foregroundColor(Theme.textSecondary)
                            .lineLimit(1)
                    }
                    .fixedSize()
                }
            }
        }
    }

    // MARK: - 堆叠柱

    private var bars: some View {
        // 峰值整个图表只算一次（原来每根柱的每段都重算全表峰值）
        let peak = maxTotal
        return HStack(alignment: .bottom, spacing: 6) {
            ForEach(1...12, id: \.self) { month in
                column(month, peak: peak)
            }
        }
        .frame(height: chartHeight)
    }

    @ViewBuilder
    private func column(_ month: Int, peak: Decimal) -> some View {
        let values = segmentValues(month)
        let nonZero = values.filter { $0.value > 0 }
        let total = values.reduce(Decimal(0)) { $0 + $1.value }
        let isSelected = selectedMonthNumber == month
        VStack(spacing: 1) {
            Spacer(minLength: 0)
            ForEach(nonZero) { entry in
                let fraction = peak > 0 ? (entry.value / peak).doubleValue : 0
                RoundedRectangle(cornerRadius: 2)
                    .fill(seriesColor(entry.series))
                    .frame(height: max(CGFloat(fraction) * (chartHeight - 8), 2))
            }
            if total <= 0 {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Theme.subtleBackground)
                    .frame(height: 2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .overlay(
            RoundedRectangle(cornerRadius: 3)
                .strokeBorder(isSelected || month == highlightMonth ? Theme.textSecondary : Color.clear,
                              lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            if selectedMonthNumber == month {
                selectedMonthNumber = nil
            } else {
                selectedMonthNumber = month
            }
        }
        .accessibilityLabel(String(month) + "月，合计 ¥" + Money.format(total))
    }

    private var monthLabels: some View {
        HStack(spacing: 4) {
            ForEach(1...12, id: \.self) { month in
                // 只标数字：两位数的「10月 / 11月 / 12月」在窄屏会折行
                Text(String(month))
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundColor(Theme.textMuted)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    // MARK: - 选中月明细

    @ViewBuilder
    private func monthBreakdown(_ month: Int) -> some View {
        let values = segmentValues(month).filter { $0.value > 0 }
        let total = values.reduce(Decimal(0)) { $0 + $1.value }
        VStack(alignment: .leading, spacing: 4) {
            ForEach(values) { entry in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(seriesColor(entry.series))
                        .frame(width: 8, height: 8)
                    Text(entry.series.name)
                        .font(.caption)
                        .foregroundColor(Theme.textSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text("¥" + Money.format(entry.value))
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundColor(Theme.text)
                }
                .privacyRedacted()
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("合计")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(Theme.textSecondary)
                Spacer(minLength: 8)
                Text("¥" + Money.format(total))
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundColor(Theme.textHeading)
            }
            .privacyRedacted()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.chipRadius)
                .fill(Theme.insetBackground)
        )
        .padding(.top, 6)
    }

    // MARK: - 颜色与量程

    private func segmentValues(_ month: Int) -> [SegmentValue] {
        series.compactMap { segment in
            guard month <= segment.monthly.count else { return nil }
            return SegmentValue(series: segment, value: segment.monthly[month - 1])
        }
    }

    private func seriesColor(_ segment: StructureSeries) -> Color {
        segment.color.map { Theme.categoryColor($0) } ?? Theme.textMuted
    }

    private var maxTotal: Decimal {
        var peak = Decimal(0)
        for month in 1...12 {
            let total = series.reduce(Decimal(0)) { value, segment in
                value + (month <= segment.monthly.count ? segment.monthly[month - 1] : 0)
            }
            peak = Swift.max(peak, total)
        }
        return peak
    }
}
