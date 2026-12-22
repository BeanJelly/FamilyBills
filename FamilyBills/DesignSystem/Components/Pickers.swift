import SwiftUI

// 任务 A4 · 表单行控件（docs/02-DESIGN-SYSTEM.md §6.9）
// 一行布局（左标题右值），供 Form 的 Section 与普通 VStack 两处使用。

/// 成员选择；自己那一位显示「（我）」
@MainActor struct MemberPicker: View {
    @Environment(AppModel.self) private var app
    private let title: String
    private let selection: Binding<Int>
    private let members: [Member]

    init(title: String, selection: Binding<Int>, members: [Member]) {
        self.title = title
        self.selection = selection
        self.members = members
    }

    var body: some View {
        HStack {
            Text(title)
                .foregroundColor(Theme.text)
            Spacer(minLength: 12)
            Picker(title, selection: selection) {
                ForEach(members) { member in
                    Text(displayName(member)).tag(member.id)
                }
            }
            .pickerStyle(.menu)
        }
        .frame(minHeight: 44)
    }

    private func displayName(_ member: Member) -> String {
        member.id == app.session.user?.id ? member.nickname + "（我）" : member.nickname
    }
}

/// 账户选择；allowNone = true 时首项「不指定」（nil 选择用哨兵 tag 0 再映射）；
/// 已归档账户仅在 includeArchivedIDs 中出现，并带「（已归档）」后缀
@MainActor struct AccountPicker: View {
    private let title: String
    private let selection: Binding<Int?>
    private let accounts: [AccountOption]
    private let allowNone: Bool
    private let includeArchivedIDs: Set<Int>

    init(title: String, selection: Binding<Int?>, accounts: [AccountOption],
         allowNone: Bool = true, includeArchivedIDs: Set<Int> = []) {
        self.title = title
        self.selection = selection
        self.accounts = accounts
        self.allowNone = allowNone
        self.includeArchivedIDs = includeArchivedIDs
    }

    private var visibleAccounts: [AccountOption] {
        accounts.filter { !$0.archived || includeArchivedIDs.contains($0.id) }
    }

    /// allowNone = true 时 nil ↔ 哨兵 0（「不指定」项独占，服务端账户 id 从正数起不冲突）；
    /// allowNone = false 时不经过哨兵 0：nil 是「未选择」，不该被映射成 0（防 id 为 0 的账户歧义）
    private var sentinelSelection: Binding<Int> {
        Binding(
            get: { allowNone ? (selection.wrappedValue ?? 0) : (selection.wrappedValue ?? -1) },
            set: {
                if allowNone {
                    selection.wrappedValue = $0 == 0 ? nil : $0
                } else {
                    selection.wrappedValue = $0 > 0 ? $0 : nil
                }
            }
        )
    }

    var body: some View {
        HStack {
            Text(title)
                .foregroundColor(Theme.text)
            Spacer(minLength: 12)
            Picker(title, selection: sentinelSelection) {
                if allowNone {
                    Text("不指定").tag(0)
                } else if selection.wrappedValue == nil {
                    // 未选账户时的占位项（哨兵 -1）：不然菜单只剩绿色箭头没有文字；
                    // 选定后占位项消失，不可再选回空
                    Text("请选择账户").tag(-1)
                }
                ForEach(visibleAccounts) { option in
                    Text(displayName(option)).tag(option.id)
                }
            }
            .pickerStyle(.menu)
        }
        .frame(minHeight: 44)
    }

    private func displayName(_ option: AccountOption) -> String {
        var text = option.name
        if option.type == .credit { text += "（信用卡）" }
        if option.archived { text += "（已归档）" }
        return text
    }
}

/// 金额输入行：标题（左）+ 右对齐、等宽数字、decimalPad 的输入框
@MainActor struct AmountField: View {
    private let title: String
    private let text: Binding<String>
    private let placeholder: String

    init(_ title: String, text: Binding<String>, placeholder: String = "0.00") {
        self.title = title
        self.text = text
        self.placeholder = placeholder
    }

    var body: some View {
        HStack {
            Text(title)
                .foregroundColor(Theme.text)
            Spacer(minLength: 12)
            TextField(placeholder, text: text)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .keyboardType(.decimalPad)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Theme.insetBackground)
                )
                // 视觉框比 44pt 矮：外扩命中区域，保证触控目标达标（外观不变）
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .frame(minHeight: 44)
    }
}

