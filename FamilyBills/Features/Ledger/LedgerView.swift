import SwiftUI

// 任务 B1 · 账单 Tab 首页（移植 LedgerView.vue 列表与工具部分）。
// 导航栏：中间 = MonthPicker / 全部日期胶囊；左上角 = 筛选按钮（条件角标）；右上角 =「…」菜单 + 聊天 + 记一笔；
// 批量管理模式下导航栏切为操作工具栏；列表按日分组（金额排序平铺）。

@MainActor struct LedgerView: View {
    @Environment(AppModel.self) private var app
    @State private var model = LedgerModel()

    @State private var showFilterSheet = false
    @State private var pendingExportFormat: EntryExportFormat?
    @State private var showExportConfirm = false
    @State private var showBatchCategorySheet = false
    @State private var showBatchDeleteConfirm = false
    /// 后台 Tab 收到领域变更时仅打脏标记，切回账单 Tab 再刷新，避免后台无效请求
    @State private var needsRefreshWhenVisible = false
    @State private var needsStatementsRefreshWhenVisible = false

    private var ledgerRevisionKey: String {
        String(app.revisions.entries) + ":"
            + String(app.revisions.accounts) + ":"
            + String(app.revisions.receivables) + ":"
            + String(app.revisions.categories) + ":"
            + String(app.revisions.tags)
    }

