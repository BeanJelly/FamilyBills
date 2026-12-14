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
            formError = "截止日期不能早于今天"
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
            memberId: memberID,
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
            app.dataChanged(domains: .recurring)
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
    private let editing: Recurring?

    init(rule: Recurring?) {
        editing = rule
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
            .navigationTitle(editing != nil ? "编辑周期账单" : "添加周期账单")
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .interactiveDismissDisabled(model.isSaving)
            .sensoryFeedback(.selection, trigger: model.selectionTick)
            .sensoryFeedback(.success, trigger: model.successTick)
            .sensoryFeedback(.error, trigger: model.errorTick)
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 10) {
                    Button {
                        dismiss()
                    } label: {
                        Text("取消")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.glass)
                    .disabled(model.isSaving)
                    Button {
                        Task {
                            if await model.save(app) {
                                dismiss()
                            }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            if model.isSaving {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(Theme.onPrimary)
                            }
                            Text(model.isSaving ? "保存中…" : "保存")
                                .foregroundStyle(Theme.onPrimary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(Theme.primary)
                    .disabled(model.isSaving)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 8)
                .background(Theme.pageBackground.ignoresSafeArea(edges: .bottom))
                .overlay(alignment: .top) {
                    Rectangle()
                        .fill(Theme.borderLight)
                        .frame(height: 1)
                }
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
            startDateRow
            endDateRow
        }
    }

    @ViewBuilder
    private var dueDayRow: some View {
        @Bindable var model = model
        if model.frequency == APIConstants.frequencyWeekly {
            HStack {
                Text("扣款日")
                    .foregroundStyle(Theme.text)
                Spacer(minLength: 12)
                Picker("每周扣款日", selection: $model.dayOfWeek) {
                    ForEach(1...7, id: \.self) { index in
                        Text("每" + RecurringFormModel.weekdayLabels[index - 1]).tag(index)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
            }
        } else if model.frequency == APIConstants.frequencyYearly {
            HStack {
                Text("扣款日")
                    .foregroundStyle(Theme.text)
                Spacer(minLength: 12)
                Picker("每年扣款月份", selection: $model.monthOfYear) {
                    ForEach(1...12, id: \.self) { month in
                        Text(RecurringFormModel.monthLabels[month - 1]).tag(month)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                Picker("每年扣款日", selection: $model.dayOfMonth) {
                    ForEach(1...28, id: \.self) { day in
                        Text(String(day) + " 日").tag(day)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
            }
        } else if model.frequency == APIConstants.frequencyInterval {
            HStack {
                Text("间隔天数")
                    .foregroundStyle(Theme.text)
                Spacer(minLength: 12)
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
            }
        } else {
            HStack {
                Text("扣款日")
                    .foregroundStyle(Theme.text)
                Spacer(minLength: 12)
                Picker("每月扣款日", selection: $model.dayOfMonth) {
                    ForEach(1...28, id: \.self) { day in
                        Text(String(day) + " 日").tag(day)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
            }
        }
    }

    // MARK: - 起止日期（可选，可清除）

    private var startBinding: Binding<Date> {
        Binding(
            get: { model.startDate.flatMap { LedgerDate.parse($0) } ?? Date() },
            set: { model.startDate = LedgerDate.string(from: $0) }
        )
    }

    /// 起始日期可选范围：1900-01-01 … 9999-12-31（可补记历史、也可约定远期生效）
    private var startDateBounds: ClosedRange<Date> {
        let lower = LedgerDate.parse("1900-01-01") ?? Date.distantPast
        let upper = LedgerDate.parse("9999-12-31") ?? Date.distantFuture
        return lower...upper
    }

    private var endBinding: Binding<Date> {
        Binding(
            get: { model.endDate.flatMap { LedgerDate.parse($0) } ?? Date() },
            set: { model.endDate = LedgerDate.string(from: $0) }
        )
    }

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

    private var startDateRow: some View {
        HStack {
            Text("起始日期")
                .foregroundStyle(Theme.text)
            Spacer(minLength: 12)
            if model.startDate != nil {
                DatePicker("起始日期", selection: startBinding, in: startDateBounds,
                           displayedComponents: .date)
                    .labelsHidden()
                Button {
                    model.startDate = nil
                } label: {
                    Text("清除")
                        .font(.footnote)
                        .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.primary)
            } else {
                Button {
                    model.startDate = LedgerDate.today()
                } label: {
                    Text("设置起始日期")
                        .font(.footnote)
                        .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.primary)
            }
        }
    }

    private var endDateRow: some View {
        HStack {
            Text("截止日期")
                .foregroundStyle(Theme.text)
            Spacer(minLength: 12)
            if model.endDate != nil {
                DatePicker("截止日期", selection: endBinding, in: endDateRange, displayedComponents: .date)
                    .labelsHidden()
                Button {
                    model.endDate = nil
                } label: {
                    Text("清除")
                        .font(.footnote)
                        .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.primary)
            } else {
                Button {
                    // 默认取今天与起始日期较晚者：起始日在未来时不立刻产生 start > end 倒挂
                    model.endDate = RecurringFormModel.defaultEndDate(
                        today: LedgerDate.today(),
                        startDate: model.startDate
                    )
                } label: {
                    Text("设置截止日期")
                        .font(.footnote)
                        .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.primary)
            }
        }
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
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 4)
    }
}
