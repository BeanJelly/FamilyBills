import SwiftUI

// 任务 B4 · 全年记账热力图（纯 SwiftUI：周一起始的周列 + 5 档色阶 + 少…多图例）。

@MainActor struct HeatmapView: View {
    /// 全年周历网格（周一起始的周列，全年）
    let grid: [[HeatCell]]
    let max: Decimal
    let year: Int
    let totalExpense: Decimal

    @State private var selectedDate: String?

    private let cellSize: CGFloat = 13
    private let cellGap: CGFloat = 3.5

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: cellGap) {
                    ForEach(Array(grid.enumerated()), id: \.offset) { _, week in
                        VStack(spacing: cellGap) {
                            ForEach(week) { cell in
                                cellView(cell)
                            }
                        }
                    }
                }
                .padding(.bottom, 2)
            }
            if let selected = selectedDate {
                selectedLine(selected)
            }
            legend
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(String(year)) 年记账热力图，全年支出 ¥" + Money.format(totalExpense))
    }

    // MARK: - 格子

    @ViewBuilder
    private func cellView(_ cell: HeatCell) -> some View {
        if cell.inYear {
            RoundedRectangle(cornerRadius: 3)
                .fill(Theme.insetBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: 3)
                        .fill(cellColor(level(for: cell.expense)))
                )
                .overlay(
                    // 选中格子：细描边高亮
                    RoundedRectangle(cornerRadius: 3)
                        .strokeBorder(selectedDate == cell.date ? Theme.textHeading : Color.clear,
                                      lineWidth: 1)
                )
                .frame(width: cellSize, height: cellSize)
                .onTapGesture {
                    selectedDate = selectedDate == cell.date ? nil : cell.date
                }
                .accessibilityLabel("\(cell.date)：¥" + Money.format(cell.expense))
        } else {
            Color.clear
                .frame(width: cellSize, height: cellSize)
        }
    }

    private func level(for expense: Decimal) -> Int {
        guard expense > 0 else { return 0 }
        let quarter = Swift.max(max / 4, Decimal(string: "0.01") ?? 0)
        guard quarter > 0 else { return 4 }
        let level = Int((expense / quarter).rounded(toPlaces: 0).doubleValue)
        return Swift.min(4, level)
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
        let expense = grid.flatMap { $0 }.first(where: { $0.date == date })?.expense ?? 0
        return Text("\(date)：¥" + Money.format(expense))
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
