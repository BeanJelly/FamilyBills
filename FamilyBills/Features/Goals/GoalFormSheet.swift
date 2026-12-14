import SwiftUI

// 任务 B7 · 储蓄目标新建 / 编辑表单（移植 GoalSettingsView.vue 的底部弹层）
// 目标名称 ≤ 40；目标金额 > 0；目标日期选填（≥ 今天）；备注选填。

@MainActor
@Observable
final class GoalFormModel {
    var name = ""
    var targetAmount = ""
    var hasTargetOn = false
    var targetDate = Date()
    var note = ""
    var isSaving = false
    var formError = ""
    /// 触感反馈计数（成功 / 失败）
    var successTick = 0
    var errorTick = 0

    let editing: SavingsGoal?
    /// 打开表单时既有的目标日期：逾期目标编辑时日期下限取它，保证原日期仍可选
    let originalTargetDate: Date

    init(goal: SavingsGoal?) {
        self.editing = goal
        self.originalTargetDate = goal?.targetOn.flatMap { LedgerDate.parse($0) } ?? Date()
        guard let goal else { return }
        name = goal.name
        targetAmount = Money.compact(goal.targetAmount)
        hasTargetOn = goal.targetOn != nil
        targetDate = goal.targetOn.flatMap { LedgerDate.parse($0) }
            ?? LedgerDate.parse(LedgerDate.today())
            ?? Date()
        note = goal.note ?? ""
    }

    /// 保存成功 → true（调用方据此关闭弹层；列表经 app.dataChanged 自动重载）
    @MainActor func save(_ app: AppModel) async -> Bool {
        guard !isSaving else { return false }
        formError = ""
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedName.isEmpty {
            formError = "请输入目标名称"
            errorTick += 1
            return false
        }
        let trimmedAmount = targetAmount.trimmingCharacters(in: .whitespaces)
        guard Money.isValidAmount(trimmedAmount) else {
            formError = "目标金额须为大于 0 的金额，最多两位小数"
            errorTick += 1
            return false
        }
        isSaving = true
        defer { isSaving = false }
        let input = GoalInput(
            name: trimmedName,
            targetAmount: trimmedAmount,
            targetOn: hasTargetOn ? LedgerDate.string(from: targetDate) : nil,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines),
            version: editing?.version
        )
        do {
            if let editing {
                _ = try await app.services.savings.update(id: editing.id, input: input)
                app.toast.success("目标已更新")
            } else {
                _ = try await app.services.savings.create(input)
                app.toast.success("目标已创建")
            }
            app.dataChanged(domains: .goals)
            successTick += 1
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
struct GoalFormSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var model: GoalFormModel

    /// 今天 00:00（目标日期可选范围的下限）
    private var todayDate: Date {
        LedgerDate.parse(LedgerDate.today()) ?? Date()
    }

    init(goal: SavingsGoal?) {
        _model = State(initialValue: GoalFormModel(goal: goal))
    }

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    nameField
                    amountField
                    targetOnFields
                    noteField
                    if !model.formError.isEmpty {
                        Text(model.formError)
                            .font(.footnote)
                            .foregroundStyle(Theme.danger)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Theme.pageBackground)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(model.editing != nil ? "编辑目标" : "新建储蓄目标")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    closeButton
                }
            }
            .safeAreaInset(edge: .bottom) {
                actions
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Theme.pageBackground.ignoresSafeArea(edges: .bottom))
                    .overlay(alignment: .top) {
                        Rectangle()
                            .fill(Theme.borderLight)
                            .frame(height: 1)
                    }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(model.isSaving)
        .sensoryFeedback(.success, trigger: model.successTick)
        .sensoryFeedback(.error, trigger: model.errorTick)
    }

    private var closeButton: some View {
        Button {
            dismiss()
        } label: {
            Image(systemName: "xmark")
                .font(.subheadline)
                .foregroundStyle(Theme.textSecondary)
        }
        .buttonStyle(.plain)
        .frame(minWidth: 44, minHeight: 44)
        .disabled(model.isSaving)
        .accessibilityLabel("关闭")
    }

    private var nameField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("目标名称")
                .font(.subheadline)
                .foregroundStyle(Theme.textSecondary)
            TextField("如：去北海道看雪", text: Binding(
                get: { model.name },
                set: { model.name = String($0.prefix(40)) }
            ))
            .font(.body)
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: Theme.chipRadius)
                    .fill(Theme.insetBackground)
            )
        }
    }

    private var amountField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("目标金额")
                .font(.subheadline)
                .foregroundStyle(Theme.textSecondary)
            Text("达成 = 累计存入达到这个数")
                .font(.caption2)
                .foregroundStyle(Theme.textMuted)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("¥")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Theme.textHeading)
                TextField("如 20000", text: Binding(
                    get: { model.targetAmount },
                    set: { model.targetAmount = String($0.prefix(11)) }
                ))
                .font(.body)
                .monospacedDigit()
                .foregroundStyle(Theme.text)
                .keyboardType(.decimalPad)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Theme.chipRadius)
                    .fill(Theme.insetBackground)
            )
        }
    }

    /// 目标日期：选填 → 开关 + 日期行（≥ 今天）
    private var targetOnFields: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("目标日期（选填，用于倒计时提醒）", isOn: $model.hasTargetOn)
                .font(.subheadline)
                .foregroundStyle(Theme.text)
            if model.hasTargetOn {
                DateField("目标日期", date: Binding(
                    get: { model.targetDate },
                    set: { model.targetDate = $0 }
                // 下限取「今天 / 原日期」较早者：逾期目标的原日期不被顶掉
                ), in: min(todayDate, model.originalTargetDate) ... Date.distantFuture)
            }
        }
    }

    private var noteField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("备注（选填）")
                .font(.subheadline)
                .foregroundStyle(Theme.textSecondary)
            TextField("选填", text: Binding(
                get: { model.note },
                set: { model.note = String($0.prefix(200)) }
            ))
            .font(.body)
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: Theme.chipRadius)
                    .fill(Theme.insetBackground)
            )
        }
    }

    private var actions: some View {
        HStack(spacing: 10) {
            Button {
                dismiss()
            } label: {
                Text("取消")
                    .font(.body.weight(.semibold))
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
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.onPrimary)
                }
                .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.glassProminent)
            .tint(Theme.primary)
            // 只锁保存进行中；空名称 / 非法金额交给 save() 的校验给 formError，按钮禁死会让错误提示永远出不来
            .disabled(model.isSaving)
        }
    }
}
