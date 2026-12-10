import SwiftUI

// 任务 A4 · 月份切换胶囊（docs/02-DESIGN-SYSTEM.md §6.9）
// ‹ [2026 年 12 月 ▾] ›：胶囊内用 Menu + 两个 Picker（年 / 月）直接跳转。

@MainActor struct MonthPicker: View {
    @Binding private var month: String
    private let allowFuture: Bool

    /// 下界 1900-01；上界 9999-12（不允许未来月时为当前月）
    private let lowerBound = "1900-01"
    private let upperBoundAll = "9999-12"
    private let currentMonth = LedgerDate.currentMonth()

    init(month: Binding<String>, allowFuture: Bool = false) {
        self._month = month
        self.allowFuture = allowFuture
    }

    var body: some View {
        HStack(spacing: 4) {
            Button {
                month = LedgerDate.shiftMonth(month, -1)
            } label: {
                Image(systemName: "chevron.left")
                    .font(.subheadline.weight(.semibold))
                    .frame(minWidth: 32, minHeight: 32)
                    .contentShape(Rectangle())
            }
            .disabled(month <= lowerBound)
            .accessibilityLabel("上个月")

            Menu {
                Picker("年", selection: yearBinding) {
                    ForEach(availableYears, id: \.self) { year in
                        Text("\(String(year)) 年").tag(year)
                    }
                }
                Picker("月", selection: monthNumberBinding) {
                    ForEach(1...12, id: \.self) { number in
                        Text("\(String(number)) 月").tag(number)
                    }
                }
            } label: {
                Text(LedgerDate.monthLabel(month))
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundColor(Theme.text)
            }
            // 用按钮样式渲染标签并去掉默认强调色，保持胶囊内的中性文字色
            .menuStyle(.button)
            .buttonStyle(.plain)
            .accessibilityLabel("选择月份")

            Button {
                month = LedgerDate.shiftMonth(month, 1)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .frame(minWidth: 32, minHeight: 32)
                    .contentShape(Rectangle())
            }
            .disabled(nextDisabled)
            .accessibilityLabel("下个月")
        }
        .glassCapsule()
    }

    // MARK: - 边界

    private var nextDisabled: Bool {
        if allowFuture { return month >= upperBoundAll }
        return month >= currentMonth
    }

    // MARK: - 年 / 月绑定（"yyyy-MM" ↔ Int）

    private var yearBinding: Binding<Int> {
        Binding(
            get: { LedgerDate.year(of: month) },
            set: { year in
                let number = LedgerDate.monthNumber(of: month)
                month = compose(year: year, monthNumber: number)
            }
        )
    }

    private var monthNumberBinding: Binding<Int> {
        Binding(
            get: { LedgerDate.monthNumber(of: month) },
            set: { number in
                let year = LedgerDate.year(of: month)
                month = compose(year: year, monthNumber: number)
            }
        )
    }

    private func compose(year: Int, monthNumber: Int) -> String {
        let numberText = monthNumber < 10 ? "0" + String(monthNumber) : String(monthNumber)
        return String(year) + "-" + numberText
    }

    /// 当前年 - 10 … 当前年；选中的年不在范围内时追加，保证 Picker 能显示当前选择
    private var availableYears: [Int] {
        let current = LedgerDate.currentYear()
        var years = Array((current - 10)...current)
        let selected = LedgerDate.year(of: month)
        if !years.contains(selected) {
            years.append(selected)
            years.sort()
        }
        return years
    }
}
