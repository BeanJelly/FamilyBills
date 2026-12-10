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
    /// 本地嵌套呈现的编辑器（登记到账 / 调整约定）
    var editorContext: ReceivableEditorContext?
    var confirmCancel = false

    /// 首次打开拉取详情；失败提示并让调用方关闭弹层
    @MainActor func open(_ app: AppModel, id: Int) async -> Bool {
        loading = true
        defer { loading = false }
        do {
            detail = try await app.services.settlement.receivable(id: id)
            return true
        } catch {
            if (error as? APIError)?.isCancelled == true { return false }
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
            app.dataChanged()
            await refresh(app)
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            app.toast.error(APIError.message(error))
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
            app.dataChanged()
            await refresh(app)
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            app.toast.error(APIError.message(error))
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
                        HStack {
                            Spacer()
                            ProgressView()
                            Spacer()
                        }
                        .padding(.vertical, 48)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .background(Theme.pageBackground)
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
        .interactiveDismissDisabled(model.acting)
        .task {
            _ = try? await app.features.get()
            let opened = await model.open(app, id: item.id)
            if !opened {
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
            fieldCell("原消费", value: detail.source.categoryName + " ¥" + Money.format(detail.source.amount))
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
                    actionButton(
                        "登记到账",
                        systemImage: "plus",
                        fill: Theme.primary,
                        tint: Theme.onPrimary,
                        disabled: detail.progress == APIConstants.progressSettled || model.acting
                    ) {
                        openEditor(.receipt)
                    }
                }
                HStack(alignment: .center, spacing: 10) {
                    if canOperate {
                        actionButton("调整约定", systemImage: "pencil",
                                     fill: Theme.subtleBackground, tint: Theme.text,
                                     disabled: model.acting) {
                            openEditor(.edit)
                        }
                    }
                    actionButton("取消事项", systemImage: "xmark.circle",
                                 fill: Theme.dangerBackground, tint: Theme.danger,
                                 disabled: model.acting) {
                        model.confirmCancel = true
                    }
                }
            } else {
                actionButton("恢复事项", systemImage: "checkmark.circle",
                             fill: Theme.subtleBackground, tint: Theme.text,
                             disabled: model.acting) {
                    Task { await model.restore(app) }
                }
            }
            actionButton("历史", systemImage: "clock.arrow.circlepath",
                         fill: Theme.subtleBackground, tint: Theme.text,
                         disabled: model.acting, minHeight: 40) {
                showHistory = true
            }
        }
    }

    private func openEditor(_ mode: ReceivableEditorContext.Mode) {
        guard let detail = model.detail else { return }
        model.editorContext = ReceivableEditorContext(mode: mode, source: nil, receivable: detail)
    }

    private func actionButton(_ title: String, systemImage: String, fill: Color, tint: Color,
                              disabled: Bool, minHeight: CGFloat = 44,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.footnote)
                Text(title)
            }
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: minHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(
            RoundedRectangle(cornerRadius: Theme.chipRadius)
                .fill(fill)
        )
        .foregroundColor(tint)
        .opacity(disabled ? 0.45 : 1)
        .disabled(disabled)
    }
}
