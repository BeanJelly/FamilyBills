import SwiftUI

// 任务 B4 · 全年记账热力图（周一起始的周列 + 5 档色阶 + 少…多图例）。
// 单个 Canvas 绘制全年 ~370 格（原来是一格一个 RoundedRectangle + 一个手势），
// 色阶在 StatisticsModel 建网格时预计算（cell.level），渲染零 Decimal 除法；
// 点击用 SpatialTapGesture + 坐标换算 O(1) 命中，选中金额走缓存，不再 flatMap 全网格查找。

@MainActor struct HeatmapView: View {
    /// 全年周历网格（周一起始的周列，全年；level 已预计算）
    let grid: [[HeatCell]]
    let year: Int
    let totalExpense: Decimal

    @State private var selectedDate: String?
    /// 选中格子的支出（点选时记下，避免渲染时再遍历网格找）
    @State private var selectedExpense: Decimal = 0

    private let cellSize: CGFloat = 13
    private let cellGap: CGFloat = 3.5

    /// 步长 = 格子 + 间距
    private var stride: CGFloat { cellSize + cellGap }
    private var canvasWidth: CGFloat {
        CGFloat(grid.count) * stride - cellGap
    }
    private var canvasHeight: CGFloat {
        7 * stride - cellGap
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                Canvas { context, _ in
                    for (weekIndex, week) in grid.enumerated() {
                        for (dayIndex, cell) in week.enumerated() {
                            guard cell.inYear else { continue }
                            let rect = CGRect(
                                x: CGFloat(weekIndex) * stride,
                                y: CGFloat(dayIndex) * stride,
                                width: cellSize,
                                height: cellSize
                            )
                            let path = Path(roundedRect: rect, cornerRadius: 3)
                            context.fill(path, with: .color(Theme.insetBackground))
                            if cell.level > 0 {
                                context.fill(path, with: .color(cellColor(cell.level)))
                            }
                            // 选中格子：细描边高亮
                            if selectedDate == cell.date {
                                context.stroke(path, with: .color(Theme.textHeading), lineWidth: 1)
                            }
                        }
                    }
                }
                .frame(width: canvasWidth, height: canvasHeight)
                .padding(.bottom, 2)
                .contentShape(Rectangle())
                .gesture(
                    SpatialTapGesture().onEnded { value in
                        handleTap(value.location)
                    }
                )
            }
            if let selected = selectedDate {
                selectedLine(selected)
            }
            legend
        }
        .onChange(of: grid) { _, _ in
            // 数据换了（翻年 / 维度切换）：选中格失效
            selectedDate = nil
            selectedExpense = 0
        }
        .sensoryFeedback(.selection, trigger: selectedDate)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(String(year)) 年记账热力图，全年支出 ¥" + Money.format(totalExpense))
    }

    // MARK: - 点击命中

    /// (x, y) → (周列, 星期行)，O(1)；点到间距 / 年外格子忽略
    private func handleTap(_ location: CGPoint) {
        let weekIndex = Int(location.x / stride)
        let dayIndex = Int(location.y / stride)
        guard weekIndex >= 0, weekIndex < grid.count else { return }
        let week = grid[weekIndex]
        guard dayIndex >= 0, dayIndex < week.count else { return }
        let cell = week[dayIndex]
        guard cell.inYear else { return }
        if selectedDate == cell.date {
            selectedDate = nil
            selectedExpense = 0
        } else {
            selectedDate = cell.date
            selectedExpense = cell.expense
        }
    }

    /// 5 档色阶：1–3 档为 primary 以 25/50/75% 叠在 insetBackground 上，第 4 档 = primaryDark
    private func cellColor(_ level: Int) -> Color {
        switch level {
        case 1: return Theme.primary.opacity(0.25)
        case 2: return Theme.primary.opacity(0.5)
        case 3: return Theme.primary.opacity(0.75)
        case 4: return Theme.primaryDark
        default: return Color.clear
        }
    }

    private func selectedLine(_ date: String) -> some View {
        Text("\(date)：¥" + Money.format(selectedExpense))
            .font(.caption)
            .monospacedDigit()
            .foregroundColor(Theme.textSecondary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Capsule().fill(Theme.insetBackground)
            )
            .privacyRedacted()
    }

    // MARK: - 图例

    private var legend: some View {
        HStack(spacing: 4) {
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

    /// 与格子一致的色样（insetBackground 底 + 主色叠加）
    private func swatch(_ level: Int) -> some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(Theme.insetBackground)
            .overlay(
                RoundedRectangle(cornerRadius: 3)
                    .fill(cellColor(level))
            )
            .frame(width: cellSize, height: cellSize)
    }
}
