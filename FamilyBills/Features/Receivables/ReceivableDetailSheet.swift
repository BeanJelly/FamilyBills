import SwiftUI

// 任务 B8 · 待收回事项详情（移植 ReceivablesView.vue 的详情弹层，本地 Sheet）。
// Hero 待收金额（逾期危险色 / 已取消删除线半透明）+ 字段区 + 到账记录 +
// 登记到账 / 调整约定（嵌套 ReceivableEditorSheet）/ 取消事项（确认）/ 恢复事项 / 历史 + EntryHistoryView。

// MARK: - 详情模型

@MainActor
@Observable
final class ReceivableDetailModel {
    private(set) var detail: ReceivableView?
    private(set) var loading = false
    /// 取消 / 恢复进行中（期间禁止重复操作与关闭）
    private(set) var acting = false
    /// 首次打开因真实错误失败（被取消不算）→ 调用方据此决定是否关弹层
    private(set) var openFailed = false
    /// 本地嵌套呈现的编辑器（登记到账 / 调整约定）
    var editorContext: ReceivableEditorContext?
    var confirmCancel = false
    /// 触感反馈计数（取消 / 恢复成功与失败）
    var successTick = 0
    var errorTick = 0

    /// 首次打开拉取详情；失败提示并让调用方关闭弹层
    @MainActor func open(_ app: AppModel, id: Int) async -> Bool {
        loading = true
        openFailed = false
        defer { loading = false }
        do {
            detail = try await app.services.settlement.receivable(id: id)
            return true
        } catch {
            if (error as? APIError)?.isCancelled == true { return false }
            openFailed = true
            app.toast.error(APIError.message(error))
            return false
        }
    }

    /// 操作 / 编辑保存后刷新详情；失败保留旧数据（同 Web 端 refreshDetail）
    @MainActor func refresh(_ app: AppModel) async {
        guard let id = detail?.id else { return }
        if let next = try? await app.services.settlement.receivable(id: id) {
            detail = next
        }
    }

    // MARK: - 取消 / 恢复

    @MainActor func cancel(_ app: AppModel) async {
        guard let detail, !acting else { return }
        acting = true
        defer { acting = false }
        do {
            _ = try await app.services.settlement.cancelReceivable(
                id: detail.id,
                receivableVersion: detail.version,
                sourceVersion: detail.sourceVersion)
            app.toast.success("已取消事项")
            successTick += 1
            app.dataChanged()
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
            _ = try await app.services.settlement.restoreReceivable(
                id: detail.id,
                receivableVersion: detail.version,
                sourceVersion: detail.sourceVersion)
            app.toast.success("已恢复事项")
            successTick += 1
            app.dataChanged()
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
                    app.dataChanged()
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
            Text("¥" + Money.format(detail.outstandingAmount))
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
        let canOperate = detail.active
            && app.features.current?.settlement.createReimbursement == true
        VStack(alignment: .leading, spacing: 10) {
            if detail.active {
                if canOperate {
                    prominentActionButton("登记到账", systemImage: "plus",
                                          disabled: detail.progress == APIConstants.progressSettled
                                              || model.acting) {
                        openEditor(.receipt)
                    }
                }
                HStack(alignment: .center, spacing: 10) {
                    if canOperate {
                        secondaryActionButton("调整约定", systemImage: "pencil",
                                              foreground: Theme.text, disabled: model.acting) {
                            openEditor(.edit)
                        }
                    }
                    secondaryActionButton("取消事项", systemImage: "xmark.circle",
                                          foreground: Theme.danger, disabled: model.acting) {
                        model.confirmCancel = true
                    }
                }
            } else {
                secondaryActionButton("恢复事项", systemImage: "checkmark.circle",
                                      foreground: Theme.text, disabled: model.acting) {
                    Task { await model.restore(app) }
                }
            }
            secondaryActionButton("历史", systemImage: "clock.arrow.circlepath",
                                  foreground: Theme.text, disabled: model.acting) {
                showHistory = true
            }
        }
    }

    private func openEditor(_ mode: ReceivableEditorContext.Mode) {
        guard let detail = model.detail else { return }
        model.editorContext = ReceivableEditorContext(mode: mode, source: nil, receivable: detail)
    }

    /// 主操作：玻璃拟态强调按钮（操作进行中按钮内转菊花）
    private func prominentActionButton(_ title: String, systemImage: String,
                                       disabled: Bool,
                                       action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if model.acting {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Theme.onPrimary)
                } else {
                    Image(systemName: systemImage)
                        .font(.footnote)
                }
                Text(title)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Theme.onPrimary)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.glassProminent)
        .tint(Theme.primary)
        .disabled(disabled)
    }

    /// 次操作：玻璃按钮；前景色由调用方给（常规文字 / 危险红）
    private func secondaryActionButton(_ title: String, systemImage: String, foreground: Color,
                                       disabled: Bool,
                                       action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if model.acting {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Theme.primary)
                } else {
                    Image(systemName: systemImage)
                        .font(.footnote)
                }
                Text(title)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(foreground)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.glass)
        .disabled(disabled)
    }
}
