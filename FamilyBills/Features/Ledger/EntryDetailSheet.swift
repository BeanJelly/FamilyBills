import SwiftUI

// 任务 B3 · 账目详情根级 Sheet（移植 LedgerView.vue 的详情弹层）。
// 打开即以列表数据呈现并 GET /entries/{id} 刷新；票据附件、结算折叠区、变更历史、
// 删除 / 再记一笔 / 编辑 / 登记退款等操作流与 Web 端一一对应。

/// 账目详情的加载与操作模型
@MainActor
@Observable
final class EntryDetailModel {
    var entry: Entry
    private(set) var isLoadingDetail = false
    private(set) var settlement: SettlementView?
    var settlementOpen = false
    private(set) var candidates: [Entry] = []
    private(set) var candidatesLoaded = false
    private(set) var candidatesLoading = false
    /// 正在关联的候选收入 id（防双击）
    private(set) var linkingID: Int?
    private(set) var attachments: [EntryAttachment] = []
    private(set) var attachmentsLoading = false
    private(set) var attachmentsBusy = false
    /// 本地嵌套呈现的待收回编辑器（登记到账 / 标记代垫 / 标记待报销）
    var receivingEditor: ReceivableEditorContext?
    /// 通用操作忙标记（再记一笔取最新数据期间）
    private(set) var busy = false
    private(set) var deleting = false
    var confirmDelete = false
    // 触觉反馈计数（删除 / 结算操作 / 附件操作 / 失败）
    private(set) var deleteTick = 0
    private(set) var settlementTick = 0
    private(set) var attachmentTick = 0
    private(set) var errorTick = 0
    // 功能开关（GET /features）
    private(set) var reimbursementEnabled = false
    private(set) var advanceEnabled = false

    @ObservationIgnored private var generation = 0

    init(entry: Entry) {
        self.entry = entry
    }

    /// 特殊回款（退款 / 报销到账 / 代垫收回）详情只读
    var isSpecial: Bool { entry.businessKind != .normal }
    /// 结算区仅「支出 + NORMAL」呈现
    var showsSettlement: Bool { entry.type == .expense && entry.businessKind == .normal }

    // MARK: - 加载

    @MainActor func prepare(_ app: AppModel) async {
        if let features = try? await app.features.get() {
            reimbursementEnabled = features.settlement.createReimbursement
            advanceEnabled = features.settlement.createAdvance
        }
        await refreshDetail(app)
        await loadAttachments(app)
        if showsSettlement {
            await loadSettlement(app)
        }
    }

    /// 打开后立即刷新最新数据；失败提示并关闭弹层
    @MainActor func refreshDetail(_ app: AppModel) async {
        isLoadingDetail = true
        defer { isLoadingDetail = false }
        do {
            let latest = try await app.services.entries.entry(id: entry.id)
            entry = latest
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            app.toast.error(APIError.message(error))
            app.sheets.dismiss()
        }
    }

    /// 附件加载失败不阻断详情（同 Web 静默）
    @MainActor func loadAttachments(_ app: AppModel) async {
        attachmentsLoading = true
        defer { attachmentsLoading = false }
        attachments = (try? await app.services.entries.attachments(entryID: entry.id)) ?? []
    }

    @MainActor func loadSettlement(_ app: AppModel) async {
        guard showsSettlement else { return }
        generation += 1
        let request = generation
        do {
            let view = try await app.services.settlement.settlement(entryID: entry.id)
            guard request == generation else { return }
            settlement = view
        } catch {
            guard request == generation else { return }
            if (error as? APIError)?.isCancelled == true { return }
            app.toast.error(APIError.message(error))
            settlementOpen = false
        }
    }

    @MainActor func toggleSettlement(_ app: AppModel) {
        settlementOpen.toggle()
        if settlementOpen && settlement == nil {
            Task { await loadSettlement(app) }
        }
    }

    /// 保存后重载结算（登记到账 / 标记等嵌套编辑器的回调；ReceivableEditorModel 已广播全局变更，这里只刷局部结算视图）
    @MainActor func onReceivableSaved(_ app: AppModel) async {
        await loadSettlement(app)
    }

    // MARK: - 候选收入 / 关联退款

    @MainActor func loadCandidates(_ app: AppModel) async {
        guard settlement != nil, !candidatesLoading else { return }
        candidatesLoading = true
        defer { candidatesLoading = false }
        do {
            let page = try await app.services.entries.linkCandidates(start: entry.occurredOn, size: 20)
            candidates = page.items
            candidatesLoaded = true
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            app.toast.error(APIError.message(error))
        }
    }

