import SwiftUI

// 任务 B4 · 全年记账热力图（Apple 健康风双行全年矩阵：上半年 1–6 月 + 下半年 7–12 月）。
// 全宽自适应铺满卡片（不再横向滚动，由 Canvas 尺寸直接排布），自带月份刻度与周几标注；
// 顶部健康风大字摘要随点按格子联动，点击用 SpatialTapGesture + 布局缓存 O(1) 命中。

/// 单个半年的网格切片与布局缓存（Canvas 绘制与点击命中共用）
private struct HeatmapHalf {
    let weeks: [[HeatCell]]
    let monthRange: ClosedRange<Int>
}

private final class HeatmapHitBox {
    struct HalfMetrics {
        let originX: CGFloat
        let originY: CGFloat
        let cellSize: CGFloat
        let stride: CGFloat
        let half: HeatmapHalf
    }

    var halves: [HalfMetrics] = []
}

@MainActor struct HeatmapView: View {
    /// 全年周历网格（周一起始的周列，全年；level 已预计算）
    let grid: [[HeatCell]]
    let year: Int
    let totalExpense: Decimal

    @Environment(AppModel.self) private var app

    @State private var selectedDate: String?
    /// 选中格子的支出（点选时记下，避免渲染时再遍历网格找）
    @State private var selectedExpense: Decimal = 0
    @State private var hitBox = HeatmapHitBox()

    /// 半区分片 + 摘要统计缓存：init 与 onChange(of: grid) 各重建一次，
    /// 渲染路径不再逐帧做 grid 相等性比较 / 遍历 371 格
    private final class DerivedCache {
        var grid: [[HeatCell]] = []
        var halves: [HeatmapHalf] = []
        var activeDays = 0
        var peak = Decimal(0)
    }

    @State private var derived: DerivedCache

    init(grid: [[HeatCell]], year: Int, totalExpense: Decimal) {
        self.grid = grid
        self.year = year
        self.totalExpense = totalExpense
        _derived = State(initialValue: Self.makeDerived(grid))
    }

    private let weekdayGutter: CGFloat = 18
    private let monthLabelHeight: CGFloat = 15
    private let cellGap: CGFloat = 2.5
    private let halfGap: CGFloat = 14
    private let maxCellSize: CGFloat = 10.5
    private let minCellSize: CGFloat = 6

    /// 预留足够容纳最大格子尺寸的双行高度（10.5×7 + 2.5×6 + 15 = 103.5，两行 + 14 间距 = 221）
    private var canvasHeight: CGFloat {
        let rowHeight = monthLabelHeight + 7 * maxCellSize + 6 * cellGap
        return rowHeight * 2 + halfGap
    }

    var body: some View {
        let halves = derived.halves
        let stats = (activeDays: derived.activeDays, peak: derived.peak)
        return VStack(alignment: .leading, spacing: 10) {
            highlightHeader(stats: stats)
            matrixCanvas(halves: halves)
            legend
        }
        .onChange(of: grid) { _, newGrid in
            selectedDate = nil
            selectedExpense = 0
            derived = Self.makeDerived(newGrid)
        }
        .sensoryFeedback(.selection, trigger: selectedDate)
    }

    /// 网格 → 半区分片 + 摘要统计（static：init 里也要用，不读实例状态）
    private static func makeDerived(_ source: [[HeatCell]]) -> DerivedCache {
        let cache = DerivedCache()
        cache.grid = source
        cache.halves = splitHalves(source)
        var active = 0
        var peak = Decimal(0)
        for week in source {
            for cell in week where cell.inYear && cell.expense > 0 {
                active += 1
                if cell.expense > peak {
                    peak = cell.expense
                }
            }
        }
        cache.activeDays = active
        cache.peak = peak
        return cache
    }

    // MARK: - 顶部健康风摘要

