import SwiftUI

// 任务 B8 · 待收回事项详情（移植 ReceivablesView.vue 的详情弹层，本地 Sheet）。
// Hero 待收金额（逾期危险色 / 已取消删除线半透明）+ 字段区 + 到账记录 +
// 登记到账 / 调整约定（嵌套 ReceivableEditorSheet）/ 取消事项（确认）/ 恢复事项 / 历史 + EntryHistoryView。

// MARK: - 详情模型

@MainActor
@Observable
final class ReceivableDetailModel {
    private(set) var detail: ReceivableView?
    /// 取消 / 恢复进行中（期间禁止重复操作与关闭）
    private(set) var acting = false
    /// 首次打开因真实错误失败（被取消不算）→ 调用方据此决定是否关弹层
    @ObservationIgnored private(set) var openFailed = false
    /// 本地嵌套呈现的编辑器（登记到账 / 调整约定）
    var editorContext: ReceivableEditorContext?
    var confirmCancel = false
    /// 触感反馈计数（取消 / 恢复成功与失败）
    var successTick = 0
    var errorTick = 0
    /// 在途请求代数：打开 / 刷新 / 取消 / 恢复并发时，旧响应不再覆盖新状态
    @ObservationIgnored private var gate = GenerationGate()

    /// 首次打开拉取详情；失败提示并让调用方关闭弹层
    @MainActor func open(_ app: AppModel, id: Int) async -> Bool {
        let token = gate.next()
        openFailed = false
        do {
            let next = try await app.services.settlement.receivable(id: id)
            guard gate.isCurrent(token) else { return false }
            detail = next
            return true
        } catch {
            guard gate.isCurrent(token) else { return false }
            if (error as? APIError)?.isCancelled == true { return false }
            openFailed = true
            app.toast.error(APIError.message(error))
            return false
        }
    }

    /// 操作 / 编辑保存后刷新详情；失败保留旧数据（同 Web 端 refreshDetail）
    @MainActor func refresh(_ app: AppModel) async {
        guard let id = detail?.id else { return }
        let token = gate.next()
        if let next = try? await app.services.settlement.receivable(id: id),
           gate.isCurrent(token) {
            detail = next
        }
    }

    // MARK: - 取消 / 恢复

    @MainActor func cancel(_ app: AppModel) async {
        guard let detail, !acting else { return }
        acting = true
        defer { acting = false }
        do {
            let result = try await app.services.settlement.cancelReceivable(
                id: detail.id,
                receivableVersion: detail.version,
                sourceVersion: detail.sourceVersion)
            // 命令结果自带最新详情（含新 version）：先直接应用，后续操作不会拿旧 version 撞乐观锁
            self.detail = result.receivable
            app.toast.success("已取消事项")
            successTick += 1
            app.dataChanged(domains: .entriesAccountsReceivables)
            await refresh(app)
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            app.toast.error(APIError.message(error))
            errorTick += 1
            await refresh(app)
        }
    }

    @MainActor func restore(_ app: AppModel) async {
        guard let detail, !acting else { return }
        acting = true
        defer { acting = false }
        do {
            let result = try await app.services.settlement.restoreReceivable(
                id: detail.id,
                receivableVersion: detail.version,
                sourceVersion: detail.sourceVersion)
            self.detail = result.receivable
            app.toast.success("已恢复事项")
            successTick += 1
            app.dataChanged(domains: .entriesAccountsReceivables)
            await refresh(app)
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            app.toast.error(APIError.message(error))
            errorTick += 1
            await refresh(app)
        }
    }
}

// MARK: - 详情视图

