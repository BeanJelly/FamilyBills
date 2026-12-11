import SwiftUI

// 任务 B1 · 筛选 Sheet（移植 LedgerView.vue 的 .filter-panel）。
// 类型 / 分类 / 成员 / 归属 / 账户 / 标签直接绑定已生效条件（即改即生效）；
// 日期与金额区间是草稿，「完成」时校验并生效。「清除条件」= resetFilters()。

@MainActor struct LedgerFilterSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: LedgerModel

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
                ToolbarItem(placement: .topBarLeading) {
                    Button("清除条件") {
                        model.resetFilters()
                    }
                    .foregroundColor(Theme.primary)
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    let dateOK = model.applyDateDraft(app)
                    let amountOK = model.applyAmountDraft(app)
                    if dateOK && amountOK {
                        dismiss()
                    }
                } label: {
                    Text("完成")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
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
            // 类型变化后分类不在列表则清空（同 Web 端 watch(type)）
            .onChange(of: model.type) { _, newType in
                if let categoryID = model.categoryID,
                   !filterCategories(for: newType).contains(where: { $0.id == categoryID }) {
                    model.categoryID = nil
                }
            }
        }
        .presentationDetents([.medium, .large])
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
                ForEach(filterCategories(for: model.type)) { category in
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
            DatePicker("开始日期", selection: dateStartBinding, in: dateBounds,
                       displayedComponents: .date)
                .labelsHidden()
        }
    }

    private var dateEndRow: some View {
        HStack {
            Text("结束日期").foregroundColor(Theme.text)
            Spacer(minLength: 12)
            DatePicker("结束日期", selection: dateEndBinding, in: dateBounds,
                       displayedComponents: .date)
                .labelsHidden()
        }
    }

    private var amountMinRow: some View {
        AmountField("金额下限", text: $model.amountMinDraft, placeholder: "0.00（不限）")
    }

    private var amountMaxRow: some View {
        AmountField("金额上限", text: $model.amountMaxDraft, placeholder: "不限")
    }

    // MARK: - 绑定（可选项用哨兵 0 / "" 再映射）

    private var typeBinding: Binding<String> {
        Binding(
            get: { model.type?.rawValue ?? "" },
            set: { model.type = EntryType(rawValue: $0) }
        )
    }

    private var categoryBinding: Binding<Int> {
        Binding(
            get: { model.categoryID ?? 0 },
            set: { model.categoryID = $0 == 0 ? nil : $0 }
        )
    }

    private var memberBinding: Binding<Int> {
        Binding(
            get: { model.memberID ?? 0 },
            set: { model.memberID = $0 == 0 ? nil : $0 }
        )
    }

    private var beneficiaryBinding: Binding<String> {
        Binding(
            get: { model.beneficiary ?? "" },
            set: { model.beneficiary = $0.isEmpty ? nil : $0 }
        )
    }

    private var accountBinding: Binding<Int> {
        Binding(
            get: { model.accountID ?? 0 },
            set: { model.accountID = $0 == 0 ? nil : $0 }
        )
    }

    private var tagBinding: Binding<Int> {
        Binding(
            get: { model.tagID ?? 0 },
            set: { model.tagID = $0 == 0 ? nil : $0 }
        )
    }

    // MARK: - 日期草稿 ↔ Date

    private var dateBounds: ClosedRange<Date> {
        let lower = LedgerDate.parse("1900-01-01") ?? Date(timeIntervalSince1970: 0)
        let upper = LedgerDate.parse("9999-12-31") ?? Date()
        return lower...upper
    }

    private var monthStartDate: Date {
        LedgerDate.parse(LedgerDate.monthRange(model.month).start) ?? Date()
    }

    private var monthEndDate: Date {
        LedgerDate.parse(LedgerDate.monthRange(model.month).end) ?? Date()
    }

    private var dateStartBinding: Binding<Date> {
        Binding(
            get: { LedgerDate.parse(model.dateStartDraft) ?? monthStartDate },
            set: { model.dateStartDraft = LedgerDate.string(from: $0) }
        )
    }

    private var dateEndBinding: Binding<Date> {
        Binding(
            get: { LedgerDate.parse(model.dateEndDraft) ?? monthEndDate },
            set: { model.dateEndDraft = LedgerDate.string(from: $0) }
        )
    }

    // MARK: - 分类选项（随类型过滤）

    private func filterCategories(for type: EntryType?) -> [Category] {
        app.session.categories.filter { category in
            type == nil || category.type == type
        }
    }
}
