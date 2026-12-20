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
    /// 用户是否真的动过日期草稿：没动就「完成」时不写回日期——保存其它筛选（如收付款人）
    /// 不会把「全部日期 / 自定义区间」无声打回当月
    @State private var datesTouched = false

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
                    AsyncActionButton(title: "完成") {
                        applyDrafts()
                    }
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

    /// 「完成」先全量本地校验日期与金额，全部合法后再原子写回模型（避免校验失败半途污染筛选状态）
    private func applyDrafts() {
        let startText = LedgerDate.string(from: dateStart)
        let endText = LedgerDate.string(from: dateEnd)
        if !LedgerDate.isValidDate(startText) || !LedgerDate.isValidDate(endText) {
            formError = "日期格式不正确"
            return
        }
        if startText > endText {
            formError = "开始日期不能晚于结束日期"
            return
        }
        let minText = amountMin.trimmingCharacters(in: .whitespaces)
        let maxText = amountMax.trimmingCharacters(in: .whitespaces)
        func validAmount(_ value: String) -> Bool {
            value.isEmpty || (!value.hasPrefix("-") && Money.isDecimalText(value))
        }
        if !validAmount(minText) || !validAmount(maxText) {
            formError = "金额区间最多两位小数"
            return
        }
        if let minValue = Money.parse(minText), let maxValue = Money.parse(maxText), minValue > maxValue {
            formError = "金额下限不能大于上限"
            return
        }

        // 全部校验通过：原子写回模型。日期草稿没被改过就不写——保住已生效的区间 / 全部日期
        model.type = type
        model.categoryID = categoryID
        model.memberID = memberID
        model.beneficiary = beneficiary
        model.accountID = accountID
        model.tagID = tagID
        if datesTouched {
            model.dateStartDraft = startText
            model.dateEndDraft = endText
            _ = model.applyDateDraft(app)
        }
        model.amountMinDraft = minText
        model.amountMaxDraft = maxText
        _ = model.applyAmountDraft(app)
        formError = ""
        dismiss()
    }

    /// 「清除条件」：只复位本 Sheet 的本地草稿（模型在「完成」时才整体写回生效，直接下滑关闭不误清）。
    /// 日期复位视为有意修改：完成后会写回当月整月并清掉自定义区间与「全部日期」
    private func clearDrafts() {
        type = nil
        categoryID = nil
        memberID = nil
        beneficiary = nil
        accountID = nil
        tagID = nil
        dateStart = LedgerDate.parse(LedgerDate.monthRange(model.month).start) ?? Date()
        dateEnd = LedgerDate.parse(LedgerDate.monthRange(model.month).end) ?? Date()
        amountMin = ""
        amountMax = ""
        datesTouched = true
        formError = ""
    }

    /// 收起数字键盘（decimalPad 没有回车键，靠「完成」/ 下滑手势收起）
    private func dismissKeyboard() {
        KeyboardHelper.dismiss()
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
        DateField("开始日期", date: dateStartBinding, in: Self.dateBounds)
    }

    private var dateEndRow: some View {
        DateField("结束日期", date: dateEndBinding, in: Self.dateBounds)
    }

    /// 日期选择器的绑定：任何改动都标记「动过日期草稿」（「完成」时才会写回模型）
    private var dateStartBinding: Binding<Date> {
        Binding(
            get: { dateStart },
            set: {
                dateStart = $0
                datesTouched = true
            }
        )
    }

    private var dateEndBinding: Binding<Date> {
        Binding(
            get: { dateEnd },
            set: {
                dateEnd = $0
                datesTouched = true
            }
        )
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

    private static let dateBounds: ClosedRange<Date> = {
        let lower = LedgerDate.parse("1900-01-01") ?? Date(timeIntervalSince1970: 0)
        let upper = LedgerDate.parse("9999-12-31") ?? Date()
        return lower...upper
    }()

    // MARK: - 分类选项（随类型过滤）

    private func filterCategories(for type: EntryType?) -> [Category] {
        app.session.categories.filter { category in
            type == nil || category.type == type
        }
    }
}