    private func highlightHeader(stats: (activeDays: Int, peak: Decimal)) -> some View {
        let isSelected = selectedDate != nil
        let kicker = selectedDate ?? "\(String(year)) 年每日支出"
        let heroAmount = isSelected ? selectedExpense : totalExpense
        let heroColor: Color = isSelected
            ? (selectedExpense > 0 ? Theme.primary : Theme.textMuted)
            : Theme.textHeading

        let subline: String
        if isSelected {
            if selectedExpense > 0 && totalExpense > 0 {
                let share = (selectedExpense / totalExpense * 100).doubleValue
                subline = "占全年支出 \(String(format: "%.1f", share))%"
            } else {
                subline = "当天无支出记录"
            }
        } else if stats.activeDays > 0 {
            let avg = totalExpense / Decimal(stats.activeDays)
            subline = "有账日均 ¥" + Money.format(avg) + " · 单日最高 ¥" + Money.format(stats.peak)
        } else {
            subline = "点击格子查看单日支出"
        }

        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(kicker)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(Theme.textSecondary)
                Spacer(minLength: 8)
                if isSelected {
                    Button {
                        withAnimation(.snappy) {
                            selectedDate = nil
                            selectedExpense = 0
                        }
                    } label: {
                        Text("看全年")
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
                    Text("记账 \(String(stats.activeDays)) 天")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundColor(Theme.textMuted)
                }
            }

            Text("¥" + Money.format(heroAmount))
                .font(.title2.weight(.bold))
                .monospacedDigit()
                .foregroundColor(heroColor)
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

    // MARK: - 双行全年矩阵 Canvas

    private func matrixCanvas(halves: [HeatmapHalf]) -> some View {
        Canvas { context, size in
            let maxCols = Swift.max(halves.map(\.weeks.count).max() ?? 26, 1)
            let availableWidth = Swift.max(size.width - weekdayGutter, 100)
            let rawCell = (availableWidth - CGFloat(maxCols - 1) * cellGap) / CGFloat(maxCols)
            let cellSize = Swift.min(Swift.max(rawCell, minCellSize), maxCellSize)
            let step = cellSize + cellGap
            let blockHeight = monthLabelHeight + 7 * cellSize + 6 * cellGap
            let totalHeight = blockHeight * CGFloat(halves.count) + halfGap * CGFloat(Swift.max(halves.count - 1, 0))
            let startY = Swift.max((size.height - totalHeight) / 2, 0)

            var recorded: [HeatmapHitBox.HalfMetrics] = []
            for (halfIndex, half) in halves.enumerated() {
                let topY = startY + CGFloat(halfIndex) * (blockHeight + halfGap)
                let gridTopY = topY + monthLabelHeight
                drawHalf(
                    context: &context,
                    half: half,
                    originX: weekdayGutter,
                    labelY: topY,
                    gridTopY: gridTopY,
                    cellSize: cellSize,
                    step: step
                )
                recorded.append(HeatmapHitBox.HalfMetrics(
                    originX: weekdayGutter,
                    originY: gridTopY,
                    cellSize: cellSize,
                    stride: step,
                    half: half
                ))
            }
            hitBox.halves = recorded
        }
        .frame(height: canvasHeight)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .gesture(
            SpatialTapGesture().onEnded { value in
                handleTap(value.location)
            }
        )
        // 读屏元素挂在矩阵本体：外层容器不再整体 ignore，摘要区的「看全年」按钮保持可聚焦
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(heatmapA11yLabel)
    }

    /// 隐私模式下读屏不播报金额；选中单日时播报当天日期
    private var heatmapA11yLabel: String {
        if let date = selectedDate {
            if app.settings.privacyOn {
                return "已选中 " + date
            }
            return date + " 支出 ¥" + Money.format(selectedExpense)
        }
        if app.settings.privacyOn {
            return String(year) + " 年记账热力图"
        }
        return String(year) + " 年记账热力图，全年支出 ¥" + Money.format(totalExpense)
    }

    private func drawHalf(
        context: inout GraphicsContext,
        half: HeatmapHalf,
        originX: CGFloat,
        labelY: CGFloat,
        gridTopY: CGFloat,
        cellSize: CGFloat,
        step: CGFloat
    ) {
        // 左侧星期标注：稀疏标出一 / 三 / 五 / 日，清爽不拥挤
        let weekdayMarks: [(row: Int, label: String)] = [
            (0, "一"), (2, "三"), (4, "五"), (6, "日")
        ]
        for mark in weekdayMarks {
            let text = Text(mark.label)
                .font(.system(size: 9))
                .foregroundColor(Theme.textMuted)
            let y = gridTopY + CGFloat(mark.row) * step + cellSize / 2
            context.draw(text, at: CGPoint(x: originX - 5, y: y), anchor: UnitPoint(x: 1, y: 0.5))
        }

        // 顶部月份标注：对齐每个月首次出现的周列
        var labeledMonths: Set<Int> = []
        var lastLabelX: CGFloat = -100
        for (weekIndex, week) in half.weeks.enumerated() {
            if let firstMonth = week.first(where: { Self.isCellActive($0, in: half.monthRange) })
                .map({ Self.monthOf($0.date) }),
               !labeledMonths.contains(firstMonth) {
                labeledMonths.insert(firstMonth)
                let x = originX + CGFloat(weekIndex) * step
                if x - lastLabelX >= 22 {
                    let text = Text("\(String(firstMonth))月")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundColor(Theme.textMuted)
                    context.draw(text, at: CGPoint(x: x, y: labelY + monthLabelHeight / 2 - 1),
                                 anchor: UnitPoint(x: 0, y: 0.5))
                    lastLabelX = x
                }
            }
        }

        // 格子矩阵
        let radius = Swift.min(cellSize * 0.28, 2.8)
        for (weekIndex, week) in half.weeks.enumerated() {
            for (dayIndex, cell) in week.enumerated() {
                guard Self.isCellActive(cell, in: half.monthRange) else { continue }
                let rect = CGRect(
                    x: originX + CGFloat(weekIndex) * step,
                    y: gridTopY + CGFloat(dayIndex) * step,
                    width: cellSize,
                    height: cellSize
                )
                let path = Path(roundedRect: rect, cornerRadius: radius)
                context.fill(path, with: .color(Theme.insetBackground))
                if cell.level > 0 {
                    context.fill(path, with: .color(cellColor(cell.level)))
                }
                if selectedDate == cell.date {
                    let ring = Path(roundedRect: rect.insetBy(dx: -0.5, dy: -0.5), cornerRadius: radius + 0.5)
                    context.stroke(ring, with: .color(Theme.textHeading), lineWidth: 1.5)
                }
            }
        }
    }

    // MARK: - 点击命中

    private func handleTap(_ location: CGPoint) {
        for metrics in hitBox.halves {
            let localX = location.x - metrics.originX
            let localY = location.y - metrics.originY
            guard localX >= 0, localY >= 0 else { continue }
            let weekIndex = Int(localX / metrics.stride)
            let dayIndex = Int(localY / metrics.stride)
            guard weekIndex >= 0, weekIndex < metrics.half.weeks.count else { continue }
            let week = metrics.half.weeks[weekIndex]
            guard dayIndex >= 0, dayIndex < week.count else { continue }
            let cell = week[dayIndex]
            guard Self.isCellActive(cell, in: metrics.half.monthRange) else { continue }
            if selectedDate == cell.date {
                selectedDate = nil
                selectedExpense = 0
            } else {
                selectedDate = cell.date
                selectedExpense = cell.expense
            }
            return
        }
    }

    // MARK: - 数据切片与派生

    private static func splitHalves(_ source: [[HeatCell]]) -> [HeatmapHalf] {
        let firstHalfRange = 1...6
        let secondHalfRange = 7...12
        let firstWeeks = source.filter { week in
            week.contains { isCellActive($0, in: firstHalfRange) }
        }
        let secondWeeks = source.filter { week in
            week.contains { isCellActive($0, in: secondHalfRange) }
        }
        return [
            HeatmapHalf(weeks: firstWeeks, monthRange: firstHalfRange),
            HeatmapHalf(weeks: secondWeeks, monthRange: secondHalfRange),
        ]
    }

    private static func isCellActive(_ cell: HeatCell, in monthRange: ClosedRange<Int>) -> Bool {
        cell.inYear && monthRange.contains(monthOf(cell.date))
    }

    /// yyyy-MM-dd → 月份整数（1–12）
    private static func monthOf(_ date: String) -> Int {
        guard date.count >= 7 else { return 0 }
        let start = date.index(date.startIndex, offsetBy: 5)
        let end = date.index(start, offsetBy: 2)
        return Int(date[start..<end]) ?? 0
    }

    /// 5 档单色阶：1–3 档为品牌绿 24/48/74% 叠在 insetBackground 上，第 4 档 = primaryDark
    private func cellColor(_ level: Int) -> Color {
        switch level {
        case 1: return Theme.primary.opacity(0.24)
        case 2: return Theme.primary.opacity(0.48)
        case 3: return Theme.primary.opacity(0.74)
        case 4: return Theme.primaryDark
        default: return Color.clear
        }
    }

    // MARK: - 图例

    private var legend: some View {
        HStack(spacing: 4) {
            if selectedDate == nil {
                Text("点击格子看单日支出")
                    .font(.caption2)
                    .foregroundColor(Theme.textMuted)
            }
            Spacer(minLength: 0)
            Text("少")
                .font(.caption2)
                .foregroundColor(Theme.textMuted)
            ForEach(0..<5, id: \.self) { level in
                swatch(level)
            }
            Text("多")
                .font(.caption2)
                .foregroundColor(Theme.textMuted)
        }
    }

    private func swatch(_ level: Int) -> some View {
        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
            .fill(Theme.insetBackground)
            .overlay(
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .fill(cellColor(level))
            )
            .frame(width: 9.5, height: 9.5)
    }
}
