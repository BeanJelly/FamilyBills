import SwiftUI

// 任务 B3 · 退款登记根级 Sheet（移植 components/RecoveryEditor.vue）。
// 顶部来源摘要常显可退上限；表单保存成功后保留弹层、清空金额备注并换新 requestId；
// DUPLICATE_RECOVERY_SUSPECTED 走确认后 force 重提；已登记退款列表支持撤销 / 解除关联。

@MainActor
@Observable
final class RecoveryEditorModel {
    let source: Entry
    private(set) var settlement: SettlementView?
    private(set) var settlementLoading = false
    private(set) var accounts: [AccountOption] = []
    var amount = ""
    var occurredDate = Date()
    var memberID = 0
    var accountID: Int?
    var note = ""
    var formError = ""
    private(set) var submitting = false
    private(set) var acting = false
    /// 结算（可退额度）加载失败的原因；非空且结算未就绪时不再按原支出全额兜底
    private(set) var settlementError = ""
    var confirmDuplicate = false
    /// 待确认撤销 / 解除关联的退款
    var confirmCancel: RefundSummary?
    var confirmUnlink: RefundSummary?
    // 触觉反馈计数（保存 / 撤销 / 失败）
    private(set) var successTick = 0
    private(set) var errorTick = 0

    @ObservationIgnored private var requestID = ""

    init(source: Entry) {
        self.source = source
    }

    var limit: Decimal { settlement?.availableRefund ?? source.amount }

    /// 保存 / 撤销 / 解除关联互斥：三者同时只允许一个在途
    var isBusy: Bool { submitting || acting }

    var limitLabel: String {
        if settlementLoading { return "正在获取额度…" }
        if settlement == nil { return "可退额度暂不可用" }
        return "本次最多可退 ¥" + Money.format(max(limit, 0))
    }

    /// 到账日期范围：原支出发生日 … 今天全天（上限补到 23:59:59，与 EntryEditorSheet 一致；
    /// max 防止原支出日在未来时 ClosedRange 崩溃）
    var dateRange: ClosedRange<Date> {
        let lower = LedgerDate.parse(source.occurredOn) ?? Date.distantPast
        let upper = (LedgerDate.parse(LedgerDate.today()) ?? Date()).addingTimeInterval(86_399)
        return lower...max(lower, upper)
    }

    // MARK: - 打开时的初始化

    @MainActor func prepare(_ app: AppModel) async {
        amount = ""
        occurredDate = LedgerDate.parse(LedgerDate.today()) ?? Date()
        memberID = app.session.user?.id ?? 0
        accountID = nil
        note = ""
        formError = ""
        requestID = UUID().uuidString.lowercased()
        let settlementTask = Task { await loadSettlement(app) }
        let accountsTask = Task { await loadAccounts(app) }
        defer {
            settlementTask.cancel()
            accountsTask.cancel()
        }
        await settlementTask.value
        await accountsTask.value
    }

    @MainActor func loadSettlement(_ app: AppModel) async {
        settlementLoading = true
        settlementError = ""
        defer { settlementLoading = false }
        do {
            settlement = try await app.services.settlement.settlement(entryID: source.id)
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            // 失败不再静默按原支出全额兜底：展示错误并拦住提交，用户可重试
            settlementError = APIError.message(error)
            app.toast.error(APIError.message(error))
        }
    }

    /// 未归档账户；加载失败不阻断表单
    @MainActor func loadAccounts(_ app: AppModel) async {
        if let options = try? await app.services.accounts.options() {
            accounts = options.filter { !$0.archived }
        } else {
            accounts = []
        }
    }

    // MARK: - 保存