    @MainActor func linkCandidate(_ app: AppModel, income: Entry) async {
        guard let view = settlement, linkingID == nil else { return }
        linkingID = income.id
        defer { linkingID = nil }
        do {
            _ = try await app.services.entries.linkIncome(
                incomeID: income.id,
                sourceID: entry.id,
                sourceVersion: view.sourceVersion,
                incomeVersion: income.version)
            app.toast.success("已关联为退款")
            settlementTick += 1
            app.dataChanged(domains: .entriesAccountsReceivables)
            candidates = []
            candidatesLoaded = false
            await loadSettlement(app)
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            app.toast.error(APIError.message(error))
            errorTick += 1
            await loadSettlement(app)
        }
    }

    // MARK: - 票据附件

    @MainActor func uploadAttachment(_ app: AppModel, data: Data) async {
        guard !attachmentsBusy else { return }
        if attachments.count >= 5 {
            app.toast.show("每笔账目最多 5 张票据")
            return
        }
        attachmentsBusy = true
        defer { attachmentsBusy = false }
        // 图片先在后台压缩（同 Web：压缩失败回退原图，服务端大小校验兜底）
        let prepared = await ImageCompression.prepareAttachmentInBackground(data)
        let payload = prepared.data
        let fileName = "receipt-" + String(entry.id) + "-" + String(attachments.count + 1)
            + (prepared.isImage ? ".jpg" : ".bin")
        let mimeType = prepared.isImage ? "image/jpeg" : "application/octet-stream"
        do {
            let attachment = try await app.services.entries.uploadAttachment(
                entryID: entry.id,
                fileData: payload,
                fileName: fileName,
                mimeType: mimeType)
            attachments.append(attachment)
            app.toast.success("票据已挂到这笔账目")
            attachmentTick += 1
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            app.toast.error(APIError.message(error))
            errorTick += 1
        }
    }

    @MainActor func deleteAttachment(_ app: AppModel, attachment: EntryAttachment) async {
        guard !attachmentsBusy else { return }
        attachmentsBusy = true
        defer { attachmentsBusy = false }
        do {
            try await app.services.entries.deleteAttachment(id: attachment.id)
            attachments.removeAll { $0.id == attachment.id }
            attachmentTick += 1
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            app.toast.error(APIError.message(error))
            errorTick += 1
        }
    }

    // MARK: - 操作流

    /// 删除：成功关弹层并通知刷新；失败提示并重载账单
    @MainActor func remove(_ app: AppModel) async {
        guard !deleting else { return }
        deleting = true
        defer { deleting = false }
        do {
            try await app.services.entries.delete(id: entry.id, version: entry.version)
            deleteTick += 1
            app.sheets.dismiss()
            app.dataChanged(domains: .entriesAndAccounts)
            app.toast.success("账目已删除")
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            app.toast.error(APIError.message(error))
            errorTick += 1
            app.sheets.dismiss()
            app.dataChanged(domains: .entriesAndAccounts)
        }
    }

    /// 再记一笔：重新读取最新内容；特殊回款不能进入普通编辑器
    @MainActor func copyEntry(_ app: AppModel) async {
        guard !busy, !deleting, !isLoadingDetail else { return }
        busy = true
        defer { busy = false }
        do {
            let source = try await app.services.entries.entry(id: entry.id)
            if source.businessKind != .normal {
                app.toast.show(source.businessKind.label + "不支持再记一笔，请在原支出的结算中重新登记")
                return
            }
            app.sheets.replace(with: .editor(.copyEntry(EntrySeed(
                type: source.type,
                amount: Money.plain(source.amount),
                categoryID: source.categoryId,
                note: source.noteText))))
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            app.toast.error(APIError.message(error))
        }
    }

    @MainActor func editEntry(_ app: AppModel) {
        guard !deleting, !isLoadingDetail else { return }
        app.sheets.replace(with: .editor(.editEntry(entry)))
    }

    @MainActor func openRefund(_ app: AppModel) {
        app.sheets.replace(with: .recovery(entry))
    }

    @MainActor func openReceivables(_ app: AppModel) {
        app.sheets.dismissAll()
        app.router.open(.receivables)
    }

    /// 备注 #标签 → 关详情、账单页按全部日期搜该标签
    @MainActor func searchTag(_ app: AppModel, tag: String) {
        app.sheets.dismissAll()
        app.router.requestLedgerFilter(LedgerFilterRequest(keyword: "#" + tag, allDates: true))
    }

    // MARK: - 待收回编辑器上下文

