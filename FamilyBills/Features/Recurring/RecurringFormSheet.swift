import SwiftUI

// 任务 B6 · 周期账单表单 Sheet（移植 Web 端 RecurringManager.vue 的编辑弹层）。
// 类型 / 金额 / 分类网格 / 频率 / 扣款日（按频率）/ 付款人 / 起止日期（可选可清除）/ 备注；
// 校验与提交字段见 docs/03 §3.6（仅对应频率提交 dayOfWeek / monthOfYear / intervalDays）。

@MainActor
@Observable
final class RecurringFormModel {
    static let weekdayLabels = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]
    static let monthLabels = ["1 月", "2 月", "3 月", "4 月", "5 月", "6 月",
                              "7 月", "8 月", "9 月", "10 月", "11 月", "12 月"]

    var type: EntryType = .expense
    var amount = ""
    var categoryID = 0
    var memberID = 0
    var frequency = APIConstants.frequencyMonthly
    var dayOfMonth = 1
    var dayOfWeek = 1
    var monthOfYear = 1
    var intervalDaysText = "3"
    var startDate: String?
    var endDate: String?
    /// 编辑已有规则时的原截止日期：DatePicker 下界用它兜底，过期规则的截止日不被强行顶掉
    let originalEndDate: String?
    var note = ""
    var isSaving = false
    var formError = ""
    var successTick = 0
    var errorTick = 0
    var selectionTick = 0

    @ObservationIgnored private let editing: Recurring?

    init(rule: Recurring?) {
        editing = rule
        originalEndDate = rule?.endDate
        guard let rule else { return }
        type = rule.type
        amount = Money.plain(rule.amount)
        categoryID = rule.categoryId
        memberID = rule.memberId
        frequency = rule.frequency.isEmpty ? APIConstants.frequencyMonthly : rule.frequency
        dayOfMonth = rule.dayOfMonth ?? 1
        dayOfWeek = rule.dayOfWeek ?? 1
        monthOfYear = rule.monthOfYear ?? 1
        intervalDaysText = String(rule.intervalDays ?? 3)
        startDate = rule.startDate
        endDate = rule.endDate
        note = rule.noteText
    }

    var isEditing: Bool { editing != nil }

    /// 截止日期可选下界：默认今天；编辑已有过期规则时保留原截止日期不被 DatePicker 强行顶掉
    nonisolated static func endDateLowerBound(today: String, originalEndDate: String?) -> String {
        if let originalEndDate, LedgerDate.isValidDate(originalEndDate), originalEndDate < today {
            return originalEndDate
        }
        return today
    }

    /// 点击「设置截止日期」时的默认日期：取今天与已选起始日期较晚者，避免立刻产生 startDate > endDate
    nonisolated static func defaultEndDate(today: String, startDate: String?) -> String {
        if let startDate, LedgerDate.isValidDate(startDate), startDate > today {
            return startDate
        }
        return today
    }

    /// 金额标题随频率（同 Web 端 label）
    var amountTitle: String {
        if frequency == APIConstants.frequencyWeekly { return "每周金额" }
        if frequency == APIConstants.frequencyYearly { return "每年金额" }
        if frequency == APIConstants.frequencyInterval { return "每期金额" }
        return "每月金额"
    }

    private var intervalDays: Int? {
        Int(intervalDaysText.trimmingCharacters(in: .whitespaces))
    }

    /// 新建时补默认值（@State 初始化时拿不到环境，task 里调用）
    @MainActor func prepareDefaults(_ app: AppModel) {
        guard editing == nil else { return }
        if memberID == 0 {
            memberID = app.session.user?.id ?? 0
        }
        if categoryID == 0 {
            categoryID = app.session.categories(of: type).first?.id ?? 0
        }
    }

    /// 类型切换后分类切到该类型第一个（同 Web 端 changeType）
    @MainActor func changeType(_ app: AppModel, _ newType: EntryType) {
        guard type != newType else { return }
        type = newType
        categoryID = app.session.categories(of: newType).first?.id ?? 0
        selectionTick += 1
    }

    @MainActor func save(_ app: AppModel) async -> Bool {
        guard !isSaving else { return false }
        formError = ""
        let amountText = amount.trimmingCharacters(in: .whitespaces)
        guard Money.isValidAmount(amountText) else {
            formError = "请输入大于 0 的金额，最多两位小数"
            errorTick += 1
            return false
        }
        guard categoryID != 0 else {
            formError = "请选择一个分类"
            errorTick += 1
            return false
        }
        if frequency == APIConstants.frequencyInterval {
            guard let interval = intervalDays, interval >= 2, interval <= 365 else {
                formError = "间隔天数须为 2–365"
                errorTick += 1
                return false
            }
        }
        if let end = endDate, end < LedgerDate.today() {
            // 编辑过期规则且没动过截止日期时放行：改个备注 / 分类不该被「已过期」卡死
            if !(isEditing && end == originalEndDate) {
                formError = "截止日期不能早于今天"
                errorTick += 1
                return false
            }
        }
        // memberID 由 prepareDefaults 兜底（init 拿不到环境）；保存时再兜一次，
        // 弹层秒开秒存的竞态下不会把 0 当 memberId 入库
        let resolvedMemberID = memberID != 0 ? memberID : (app.session.user?.id ?? 0)
        guard resolvedMemberID != 0 else {
            formError = "请选择付款人"
            errorTick += 1
            return false
        }
        if let start = startDate, let end = endDate, start > end {
            formError = "起始日期不能晚于截止日期"
            errorTick += 1
            return false
        }
        isSaving = true
        defer { isSaving = false }
        let input = RecurringInput(
            type: type,
            amount: amountText,
            categoryId: categoryID,
            memberId: resolvedMemberID,
            frequency: frequency,
            dayOfMonth: dayOfMonth,
            dayOfWeek: frequency == APIConstants.frequencyWeekly ? dayOfWeek : nil,
            monthOfYear: frequency == APIConstants.frequencyYearly ? monthOfYear : nil,
            intervalDays: frequency == APIConstants.frequencyInterval ? intervalDays : nil,
            startDate: startDate,
            endDate: endDate,
            note: note
        )
        do {
            if let editing {
                try await app.services.recurring.update(id: editing.id, input: input)
                app.toast.success("周期账单已更新")
            } else {
                try await app.services.recurring.create(input)
                app.toast.success("周期账单已添加")
            }
            successTick += 1
            // 本期扣款日已到时服务端会立即补记一笔：账单、通知提醒与订阅日历都要跟着刷新
            app.dataChanged(domains: .entriesAccountsRecurring)
            return true
        } catch {
            if (error as? APIError)?.isCancelled == true { return false }
            formError = APIError.message(error)
            errorTick += 1
            return false
        }
    }
}

