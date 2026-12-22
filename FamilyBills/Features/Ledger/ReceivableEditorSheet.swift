import SwiftUI

// 任务 B3 · 待收回编辑器（移植 components/ReceivableEditor.vue）。
// 三种模式：mark 标记代垫 / 待报销（来源上下文）、receipt 登记到账、edit 调整约定（事项上下文）。
// 根级呈现（AppSheetView）与嵌套呈现（EntryEditorSheet / SettlementSection）共用：
// 关闭时若 app.sheets.current 是本 context 的根级 Sheet 则走协调器，否则用环境 dismiss。

@MainActor
@Observable
final class ReceivableEditorModel {
    let context: ReceivableEditorContext
    /// 事项类型 REIMBURSEMENT / ADVANCE：mark 用传入 kind（可切换），receipt / edit 取事项自身 kind
    var kind: String
    var counterparty = ""
    var expectedAmount = ""
    var expectedOnDate: Date?
    var note = ""
    // receipt 专用
    var amount = ""
    var occurredDate = Date()
    var memberID = 0
    var accountID: Int?
    private(set) var accounts: [AccountOption] = []
    var formError = ""
    private(set) var submitting = false
    var confirmDuplicate = false
    // 触觉反馈计数（保存 / 失败）
    private(set) var successTick = 0
    private(set) var errorTick = 0

    @ObservationIgnored private var requestID = ""

    init(context: ReceivableEditorContext) {
        self.context = context
        let receivable = context.receivable
        switch context.mode {
        case .mark(let markKind):
            kind = markKind
        case .receipt, .edit:
            kind = receivable?.kind == APIConstants.receivableAdvance
                ? APIConstants.receivableAdvance
                : APIConstants.receivableReimbursement
        }
        if context.mode != .mark(kind: kind) {
            counterparty = receivable?.counterparty ?? ""
            // Money.compact 去掉 ".00" 尾巴；String(describing:) 会带 Decimal 的完整展开
            expectedAmount = receivable.map { Money.compact($0.expectedAmount) } ?? ""
            expectedOnDate = receivable?.expectedOn.flatMap { LedgerDate.parse($0) }
            note = receivable?.note ?? ""
        }
    }

    var isAdvance: Bool { kind == APIConstants.receivableAdvance }

    var title: String {
        switch context.mode {
        case .mark: return isAdvance ? "标记代垫" : "标记待报销"
        case .receipt: return isAdvance ? "登记代垫收回" : "登记报销到账"
        case .edit: return isAdvance ? "调整代垫约定" : "调整报销约定"
        }
    }

    /// mark / edit 的金额占位（edit 含已收与可调范围）
    var expectedPlaceholder: String {
        if context.mode == .edit, let receivable = context.receivable {
            let received = Money.format(receivable.receivedAmount)
            return "已收 ¥" + received + "，可调范围 ¥" + received + " 起"
        }
        return isAdvance ? "替对方垫付的金额" : "预计可报销的金额"
    }

    /// receipt 的金额占位
    var receiptPlaceholder: String {
        let outstanding = context.receivable?.outstandingAmount ?? 0
        return "本次最多可登记 ¥" + Money.format(outstanding)
    }

    /// 到账日期范围：原支出发生日 … 今天（max 防止原支出日在未来时 ClosedRange 崩溃）
    var receiptDateRange: ClosedRange<Date> {
        let lower = context.receivable.map { LedgerDate.parse($0.source.occurredOn) ?? Date.distantPast }
            ?? Date.distantPast
        // 上限补到今天 23:59:59（与 EntryEditorSheet 一致）：午夜上限会让「今天」在当天下午变得不可选
        let upper = (LedgerDate.parse(LedgerDate.today()) ?? Date()).addingTimeInterval(86_399)
        return lower...max(lower, upper)
    }

    var submitTitle: String {
        if submitting { return "正在保存…" }
        switch context.mode {
        case .mark: return isAdvance ? "标记代垫" : "标记待报销"
        case .receipt: return isAdvance ? "保存收回" : "保存到账"
        case .edit: return "保存调整"
        }
    }

    // MARK: - 打开时的初始化