    var body: some View {
        // 搜索层独立成子视图：搜索框每次键入 / 聚焦只重建这一小层，整页列表不再跟着重算
        LedgerSearchLayer(model: model, content: {
            listContent
        })
            .navigationTitle("家庭账单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbarContent }
            .refreshable { await model.refresh(app) }
            .onAppear {
                model.hydrateFromCache(app)
                if needsRefreshWhenVisible {
                    needsRefreshWhenVisible = false
                    Task { await model.load(app, force: true) }
                }
                if needsStatementsRefreshWhenVisible {
                    needsStatementsRefreshWhenVisible = false
                    Task { await model.loadStatements(app) }
                }
            }
            .task { await model.onAppear(app) }
            .onChange(of: model.queryKey) { _, _ in
                model.prepareForQueryChange(app)
                Task { await model.load(app) }
            }
            .onChange(of: ledgerRevisionKey) { _, _ in
                if app.router.selectedTab == .ledger {
                    Task { await model.load(app, force: true) }
                } else {
                    needsRefreshWhenVisible = true
                }
            }
            .onChange(of: app.revisions.statements) { _, _ in
                guard model.statementEnabled else { return }
                if app.router.selectedTab == .ledger {
                    Task { await model.loadStatements(app) }
                } else {
                    needsStatementsRefreshWhenVisible = true
                }
            }
            .onChange(of: app.router.selectedTab) { _, tab in
                if tab == .ledger {
                    if needsRefreshWhenVisible {
                        needsRefreshWhenVisible = false
                        Task { await model.load(app, force: true) }
                    }
                    if needsStatementsRefreshWhenVisible {
                        needsStatementsRefreshWhenVisible = false
                        Task { await model.loadStatements(app) }
                    }
                }
            }
            .onChange(of: app.resumeTick) { _, _ in
                // 切回前台超过 30 秒：仅当在账单 Tab 且数据已过旧才静默刷新
                if model.isStaleForResume() {
                    if app.router.selectedTab == .ledger {
                        Task { await model.load(app, force: true) }
                    } else {
                        needsRefreshWhenVisible = true
                    }
                }
            }
            .onChange(of: app.router.ledgerFilterRequest) { _, _ in
                model.applyFilterRequest(app)
            }
            .onChange(of: app.router.ledgerStatementMonth) { _, target in
                guard target != nil else { return }
                Task { await model.consumeStatementRequest(app) }
            }
            .sheet(isPresented: $showFilterSheet) {
                LedgerFilterSheet(model: model)
            }
            .sheet(isPresented: exportedBinding) {
                if let file = model.exportedFile {
                    ExportSheet(file: file, onClose: {
                        model.closeExportedFile()
                    })
                }
            }
            .sheet(isPresented: $showBatchCategorySheet) {
                BatchCategorySheet(model: model)
            }
            .confirmationDialog(
                exportConfirmTitle,
                isPresented: $showExportConfirm,
                titleVisibility: .visible
            ) {
                Button("导出") {
                    if let format = pendingExportFormat {
                        model.startExport(app, format: format)
                    }
                    pendingExportFormat = nil
                }
                Button("取消", role: .cancel) {
                    pendingExportFormat = nil
                }
            } message: {
                Text(exportConfirmMessage)
            }
            .confirmationDialog(
                "删除所选 \(String(model.selectedIDs.count)) 笔？",
                isPresented: $showBatchDeleteConfirm,
                titleVisibility: .visible
            ) {
                Button("删除所选", role: .destructive) {
                    Task { await model.batchRemove(app) }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将移入回收站（可在回收站恢复）；对方正在编辑的账目会自动跳过。")
            }
            .sensoryFeedback(.success, trigger: model.successTick)
            .sensoryFeedback(.error, trigger: model.errorTick)
    }

    // MARK: - 列表主体

    private var listContent: some View {
        List {
            if model.guideVisible(app) {
                onboardingRow
            }
            summaryRow
            searchHintRow
            exportProgressRow
            pendingWritesRow
            noticeRows
            filterSummaryRow
            statementRow
            detailHeaderRow
            detailRows
            updatedAtRow
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Theme.pageBackground)
        .scrollDismissesKeyboard(.interactively)
        // 底部避让：内容不再被悬浮 / 下滑折叠的 TabBar 挡住
        .contentMargins(.bottom, 96, for: .scrollContent)
    }

    private var rowInsets: EdgeInsets {
        EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16)
    }

    // MARK: - 引导卡

    private var onboardingRow: some View {
        OnboardingCard(
            familyName: app.session.family?.name ?? "",
            onRenameFamily: { app.router.open(.family) },
            onFirstEntry: { app.sheets.present(.editor(.newEntry)) },
            onInvite: { app.router.open(.family) },
            onDemo: { app.enterDemo() },
            onSkip: { app.settings.onboardingSkipped = true }
        )
        .listRowSeparator(.hidden)
        .listRowInsets(rowInsets)
    }

    // MARK: - 摘要卡 + 预算条

    private var summaryRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            SummaryCards(
                totals: model.current?.totals,
                pending: model.isInitialPending,
                expenseLabel: model.heroLabel
            )
            if model.showsBudgetBar(app.session.budgetTotal) {
                BudgetBar(
                    budget: app.session.budgetTotal,
                    spent: model.budgetSpent,
                    carry: app.session.budgetCarry,
                    note: budgetNote,
                    onAdjust: { app.router.open(.budget) }
                )
            } else if let refundIncome = model.current?.totals.refundIncome, refundIncome > 0 {
                Text("其中退款收入 ¥" + Money.format(refundIncome) + "。").privacyRedacted()
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundColor(Theme.textMuted)
                    .padding(.horizontal, 4)
            }
        }
        .listRowSeparator(.hidden)
        .listRowInsets(rowInsets)
    }

    /// 有退款收入时的说明：预算条内 vs 摘要卡下方
    private var budgetNote: String? {
        guard let refundIncome = model.current?.totals.refundIncome, refundIncome > 0 else { return nil }
        return "其中退款收入 ¥" + Money.format(refundIncome) + "，预算按扣除退款后的净支出计算。"
    }

    // MARK: - 搜索空结果提示

    @ViewBuilder
    private var searchHintRow: some View {
        if let current = model.current, !model.appliedKeyword.isEmpty, current.total == 0 {
            VStack(alignment: .leading, spacing: 6) {
                Text("当前范围没有找到" + "\"" + model.appliedKeyword + "\"" + "的账目")
                    .font(.footnote)
                    .foregroundColor(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 14) {
                    Button {
                        model.clearSearch()
                    } label: {
                        Text("清空关键词")
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    if !model.searchAllDates {
                        Button {
                            model.expandToAllDates()
                        } label: {
                            Text("扩大到全部日期")
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                    }
                }
                .font(.footnote.weight(.semibold))
                .foregroundColor(Theme.primary)
                .buttonStyle(.plain)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .listRowSeparator(.hidden)
            .listRowInsets(rowInsets)
        }
    }

    // MARK: - 导出进行中

    @ViewBuilder
    private var exportProgressRow: some View {
        if model.isExporting {
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text("正在准备导出文件…")
                    .font(.footnote)
                    .foregroundColor(Theme.textSecondary)
                Spacer(minLength: 12)
                Button {
                    model.cancelExport()
                } label: {
                    Text("取消导出")
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .font(.footnote.weight(.semibold))
                .foregroundColor(Theme.primary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .cardSurface()
            .listRowSeparator(.hidden)
            .listRowInsets(rowInsets)
        }
    }

    // MARK: - 待同步条

    @ViewBuilder
    private var pendingWritesRow: some View {
        // 离线队列按 (服务器, 家庭, 用户) 分作用域：只显示当前作用域的项，换号 / 换家庭不串账
        let userItems = app.offlineQueue.visibleItems
        let userFailures = app.offlineQueue.visibleFailures
        if !userItems.isEmpty || !userFailures.isEmpty {
            PendingWritesStrip(
                items: Array(userItems.prefix(3)),
                failures: userFailures,
                pendingCount: app.offlineQueue.pendingCount,
                pendingTotal: app.offlineQueue.pendingTotal,
                offline: model.offlineSince != nil,
                isSyncing: model.isSyncing,
                onSync: { Task { await model.syncNow(app) } },
                onDismissFailure: { failure in
                    model.dismissQueueFailure(app, id: failure.id)
                }
            )
            .listRowSeparator(.hidden)
            .listRowInsets(rowInsets)
        }
    }

    // MARK: - 离线横幅 / 行内错误条

    @ViewBuilder
    private var noticeRows: some View {
        if let offlineSince = model.offlineSince, model.current != nil {
            ErrorBanner(
                message: "当前为离线数据 · 缓存于 " + LedgerDate.clockTime(offlineSince) + "，可能不是最新。",
                actionTitle: "重新加载",
                action: { Task { await model.load(app) } }
            )
            .listRowSeparator(.hidden)
            .listRowInsets(rowInsets)
        } else if let loadError = model.loadError, model.current != nil {
            ErrorBanner(
                message: loadError + " 当前保留上次结果。",
                actionTitle: "重试",
                action: { Task { await model.load(app) } }
            )
            .listRowSeparator(.hidden)
            .listRowInsets(rowInsets)
        }
    }

    // MARK: - 筛选摘要条

    @ViewBuilder
    private var filterSummaryRow: some View {
        if model.isFiltered && !showFilterSheet {
            HStack(alignment: .center, spacing: 10) {
                Text(filterSummaryText)
                    .font(.caption)
                    .foregroundColor(Theme.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 12)
                Button {
                    model.resetFilters()
                } label: {
                    Text("清除筛选")
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .font(.caption.weight(.semibold))
                .foregroundColor(Theme.primary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .cardSurface(radius: Theme.cardRadius)
            .listRowSeparator(.hidden)
            .listRowInsets(rowInsets)
        }
    }

    private var filterSummaryText: String {
        var text = model.appliedKeyword.isEmpty ? "已应用筛选条件" : "关键词：" + model.appliedKeyword
        if model.filterCount > 1 {
            text += " · \(String(model.filterCount)) 项条件"
        }
        return text
    }

    // MARK: - 月度对账单入口

    @ViewBuilder
    private var statementRow: some View {
        if model.statementStripVisible(app) {
            StatementStrip(row: model.monthStatement, onTap: {
                if let statement = model.monthStatement {
                    app.sheets.present(.statement(id: statement.id))
                } else {
                    Task { await model.openOrCreateStatement(app, month: model.month) }
                }
            })
            .listRowSeparator(.hidden)
            .listRowInsets(rowInsets)
        }
    }

    // MARK: - 明细区头

    private var detailHeaderRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("账单明细")
                    .font(.headline)
                    .foregroundColor(Theme.textHeading)
                Text(detailCaption)
                    .font(.caption)
                    .foregroundColor(Theme.textMuted)
            }
            Spacer(minLength: 12)
            LedgerSortMenu(model: model)
        }
        .padding(.top, 8)
        .listRowSeparator(.hidden)
        .listRowInsets(rowInsets)
    }

    private var detailCaption: String {
        var text = ""
        if let current = model.current {
            text = String(current.total) + " 笔记录"
        } else {
            text = "按日期查看"
        }
        if model.isFiltered {
            text += " · 当前筛选"
        }
        return text
    }

    // MARK: - 明细行 / 状态三件套

    @ViewBuilder
    private var detailRows: some View {
        if model.isInitialPending {
            SkeletonListView()
                .listRowSeparator(.hidden)
                .listRowInsets(rowInsets)
        } else if let loadError = model.loadError, model.current == nil {
            AsyncStateView(
                kind: .error,
                title: "账单还没加载出来",
                message: loadError,
                actionTitle: "重新加载",
                action: { Task { await model.load(app) } }
            )
            .listRowSeparator(.hidden)
            .listRowInsets(rowInsets)
        } else if model.items.isEmpty || model.current == nil {
            AsyncStateView(
                kind: .empty,
                title: model.isFiltered ? "这个范围里还没有记录" : "日子，从第一笔开始",
                message: model.isFiltered ? "换个日期、分类或成员再看看。" : "一顿早餐、一袋水果，都可以是开始。",
                actionTitle: model.isFiltered ? "清除筛选" : "记下第一笔",
                action: {
                    if model.isFiltered {
                        model.resetFilters()
                    } else {
                        app.sheets.present(.editor(.newEntry))
                    }
                }
            )
            .listRowSeparator(.hidden)
            .listRowInsets(rowInsets)
            if model.isVirginEmpty(app) {
                LedgerFirstHelpRow(rowInsets: rowInsets)
            }
        } else {
            entriesSection
        }
    }

    /// 付款人配色基准：成员序号 0（账单主人）的 id；行只接收这个标量，不再每行读环境
    private var ownerMemberID: Int? {
        app.session.members.first?.id
    }

    @ViewBuilder
    private var entriesSection: some View {
        if model.isAmountSort {
            // 金额排序：平铺并在备注行显示日期
            ForEach(model.items) { entry in
                LedgerFlatEntryRow(
                    entry: entry,
                    isSelected: model.selectedIDs.contains(entry.id),
                    isManageMode: model.isManageMode,
                    ownerMemberID: ownerMemberID,
                    showsDate: true,
                    rowInsets: rowInsets,
                    onTap: { handleRowTap(entry) }
                )
            }
        } else {
            // 默认排序：每个日期一个真实 List Section（按 entry.id 稳定标识，避免增删改复用错乱）
            let owner = ownerMemberID
            ForEach(model.dayGroups) { group in
                let firstID = group.items.first?.id
                let lastID = group.items.last?.id
                Section {
                    ForEach(group.items) { entry in
                        LedgerGroupedEntryRow(
                            entry: entry,
                            isFirst: entry.id == firstID,
                            isLast: entry.id == lastID,
                            isSelected: model.selectedIDs.contains(entry.id),
                            isManageMode: model.isManageMode,
                            ownerMemberID: owner,
                            onTap: { handleRowTap(entry) }
                        )
                    }
                } header: {
                    LedgerDayHeader(group: group)
                        .listRowSeparator(.hidden)
                        .listRowInsets(rowInsets)
                }
            }
        }
        LedgerPaginationSection(model: model, rowInsets: rowInsets)
    }

    /// 管理模式点击切换选中；否则打开账目详情（B3 提供 EntryDetailSheet）
    private func handleRowTap(_ entry: Entry) {
        if model.isManageMode {
            model.toggleSelect(entry)
        } else {
            app.sheets.present(.entryDetail(entry))
        }
    }

    private var updatedAtRow: some View {
        Group {
            if !model.lastUpdatedAt.isEmpty && model.current != nil {
                Text(model.lastUpdatedAt + " 更新")
                    .font(.caption2)
                    .foregroundColor(Theme.textFaint)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.bottom, 8)
                    .listRowSeparator(.hidden)
                    .listRowInsets(rowInsets)
            }
        }
    }

    // MARK: - 导航栏

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if model.isManageMode {
            ToolbarItem(placement: .topBarLeading) {
                Button("完成") {
                    model.toggleManage()
                }
            }
            ToolbarItem(placement: .principal) {
                LedgerManageToolbarPrincipal(
                    selectedCount: model.selectedIDs.count,
                    onSelectAll: { model.selectAllPage() }
                )
            }
            ToolbarItem(placement: .topBarTrailing) {
                LedgerManageToolbarTrailing(
                    isDisabled: model.selectedIDs.isEmpty || model.isBatchBusy,
                    onChangeCategory: { showBatchCategorySheet = true },
                    onDelete: { showBatchDeleteConfirm = true }
                )
            }
        } else {
            // 月份胶囊放中间（principal）：放左上角时右侧有 4 个按钮，导航栏只给它 80 多 pt，
            // 两个箭头占满后文字被挤成空白（UI-03 对照实验的结论）。标题让位给胶囊，底部 Tab 已标明页面
            ToolbarItem(placement: .principal) {
                principalView
            }
            ToolbarItem(placement: .topBarLeading) {
                // 筛选独占左侧：角标有完整落点，右侧按钮组也不再被挤
                LedgerFilterToolbarButton(filterCount: model.filterCount) {
                    showFilterSheet = true
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                // 更多、聊天、记一笔：导航栏右上角一组，不再用挡内容的悬浮按钮
                HStack(spacing: 2) {
                    LedgerMoreToolbarMenu(model: model) { format in
                        pendingExportFormat = format
                        showExportConfirm = true
                    }
                    ChatToolbarButton()
                    AddEntryToolbarButton()
                }
            }
        }
    }

    /// searchAllDates 时顶栏显示「全部日期」胶囊；点按退出全部日期（只清这一项，其它筛选保留），
    /// 回到月份选择器
    private var principalView: some View {
        Group {
            if model.searchAllDates {
                Button {
                    model.searchAllDates = false
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "calendar")
                            .font(.footnote)
                            .foregroundColor(Theme.primary)
                        Text("全部日期")
                            .font(.subheadline.weight(.medium))
                            .foregroundColor(Theme.text)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .padding(.horizontal, 8)
                    .frame(minHeight: 34)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .layoutPriority(1)
                .glassPill()
                .accessibilityLabel("退出全部日期")
            } else {
                MonthPicker(month: monthBinding, allowFuture: true)
            }
        }
    }

    private var monthBinding: Binding<String> {
        Binding(
            get: { model.month },
            set: { model.month = $0 }
        )
    }

    // MARK: - 导出确认

    private var exportedBinding: Binding<Bool> {
        Binding(
            get: { model.exportedFile != nil },
            set: { if !$0 { model.closeExportedFile() } }
        )
    }

    private var exportConfirmTitle: String {
        guard let format = pendingExportFormat else { return "导出" }
        switch format {
        case .settlementV1: return "导出（含结算列）"
        case .xlsx: return "导出 Excel"
        case .standard: return "导出 CSV"
        }
    }

    private var exportConfirmMessage: String {
        let summary = model.exportSummary(app)
        var message = "将导出 " + model.range.start + " 至 " + model.range.end
        if !summary.isEmpty {
            message += "，" + summary
        }
        message += " 的全部有效账目。"
        return message
    }
}