    @MainActor func submit(_ app: AppModel, force: Bool) async {
        guard !isBusy else { return }
        formError = ""
        let trimmed = amount.trimmingCharacters(in: .whitespaces)
        let parsed = Money.parse(trimmed)
        if trimmed.isEmpty || parsed == nil || (parsed ?? 0) <= 0 {
            formError = "请输入退款金额"
            return
        }
        if !Money.isValidAmount(trimmed) {
            formError = "金额最多两位小数"
            return
        }
        // 额度必须来自结算视图：加载失败时不再按原支出全额兜底放行
        guard let settlement else {
            formError = settlementError.isEmpty ? "可退额度还没加载出来，请稍后再试" : settlementError
            return
        }
        guard settlement.availableRefund > 0 else {
            formError = "这笔支出已经没有可退额度了"
            return
        }
        if (parsed ?? 0) > settlement.availableRefund {
            formError = "退款金额不能超过可退额度 ¥" + Money.format(settlement.availableRefund)
            return
        }
        submitting = true
        defer { submitting = false }
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            _ = try await app.services.settlement.createRefund(
                sourceEntryID: source.id,
                RefundRequest(
                    sourceVersion: settlement.sourceVersion,
                    amount: trimmed,
                    occurredOn: LedgerDate.string(from: occurredDate),
                    occurredTime: nil,
                    memberId: memberID > 0 ? memberID : nil,
                    accountId: accountID,
                    note: trimmedNote.isEmpty ? nil : trimmedNote,
                    force: force ? true : nil,
                    requestId: requestID))
            app.toast.success("已登记退款 ¥" + Money.format(parsed ?? 0))
            successTick += 1
            app.dataChanged(domains: .entriesAccountsReceivables)
            await loadSettlement(app)
            // 成功后保留弹层：清空金额与备注，换新幂等键
            amount = ""
            note = ""
            formError = ""
            requestID = UUID().uuidString.lowercased()
        } catch {
            let api = error as? APIError
            if api?.isCancelled == true { return }
            if api?.code == "DUPLICATE_RECOVERY_SUSPECTED" {
                confirmDuplicate = true
            } else if api?.code == "RECOVERY_LIMIT_EXCEEDED" {
                errorTick += 1
                app.toast.show(api?.message ?? APIError.message(error))
                await loadSettlement(app)
            } else if api?.code == "VERSION_CONFLICT" {
                errorTick += 1
                app.toast.show("这笔支出刚被修改过，正在刷新额度…")
                await loadSettlement(app)
            } else {
                app.toast.error(APIError.message(error))
                errorTick += 1
            }
        }
    }

    // MARK: - 撤销 / 解除关联

    @MainActor func cancelRefund(_ app: AppModel, refund: RefundSummary) async {
        guard !isBusy else { return }
        acting = true
        defer { acting = false }
        do {
            _ = try await app.services.settlement.cancelRecovery(
                recoveryID: refund.id,
                recoveryVersion: refund.version,
                sourceVersion: settlement?.sourceVersion ?? source.version)
            app.toast.success("已撤销退款")
            successTick += 1
            app.dataChanged(domains: .entriesAccountsReceivables)
            await loadSettlement(app)
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            app.toast.error(APIError.message(error))
            errorTick += 1
            await loadSettlement(app)
        }
    }

    @MainActor func unlinkRefund(_ app: AppModel, refund: RefundSummary) async {
        guard !isBusy else { return }
        acting = true
        defer { acting = false }
        do {
            _ = try await app.services.settlement.unlinkRecovery(
                recoveryID: refund.id,
                recoveryVersion: refund.version,
                sourceVersion: settlement?.sourceVersion ?? source.version)
            app.toast.success("已恢复为普通收入")
            successTick += 1
            app.dataChanged(domains: .entriesAccountsReceivables)
            await loadSettlement(app)
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            app.toast.error(APIError.message(error))
            errorTick += 1
            await loadSettlement(app)
        }
    }
}

// MARK: - 视图

@MainActor struct RecoveryEditorSheet: View {
    @Environment(AppModel.self) private var app
    @State private var model: RecoveryEditorModel