@MainActor
struct RecurringFormSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var model: RecurringFormModel

    init(rule: Recurring?) {
        _model = State(initialValue: RecurringFormModel(rule: rule))
    }

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Form {
                Section {
                    Picker("收支类型", selection: Binding(
                        get: { model.type },
                        set: { model.changeType(app, $0) }
                    )) {
                        Label("支出", systemImage: "arrow.up.right").tag(EntryType.expense)
                        Label("收入", systemImage: "arrow.down.left").tag(EntryType.income)
                    }
                    .pickerStyle(.segmented)
                    AmountField(model.amountTitle, text: $model.amount)
                }
                Section("选择分类") {
                    categoryGrid(app.session.categories(of: model.type))
                }
                scheduleSection
                Section("备注") {
                    TextField("如：房贷、车贷", text: $model.note)
                        .foregroundStyle(Theme.text)
                        .onChange(of: model.note) { _, newValue in
                            if newValue.count > 200 {
                                model.note = String(newValue.prefix(200))
                            }
                        }
                }
                Section {
                    Text("起始日期留空表示立即生效；扣款日早于起始日的周期不记账，如次年才开始的房租。截止日期留空表示一直有效——如房贷到期日，最后一期之后自动完结。起始与截止都填好后，列表会显示还款进度（已还/剩余金额）。添加或修改后，若本期扣款日已到，会立即补记这一笔（起始日未到的不补）。")
                        .font(.footnote)
                        .foregroundStyle(Theme.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !model.formError.isEmpty {
                    Section {
                        Text(model.formError)
                            .font(.footnote)
                            .foregroundStyle(Theme.danger)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .navigationTitle(model.isEditing ? "编辑周期账单" : "添加周期账单")
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .interactiveDismissDisabled(model.isSaving)
            .sensoryFeedback(.selection, trigger: model.selectionTick)
            .sensoryFeedback(.success, trigger: model.successTick)
            .sensoryFeedback(.error, trigger: model.errorTick)
            .safeAreaInset(edge: .bottom) {
                SheetActionBar(
                    cancelTitle: "取消",
                    saveTitle: model.isSaving ? "保存中…" : "保存",
                    isSaving: model.isSaving,
                    onCancel: { dismiss() },
                    onSave: {
                        KeyboardHelper.dismiss()
                        Task {
                            if await model.save(app) {
                                dismiss()
                            }
                        }
                    }
                )
            }
            .task {
                await app.session.loadCategories()
                model.prepareDefaults(app)
            }
        }
        .presentationDetents([.large])
    }

    // MARK: - 频率与扣款日

    private var scheduleSection: some View {
        @Bindable var model = model
        return Section {
            HStack {
                Text("频率")
                    .foregroundStyle(Theme.text)
                Spacer(minLength: 12)
                Picker("频率", selection: $model.frequency) {
                    Text("每月").tag(APIConstants.frequencyMonthly)
                    Text("每周").tag(APIConstants.frequencyWeekly)
                    Text("每年").tag(APIConstants.frequencyYearly)
                    Text("每 N 天").tag(APIConstants.frequencyInterval)
                }
                .pickerStyle(.menu)
                .labelsHidden()
            }
            dueDayRow
            MemberPicker(title: "付款人", selection: $model.memberID, members: app.session.members)
            optionalDateRow("起始日期", value: $model.startDate, range: Self.startDateBounds) {
                LedgerDate.today()
            }
            optionalDateRow("截止日期", value: $model.endDate, range: endDateRange) {
                // 默认取今天与起始日期较晚者：起始日在未来时不立刻产生 start > end 倒挂
                RecurringFormModel.defaultEndDate(today: LedgerDate.today(), startDate: model.startDate)
            }
        }
    }

    private var isInterval: Bool {
        model.frequency == APIConstants.frequencyInterval
    }

    /// 「扣款日」（间隔频率下是「间隔天数」）：行标题固定，右侧控件随频率变化
    private var dueDayRow: some View {
        @Bindable var model = model
        return HStack {
            Text(isInterval ? "间隔天数" : "扣款日")
                .foregroundStyle(Theme.text)
            Spacer(minLength: 12)
            if isInterval {
                TextField("3", text: $model.intervalDaysText)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .keyboardType(.numberPad)
                    .frame(width: 60)
                    .onChange(of: model.intervalDaysText) { _, newValue in
                        let capped = String(newValue.filter { $0.isNumber }.prefix(3))
                        if capped != newValue {
                            model.intervalDaysText = capped
                        }
                    }
                Text("天一次")
                    .font(.footnote)
                    .foregroundStyle(Theme.textMuted)
            } else if model.frequency == APIConstants.frequencyWeekly {
                numberPicker("每周扣款日", selection: $model.dayOfWeek, count: 7) {
                    "每" + RecurringFormModel.weekdayLabels[$0 - 1]
                }
            } else {
                if model.frequency == APIConstants.frequencyYearly {
                    numberPicker("每年扣款月份", selection: $model.monthOfYear, count: 12) {
                        RecurringFormModel.monthLabels[$0 - 1]
                    }
                }
                // 月频与年频共用 1–28 日（避开各月天数差异）
                numberPicker("扣款日", selection: $model.dayOfMonth, count: 28) { String($0) + " 日" }
            }
        }
    }

    /// 1…count 的整数菜单（星期 / 月份 / 扣款日共用）
    private func numberPicker(_ title: String, selection: Binding<Int>, count: Int,
                              label: @escaping (Int) -> String) -> some View {
        Picker(title, selection: selection) {
            ForEach(1...count, id: \.self) { value in
                Text(label(value)).tag(value)
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
    }

    // MARK: - 起止日期（可选，可清除）

    /// 起始日期可选范围：1900-01-01 … 9999-12-31（可补记历史、也可约定远期生效）
    private static let startDateBounds: ClosedRange<Date> = {
        let lower = LedgerDate.parse("1900-01-01") ?? Date.distantPast
        let upper = LedgerDate.parse("9999-12-31") ?? Date.distantFuture
        return lower...upper
    }()

    /// 截止日期下界：今天（编辑过期规则时保留原截止日期），上界 9999-12-31；max 保证 lower <= upper
    private var endDateRange: ClosedRange<Date> {
        let lowerText = RecurringFormModel.endDateLowerBound(
            today: LedgerDate.today(),
            originalEndDate: model.originalEndDate
        )
        let lower = LedgerDate.parse(lowerText) ?? Date.distantPast
        let upper = LedgerDate.parse("9999-12-31") ?? Date.distantFuture
        return lower...max(lower, upper)
    }

    /// 「起始日期 / 截止日期」行：未设置时是「设置…」文字按钮；设置后是日期选择器 + 「清除」。
    /// defaultText 给出点「设置」时写入的默认日期。
    /// DatePicker 必须注入上海日历 / 时区：默认跟随设备时区，UTC 以西的设备会把
    /// yyyy-MM-dd 解析出的日期回退一天，选「12-31」存成「12-30」
    private func optionalDateRow(_ title: String, value: Binding<String?>,
                                 range: ClosedRange<Date>,
                                 defaultText: @escaping () -> String) -> some View {
        HStack {
            Text(title)
                .foregroundStyle(Theme.text)
            Spacer(minLength: 12)
            if value.wrappedValue != nil {
                DatePicker(title, selection: Binding(
                    get: { value.wrappedValue.flatMap { LedgerDate.parse($0) } ?? Date() },
                    set: { value.wrappedValue = LedgerDate.string(from: $0) }
                ), in: range, displayedComponents: .date)
                    .labelsHidden()
                    .environment(\.calendar, LedgerDate.shanghaiCalendar)
                    .environment(\.timeZone, LedgerDate.shanghai)
                linkButton("清除") { value.wrappedValue = nil }
            } else {
                linkButton("设置" + title) { value.wrappedValue = defaultText() }
            }
        }
    }

    /// 行内文字按钮（44pt 热区）
    private func linkButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.footnote)
                .frame(minHeight: 44)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.primary)
    }

    // MARK: - 分类网格

    private var gridColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 10),
              count: dynamicTypeSize.isAccessibilitySize ? 3 : 5)
    }

    private func categoryGrid(_ categories: [Category]) -> some View {
        LazyVGrid(columns: gridColumns, spacing: 10) {
            ForEach(categories) { category in
                let selected = model.categoryID == category.id
                Button {
                    model.categoryID = category.id
                    model.selectionTick += 1
                } label: {
                    VStack(spacing: 6) {
                        CategoryIconView(name: category.icon, color: category.color, size: 22)
                        Text(category.name)
                            .font(.caption2)
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.chipRadius)
                            .fill(selected ? Theme.primarySoft : Theme.subtleBackground)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.chipRadius)
                            .strokeBorder(selected ? Theme.primary : Theme.borderLight,
                                          lineWidth: selected ? 1.5 : 1)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(category.name)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(.vertical, 4)
    }
}
