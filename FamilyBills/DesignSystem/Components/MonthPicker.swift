import SwiftUI

// 任务 A4 · 月份切换胶囊（docs/02-DESIGN-SYSTEM.md §6.9）
// ‹ [12月 ▾] ›：点击中间标签弹出「年份切换 + 4×3 月份网格 + 回到本月」紧凑浮层，
// 切年份不关闭浮层也不提前触发请求，点选具体月份后一次性确认生效。
// 放在导航栏中间（principal）；当年只显示「N月」，其它年份显示「yyyy年N月」。
// 浮层本体抽成 MonthPickerPopover，供预算设置（BudgetSettingsView）、
// 财务日历（SubscriptionsView）等卡片内场景复用。

/// 月份选择器的纯边界与跳转计算（纯函数，与 UI 解耦、便于单元测试）
enum MonthPickerMath {
    static let lowerYear = 1900
    static let upperYear = 9999
    static let lowerBound = "1900-01"
    static let upperBoundAll = "9999-12"

    /// 组合成标准 "yyyy-MM"
    static func compose(year: Int, monthNumber: Int) -> String {
        let clampedYear = min(max(year, lowerYear), upperYear)
        let clampedMonth = min(max(monthNumber, 1), 12)
        let monthText = clampedMonth < 10 ? "0" + String(clampedMonth) : String(clampedMonth)
        return String(clampedYear) + "-" + monthText
    }

    /// 校验某个年月是否允许被选中（!allowFuture 时不能超过 currentMonth）
    static func isAllowed(year: Int, monthNumber: Int,
                          allowFuture: Bool, currentMonth: String) -> Bool {
        guard year >= lowerYear, year <= upperYear,
              monthNumber >= 1, monthNumber <= 12 else { return false }
        if allowFuture { return true }
        return compose(year: year, monthNumber: monthNumber) <= currentMonth
    }

    /// 将目标年月收敛到合法区间（!allowFuture 时大于 currentMonth 的年份或月份一律收敛至 currentMonth）
    static func clamp(year: Int, monthNumber: Int,
                      allowFuture: Bool, currentMonth: String) -> String {
        if year < lowerYear { return lowerBound }
        if year > upperYear { return allowFuture ? upperBoundAll : currentMonth }
        let candidate = compose(year: year, monthNumber: monthNumber)
        if candidate < lowerBound { return lowerBound }
        let upper = allowFuture ? upperBoundAll : currentMonth
        if candidate > upper { return upper }
        return candidate
    }

    /// 左右步进翻月（带上下界收敛；纯整数算年月，避免 9999-12 + 1 变成 8 字节字符串解析失效）
    static func step(_ month: String, by offset: Int,
                     allowFuture: Bool, currentMonth: String) -> String {
        let base = LedgerDate.isValidMonth(month) ? month : currentMonth
        let total = LedgerDate.year(of: base) * 12 + (LedgerDate.monthNumber(of: base) - 1) + offset
        let minTotal = lowerYear * 12
        let maxTotal = upperYear * 12 + 11
        if total < minTotal { return lowerBound }
        if total > maxTotal { return allowFuture ? upperBoundAll : currentMonth }
        let year = total / 12
        let number = total % 12 + 1
        return clamp(year: year, monthNumber: number,
                     allowFuture: allowFuture, currentMonth: currentMonth)
    }

    /// 弹窗内允许翻到的最大年份
    static func maxYear(allowFuture: Bool, currentYear: Int) -> Int {
        allowFuture ? upperYear : min(max(currentYear, lowerYear), upperYear)
    }

    /// 年份快捷菜单列表（降序，最近年份在最前面，方便单手点选）
    static func yearOptions(selectedYear: Int, allowFuture: Bool, currentYear: Int) -> [Int] {
        let top = allowFuture ? min(currentYear + 1, upperYear) : currentYear
        let bottom = max(currentYear - 10, lowerYear)
        var years = Array((bottom...max(bottom, top)).reversed())
        if selectedYear >= lowerYear, selectedYear <= maxYear(allowFuture: allowFuture, currentYear: currentYear),
           !years.contains(selectedYear) {
            years.append(selectedYear)
            years.sort(by: >)
        }
        return years
    }
}

/// 可复用的年月选择浮层：顶部年份切换条 + 4×3 月份网格 + 「回到本月」。
/// 浮层不持有开合状态：点选月份 / 回到本月都经 onSelect 交回调用方，
/// 由调用方决定关闭浮层与落库（预算范围切换还要先过未保存修改确认）。
@MainActor struct MonthPickerPopover: View {
    private let selectedMonth: String
    private let allowFuture: Bool
    private let onSelect: (String) -> Void