    init(source: Entry) {
        _model = State(initialValue: RecoveryEditorModel(source: source))
    }

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.spacing) {
                    sourceHeader
                    summaryGrid
                    formSection
                    refundList
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Theme.pageBackground)
            .navigationTitle("登记退款")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        app.sheets.dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .medium))
                    }
                    .disabled(model.submitting || model.acting)
                    .accessibilityLabel("关闭")
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") {
                        dismissKeyboard()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(model.submitting || model.acting)
        .sensoryFeedback(.success, trigger: model.successTick)
        .sensoryFeedback(.error, trigger: model.errorTick)
        .task {
            await model.prepare(app)
        }
        .confirmationDialog("疑似重复退款", isPresented: $model.confirmDuplicate, titleVisibility: .visible) {
            Button("仍要登记") {
                Task { await model.submit(app, force: true) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("同来源已有一笔金额、日期和收款人都相同的退款。确认不是重复登记吗？")
        }
        .confirmationDialog(
            "撤销这笔退款？",
            isPresented: Binding(
                get: { model.confirmCancel != nil },
                set: { if !$0 { model.confirmCancel = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("撤销退款", role: .destructive) {
                if let refund = model.confirmCancel {
                    Task { await model.cancelRefund(app, refund: refund) }
                }
                model.confirmCancel = nil
            }
            Button("取消", role: .cancel) {
                model.confirmCancel = nil
            }
        } message: {
            Text("撤销后净支出与可退额度将恢复，退款记录进入回收站。")
        }
        .confirmationDialog(
            "解除关联？",
            isPresented: Binding(
                get: { model.confirmUnlink != nil },
                set: { if !$0 { model.confirmUnlink = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("解除关联", role: .destructive) {
                if let refund = model.confirmUnlink {
                    Task { await model.unlinkRefund(app, refund: refund) }
                }
                model.confirmUnlink = nil
            }
            Button("取消", role: .cancel) {
                model.confirmUnlink = nil
            }
        } message: {
            Text("这笔历史收入将恢复为普通收入，现金流和余额不变。")
        }
    }

    // MARK: - 键盘

    /// 收起数字键盘（金额 .decimalPad 没有回车键）
    private func dismissKeyboard() {
        KeyboardHelper.dismiss()
    }

    // MARK: - 来源摘要

    private var sourceHeader: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text("原支出：" + model.source.categoryName + " ")
            MoneyText(model.source.amount, showsCurrency: true, font: .footnote)
            Text(" · " + model.source.occurredOn)
        }
        .font(.footnote)
        .foregroundColor(Theme.textMuted)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - 三格摘要（已退 / 净支出 / 可再退）

    private var summaryGrid: some View {
        HStack(alignment: .top, spacing: 10) {
            statCell("已退", model.settlement?.refundTotal ?? 0)
            statCell("净支出", model.settlement?.netExpense ?? model.source.amount)
            statCell("可再退", max(model.settlement?.availableRefund ?? model.source.amount, 0))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: Theme.chipRadius)
                .fill(Theme.subtleBackground)
        )
    }

    private func statCell(_ title: String, _ value: Decimal) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundColor(Theme.textMuted)
            MoneyText(value, showsCurrency: true, colorized: true, font: .subheadline.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 表单

    private var formSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !model.settlementError.isEmpty && model.settlement == nil {
                // 可退额度加载失败：行内展示原因并给重试入口，不再按原支出全额放行
                HStack(alignment: .center, spacing: 10) {
                    Text(model.settlementError)
                        .font(.footnote)
                        .foregroundColor(Theme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 12)
                    Button("重试") {
                        Task { await model.loadSettlement(app) }
                    }
                    .buttonStyle(.plain)
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(Theme.primary)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                    .disabled(model.settlementLoading || model.isBusy)
                }
            }
            AmountField("退款金额", text: $model.amount, placeholder: model.limitLabel)
            if !model.formError.isEmpty {
                Text(model.formError)
                    .font(.footnote)
                    .foregroundColor(Theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            DateField("到账日期", date: $model.occurredDate, in: model.dateRange)
            MemberPicker(title: "收款人", selection: $model.memberID, members: app.session.members)
            AccountPicker(title: "到账账户（可选）", selection: $model.accountID,
                          accounts: model.accounts, allowNone: true)
            VStack(alignment: .leading, spacing: 6) {
                Text("备注（可选）")
                    .font(.subheadline)
                    .foregroundColor(Theme.text)
                TextField(
                    "例如：退回其中一件商品",
                    text: Binding(
                        get: { model.note },
                        set: { model.note = String($0.prefix(200)) }
                    ),
                    axis: .vertical
                )
                .lineLimit(2...4)
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: Theme.chipRadius)
                        .fill(Theme.insetBackground)
                )
            }
            if model.accountID == nil {
                Text("未指定账户时，资金账户余额不变。")
                    .font(.caption)
                    .foregroundColor(Theme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            submitButton
        }
    }

    private var submitButton: some View {
        AsyncActionButton(
            title: model.submitting ? "正在保存…" : "保存退款",
            busy: model.submitting,
            // 撤销 / 解除关联进行中同样禁用：三者互斥
            disabled: model.isBusy || model.settlementLoading
        ) {
            Task { await model.submit(app, force: false) }
        }
    }

    // MARK: - 已登记退款列表

    @ViewBuilder
    private var refundList: some View {
        if let settlement = model.settlement, !settlement.refunds.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("已登记退款（" + String(settlement.refundCount) + " 笔）")
                    .font(.footnote)
                    .foregroundColor(Theme.textMuted)
                ForEach(settlement.refunds) { refund in
                    refundRow(refund)
                }
            }
            .padding(.top, 4)
        }
    }

    private func refundRow(_ refund: RefundSummary) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                MoneyText(refund.amount, font: .subheadline.weight(.semibold))
                Text(refundDetail(refund))
                    .font(.caption)
                    .foregroundColor(Theme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(refund.recoveryOrigin == .linkedIncome ? "解除关联" : "撤销") {
                if refund.recoveryOrigin == .linkedIncome {
                    model.confirmUnlink = refund
                } else {
                    model.confirmCancel = refund
                }
            }
            .buttonStyle(.plain)
            .font(.footnote.weight(.semibold))
            // 撤销 / 解除关联是破坏性操作：用危险色而非品牌绿，44pt 热区好点准；
            // 保存提交中同样禁用（isBusy 互斥）
            .foregroundColor(Theme.danger)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            .disabled(model.isBusy || model.settlementLoading)
        }
        .padding(.vertical, 2)
    }

    private func refundDetail(_ refund: RefundSummary) -> String {
        var text = refund.occurredOn + " · 收款 " + refund.memberNickname
        if let accountName = refund.accountName {
            text += " · " + accountName
        }
        if let note = refund.note, !note.isEmpty {
            text += " · " + note
        }
        if refund.recoveryOrigin == .linkedIncome {
            text += " · 历史关联"
        }
        return text
    }
}
