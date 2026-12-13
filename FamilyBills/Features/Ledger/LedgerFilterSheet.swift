import SwiftUI

// 任务 B1 · 筛选 Sheet（移植 LedgerView.vue 的 .filter-panel）。
// 全部条件先落本地草稿，「完成」才校验并写回模型生效（列表不在半途抖动）；
// 校验错误行内展示（嵌套 Sheet 里主窗口 Toast 不可见）。「清除条件」= 复位模型与草稿。

@MainActor struct LedgerFilterSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let model: LedgerModel

    // —— 本地草稿：与模型字段一一对应，「完成」时整体写回 ——
    @State private var type: EntryType?
    @State private var categoryID: Int?
    @State private var memberID: Int?
    @State private var beneficiary: String?
    @State private var accountID: Int?
    @State private var tagID: Int?
    @State private var dateStart: Date
    @State private var dateEnd: Date
    @State private var amountMin: String
    @State private var amountMax: String
    /// 行内错误文案（空 = 无错误）
    @State private var formError = ""

    init(model: LedgerModel) {
        self.model = model
        _type = State(initialValue: model.type)
        _categoryID = State(initialValue: model.categoryID)
        _memberID = State(initialValue: model.memberID)
        _beneficiary = State(initialValue: model.beneficiary)
        _accountID = State(initialValue: model.accountID)
        _tagID = State(initialValue: model.tagID)
        let monthRange = LedgerDate.monthRange(model.month)
        _dateStart = State(initialValue: LedgerDate.parse(model.dateStartDraft)
            ?? LedgerDate.parse(monthRange.start) ?? Date())
        _dateEnd = State(initialValue: LedgerDate.parse(model.dateEndDraft)
            ?? LedgerDate.parse(monthRange.end) ?? Date())
        _amountMin = State(initialValue: model.amountMinDraft)
        _amountMax = State(initialValue: model.amountMaxDraft)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("条件") {
                    typeRow
                    categoryRow
                    memberRow
                    beneficiaryRow
                    accountRow
                    tagRow
                }
                Section("区间") {
                    dateStartRow
                    dateEndRow
                    amountMinRow
                    amountMaxRow
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("筛选账单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .medium))
                    }
                    .accessibilityLabel("关闭筛选")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("清除条件") {
                        clearDrafts()
                    }
                    .foregroundColor(Theme.primary)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") {
                        dismissKeyboard()
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 10) {
                    if !formError.isEmpty {
                        Text(formError)
                            .font(.footnote)
                            .foregroundColor(Theme.danger)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Button {
                        applyDrafts()
                    } label: {
                        Text("完成")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
                // 内容会从按钮栏下面滚过：实底铺到屏幕底边，顶部一条细线
                .background(Theme.pageBackground.ignoresSafeArea(edges: .bottom))
                .overlay(alignment: .top) {
                    Rectangle()
                        .fill(Theme.borderLight)
                        .frame(height: 1)
                }
            }
            .task { await model.loadFilterOptions(app) }
            // 类型变化后分类不在列表则清空（同 Web 端 watch(type)，作用于草稿）
            .onChange(of: type) { _, newType in
                if let current = categoryID,
                   !filterCategories(for: newType).contains(where: { $0.id == current }) {
                    categoryID = nil
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: - 草稿生效 / 复位

    /// 「完成」才把草稿写回模型：选择条件直接生效，日期 / 金额走模型校验，错误行内展示
    private func applyDrafts() {
        model.type = type
        model.categoryID = categoryID
        model.memberID = memberID
        model.beneficiary = beneficiary
        model.accountID = accountID
        model.tagID = tagID
        model.dateStartDraft = LedgerDate.string(from: dateStart)
        model.dateEndDraft = LedgerDate.string(from: dateEnd)
        let dateError = model.applyDateDraft(app)
        model.amountMinDraft = amountMin.trimmingCharacters(in: .whitespaces)
        model.amountMaxDraft = amountMax.trimmingCharacters(in: .whitespaces)
        let amountError = model.applyAmountDraft(app)
        if let firstError = dateError ?? amountError {
            formError = firstError
            return
        }
        formError = ""
        dismiss()
    }

    /// 「清除条件」：模型复位 + 本地草稿同步复位（面板保持打开，可继续重选）
    private func clearDrafts() {
        model.resetFilters()
        type = model.type
        categoryID = model.categoryID
        memberID = model.memberID
        beneficiary = model.beneficiary
        accountID = model.accountID
        tagID = model.tagID
        dateStart = LedgerDate.parse(LedgerDate.monthRange(model.month).start) ?? Date()
        dateEnd = LedgerDate.parse(LedgerDate.monthRange(model.month).end) ?? Date()
        amountMin = model.amountMinDraft
        amountMax = model.amountMaxDraft
        formError = ""
    }

    /// 收起数字键盘（decimalPad 没有回车键，靠「完成」/ 下滑手势收起）
    private func dismissKeyboard() {
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    // MARK: - 条件行

    private var typeRow: some View {
        HStack {
            Text("收支类型").foregroundColor(Theme.text)
            Spacer(minLength: 12)
            Picker("收支类型", selection: typeBinding) {
                Text("全部类型").tag("")
                Text("支出").tag(EntryType.expense.rawValue)
                Text("收入").tag(EntryType.income.rawValue)
            }
            .pickerStyle(.menu)
        }
    }

    private var categoryRow: some View {
        HStack {
            Text("分类").foregroundColor(Theme.text)
            Spacer(minLength: 12)
            Picker("分类", selection: categoryBinding) {
                Text("全部分类").tag(0)
                ForEach(filterCategories(for: type)) { category in
                    Text(category.name).tag(category.id)
                }
            }
            .pickerStyle(.menu)
        }
    }

    private var memberRow: some View {
        HStack {
            Text("收付款人").foregroundColor(Theme.text)
            Spacer(minLength: 12)
            Picker("收付款人", selection: memberBinding) {
                Text("全部成员").tag(0)
                ForEach(app.session.members) { member in
                    Text(member.nickname).tag(member.id)
                }
            }
            .pickerStyle(.menu)
        }
    }

    private var beneficiaryRow: some View {
        HStack {
            Text("归属").foregroundColor(Theme.text)
            Spacer(minLength: 12)
            Picker("归属", selection: beneficiaryBinding) {
                Text("全部归属").tag("")
                ForEach(Beneficiary.options(app.session.members)) { option in
                    Text(option.label).tag(option.key)
                }
            }
            .pickerStyle(.menu)
        }
    }

    private var accountRow: some View {
        HStack {
            Text("资金账户").foregroundColor(Theme.text)
            Spacer(minLength: 12)
            Picker("资金账户", selection: accountBinding) {
                Text("全部账户").tag(0)
                ForEach(model.accountOptions) { option in
                    Text(option.type == .credit ? option.name + " · 信用卡" : option.name).tag(option.id)
                }
            }
            .pickerStyle(.menu)
        }
    }

    private var tagRow: some View {
        HStack {
            Text("标签").foregroundColor(Theme.text)
            Spacer(minLength: 12)
            Picker("标签", selection: tagBinding) {
                Text("全部标签").tag(0)
                ForEach(model.tagOptions) { tag in
                    Text("#" + tag.name + "（" + String(tag.usage) + "）").tag(tag.id)
                }
            }
            .pickerStyle(.menu)
        }
    }

    // MARK: - 区间行（草稿）

    private var dateStartRow: some View {
        HStack {
            Text("开始日期").foregroundColor(Theme.text)
            Spacer(minLength: 12)
            DatePicker("开始日期", selection: $dateStart, in: dateBounds,
                       displayedComponents: .date)
                .labelsHidden()
        }
    }

    private var dateEndRow: some View {
        HStack {
            Text("结束日期").foregroundColor(Theme.text)
            Spacer(minLength: 12)
            DatePicker("结束日期", selection: $dateEnd, in: dateBounds,
                       displayedComponents: .date)
                .labelsHidden()
        }
    }

    private var amountMinRow: some View {
        AmountField("金额下限", text: $amountMin, placeholder: "0.00（不限）")
    }

    private var amountMaxRow: some View {
        AmountField("金额上限", text: $amountMax, placeholder: "不限")
    }

    // MARK: - 绑定（可选项用哨兵 0 / "" 再映射到本地草稿）

    private var typeBinding: Binding<String> {
        Binding(
            get: { type?.rawValue ?? "" },
            set: { type = EntryType(rawValue: $0) }
        )
    }

    private var categoryBinding: Binding<Int> {
        Binding(
            get: { categoryID ?? 0 },
            set: { categoryID = $0 == 0 ? nil : $0 }
        )
    }

    private var memberBinding: Binding<Int> {
        Binding(
            get: { memberID ?? 0 },
            set: { memberID = $0 == 0 ? nil : $0 }
        )
    }

    private var beneficiaryBinding: Binding<String> {
        Binding(
            get: { beneficiary ?? "" },
            set: { beneficiary = $0.isEmpty ? nil : $0 }
        )
    }

    private var accountBinding: Binding<Int> {
        Binding(
            get: { accountID ?? 0 },
            set: { accountID = $0 == 0 ? nil : $0 }
        )
    }

    private var tagBinding: Binding<Int> {
        Binding(
            get: { tagID ?? 0 },
            set: { tagID = $0 == 0 ? nil : $0 }
        )
    }

    // MARK: - 日期边界

    private var dateBounds: ClosedRange<Date> {
        let lower = LedgerDate.parse("1900-01-01") ?? Date(timeIntervalSince1970: 0)
        let upper = LedgerDate.parse("9999-12-31") ?? Date()
        return lower...upper
    }

    // MARK: - 分类选项（随类型过滤）

    private func filterCategories(for type: EntryType?) -> [Category] {
        app.session.categories.filter { category in
            type == nil || category.type == type
        }
    }
}