    /// 浮层内当前浏览的年份：仅切换年份不立即确认，点选月份才真正生效
    @State private var draftYear: Int

    init(selectedMonth: String, allowFuture: Bool, onSelect: @escaping (String) -> Void) {
        self.selectedMonth = selectedMonth
        self.allowFuture = allowFuture
        self.onSelect = onSelect
        let currentYear = LedgerDate.currentYear()
        let maxBrowse = MonthPickerMath.maxYear(allowFuture: allowFuture, currentYear: currentYear)
        if LedgerDate.isValidMonth(selectedMonth) {
            let selectedYear = LedgerDate.year(of: selectedMonth)
            _draftYear = State(initialValue: min(max(selectedYear, MonthPickerMath.lowerYear), maxBrowse))
        } else {
            _draftYear = State(initialValue: currentYear)
        }
    }

    var body: some View {
        let currentYear = LedgerDate.currentYear()
        let currentMonth = LedgerDate.currentMonth()
        let currentMonthNum = LedgerDate.monthNumber(of: currentMonth)
        let selectedYear = LedgerDate.year(of: selectedMonth)
        let selectedMonthNum = LedgerDate.monthNumber(of: selectedMonth)
        let maxBrowseYear = MonthPickerMath.maxYear(allowFuture: allowFuture, currentYear: currentYear)
        let years = MonthPickerMath.yearOptions(selectedYear: draftYear,
                                                allowFuture: allowFuture,
                                                currentYear: currentYear)
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 4)