    @MainActor func prepare(_ app: AppModel) async {
        requestID = UUID().uuidString.lowercased()
        memberID = app.session.user?.id ?? 0
        occurredDate = LedgerDate.parse(LedgerDate.today()) ?? Date()
        if context.mode == .receipt {
            if let options = try? await app.services.accounts.options() {
                accounts = options.filter { !$0.archived }
            } else {
                accounts = []
            }
        }
    }

    // MARK: - 保存

    /// 返回是否保存成功（疑似重复确认弹层由 confirmDuplicate 驱动，取消重提后再次调用）
    @MainActor func submit(_ app: AppModel, force: Bool) async -> Bool {
        guard !submitting else { return false }
        formError = ""
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCounterparty = counterparty.trimmingCharacters(in: .whitespaces)
        let trimmedExpected = expectedAmount.trimmingCharacters(in: .whitespaces)
        var trimmedAmount = ""
        if context.mode == .receipt {
            let parsed = Money.parse(amount.trimmingCharacters(in: .whitespaces))
            let text = amount.trimmingCharacters(in: .whitespaces)
            trimmedAmount = text
            if text.isEmpty || parsed == nil || (parsed ?? 0) <= 0 {
                formError = "请输入到账金额"
                return false
            }
            if !Money.isValidAmount(text) {
                formError = "金额最多两位小数"
                return false
            }
            // 客户端先拦一次：到账金额不能超过待收余额（服务端仍会兜底）
            if let receivable = context.receivable, (parsed ?? 0) > receivable.outstandingAmount {
                formError = "本次到账不能超过待收 ¥" + Money.format(receivable.outstandingAmount)
                return false
            }
        } else {
            if trimmedCounterparty.isEmpty {
                formError = isAdvance ? "请输入代垫对象（向谁垫付）" : "请输入报销对象"
                return false
            }
            let parsed = Money.parse(trimmedExpected)
            if trimmedExpected.isEmpty || parsed == nil || (parsed ?? 0) <= 0 {
                formError = "请输入约定金额"
                return false
            }
            if !Money.isValidAmount(trimmedExpected) {
                formError = "约定金额最多两位小数"
                return false
            }
            // 调整约定不能低于已收金额（服务端仍会兜底）
            if context.mode == .edit, let receivable = context.receivable,
               (parsed ?? 0) < receivable.receivedAmount {
                formError = "约定金额不能低于已收 ¥" + Money.format(receivable.receivedAmount)
                return false
            }
        }
        let expectedOnText = expectedOnDate.map { LedgerDate.string(from: $0) }
        submitting = true
        defer { submitting = false }
        do {
            switch context.mode {
            case .mark:
                guard let source = context.source else { return false }
                _ = try await app.services.settlement.markReceivable(MarkReceivableRequest(
                    sourceEntryId: source.id,
                    sourceVersion: source.version,
                    kind: kind,
                    counterparty: trimmedCounterparty,
                    expectedAmount: trimmedExpected,
                    expectedOn: expectedOnText,
                    note: trimmedNote.isEmpty ? nil : trimmedNote,
                    requestId: requestID))
                app.toast.success(isAdvance ? "已标记代垫" : "已标记待报销")
                successTick += 1
            case .receipt:
                guard let receivable = context.receivable else { return false }
                let parsed = Money.parse(trimmedAmount) ?? 0
                _ = try await app.services.settlement.addReceipt(
                    receivableID: receivable.id,
                    ReceiptRequest(
                        receivableVersion: receivable.version,
                        sourceVersion: receivable.sourceVersion,
                        amount: trimmedAmount,
                        occurredOn: LedgerDate.string(from: occurredDate),
                        occurredTime: nil,
                        memberId: memberID > 0 ? memberID : nil,
                        accountId: accountID,
                        note: trimmedNote.isEmpty ? nil : trimmedNote,
                        requestId: requestID,
                        force: force ? true : nil))
                app.toast.success("已登记到账 ¥" + Money.format(parsed))
                successTick += 1
            case .edit:
                guard let receivable = context.receivable else { return false }
                _ = try await app.services.settlement.editReceivable(
                    id: receivable.id,
                    EditReceivableRequest(
                        receivableVersion: receivable.version,
                        sourceVersion: receivable.sourceVersion,
                        counterparty: trimmedCounterparty,
                        expectedAmount: trimmedExpected,
                        expectedOn: expectedOnText,
                        note: trimmedNote.isEmpty ? nil : trimmedNote,
                        requestId: requestID))
                app.toast.success(isAdvance ? "已调整代垫约定" : "已调整报销约定")
                successTick += 1
            }
            requestID = UUID().uuidString.lowercased()
            // 统一广播数据变更：链式标记（记完标记）与根级弹层不再遗漏跨页刷新
            app.dataChanged(domains: .entriesAccountsReceivables)
            return true
        } catch {
            if (error as? APIError)?.isCancelled == true { return false }
            if (error as? APIError)?.code == "DUPLICATE_RECOVERY_SUSPECTED" {
                confirmDuplicate = true
            } else {
                formError = APIError.message(error)
                app.toast.error(APIError.message(error))
                errorTick += 1
            }
            return false
        }
    }
}

