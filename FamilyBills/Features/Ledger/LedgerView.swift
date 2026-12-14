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

    private var ledgerRevisionKey: String {
        String(app.revisions.entries) + ":"
            + String(app.revisions.accounts) + ":"
            + String(app.revisions.receivables) + ":"
            + String(app.revisions.categories) + ":"
            + String(app.revisions.tags) + ":"
            + String(app.revisions.statements)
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
            .onChange(of: app.router.selectedTab) { _, tab in
                if tab == .ledger, needsRefreshWhenVisible {
                    needsRefreshWhenVisible = false
                    Task { await model.load(app, force: true) }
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
        let userItems = app.offlineQueue.visibleItems(for: app.currentMemberID)
        let userFailures = app.offlineQueue.visibleFailures(for: app.currentMemberID)
        if !userItems.isEmpty || !userFailures.isEmpty {
            PendingWritesStrip(
                items: Array(userItems.prefix(3)),
                failures: userFailures,
                pendingCount: app.offlineQueue.pendingCount(for: app.currentMemberID),
                pendingTotal: app.offlineQueue.pendingTotal(for: app.currentMemberID),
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
            sortMenu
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

    private var sortMenu: some View {
        Menu {
            ForEach(sortOptions, id: \.sort) { option in
                Button {
                    model.sort = option.sort
                } label: {
                    if model.sort == option.sort {
                        Label(option.title, systemImage: "checkmark")
                    } else {
                        Text(option.title)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 12, weight: .medium))
                Text("排序")
                    .font(.caption)
            }
            .foregroundColor(Theme.textSecondary)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("排序方式")
    }

    private struct SortOption {
        let sort: EntrySort
        let title: String
    }

    private var sortOptions: [SortOption] {
        [
            SortOption(sort: .dateDesc, title: "日期 · 最新"),
            SortOption(sort: .dateAsc, title: "日期 · 最早"),
            SortOption(sort: .amountDesc, title: "金额 · 高→低"),
            SortOption(sort: .amountAsc, title: "金额 · 低→高"),
        ]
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
                firstHelpRow
            }
        } else {
            entriesSection
        }
    }

    private var firstHelpRow: some View {
        HStack(spacing: 4) {
            Text("第一次用？")
                .font(.footnote)
                .foregroundColor(Theme.textMuted)
            Button {
                app.router.open(.help)
            } label: {
                Text("查看使用帮助")
                    .font(.footnote.weight(.semibold))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundColor(Theme.primary)
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .listRowSeparator(.hidden)
        .listRowInsets(rowInsets)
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
                entryRow(entry, showsDate: true)
            }
        } else {
            // 默认排序：每个日期一个真实 List Section（按 entry.id 稳定标识，避免增删改复用错乱）
            let owner = ownerMemberID
            ForEach(model.dayGroups) { group in
                let firstID = group.items.first?.id
                let lastID = group.items.last?.id
                Section {
                    ForEach(group.items) { entry in
                        groupedEntryRow(
                            entry: entry,
                            isFirst: entry.id == firstID,
                            isLast: entry.id == lastID,
                            ownerMemberID: owner)
                    }
                } header: {
                    LedgerDayHeader(group: group)
                        .listRowSeparator(.hidden)
                        .listRowInsets(rowInsets)
                }
            }
        }
        paginationRows
    }

    /// 日分组卡片内的一行：listRowBackground 用分段圆角拼成一张实底卡片，
    /// 行间细线只在非首行时出现；长按菜单提供查看详情 / 编辑 / 再记一笔。
    private func groupedEntryRow(entry: Entry, isFirst: Bool, isLast: Bool,
                                 ownerMemberID: Int?) -> some View {
        Button {
            handleRowTap(entry)
        } label: {
            VStack(spacing: 0) {
                if !isFirst {
                    Rectangle()
                        .fill(Theme.borderLight)
                        .frame(height: 1)
                        .padding(.leading, 56)
                }
                LedgerRow(
                    entry: entry,
                    isSelected: model.selectedIDs.contains(entry.id),
                    isManageMode: model.isManageMode,
                    ownerMemberID: ownerMemberID
                )
                .padding(.horizontal, 14)
            }
        }
        .buttonStyle(.plain)
        .foregroundColor(Theme.text)
        .contextMenu {
            Button {
                handleRowTap(entry)
            } label: {
                Label("查看详情", systemImage: "doc.text.magnifyingglass")
            }
            if entry.businessKind == .normal {
                Button {
                    app.sheets.present(.editor(.editEntry(entry)))
                } label: {
                    Label("编辑", systemImage: "pencil")
                }
                Button {
                    app.sheets.present(.editor(.copyEntry(EntrySeed(
                        type: entry.type,
                        amount: Money.plain(entry.amount),
                        categoryID: entry.categoryId,
                        note: entry.noteText))))
                } label: {
                    Label("再记一笔", systemImage: "plus.square.on.square")
                }
            }
        }
        .listRowBackground(sectionPiece(isFirst: isFirst, isLast: isLast))
        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        .listRowSeparator(.hidden)
    }

    /// 分组卡片的一段背景：首行上圆角、末行下圆角、中间直角（多行拼成一张实底卡片）
    private func sectionPiece(isFirst: Bool, isLast: Bool) -> some View {
        UnevenRoundedRectangle(
            topLeadingRadius: isFirst ? Theme.cardRadius : 0,
            bottomLeadingRadius: isLast ? Theme.cardRadius : 0,
            bottomTrailingRadius: isLast ? Theme.cardRadius : 0,
            topTrailingRadius: isFirst ? Theme.cardRadius : 0,
            style: .continuous
        )
        .fill(Theme.panel)
    }

    private func entryRow(_ entry: Entry, showsDate: Bool) -> some View {
        Button {
            handleRowTap(entry)
        } label: {
            LedgerRow(
                entry: entry,
                isSelected: model.selectedIDs.contains(entry.id),
                isManageMode: model.isManageMode,
                ownerMemberID: ownerMemberID,
                showsDate: showsDate
            )
        }
        .buttonStyle(.plain)
        .foregroundColor(Theme.text)
        // 金额排序平铺行与日分组行同款长按菜单：查看详情 / 编辑 / 再记一笔
        .contextMenu {
            Button {
                handleRowTap(entry)
            } label: {
                Label("查看详情", systemImage: "doc.text.magnifyingglass")
            }
            if entry.businessKind == .normal {
                Button {
                    app.sheets.present(.editor(.editEntry(entry)))
                } label: {
                    Label("编辑", systemImage: "pencil")
                }
                Button {
                    app.sheets.present(.editor(.copyEntry(EntrySeed(
                        type: entry.type,
                        amount: Money.plain(entry.amount),
                        categoryID: entry.categoryId,
                        note: entry.noteText))))
                } label: {
                    Label("再记一笔", systemImage: "plus.square.on.square")
                }
            }
        }
        .padding(.horizontal, 14)
        .cardSurface()
        .listRowSeparator(.hidden)
        .listRowInsets(rowInsets)
    }

    /// 管理模式点击切换选中；否则打开账目详情（B3 提供 EntryDetailSheet）
    private func handleRowTap(_ entry: Entry) {
        if model.isManageMode {
            model.toggleSelect(entry)
        } else {
            app.sheets.present(.entryDetail(entry))
        }
    }

    // MARK: - 分页哨兵 / 结尾

    @ViewBuilder
    private var paginationRows: some View {
        if model.reachedRenderCap {
            Text("已加载 \(String(model.items.count)) 笔（为保流畅已到上限），请缩小日期范围或搜索关键词查看更多。")
                .font(.caption)
                .foregroundColor(Theme.textMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .listRowSeparator(.hidden)
                .listRowInsets(rowInsets)
        } else if model.hasNext {
            if model.isLoadingMore {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在加载…")
                        .font(.caption)
                        .foregroundColor(Theme.textMuted)
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 8)
                .listRowSeparator(.hidden)
                .listRowInsets(rowInsets)
            }
            if model.loadError != nil {
                // 下一页加载失败：已加载数没变，哨兵 .task 不会再次触发，需显式重试入口
                Button {
                    Task { await model.load(app, more: true) }
                } label: {
                    Text("加载更多失败，点按重试")
                        .font(.footnote.weight(.semibold))
                        .foregroundColor(Theme.primary)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowSeparator(.hidden)
                .listRowInsets(rowInsets)
            } else {
                // 末尾哨兵行：出现 / 已加载数变化时取下一页
                Color.clear
                    .frame(height: 1)
                    .task(id: model.items.count) {
                        await model.load(app, more: true)
                    }
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets())
            }
        } else if model.reachedTotal {
            listEndMarker
        }
    }

    /// 「日子有迹可循」收尾线
    private var listEndMarker: some View {
        HStack(spacing: 10) {
            Rectangle()
                .fill(Theme.borderLight)
                .frame(height: 1)
                .frame(maxWidth: .infinity)
            Text("日子有迹可循")
                .font(.caption2)
                .foregroundColor(Theme.textFaint)
                .lineLimit(1)
            Rectangle()
                .fill(Theme.borderLight)
                .frame(height: 1)
                .frame(maxWidth: .infinity)
        }
        .padding(.vertical, 12)
        .listRowSeparator(.hidden)
        .listRowInsets(rowInsets)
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
                managePrincipal
            }
            ToolbarItem(placement: .topBarTrailing) {
                manageTrailing
            }
        } else {
            // 月份胶囊放中间（principal）：放左上角时右侧有 4 个按钮，导航栏只给它 80 多 pt，
            // 两个箭头占满后文字被挤成空白（UI-03 对照实验的结论）。标题让位给胶囊，底部 Tab 已标明页面
            ToolbarItem(placement: .principal) {
                principalView
            }
            ToolbarItem(placement: .topBarLeading) {
                // 筛选独占左侧：角标有完整落点，右侧按钮组也不再被挤
                filterButton
            }
            ToolbarItem(placement: .topBarTrailing) {
                // 更多、聊天、记一笔：导航栏右上角一组，不再用挡内容的悬浮按钮
                HStack(spacing: 2) {
                    moreMenu
                    ChatToolbarButton()
                    AddEntryToolbarButton()
                }
            }
        }
    }

    private var managePrincipal: some View {
        HStack(spacing: 8) {
            Text("已选 \(String(model.selectedIDs.count)) 笔")
                .font(.footnote.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            Button("全选本页") {
                model.selectAllPage()
            }
            .font(.footnote)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    private var manageTrailing: some View {
        HStack(spacing: 4) {
            Button {
                showBatchCategorySheet = true
            } label: {
                Text("改分类")
                    .font(.footnote)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 6)
                    .frame(minHeight: 36)
                    .contentShape(Rectangle())
            }
            .disabled(model.selectedIDs.isEmpty || model.isBatchBusy)
            Button {
                showBatchDeleteConfirm = true
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 15, weight: .medium))
                    // iOS 26 导航栏按钮自带外层玻璃胶囊，内部保持紧凑，
                    // 不再用 44×44 挤爆中间「已选 N 笔 / 全选本页」
                    .frame(width: 34, height: 36)
                    .contentShape(Rectangle())
            }
            .disabled(model.selectedIDs.isEmpty || model.isBatchBusy)
            .accessibilityLabel("删除所选")
        }
    }

    /// searchAllDates 时顶栏显示「全部日期」胶囊
    private var principalView: some View {
        Group {
            if model.searchAllDates {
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
                .layoutPriority(1)
                .glassPill()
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

    private var filterButton: some View {
        Button {
            showFilterSheet = true
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(model.filterCount > 0 ? Theme.primary : Theme.text)
                // iOS 26 导航栏自带外层玻璃圆钮，内部保持 36×36 给中间月份胶囊留出宽度
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
                .overlay(alignment: .topTrailing) {
                    if model.filterCount > 0 {
                        Text(String(model.filterCount))
                            .font(.system(size: 10, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Theme.danger))
                            .offset(x: 3, y: -2)
                            .accessibilityHidden(true)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            model.filterCount > 0 ? "筛选，\(String(model.filterCount)) 项条件生效" : "筛选"
        )
    }

    private var moreMenu: some View {
        Menu {
            Button {
                Task { await model.refresh(app) }
            } label: {
                Label("刷新", systemImage: "arrow.clockwise")
            }
            Button {
                model.toggleManage()
            } label: {
                Label(model.isManageMode ? "完成批量管理" : "批量管理", systemImage: "checklist")
            }
            Section("导出") {
                Button("标准 CSV") {
                    pendingExportFormat = .standard
                    showExportConfirm = true
                }
                Button("含结算列 CSV") {
                    pendingExportFormat = .settlementV1
                    showExportConfirm = true
                }
                Button("Excel 表格") {
                    pendingExportFormat = .xlsx
                    showExportConfirm = true
                }
            }
            Button {
                app.sheets.present(.transfers(
                    month: model.month,
                    start: model.range.start,
                    end: model.range.end
                ))
            } label: {
                Label("转账", systemImage: "arrow.left.arrow.right")
            }
            Toggle("隐私模式", isOn: privacyBinding)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(Theme.text)
                .frame(width: 32, height: 36)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("更多操作")
    }

    private var privacyBinding: Binding<Bool> {
        Binding(
            get: { app.settings.privacyOn },
            set: { app.settings.privacyOn = $0 }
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

    // MARK: - 搜索建议（最近 8 条）：随搜索层下沉到 LedgerSearchLayer
}

/// 搜索层子视图：持有搜索草稿与聚焦态。每次键入 / 聚焦只让这一小层重算，
/// LedgerView.body 与整张列表（dayGroups 等大对象）不再参与逐字符 diff。
@MainActor private struct LedgerSearchLayer<Content: View>: View {
    @Environment(AppModel.self) private var app
    let model: LedgerModel
    @ViewBuilder let content: Content

    /// 搜索框本地草稿：打字不再写回 model（避免每个字符触发 queryKey 级联重算）
    @State private var searchDraft = ""
    /// 其它页面请求聚焦搜索框（Router.requestLedgerSearchFocus）
    @FocusState private var searchFocused: Bool

    var body: some View {
        content
            .searchable(
                text: $searchDraft,
                placement: .navigationBarDrawer(displayMode: .automatic),
                prompt: "搜索备注或 #标签"
            )
            .searchFocused($searchFocused)
            .searchSuggestions {
                suggestions
            }
            .onChange(of: app.router.ledgerSearchFocusTick) { _, _ in
                searchFocused = true
            }
            .onSubmit(of: .search) {
                model.searchDraft = searchDraft
                model.applySearch(app)
            }
            .onChange(of: model.searchDraft, initial: true) { _, value in
                // 外部改动（清空搜索 / applyFilterRequest）同步进本地草稿，双向一致
                if searchDraft != value {
                    searchDraft = value
                }
            }
    }

    // MARK: - 搜索建议（最近 8 条）

    @ViewBuilder
    private var suggestions: some View {
        if !model.searchHistory.isEmpty {
            ForEach(model.searchHistory, id: \.self) { keyword in
                Text(keyword)
                    .searchCompletion(keyword)
            }
            Button {
                model.clearSearchHistory(app)
            } label: {
                Text("清除搜索历史")
                    .font(.caption)
                    .foregroundColor(Theme.textMuted)
            }
            .buttonStyle(.plain)
        }
    }
}

// MARK: - 批量改分类 Sheet（分类网格 → 确认）

@MainActor private struct BatchCategorySheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let model: LedgerModel
    @State private var selection: Int?
    @State private var showConfirm = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("为已选 \(String(model.selectedIDs.count)) 笔选择目标分类；收支类型不匹配的账目会自动跳过。")
                        .font(.footnote)
                        .foregroundColor(Theme.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 10)], spacing: 10) {
                        ForEach(app.session.categories) { category in
                            categoryCell(category)
                        }
                    }
                }
                .padding(16)
            }
            .navigationTitle("改到哪个分类")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .medium))
                    }
                    .accessibilityLabel("关闭")
                }
            }
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 12) {
                    Button("取消") {
                        dismiss()
                    }
                    .buttonStyle(.glass)
                    Button {
                        showConfirm = true
                    } label: {
                        if model.isBatchBusy {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Text("改 \(String(model.selectedIDs.count)) 笔分类")
                        }
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(selection == nil || model.isBatchBusy)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
                // 内容会从按钮栏下面滚过：实底铺到屏幕底边，顶部一条细线
                .background(Theme.pageBackground.ignoresSafeArea(edges: .bottom))
                .overlay(alignment: .top) {
                    Rectangle()
                        .fill(Theme.borderLight)
                        .frame(height: 1)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .confirmationDialog(
            "改 \(String(model.selectedIDs.count)) 笔的分类？",
            isPresented: $showConfirm,
            titleVisibility: .visible
        ) {
            Button("确认修改") {
                guard let selection else { return }
                dismiss()
                Task { await model.batchChangeCategory(app, to: selection) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("类型不匹配或有关联结算的账目会自动跳过；操作逐笔留痕。")
        }
    }

    private func categoryCell(_ category: Category) -> some View {
        let selected = selection == category.id
        return Button {
            selection = category.id
        } label: {
            VStack(spacing: 6) {
                CategoryIconView(name: category.icon, color: category.color, size: 22)
                Text(category.name)
                    .font(.caption)
                    .foregroundColor(Theme.text)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: Theme.chipRadius)
                    .fill(selected ? Theme.primarySoft : Theme.subtleBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.chipRadius)
                    .strokeBorder(selected ? Theme.primary : Theme.borderLight, lineWidth: selected ? 1.5 : 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