    /// 标记代垫 / 标记待报销：source 版本用结算视图的 sourceVersion（回退账单版本）
    @MainActor func markContext(kind: String) -> ReceivableEditorContext {
        let source = ReceivableMarkSource(
            id: entry.id,
            version: settlement?.sourceVersion ?? entry.version,
            amount: entry.amount,
            categoryName: entry.categoryName,
            occurredOn: entry.occurredOn)
        return ReceivableEditorContext(mode: .mark(kind: kind), source: source, receivable: nil)
    }

    /// 结算视图里的报销/代垫摘要适配为编辑器上下文（按真实 kind 区分报销与代垫）
    @MainActor func receiptContext() -> ReceivableEditorContext? {
        guard let view = settlement, let brief = view.receivable else { return nil }
        let adapted = ReceivableView(
            id: brief.id,
            version: brief.version,
            sourceEntryId: view.sourceId,
            sourceVersion: view.sourceVersion,
            kind: brief.resolvedKind,
            counterparty: brief.counterparty,
            expectedAmount: brief.expectedAmount,
            receivedAmount: brief.receivedAmount,
            outstandingAmount: brief.outstandingAmount,
            expectedOn: brief.expectedOn,
            note: brief.note,
            active: brief.active,
            overdue: brief.overdue,
            progress: APIConstants.progressPartial,
            createdAt: Date(timeIntervalSince1970: 0),
            source: ReceivableSource(
                id: view.sourceId,
                amount: view.originalAmount,
                categoryName: view.categoryName,
                categoryIcon: view.categoryIcon,
                occurredOn: view.occurredOn,
                note: view.note,
                memberId: 0,
                memberNickname: ""),
            receipts: [])
        return ReceivableEditorContext(mode: .receipt, source: nil, receivable: adapted)
    }
}

// MARK: - 视图

