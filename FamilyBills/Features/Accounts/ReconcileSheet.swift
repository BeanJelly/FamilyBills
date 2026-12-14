import SwiftUI

// 任务 B6 · 一键对账 Sheet（移植 Web 端 AccountManager.vue 的对账弹层）。
// 输入当前真实余额（允许负数）→ 实时预览将调整的金额（差额并入期初余额）→ reconcile。

@MainActor
@Observable
final class ReconcileModel {
    let account: Account
    var draft = ""
    var isSaving = false
    var formError = ""
    var successTick = 0
    var errorTick = 0

    init(account: Account) {
        self.account = account
    }

    /// 合法输入 → 将调整的金额（真实余额 − 系统余额；负数表示调低）
    var adjustment: Decimal? {
        let text = draft.trimmingCharacters(in: .whitespaces)
        guard Money.isDecimalText(text), let value = Money.parse(text) else { return nil }
        return value - account.balance
    }

    @MainActor func submit(_ app: AppModel) async -> Bool {
        guard !isSaving else { return false }
        let text = draft.trimmingCharacters(in: .whitespaces)
        guard Money.isDecimalText(text) else {
            formError = "请输入当前真实余额（最多两位小数）"
            errorTick += 1
            return false
        }
        formError = ""
        isSaving = true
        defer { isSaving = false }
        do {
            let updated = try await app.services.accounts.reconcile(id: account.id, currentBalance: text)
            successTick += 1
            app.dataChanged(domains: .accounts)
            app.toast.success("已校准，当前 ¥" + Money.format(updated.balance))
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
struct ReconcileSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var model: ReconcileModel

    init(account: Account) {
        _model = State(initialValue: ReconcileModel(account: account))
    }

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Form {
                Section {
                    // 只打码带金额的那一句；引导说明保持可读，不再整段一起变占位符
                    VStack(alignment: .leading, spacing: 4) {
                        Text("系统当前记的余额是 " + Money.signed(model.account.balance) + "。")
                            .font(.footnote)
                            .monospacedDigit()
                            .foregroundStyle(Theme.textMuted)
                            .privacyRedacted()
                        Text("打开对应 App 看一眼真实余额，填进来即可自动校准——不会产生任何账目，不影响收支统计。")
                            .font(.footnote)
                            .foregroundStyle(Theme.textMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    // 真实余额可为负数（欠款卡），decimalPad 无负号 → 用带标点数字键盘
                    HStack {
                        Text("当前真实余额")
                            .foregroundColor(Theme.text)
                        Spacer(minLength: 12)
                        TextField("如 386.50 或 -120", text: $model.draft)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .keyboardType(.numbersAndPunctuation)
                    }
                    if let adjustment = model.adjustment {
                        Text("将调整 " + (adjustment >= 0 ? "+" : "−") + "¥" + Money.format(adjustment.absolute)
                             + "（差额并入期初余额）")
                            .font(.footnote)
                            .monospacedDigit()
                            .foregroundStyle(Theme.primary)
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
            .navigationTitle("对账「" + model.account.name + "」")
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .interactiveDismissDisabled(model.isSaving)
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
                            if await model.submit(app) {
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
                            Text(model.isSaving ? "校准中…" : "校准")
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
        .presentationDetents([.medium, .large])
    }
}