@MainActor struct ReceivableDetailSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let item: ReceivableListItem
    @State private var model = ReceivableDetailModel()
    @State private var showHistory = false

    @ScaledMetric(relativeTo: .largeTitle) private var heroSize: CGFloat = 30

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.spacing) {
                    if let detail = model.detail {
                        hero(detail)
                        fieldsCard(detail)
                        receiptsSection(detail)
                        actionsSection(detail)
                        EntryHistoryView(entryID: detail.sourceEntryId, active: true)
                    } else {
                        SkeletonListView(rows: 4)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }
            .background(Theme.pageBackground)
            .contentMargins(.bottom, 24, for: .scrollContent)
            .navigationTitle(navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .medium))
                    }
                    .disabled(model.acting)
                    .accessibilityLabel("关闭详情")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(model.acting)
        .sensoryFeedback(.success, trigger: model.successTick)
        .sensoryFeedback(.error, trigger: model.errorTick)
        .task {
            // 功能开关与详情并发；被取消（弹层正在消失）不触发兜底关闭
            let featuresTask = Task { try await app.features.get() }
            let openTask = Task { await model.open(app, id: item.id) }
            defer {
                featuresTask.cancel()
                openTask.cancel()
            }
            _ = try? await featuresTask.value
            let opened = await openTask.value
            if !opened && model.openFailed {
                dismiss()
            }
        }
        .sheet(isPresented: $showHistory) {
            ReceivableHistorySheet(receivableID: item.id)
        }
        .sheet(isPresented: Binding(
            get: { model.editorContext != nil },
            set: { if !$0 { model.editorContext = nil } }
        )) {
            if let context = model.editorContext {
                ReceivableEditorSheet(context: context, onSaved: {
                    app.dataChanged(domains: .entriesAccountsReceivables)
                    Task { await model.refresh(app) }
                })
            }
        }
        .confirmationDialog(cancelDialogTitle, isPresented: $model.confirmCancel, titleVisibility: .visible) {
            Button("取消事项", role: .destructive) {
                Task { await model.cancel(app) }
            }
            Button("先不取消", role: .cancel) {}
        } message: {
            Text("取消后不再跟踪该笔应收；已登记的到账需先撤销。代垫取消后原支出的消费口径会即时恢复全额。")
        }
    }

    private var navigationTitle: String {
        if let detail = model.detail {
            return detail.kind == APIConstants.receivableAdvance ? "代垫事项" : "报销事项"
        }
        return "事项详情"
    }

    private var cancelDialogTitle: String {
        model.detail?.kind == APIConstants.receivableAdvance ? "取消代垫事项？" : "取消报销事项？"
    }

    // MARK: - Hero

    private func hero(_ detail: ReceivableView) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            // outstanding 可能算出负数（多收了）：signed 让负号落在 ¥ 前，不再出现 "¥-…"
            Text(Money.signed(detail.outstandingAmount))
                .font(.system(size: heroSize, weight: .semibold))
                .monospacedDigit()
                .minimumScaleFactor(0.6)
                .lineLimit(1)
                .strikethrough(!detail.active)
                .opacity(detail.active ? 1 : 0.5)
                .foregroundColor(heroColor(detail))
                .privacyRedacted()
            Text(heroCaption(detail))
                .font(.caption)
                .foregroundColor(Theme.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
    }

    /// 逾期（进行中）危险色，其余标题色
    private func heroColor(_ detail: ReceivableView) -> Color {
        detail.active && detail.overdue ? Theme.danger : Theme.textHeading
    }

    private func heroCaption(_ detail: ReceivableView) -> String {
        var text = detail.counterparty + " · "
            + ReceivableProgressLabel.text(progress: detail.progress, active: detail.active)
        if let expectedOn = detail.expectedOn {
            text += " · 预计 " + expectedOn
        }
        return text
    }

    // MARK: - 字段区

    private var fieldColumns: [GridItem] {
        dynamicTypeSize.isAccessibilitySize
            ? [GridItem(.flexible(), spacing: 12)]
            : [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
    }

    private func fieldsCard(_ detail: ReceivableView) -> some View {
        LazyVGrid(columns: fieldColumns, alignment: .leading, spacing: 14) {
            fieldCellMoney("约定金额", value: detail.expectedAmount)
            fieldCellMoney("已收到账", value: detail.receivedAmount)
            fieldCellOriginal("原消费",
                              value: detail.source.categoryName + " ¥" + Money.format(detail.source.amount))
            fieldCell("原付款人", value: detail.source.memberNickname)
            fieldCell("发生日期", value: detail.source.occurredOn)
            if let note = detail.note, !note.isEmpty {
                fieldCell("备注", value: note)
                    .gridCellColumns(fieldColumns.count)
            }
        }
        .padding(14)
        .cardSurface()
    }

    private func fieldCell(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundColor(Theme.textMuted)
            Text(value)
                .font(.subheadline)
                .foregroundColor(Theme.textHeading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 原消费：混排「分类 + 金额」，金额随整格等宽遮罩
    private func fieldCellOriginal(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundColor(Theme.textMuted)
            Text(value)
                .font(.subheadline)
                .monospacedDigit()
                .foregroundColor(Theme.textHeading)
                .privacyRedacted()
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func fieldCellMoney(_ title: String, value: Decimal) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundColor(Theme.textMuted)
            MoneyText(value, showsCurrency: true, font: .subheadline)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 到账记录

    private func receiptsSection(_ detail: ReceivableView) -> some View {
        Group {
            if !detail.receipts.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("到账记录（" + String(detail.receipts.count) + " 笔）")
                        .font(.footnote)
                        .foregroundColor(Theme.textSecondary)
                    ForEach(detail.receipts) { receipt in
                        VStack(alignment: .leading, spacing: 2) {
                            MoneyText(receipt.amount, showsCurrency: true,
                                      font: .subheadline.weight(.semibold))
                            Text(receiptLine(receipt))
                                .font(.caption)
                                .foregroundColor(Theme.textMuted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        }
    }

    private func receiptLine(_ receipt: ReceiptSummary) -> String {
        var text = receipt.occurredOn + " · 收款 " + receipt.memberNickname
        if let accountName = receipt.accountName, !accountName.isEmpty {
            text += " · " + accountName
        }
        if let note = receipt.note, !note.isEmpty {
            text += " · " + note
        }
        return text
    }

    // MARK: - 操作区

    @ViewBuilder
    private func actionsSection(_ detail: ReceivableView) -> some View {
        let featuresUnavailable = app.features.current == nil
        let canOperate = detail.active
            && app.features.current?.settlement.createReimbursement == true
        VStack(alignment: .leading, spacing: 10) {
            if featuresUnavailable {
                // 功能开关没拿到时主操作被隐藏（看起来像没有权限）：给可重试的横幅而不是无声消失
                ErrorBanner(message: "功能开关还没加载，「登记到账 / 调整约定」暂时隐藏。",
                            actionTitle: "重新加载",
                            action: { Task { _ = try? await app.features.get() } })
            }
            if detail.active {
                if canOperate {
                    AsyncActionButton(
                        title: "登记到账",
                        systemImage: "plus",
                        style: .primary,
                        busy: model.acting,
                        disabled: detail.progress == APIConstants.progressSettled || model.acting,
                        action: { openEditor(.receipt) }
                    )
                }
                HStack(alignment: .center, spacing: 10) {
                    if canOperate {
                        AsyncActionButton(
                            title: "调整约定",
                            systemImage: "pencil",
                            style: .secondary,
                            busy: model.acting,
                            disabled: model.acting,
                            action: { openEditor(.edit) }
                        )
                    }
                    AsyncActionButton(
                        title: "取消事项",
                        systemImage: "xmark.circle",
                        style: .destructive,
                        busy: model.acting,
                        disabled: model.acting,
                        action: { model.confirmCancel = true }
                    )
                }
            } else {
                AsyncActionButton(
                    title: "恢复事项",
                    systemImage: "checkmark.circle",
                    style: .secondary,
                    busy: model.acting,
                    disabled: model.acting,
                    action: { Task { await model.restore(app) } }
                )
            }
            AsyncActionButton(
                title: "历史",
                systemImage: "clock.arrow.circlepath",
                style: .secondary,
                busy: model.acting,
                disabled: model.acting,
                action: { showHistory = true }
            )
        }
    }

    private func openEditor(_ mode: ReceivableEditorContext.Mode) {
        guard let detail = model.detail else { return }
        model.editorContext = ReceivableEditorContext(mode: mode, source: nil, receivable: detail)
    }
}