@MainActor struct EntryDetailSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var model: EntryDetailModel

    init(entry: Entry) {
        _model = State(initialValue: EntryDetailModel(entry: entry))
    }

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.spacing) {
                    hero
                    fieldsCard
                    AttachmentGrid(
                        entryID: model.entry.id,
                        attachments: model.attachments,
                        isLoading: model.attachmentsLoading,
                        busy: model.attachmentsBusy,
                        onAdd: { data in
                            Task { await model.uploadAttachment(app, data: data) }
                        },
                        onDelete: { attachment in
                            Task { await model.deleteAttachment(app, attachment: attachment) }
                        }
                    )
                    if model.showsSettlement {
                        // 与 fieldsCard 同款实底卡面：结算区不再裸露在页面底色上
                        SettlementSection(model: model)
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .cardSurface()
                    }
                    // 嵌套待收回编辑器盖上来时强制收起历史（active=false），
                    // 不再硬编码 true：历史区随真实呈现状态折叠，关闭后需重新展开
                    EntryHistoryView(entryID: model.entry.id, active: model.receivingEditor == nil)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .cardSurface()
                    actionsFooter
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 32)
            }
            .background(Theme.pageBackground)
            .navigationTitle("账目详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        app.sheets.dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .medium))
                    }
                    .disabled(model.deleting)
                    .accessibilityLabel("关闭详情")
                }
                // 「编辑」只保留底部主动作栏一处，顶栏保持干净（关闭即可）
            }
        }
        // 默认以大弹层打开；下拉可收到半屏
        .presentationDetents([.large, .medium])
        .interactiveDismissDisabled(model.deleting)
        .sensoryFeedback(.success, trigger: model.deleteTick)
        .sensoryFeedback(.success, trigger: model.settlementTick)
        .sensoryFeedback(.success, trigger: model.attachmentTick)
        .sensoryFeedback(.error, trigger: model.errorTick)
        .task {
            await model.prepare(app)
        }
        .confirmationDialog("删除这笔账目？", isPresented: $model.confirmDelete, titleVisibility: .visible) {
            Button("确认删除", role: .destructive) {
                Task { await model.remove(app) }
            }
            Button("保留账目", role: .cancel) {}
        } message: {
            // 系统弹窗不吃 .privacyRedacted()：隐私模式下不回显金额，只提示后果
            if app.settings.privacyOn {
                Text("删除后不再计入收支统计。")
            } else {
                Text("\(model.entry.categoryName) ¥\(Money.format(model.entry.amount))，删除后不再计入收支统计。")
            }
        }
    }

    // MARK: - Hero

    private var hero: some View {
        HStack(alignment: .center, spacing: 14) {
            CategoryIconView(name: model.entry.categoryIcon, color: model.entry.categoryColor, size: 26)
            VStack(alignment: .leading, spacing: 4) {
                MoneyText(
                    model.entry.amount,
                    sign: model.entry.type == .expense ? .expense : .income,
                    showsCurrency: true,
                    colorized: true,
                    font: .title.bold()
                )
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                Text(heroCaption)
                    .font(.caption)
                    .foregroundColor(Theme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }

    private var heroCaption: String {
        var text = model.entry.categoryName + " · " + model.entry.type.label
        if model.isSpecial {
            text += " · " + model.entry.businessKind.label
        }
        return text
    }

    // MARK: - 字段区（两列网格；大字号单列）

    private var fieldColumns: [GridItem] {
        dynamicTypeSize.isAccessibilitySize
            ? [GridItem(.flexible(), spacing: 12)]
            : [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
    }

    private var fieldsCard: some View {
        // 备注不进两列网格（.gridCellColumns 会被 SwiftUI 静默忽略，备注被压在半栏）：
        // 放到网格下方的通栏，前面一条细分隔线，备注与 #标签 占满整卡宽度
        VStack(alignment: .leading, spacing: 14) {
            LazyVGrid(columns: fieldColumns, alignment: .leading, spacing: 14) {
                fieldCell(
                    model.entry.type == .expense ? "支出人" : "收款人",
                    value: model.entry.memberNickname)
                if model.entry.type == .expense {
                    fieldCell(
                        "归属",
                        value: Beneficiary.label(model.entry.beneficiaryKey, members: app.session.members))
                }
                if let discount = model.entry.discountAmount {
                    fieldCellMoney("优惠券", value: discount)
                }
                if let sourceID = model.entry.sourceEntryId {
                    fieldCell("关联支出", value: "#" + String(sourceID))
                }
                if let accountName = model.entry.accountName {
                    fieldCell("账户", value: accountName)
                }
                fieldCell("发生时间", value: model.entry.occurredOn + " " + model.entry.timeText)
                    .monospacedDigit()
                fieldCell(
                    "录入",
                    value: model.entry.createdByNickname + " · " + LedgerDate.shortStamp(model.entry.createdAt))
                    .monospacedDigit()
                if model.entry.updatedAt != model.entry.createdAt {
                    fieldCell(
                        "修改",
                        value: model.entry.updatedByNickname + " · " + LedgerDate.shortStamp(model.entry.updatedAt))
                        .monospacedDigit()
                }
            }
            if !model.entry.noteText.isEmpty {
                Rectangle()
                    .fill(Theme.borderLight)
                    .frame(height: 1)
                noteCell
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

    private var noteCell: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("备注")
                .font(.caption)
                .foregroundColor(Theme.textMuted)
            TaggedNoteText(model.entry.noteText, font: .subheadline, onTapTag: { tag in
                model.searchTag(app, tag: tag)
            })
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 操作区

    @ViewBuilder
    private var actionsFooter: some View {
        if model.isSpecial {
            Text(model.entry.businessKind.label + "记录请在原支出的结算中操作，或撤销后在回收站恢复。")
                .font(.footnote)
                .foregroundColor(Theme.textMuted)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 6)
        } else if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: 10) {
                deleteButton
                copyButton
                editButton
            }
        } else {
            HStack(spacing: 10) {
                deleteButton
                copyButton
                editButton
            }
        }
    }

    private var deleteButton: some View {
        Button {
            model.confirmDelete = true
        } label: {
            HStack(spacing: 6) {
                if model.deleting {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Theme.danger)
                } else {
                    Image(systemName: "trash")
                        .font(.footnote)
                }
                Text(model.deleting ? "删除中…" : "删除")
            }
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(
            RoundedRectangle(cornerRadius: Theme.chipRadius)
                .fill(Theme.dangerBackground)
        )
        .foregroundColor(Theme.danger)
        .disabled(model.deleting || model.isLoadingDetail)
    }

    private var copyButton: some View {
        Button {
            Task { await model.copyEntry(app) }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "plus.square.on.square")
                    .font(.footnote)
                Text("再记一笔")
            }
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(
            RoundedRectangle(cornerRadius: Theme.chipRadius)
                .fill(Theme.subtleBackground)
        )
        .foregroundColor(Theme.text)
        .disabled(model.deleting || model.isLoadingDetail)
    }

    private var editButton: some View {
        Button {
            model.editEntry(app)
        } label: {
            HStack(spacing: 6) {
                if model.isLoadingDetail {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Theme.onPrimary)
                } else {
                    Image(systemName: "pencil")
                        .font(.footnote)
                }
                Text(model.isLoadingDetail ? "正在获取…" : "编辑")
            }
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(
            RoundedRectangle(cornerRadius: Theme.chipRadius)
                .fill(Theme.primary)
        )
        .foregroundColor(Theme.onPrimary)
        .disabled(model.deleting || model.isLoadingDetail)
    }
}
