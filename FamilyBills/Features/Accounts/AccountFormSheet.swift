import SwiftUI

// 任务 B6 · 账户表单 Sheet（移植 Web 端 AccountManager.vue 的编辑弹层）。
// 名称 ≤ 20；类型分段（资产账户 / 信用卡）；信用卡账单日 1–28 / 还款日 1–31；
// 图标 7 选；期初余额按类型给出不同提示；校验失败行内提示。

@MainActor
@Observable
final class AccountFormModel {
    static let iconChoices = ["wallet", "message-circle", "smartphone", "credit-card",
                              "banknote", "piggy-bank", "landmark"]

    var name = ""
    var icon = "wallet"
    var initialBalanceText = ""
    var type: AccountType = .asset
    var statementDay = 5
    var dueDay = 24
    var isSaving = false
    var formError = ""
    var successTick = 0
    var errorTick = 0
    var selectionTick = 0

    @ObservationIgnored private let editing: Account?

    init(account: Account?) {
        editing = account
        guard let account else { return }
        name = account.name
        icon = account.icon
        initialBalanceText = Money.plain(account.initialBalance)
        type = account.type
        statementDay = account.statementDay ?? 5
        dueDay = account.dueDay ?? 24
    }

    var isEditing: Bool { editing != nil }

    /// 「上次对账：…（调整 ±¥…）」（编辑态且 lastReconciledAt 非空才显示）
    var lastReconciledText: String? {
        guard let date = editing?.lastReconciledAt else { return nil }
        var text = "上次对账：" + LedgerDate.timestamp(date)
        if let adjustment = editing?.lastReconciledAdjustment {
            text += "（调整 " + (adjustment >= 0 ? "+" : "−") + "¥" + Money.format(adjustment.absolute) + "）"
        }
        return text
    }

    /// 期初余额提示（按类型不同，同 Web 端 field-hint）
    var initialBalanceHint: String {
        if type == .credit {
            return "开始记账时这张卡的余额，欠款填负数（如已欠 3500 填 -3500），与「对账」口径一致"
        }
        return "第一次使用时账户里已有的钱（可为负）"
    }

    @MainActor func save(_ app: AppModel) async -> Bool {
        guard !isSaving else { return false }
        formError = ""
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedName.isEmpty {
            formError = "请输入账户名称"
            errorTick += 1
            return false
        }
        let balanceText = initialBalanceText.trimmingCharacters(in: .whitespaces)
        if !balanceText.isEmpty && !Money.isDecimalText(balanceText) {
            formError = "期初余额最多两位小数"
            errorTick += 1
            return false
        }
        isSaving = true
        defer { isSaving = false }
        let input = AccountInput(
            name: trimmedName,
            icon: icon,
            initialBalance: balanceText.isEmpty ? "0" : balanceText,
            type: type,
            statementDay: type == .credit ? statementDay : nil,
            dueDay: type == .credit ? dueDay : nil
        )
        do {
            if let editing {
                try await app.services.accounts.update(id: editing.id, input: input)
                app.toast.success("账户已更新")
            } else {
                try await app.services.accounts.create(input)
                app.toast.success("账户已添加")
            }
            successTick += 1
            app.dataChanged(domains: .accounts)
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
struct AccountFormSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var model: AccountFormModel
    private let editing: Account?

    init(account: Account?) {
        editing = account
        _model = State(initialValue: AccountFormModel(account: account))
    }

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Form {
                Section {
                    TextField("如：微信零钱、招行储蓄卡", text: $model.name)
                        .foregroundStyle(Theme.text)
                        .onChange(of: model.name) { _, newValue in
                            if newValue.count > 20 {
                                model.name = String(newValue.prefix(20))
                            }
                        }
                } header: {
                    Text("账户名称")
                }
                typeSection
                iconSection
                Section {
                    // 期初余额可为负数（信用卡欠款），decimalPad 无负号 → 用带标点数字键盘
                    HStack {
                        Text("期初余额")
                            .foregroundColor(Theme.text)
                        Spacer(minLength: 12)
                        TextField("0.00", text: $model.initialBalanceText)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .keyboardType(.numbersAndPunctuation)
                    }
                } header: {
                    Text("期初余额")
                } footer: {
                    Text(model.initialBalanceHint)
                }
                if let reconciledText = model.lastReconciledText {
                    Section {
                        Text(reconciledText)
                            .font(.footnote)
                            .monospacedDigit()
                            .foregroundStyle(Theme.textMuted)
                            .privacyRedacted()
                    }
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
            .navigationTitle(editing != nil ? "编辑账户" : "添加账户")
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
                        }
                        .foregroundStyle(Theme.onPrimary)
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
        }
        .presentationDetents([.large])
    }

    // MARK: - 类型与信用卡日

    private var typeSection: some View {
        @Bindable var model = model
        return Section {
            Picker("账户类型", selection: $model.type) {
                Label("资产账户", systemImage: "wallet.pass.fill").tag(AccountType.asset)
                Label("信用卡", systemImage: "creditcard.fill").tag(AccountType.credit)
            }
            .pickerStyle(.segmented)
            .onChange(of: model.type) { _, _ in
                model.selectionTick += 1
            }
            if model.type == .credit {
                Text("信用卡 = 负债账户：刷卡消费照常记支出（付款账户选这张卡），还款用「转账」还进卡里，不会重复计支出。")
                    .font(.footnote)
                    .foregroundStyle(Theme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                Picker("账单日", selection: $model.statementDay) {
                    ForEach(1...28, id: \.self) { day in
                        Text(String(day) + " 日").tag(day)
                    }
                }
                .pickerStyle(.menu)
                Picker("还款日", selection: $model.dueDay) {
                    ForEach(1...31, id: \.self) { day in
                        Text(String(day) + " 日").tag(day)
                    }
                }
                .pickerStyle(.menu)
                Text("每张卡的账单日不一样没关系，账单和还款日倒计时按各卡自己的日期切分。")
                    .font(.footnote)
                    .foregroundStyle(Theme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - 图标

    private var iconSection: some View {
        Section {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 48), spacing: 10)], spacing: 10) {
                ForEach(AccountFormModel.iconChoices, id: \.self) { icon in
                    let selected = model.icon == icon
                    Button {
                        model.icon = icon
                        model.selectionTick += 1
                    } label: {
                        CategoryIconView(name: icon, size: 20)
                            .frame(maxWidth: .infinity, minHeight: 44)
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
        } header: {
            Text("图标")
        }
    }
}
