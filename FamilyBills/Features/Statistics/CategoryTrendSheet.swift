import SwiftUI
import Charts

// 任务 B4 · 分类走势抽屉（移植 CategoryTrendDrawer.vue）：
// 12 个月净支出折线（配方 (b)，当前月点加大）+ 全年累计 / 有账月均 / 峰值摘要 + 逐月明细。

/// 折线图数据点
private struct TrendPoint: Identifiable {
    let index: Int
    let label: String
    let value: Decimal

    var id: Int { index }
}

@MainActor struct CategoryTrendSheet: View {
    @Environment(\.dismiss) private var dismiss
    let trend: CategoryTrend
    let year: Int

    @State private var detailExpanded = false

    var body: some View {
        // 派生数据整个抽屉只算一次（原来 points / peakValue / 当前月在图表、明细里各算多遍）
        let chartPoints = points
        let peak = peakValue
        let peakMonthNumber = peakMonth
        let activeCurrent = activeCurrentMonth
        return NavigationStack {
            // 包一层 ScrollView：展开「逐月明细」12 行不会被弹层高度裁切出屏
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    header
                    summary(peakValue: peak, peakMonth: peakMonthNumber)
                    lineChart(chartPoints, activeCurrentMonth: activeCurrent)
                    monthlyDetail(chartPoints, peak: peak)
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 20)
            }
            .background(Theme.pageBackground)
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
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    // MARK: - 头部

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            RoundedRectangle(cornerRadius: 3)
                .fill(Theme.categoryColor(trend.color))
                .frame(width: 10, height: 10)
            Text("\(trend.name) · \(String(year)) 年走势")
                .font(.headline)
                .foregroundColor(Theme.textHeading)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - 三格摘要

    private func summary(peakValue: Decimal, peakMonth: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            summaryCell(title: "全年累计", value: totalValue)
            summaryCell(title: "有账月均", value: averageValue)
            summaryCell(title: "最高 \(String(peakMonth)) 月", value: peakValue)
        }
    }

    private func summaryCell(title: String, value: Decimal) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption2)
                .foregroundColor(Theme.textMuted)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            MoneyText(value, font: .subheadline.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 折线图（配方 (b)，当前月点加大）

    private func lineChart(_ chartPoints: [TrendPoint], activeCurrentMonth: Int) -> some View {
        Chart(chartPoints) { point in
            AreaMark(x: .value("x", Double(point.index)), y: .value("金额", point.value.doubleValue))
                .interpolationMethod(.catmullRom)
                .foregroundStyle(.linearGradient(colors: [Theme.primary.opacity(0.25), .clear],
                                                 startPoint: .top, endPoint: .bottom))
            LineMark(x: .value("x", Double(point.index)), y: .value("金额", point.value.doubleValue))
                .interpolationMethod(.catmullRom)
                .lineStyle(StrokeStyle(lineWidth: 2.5))
                .foregroundStyle(Theme.primary)
            // 当前月的点加大加深。写成修饰符里的三元而不是 Chart 内容里的 if：
            // Chart 内容里的条件语句在部署目标低于 iOS 27 时有运行时崩溃风险（iOS 27 Release Notes「Swift Charts」）。
            let isCurrentMonth = point.index + 1 == activeCurrentMonth
            PointMark(x: .value("x", Double(point.index)), y: .value("金额", point.value.doubleValue))
                .foregroundStyle(isCurrentMonth ? Theme.primaryDark : Theme.primary)
                .symbolSize(isCurrentMonth ? 60 : 30)
        }
        .chartXAxis {
            AxisMarks(values: stride(from: 0, to: chartPoints.count, by: 2).map { Double($0) }) { value in
                AxisValueLabel {
                    if let i = value.as(Double.self), chartPoints.indices.contains(Int(i)) {
                        Text(chartPoints[Int(i)].label)
                    }
                }
            }
        }
        .chartYAxis {
            // 数值标在左边；放右边会压住最右的数据点
            AxisMarks(position: .leading) {
                AxisGridLine().foregroundStyle(Theme.borderLight)
                AxisValueLabel()
                    .font(.caption2)
                    .foregroundStyle(Theme.textMuted)
            }
        }
        .frame(height: 190)
        .frame(maxWidth: .infinity)
    }

    // MARK: - 逐月明细

    private func monthlyDetail(_ chartPoints: [TrendPoint], peak: Decimal) -> some View {
        DisclosureGroup(isExpanded: $detailExpanded) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(chartPoints) { point in
                    row(point, peak: peak)
                }
            }
            .padding(.vertical, 4)
            Text("净支出按消费口径：退款、报销已抵扣，与分类预算同口径。")
                .font(.caption2)
                .foregroundColor(Theme.textMuted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
        } label: {
            Text("逐月明细")
                .font(.subheadline.weight(.medium))
                .foregroundColor(Theme.textSecondary)
        }
        .font(.subheadline)
        .padding(.top, 4)
    }

    private func row(_ point: TrendPoint, peak: Decimal) -> some View {
        let fraction = peak > 0 ? (point.value / peak).doubleValue : 0
        return HStack(alignment: .center, spacing: 12) {
            Text("\(String(point.index + 1)) 月")
                .font(.caption)
                .monospacedDigit()
                .foregroundColor(Theme.textSecondary)
                .frame(width: 42, alignment: .leading)
            // 弹性进度条：占满月份与金额之间的整段宽度，不再写死 120pt
            ProgressBar(progress: fraction, tint: Theme.categoryColor(trend.color), height: 7)
            Spacer(minLength: 8)
            Text(point.value > 0 ? "¥" + Money.format(point.value) : "—")
                .font(.caption)
                .monospacedDigit()
                .foregroundColor(point.value > 0 ? Theme.text : Theme.textMuted)
        }
        .padding(.vertical, 6)
        .privacyRedacted()
    }

    // MARK: - 数据

    private var points: [TrendPoint] {
        trend.monthly.enumerated().map { index, value in
            TrendPoint(index: index, label: "\(String(index + 1))月", value: value)
        }
    }

    private var totalValue: Decimal {
        trend.monthly.reduce(Decimal(0)) { $0 + $1 }
    }

    private var activeMonths: Int {
        trend.monthly.filter { $0 > 0 }.count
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

    private var currentMonthNumber: Int {
        LedgerDate.monthNumber(of: LedgerDate.currentMonth())
    }

    /// 当前查看年就是今年时才加大「本月」点（0 = 无当前月）
    private var activeCurrentMonth: Int {
        year == LedgerDate.currentYear() ? currentMonthNumber : 0
    }
}