        return VStack(spacing: 14) {
            // 顶部年份切换条（翻年不关闭浮层、不发多余请求）
            HStack(spacing: 4) {
                Button {
                    if draftYear > MonthPickerMath.lowerYear {
                        draftYear -= 1
                    }
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(draftYear <= MonthPickerMath.lowerYear ? Theme.textFaint : Theme.text)
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(draftYear <= MonthPickerMath.lowerYear)
                .accessibilityLabel("上一年")

                Spacer(minLength: 4)

                Menu {
                    ForEach(years, id: \.self) { year in
                        Button {
                            draftYear = year
                        } label: {
                            if year == draftYear {
                                Label("\(String(year)) 年", systemImage: "checkmark")
                            } else {
                                Text("\(String(year)) 年")
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text("\(String(draftYear)) 年")
                            .font(.headline.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(Theme.textHeading)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    .padding(.horizontal, 10)
                    .frame(minHeight: 40)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("切换年份")
                .accessibilityValue("\(String(draftYear)) 年")

                Spacer(minLength: 4)

                Button {
                    if draftYear < maxBrowseYear {
                        draftYear += 1
                    }
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(draftYear >= maxBrowseYear ? Theme.textFaint : Theme.text)
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(draftYear >= maxBrowseYear)
                .accessibilityLabel("下一年")
            }

            // 4 × 3 月份网格：点选即确认生效并关闭浮层
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(1...12, id: \.self) { number in
                    let allowed = MonthPickerMath.isAllowed(
                        year: draftYear,
                        monthNumber: number,
                        allowFuture: allowFuture,
                        currentMonth: currentMonth
                    )
                    let isSelected = draftYear == selectedYear && number == selectedMonthNum
                    let isCurrentMonth = draftYear == currentYear && number == currentMonthNum
                    monthCell(
                        number: number,
                        allowed: allowed,
                        isSelected: isSelected,
                        isCurrentMonth: isCurrentMonth
                    )
                }
            }

            // 不在本月（含浏览到历史年份）时提供「回到本月」一键跳转
            if selectedMonth != currentMonth || draftYear != currentYear {
                Button {
                    onSelect(currentMonth)
                } label: {
                    Text("回到本月")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.primary)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(
                            RoundedRectangle(cornerRadius: Theme.chipRadius, style: .continuous)
                                .fill(Theme.primarySoft)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        // 弹性最小宽度：大字号 / 长年份时允许浮层长开，不再把内容裁掉
        .frame(minWidth: 280)
        .sensoryFeedback(.selection, trigger: draftYear)
    }

    private func monthCell(number: Int, allowed: Bool,
                           isSelected: Bool, isCurrentMonth: Bool) -> some View {
        let foreground: Color
        if !allowed {
            foreground = Theme.textFaint
        } else if isSelected {
            foreground = Theme.onPrimary
        } else if isCurrentMonth {
            foreground = Theme.primary
        } else {
            foreground = Theme.text
        }

        let background: Color
        if isSelected {
            background = Theme.primary
        } else if isCurrentMonth {
            background = Theme.primarySoft
        } else {
            background = Theme.subtleBackground
        }

        return Button {
            onSelect(MonthPickerMath.clamp(
                year: draftYear,
                monthNumber: number,
                allowFuture: allowFuture,
                currentMonth: LedgerDate.currentMonth()
            ))
        } label: {
            Text("\(String(number))月")
                .font(.subheadline.weight(isSelected || isCurrentMonth ? .semibold : .regular))
                .monospacedDigit()
                .foregroundStyle(foreground)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(
                    RoundedRectangle(cornerRadius: Theme.chipRadius, style: .continuous)
                        .fill(background)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!allowed)
        .accessibilityLabel("\(String(draftYear))年\(String(number))月")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// 月份选择器外观：.glassPill 用于导航栏居中胶囊；.inline 用于预算/财务日历卡片内联步进条
enum MonthPickerStyle: Hashable, Sendable {
    case glassPill
    case inline
}

@MainActor struct MonthPicker: View {
    @Binding private var month: String
    private let allowFuture: Bool
    private let style: MonthPickerStyle
    private let onRequestChange: ((String) -> Void)?

    @State private var showPicker = false

    init(month: Binding<String>, allowFuture: Bool = false,
         style: MonthPickerStyle = .glassPill,
         onRequestChange: ((String) -> Void)? = nil) {
        self._month = month
        self.allowFuture = allowFuture
        self.style = style
        self.onRequestChange = onRequestChange
    }

    var body: some View {
        let current = currentMonth
        let label = labelText
        let content = HStack(spacing: style == .inline ? 4 : 0) {
            stepButton("chevron.left", label: "上个月", disabled: prevDisabled) {
                commitChange(MonthPickerMath.step(month, by: -1,
                                                  allowFuture: allowFuture,
                                                  currentMonth: current))
            }

            Button {
                showPicker = true
            } label: {
                HStack(spacing: 2) {
                    Text(label)
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(Theme.text)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                }
                .padding(.horizontal, style == .inline ? 8 : 4)
                .frame(minHeight: style == .inline ? 36 : 34)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .layoutPriority(1)
            .accessibilityLabel("选择年月")
            .accessibilityValue(label)
            .popover(isPresented: $showPicker, arrowEdge: .top) {
                pickerPopover
                    .presentationCompactAdaptation(.popover)
            }

            stepButton("chevron.right", label: "下个月", disabled: nextDisabled(current: current)) {
                commitChange(MonthPickerMath.step(month, by: 1,
                                                  allowFuture: allowFuture,
                                                  currentMonth: current))
            }
        }
        .sensoryFeedback(.selection, trigger: month)

        if style == .inline {
            content
                .background(
                    Capsule(style: .continuous)
                        .fill(Theme.subtleBackground)
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(Theme.border, lineWidth: 1)
                )
        } else {
            content
                .glassPill()
        }
    }

    private func commitChange(_ next: String) {
        if let onRequestChange {
            onRequestChange(next)
        } else {
            month = next
        }
    }

    /// 紧凑箭头钮：触控目标放大到接近 44pt（视觉箭头大小不变，命中区整块外扩），
    /// 导航栏里左右点「上 / 下个月」不再经常点空。
    /// 禁用态必须显式用 Theme.textFaint（.buttonStyle(.plain) 不会自动弱化禁用外观）
    private func stepButton(_ systemImage: String, label: String, disabled: Bool,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(disabled ? Theme.textFaint : Theme.text)
                .frame(width: style == .inline ? 40 : 44, height: style == .inline ? 40 : 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityLabel(label)
    }

    // MARK: - 动作与文案

    private var pickerPopover: some View {
        MonthPickerPopover(selectedMonth: month, allowFuture: allowFuture) { picked in
            commitChange(picked)
            showPicker = false
        }
    }

    private var currentMonth: String {
        LedgerDate.currentMonth()
    }

    /// 当年显示「N月」，跨年显示「yyyy年N月」；畸形年月（外部写坏绑定值）显示「--」，
    /// 不再把 monthNumber(of:) 的 0 兜底渲染成「0月」
    private var labelText: String {
        guard LedgerDate.isValidMonth(month) else { return "--" }
        let number = String(LedgerDate.monthNumber(of: month)) + "月"
        let year = LedgerDate.year(of: month)
        return year == LedgerDate.currentYear() ? number : String(year) + "年" + number
    }

    private var prevDisabled: Bool {
        month <= MonthPickerMath.lowerBound
    }

    private func nextDisabled(current: String) -> Bool {
        if allowFuture { return month >= MonthPickerMath.upperBoundAll }
        return month >= current
    }
}
