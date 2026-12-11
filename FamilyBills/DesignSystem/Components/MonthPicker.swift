import SwiftUI

// 任务 A4 · 月份切换胶囊（docs/02-DESIGN-SYSTEM.md §6.9）
// ‹ [12月 ▾] ›：胶囊内用 Menu + 两个 Picker（年 / 月）直接跳转。
// 放在导航栏中间（principal，和 ReviewView 一样）：左上角位置只有 80 多 pt，放不下整个胶囊；
// 当年只显示「N月」，其它年份显示「yyyy年N月」。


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
        HStack(spacing: 6) {
            stepButton("chevron.left", label: "上个月") {
                month = LedgerDate.shiftMonth(month, -1)
            }
            .disabled(month <= lowerBound)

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
                // 标签只放 Text 和文字样式。导航栏里显示空白不是写法问题，是位置太窄被压缩
                //（UI-03 对照实验：同一个控件放页面里、右上角都正常）
                Text(labelText)
                    .font(.subheadline.weight(.medium))
                    .monospacedDigit()
                    .foregroundColor(Theme.text)
            }
            // 用按钮样式渲染标签并去掉默认强调色，保持胶囊内的中性文字色
            .menuStyle(.button)
            .buttonStyle(.plain)
            .accessibilityLabel("选择月份")

            stepButton("chevron.right", label: "下个月") {
                month = LedgerDate.shiftMonth(month, 1)
            }
            .disabled(nextDisabled)
        }
        .glassPill()
    }

    private func stepButton(_ systemImage: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.text)
                .frame(minWidth: 30, minHeight: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    // MARK: - 文案

    /// 当年只显示「N月」，其它年份显示「yyyy年N月」
    private var labelText: String {
        let number = String(LedgerDate.monthNumber(of: month)) + "月"
        let year = LedgerDate.year(of: month)
        return year == LedgerDate.currentYear() ? number : String(year) + "年" + number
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