/// 日期行（紧凑 DatePicker；range 限制可选范围）。
/// 日历与时区固定上海：DatePicker 默认跟随设备时区，UTC+8 之外的设备会把日期偏移一天
@MainActor struct DateField: View {
    private let title: String
    private let date: Binding<Date>
    private let range: ClosedRange<Date>?

    init(_ title: String, date: Binding<Date>, in range: ClosedRange<Date>? = nil) {
        self.title = title
        self.date = date
        self.range = range
    }

    var body: some View {
        HStack {
            Text(title)
                .foregroundColor(Theme.text)
            Spacer(minLength: 12)
            if let range {
                DatePicker(title, selection: date, in: range,
                           displayedComponents: .date)
                    .labelsHidden()
                    // 紧凑样式自身的可点区域偏小：撑满整行高度并外扩命中区域
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            } else {
                DatePicker(title, selection: date, displayedComponents: .date)
                    .labelsHidden()
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
        }
        .frame(minHeight: 44)
        // 业务口径一律 Asia/Shanghai：环境日历/时区注入给 DatePicker 与其弹出的选择器
        .environment(\.calendar, LedgerDate.shanghaiCalendar)
        .environment(\.timeZone, LedgerDate.shanghai)
    }
}

/// 时刻行（时:分）；绑定值为 "HH:mm"（日期部分固定今天）
@MainActor struct TimeField: View {
    private let title: String
    private let time: Binding<String>
    @State private var date: Date

    init(_ title: String, time: Binding<String>) {
        self.title = title
        self.time = time
        _date = State(initialValue: Self.toDate(time.wrappedValue))
    }

    var body: some View {
        HStack {
            Text(title)
                .foregroundColor(Theme.text)
            Spacer(minLength: 12)
            DatePicker(title, selection: $date, displayedComponents: .hourAndMinute)
                .labelsHidden()
        }
        .frame(minHeight: 44)
        // 业务口径一律 Asia/Shanghai：环境日历/时区注入给 DatePicker 与其弹出的选择器
        .environment(\.calendar, LedgerDate.shanghaiCalendar)
        .environment(\.timeZone, LedgerDate.shanghai)
        .onChange(of: date) { _, newValue in
            // 用上海日历取回时:分：DatePicker 注入的是上海日历/时区，取值口径必须一致——
            // 走设备时区的 clockTime 会在非 UTC+8 设备上把 14:05 读成 06:05，
            // 回写绑定值后再转回 Date 就来回震荡（永远停不下来）
            let text = LedgerDate.shanghaiClockTime(newValue)
            if text != time.wrappedValue {
                time.wrappedValue = text
            }
        }
        .onChange(of: time.wrappedValue) { _, newTime in
            let converted = Self.toDate(newTime)
            if converted != date {
                date = converted
            }
        }
    }

    /// 2000-01-01 00:00（上海时区，无夏令时）：时刻选择的稳定参照日。
    /// 不用「今天」：设备时区恰逢夏令时切换日时某个墙上时刻不存在，date(from:) 会给出意外偏移
    private static let referenceDate: Date = {
        var components = DateComponents()
        components.year = 2000
        components.month = 1
        components.day = 1
        components.timeZone = LedgerDate.shanghai
        return LedgerDate.shanghaiCalendar.date(from: components)
            ?? Date(timeIntervalSince1970: 946_684_800)
    }()

    /// "HH:mm" → 固定参照日该时刻（上海时区，秒固定为 0）；解析失败 → 参照日 00:00。
    /// 日期部分没有意义：绑定量只有 "HH:mm"，date 变化也只取回时钟时刻
    private static func toDate(_ value: String) -> Date {
        let calendar = LedgerDate.shanghaiCalendar
        var components = calendar.dateComponents([.year, .month, .day], from: referenceDate)
        let parts = value.split(separator: ":")
        let hour = parts.first.flatMap { Int($0) } ?? 0
        let minute = parts.count > 1 ? (Int(parts[1]) ?? 0) : 0
        components.hour = min(max(hour, 0), 23)
        components.minute = min(max(minute, 0), 59)
        components.second = 0
        return calendar.date(from: components) ?? referenceDate
    }
}