// MARK: - 视图

@MainActor struct ReceivableEditorSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let context: ReceivableEditorContext
    /// 嵌套呈现时的保存回调（根级呈现传 nil）
    var onSaved: (() -> Void)? = nil
    @State private var model: ReceivableEditorModel

    init(context: ReceivableEditorContext, onSaved: (() -> Void)? = nil) {
        self.context = context
        self.onSaved = onSaved
        _model = State(initialValue: ReceivableEditorModel(context: context))
    }

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.spacing) {
                    subtitleHeader
                    formSection
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Theme.pageBackground)
            .navigationTitle(model.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        close()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .medium))
                    }
                    .disabled(model.submitting)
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
        .interactiveDismissDisabled(model.submitting)
        .sensoryFeedback(.success, trigger: model.successTick)
        .sensoryFeedback(.error, trigger: model.errorTick)
        .task {
            await model.prepare(app)
        }
        .confirmationDialog("疑似重复到账", isPresented: $model.confirmDuplicate, titleVisibility: .visible) {
            Button("仍要登记") {
                Task {
                    if await model.submit(app, force: true) {
                        finish()
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("该事项已有一笔金额、日期和收款人都相同的到账。确认不是重复登记吗？")
        }
    }

    // MARK: - 头部副文案

    @ViewBuilder
    private var subtitleHeader: some View {
        if case .mark = context.mode, let source = context.source {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text("原支出：" + source.categoryName + " ")
                MoneyText(source.amount, showsCurrency: true, font: .footnote)
                Text(" · " + source.occurredOn)
            }
            .font(.footnote)
            .foregroundColor(Theme.textMuted)
            .fixedSize(horizontal: false, vertical: true)
        } else if let receivable = context.receivable {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(receivable.counterparty + " · 约定 ")
                MoneyText(receivable.expectedAmount, showsCurrency: true, font: .footnote)
                if context.mode == .receipt {
                    Text(" · 待收 ")
                    MoneyText(receivable.outstandingAmount, showsCurrency: true, font: .footnote)
                }
            }
            .font(.footnote)
            .foregroundColor(Theme.textMuted)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - 表单

    @ViewBuilder
    private var formSection: some View {
        @Bindable var model = model
        if context.mode == .receipt {
            VStack(alignment: .leading, spacing: 12) {
                AmountField("到账金额", text: $model.amount, placeholder: model.receiptPlaceholder)
                DateField("到账日期", date: $model.occurredDate, in: model.receiptDateRange)
                MemberPicker(title: "收款人", selection: $model.memberID, members: app.session.members)
                AccountPicker(title: "到账账户（可选）", selection: $model.accountID,
                              accounts: model.accounts, allowNone: true)
                noteRow(placeholder: "例如：第一批差旅报销")
                errorRow
                submitButton
            }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                if case .mark = context.mode {
                    kindSwitch
                }
                textFieldRow(
                    model.isAdvance ? "代垫对象" : "报销对象",
                    text: $model.counterparty,
                    placeholder: model.isAdvance ? "向谁垫付，例如：朋友小王" : "例如：公司 / 单位名称",
                    limit: 60
                )
                AmountField(
                    model.isAdvance ? "代垫金额" : "约定报销金额",
                    text: $model.expectedAmount,
                    placeholder: model.expectedPlaceholder)
                expectedOnRow
                noteRow(placeholder: model.isAdvance ? "例如：聚餐 AA，小王那部分" : "例如：差旅 10 月批次")
                if case .mark = context.mode {
                    Text(model.isAdvance
                        ? "代垫部分从发生月起不计入自家消费（净支出=支出−代垫）；收回时只增加资金，不影响统计。"
                        : "标记只记录应收信息，不影响账目与统计；到账时再逐笔登记。")
                        .font(.caption)
                        .foregroundColor(Theme.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                errorRow
                submitButton
            }
        }
    }

    /// 事项类型切换（仅 mark 模式；receipt / edit 的类型不可改）
    private var kindSwitch: some View {
        HStack(spacing: 8) {
            kindPill("报销", advance: false)
            kindPill("代垫", advance: true)
        }
    }

    private func kindPill(_ title: String, advance: Bool) -> some View {
        let selected = model.isAdvance == advance
        return Button {
            model.kind = advance ? APIConstants.receivableAdvance : APIConstants.receivableReimbursement
        } label: {
            Text(title)
                .font(.footnote.weight(.medium))
                .padding(.horizontal, 18)
                .frame(minWidth: 72, minHeight: 44)
                .background(
                    Capsule().fill(selected ? Theme.primarySoft : Theme.subtleBackground)
                )
                .foregroundColor(selected ? Theme.primary : Theme.text)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    /// 收起数字键盘（金额 .decimalPad 没有回车键）
    private func dismissKeyboard() {
        KeyboardHelper.dismiss()
    }

    /// 文本行（对象等）：左标题 + 右对齐输入框
    private func textFieldRow(_ title: String, text: Binding<String>,
                              placeholder: String, limit: Int) -> some View {
        HStack {
            Text(title)
                .foregroundColor(Theme.text)
            Spacer(minLength: 12)
            TextField(placeholder, text: Binding(
                get: { text.wrappedValue },
                set: { text.wrappedValue = String($0.prefix(limit)) }
            ))
            .multilineTextAlignment(.trailing)
        }
    }

    /// 预计到账日（可选）：未选时提供「选择日期」，已选时可清除
    private var expectedOnRow: some View {
        HStack {
            Text("预计到账日（可选）")
                .foregroundColor(Theme.text)
            Spacer(minLength: 12)
            if model.expectedOnDate != nil {
                DatePicker(
                    "预计到账日",
                    selection: Binding(
                        get: { model.expectedOnDate ?? Date() },
                        set: { model.expectedOnDate = $0 }
                    ),
                    displayedComponents: .date
                )
                .labelsHidden()
                // 业务的「一天」按上海时区算：不注入环境时 DatePicker 跟随设备时区，
                // UTC-8 设备上选「今天」会落到上海的昨天（差一天）
                .environment(\.calendar, LedgerDate.shanghaiCalendar)
                .environment(\.timeZone, LedgerDate.shanghai)
                Button {
                    model.expectedOnDate = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundColor(Theme.textFaint)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除预计到账日")
            } else {
                Button("选择日期") {
                    model.expectedOnDate = LedgerDate.parse(LedgerDate.today()) ?? Date()
                }
                .font(.footnote)
                .foregroundColor(Theme.primary)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
        }
    }

    private func noteRow(placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("备注（可选）")
                .font(.subheadline)
                .foregroundColor(Theme.text)
            TextField(
                placeholder,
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
    }

    @ViewBuilder
    private var errorRow: some View {
        if !model.formError.isEmpty {
            Text(model.formError)
                .font(.footnote)
                .foregroundColor(Theme.danger)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var submitButton: some View {
        AsyncActionButton(title: model.submitTitle, busy: model.submitting) {
            Task {
                if await model.submit(app, force: false) {
                    finish()
                }
            }
        }
    }

    // MARK: - 关闭

    /// 保存成功：回调 onSaved 后关闭。根级呈现走协调器；嵌套呈现走环境 dismiss。
    private func finish() {
        onSaved?()
        close()
    }

    private func close() {
        if app.sheets.current == AppSheet.receivableEditor(context) {
            app.sheets.dismiss()
        } else {
            dismiss()
        }
    }
}
