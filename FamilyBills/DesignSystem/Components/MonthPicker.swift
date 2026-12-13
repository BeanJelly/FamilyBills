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
                    ForEach(availableMonthNumbers, id: \.self) { number in
                        Text("\(String(number)) 月").tag(number)
                    }
                }
            } label: {
                // 标签放文字 + 一个小下箭头（提示胶囊能点开年 / 月选择）。
                // 导航栏里显示空白不是写法问题，是位置太窄被压缩
                //（UI-03 对照实验：同一个控件放页面里、右上角都正常）
                HStack(spacing: 3) {
                    Text(labelText)
                        .font(.subheadline.weight(.medium))
                        .monospacedDigit()
                        .lineLimit(1)
                        .foregroundColor(Theme.text)
                    Image(systemName: "chevron.down")
                        .font(.caption2)
                        .foregroundColor(Theme.textSecondary)
                }
            }
            // 用按钮样式渲染标签并去掉默认强调色，保持胶囊内的中性文字色
            .menuStyle(.button)
            .buttonStyle(.plain)
            .accessibilityLabel("选择月份")
            .accessibilityValue(labelText)

            stepButton("chevron.right", label: "下个月") {
                month = LedgerDate.shiftMonth(month, 1)
            }
            .disabled(nextDisabled)
        }
        .glassPill()
        .sensoryFeedback(.selection, trigger: month)
    }

    private func stepButton(_ systemImage: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.text)
                // HIG 最小触控目标 44×44
                .frame(minWidth: 44, minHeight: 44)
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

    /// 当前月的月序号（不允许未来月时，当年只能选到这一月）
    private var currentMonthNumber: Int {
        LedgerDate.monthNumber(of: currentMonth)
    }

    /// Menu 里的月选项：不允许未来月时，当前年过滤成 1…当前月
    private var availableMonthNumbers: [Int] {
        if allowFuture { return Array(1...12) }
        guard LedgerDate.year(of: month) == LedgerDate.currentYear() else {
            return Array(1...12)
        }
        return Array(1...max(currentMonthNumber, 1))
    }

    /// 不允许未来月时，当年选月不能超过当前月（› 已禁用时 Menu 也不能绕过）
    private func clampedMonthNumber(_ number: Int, year: Int) -> Int {
        if allowFuture { return number }
        guard year == LedgerDate.currentYear() else { return number }
        return min(max(number, 1), currentMonthNumber)
    }

    // MARK: - 年 / 月绑定（"yyyy-MM" ↔ Int）

    private var yearBinding: Binding<Int> {
        Binding(
            get: { LedgerDate.year(of: month) },
            set: { year in
                let number = clampedMonthNumber(LedgerDate.monthNumber(of: month), year: year)
                month = compose(year: year, monthNumber: number)
            }
        )
    }

    private var monthNumberBinding: Binding<Int> {
        Binding(
            get: { LedgerDate.monthNumber(of: month) },
            set: { number in
                let year = LedgerDate.year(of: month)
                month = compose(year: year, monthNumber: clampedMonthNumber(number, year: year))
            }
        )
    }

    private func compose(year: Int, monthNumber: Int) -> String {
        let numberText = monthNumber < 10 ? "0" + String(monthNumber) : String(monthNumber)
        return String(year) + "-" + numberText
    }

    /// 当前年 - 10 … 当前年（允许未来月时到当前年 + 1，跨年前后都能翻）；
    /// 选中的年不在范围内时追加，保证 Picker 能显示当前选择
    private var availableYears: [Int] {
        let current = LedgerDate.currentYear()
        var years = Array((current - 10)...(allowFuture ? current + 1 : current))
        let selected = LedgerDate.year(of: month)
        if !years.contains(selected) {
            years.append(selected)
            years.sort()
        }
        return years
    }
}
