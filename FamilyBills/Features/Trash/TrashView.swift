import SwiftUI

// 任务 B3 · 回收站（移植 views/TrashView.vue，Route.trash 目的地）。
// 类型 / 收付款人 / 删除人筛选 + 游标分页；恢复按普通 / 特殊回款分流：
// 普通 = restoreEntry（DUPLICATE_SUSPECTED 确认后同 requestId + force 重试，按账目缓存命令），
// 特殊回款 = settlement(sourceEntryId) → restoreRecovery。彻底删除 / 清空均需确认。

/// 普通恢复的命令缓存：同一 requestId 贯穿 DUPLICATE_SUSPECTED 的 force 重试
private struct RestoreCommand {
    let version: Int
    let requestID: String
    var force: Bool
}

/// 列表行快照：删除时间短格式在加载 / 翻页合并时算好，行 body 零格式化
struct TrashRowSnapshot: Identifiable {
    let entry: TrashEntry
    /// entry.deletedAt 的短格式（"12-11 14:06" 口径）；无删除时间为空串
    let deletedAtShort: String

    init(entry: TrashEntry) {
        self.entry = entry
        if let deletedAt = entry.deletedAt {
            self.deletedAtShort = LedgerDate.shortStamp(deletedAt)
        } else {
            self.deletedAtShort = ""
        }
    }

    var id: Int { entry.id }
}

@MainActor
@Observable
final class TrashModel {
    // 筛选（0 = 全部）
    var typeSentinel = 0
    var memberFilter = 0
    var deleterFilter = 0

    private(set) var result: TrashPage?
    /// 列表行快照（含预格式化的删除时间短文案）
    private(set) var rows: [TrashRowSnapshot] = []
    private(set) var isLoading = false
    private(set) var isLoadingMore = false
    private(set) var error = ""
    /// 详情 Sheet 的条目（fetch trashEntry 后的最新数据）
    private(set) var selected: TrashEntry?
    private(set) var restoringID: Int?
    private(set) var purgingID: Int?
    private(set) var emptying = false
    /// DUPLICATE_SUSPECTED 待确认的恢复目标
    var duplicateTarget: TrashEntry?
    /// 恢复 / 删除 / 清空成功与失败计数（触觉反馈）
    var successTick = 0
    var errorTick = 0

    @ObservationIgnored private var commands: [Int: RestoreCommand] = [:]
    @ObservationIgnored private var generation = 0
    /// 已并入列表的条目 id（跨页去重，翻页只做 O(pageSize) 追加；非观察字段）
    @ObservationIgnored private var seenIDs: Set<Int> = []
    /// 当前列表对应的筛选键：筛选变化后的整页加载失败时不再保留旧筛选的行与游标
    @ObservationIgnored private var loadedFilterKey: String?
    /// 最近一次失败的是否是「加载更多」：重试按钮按它决定续拉还是整页重载
    @ObservationIgnored private(set) var failedMore = false
    /// 本地已移除（恢复 / 彻底删除成功）的条目 id：在途「加载更多」返回时不再把它们并回列表
    @ObservationIgnored private var removedIDs: Set<Int> = []

    var total: Int { result?.total ?? 0 }
    var hasMore: Bool { result?.hasMore ?? false }

    /// 任一筛选生效中：筛选状态下的列表不是「全部回收站」，清空按钮隐藏（防误删筛选外的账目）
    var hasActiveFilter: Bool {
        typeSentinel != 0 || memberFilter != 0 || deleterFilter != 0
    }

    /// 三个筛选项的组合键：任一变化只触发一次列表重载
    var filterKey: String {
        String(typeSentinel) + ":" + String(memberFilter) + ":" + String(deleterFilter)
    }

    var typeFilter: EntryType? {
        switch typeSentinel {
        case 1: return .expense
        case 2: return .income
        default: return nil
        }
    }

    // MARK: - 列表

    @MainActor func load(_ app: AppModel, more: Bool = false) async {
        if more {
            guard !isLoading, !isLoadingMore, result?.hasMore == true else { return }
        } else if loadedFilterKey != filterKey {
            // 筛选变化后的整页加载：先清掉旧筛选的行 / 游标，失败时也不会拿旧游标在新筛选下续拉
            rows = []
            seenIDs = []
            result = nil
            failedMore = false
        }
        generation += 1
        let request = generation
        if more {
            isLoadingMore = true
        } else {
            isLoading = true
            isLoadingMore = false
            failedMore = false
        }
        error = ""
        defer {
            if request == generation {
                isLoading = false
                isLoadingMore = false
            }
        }
        do {
            let page = try await app.services.entries.trash(TrashQuery(
                type: typeFilter,
                memberId: memberFilter > 0 ? memberFilter : nil,
                deletedBy: deleterFilter > 0 ? deleterFilter : nil,
                cursor: more ? result?.nextCursor : nil,
                size: 20))
            guard request == generation else { return }
            result = page
            loadedFilterKey = filterKey
            // 按 id 去重合并，保持出现顺序；翻页不再重建已有行的 order+byID
            if more {
                var appended: [TrashRowSnapshot] = []
                for item in page.items where !seenIDs.contains(item.id) && !removedIDs.contains(item.id) {
                    seenIDs.insert(item.id)
                    appended.append(TrashRowSnapshot(entry: item))
                }
                rows.append(contentsOf: appended)
            } else {
                var fresh: [TrashRowSnapshot] = []
                var ids: Set<Int> = []
                for item in page.items where !ids.contains(item.id) {
                    ids.insert(item.id)
                    fresh.append(TrashRowSnapshot(entry: item))
                }
                seenIDs = ids
                rows = fresh
                // 全量重取是权威数据：本地移除记录就此作废
                removedIDs = []
            }
        } catch {
            guard request == generation else { return }
            if (error as? APIError)?.isCancelled == true { return }
            self.error = APIError.message(error)
            failedMore = more
        }
    }

    /// 点击行：拉最新详情后打开弹层（detailLoadingID 忙锁防重复点击重复请求）
    /// 正在拉详情的条目 id（非 nil = 详情请求进行中）
    private(set) var detailLoadingID: Int?

    @MainActor func openDetail(_ app: AppModel, entry: TrashEntry) async {
        guard detailLoadingID == nil else { return }
        // 换一条详情就作废上一条挂着的「疑似重复」目标：确认弹层绑定的是当前详情条目
        duplicateTarget = nil
        detailLoadingID = entry.id
        defer { detailLoadingID = nil }
        do {
            selected = try await app.services.entries.trashEntry(id: entry.id)
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            app.toast.error(APIError.message(error))
        }
    }

    func closeDetail() {
        selected = nil
        duplicateTarget = nil
    }

    /// 就地移除一行并同步总数：恢复 / 彻底删除成功后列表立即反馈，不必等重载返回
    private func removeRow(_ id: Int) {
        rows.removeAll { $0.id == id }
        seenIDs.remove(id)
        // 记进已移除集合：在途「加载更多」返回时不再把这一行并回列表
        removedIDs.insert(id)
        if let page = result {
            result = TrashPage(
                items: page.items.filter { $0.id != id },
                total: max(0, page.total - 1),
                nextCursor: page.nextCursor,
                hasMore: page.hasMore)
        }
    }

    // MARK: - 恢复

    /// 确认弹层之后执行；普通 / 特殊回款分流（同 TrashView.vue 的 restore）
    /// 统一写互斥：恢复 / 彻底删除 / 清空同时只允许一个在途（并发会让行移除与重载互相踩）
    var isBusy: Bool { restoringID != nil || purgingID != nil || emptying }

    @MainActor func restore(_ app: AppModel, entry: TrashEntry) async {
        guard !isBusy else { return }
        let special = entry.businessKind != .normal
        restoringID = entry.id
        defer { restoringID = nil }
        if special {
            guard let sourceID = entry.sourceEntryId else {
                app.toast.error("账目信息不完整，请刷新后再试")
                return
            }
            do {
                let settlement = try await app.services.settlement.settlement(entryID: sourceID)
                let response = try await app.services.settlement.restoreRecovery(
                    recoveryID: entry.id,
                    recoveryVersion: entry.version,
                    sourceVersion: settlement.sourceVersion)
                selected = nil
                app.toast.success(response.replayed ? "已确认恢复状态" : "退款已恢复")
                successTick += 1
                // 特殊回款恢复关联退款来源账目与备注标签：receivables / tags 一起广播
                app.dataChanged(domains: .entriesAccountsReceivablesTags)
                await load(app)
            } catch {
                if (error as? APIError)?.isCancelled == true { return }
                app.toast.error(APIError.message(error))
                errorTick += 1
            }
            return
        }
        var command = commands[entry.id]
        if command == nil || command?.version != entry.version {
            command = RestoreCommand(
                version: entry.version,
                requestID: UUID().uuidString.lowercased(),
                force: false)
            commands[entry.id] = command
        }
        guard let command else { return }
        await runRestore(app, entry: entry, command: command)
    }

    /// 「已有相似账目」确认后：同一 requestId + force 重试
    @MainActor func confirmDuplicateRestore(_ app: AppModel) async {
        guard let entry = duplicateTarget else { return }
        duplicateTarget = nil
        guard var command = commands[entry.id] else { return }
        guard !isBusy else { return }
        command.force = true
        commands[entry.id] = command
        restoringID = entry.id
        defer { restoringID = nil }
        await runRestore(app, entry: entry, command: command)
    }

    @MainActor private func runRestore(_ app: AppModel, entry: TrashEntry,
                                       command: RestoreCommand) async {
        do {
            let response = try await app.services.entries.restoreEntry(
                id: entry.id,
                version: command.version,
                requestId: command.requestID,
                force: command.force)
            commands.removeValue(forKey: entry.id)
            selected = nil
            if response.currentState == "ACTIVE" {
                app.toast.success(response.replayed ? "已确认这笔账处于有效状态" : "已恢复")
                successTick += 1
                removeRow(entry.id)
            } else {
                app.toast.show("上次恢复已完成，但这笔账后来又被删除；已刷新当前状态")
            }
            // 恢复可能带回原备注的标签：tags 一并广播
            app.dataChanged(domains: .entriesAccountsTags)
            await load(app)
        } catch {
            let api = error as? APIError
            if api?.isCancelled == true { return }
            if api?.code == "DUPLICATE_SUSPECTED" {
                // 疑似重复：弹确认（同一 requestId 缓存不动），确认后 force 重试
                duplicateTarget = entry
                return
            }
            app.toast.error(APIError.message(error))
            errorTick += 1
            if let api, api.status == 409, api.code != "OPERATION_BUSY" {
                commands.removeValue(forKey: entry.id)
                selected = nil
                await load(app)
            }
        }
    }

    // MARK: - 彻底删除 / 清空

    @MainActor func purge(_ app: AppModel, entry: TrashEntry) async {
        guard !isBusy else { return }
        purgingID = entry.id
        defer { purgingID = nil }
        do {
            try await app.services.entries.purgeEntry(id: entry.id)
            selected = nil
            removeRow(entry.id)
            // 行已永久删除：挂着的恢复指令一并清掉（requestId 不会再被用到）
            commands.removeValue(forKey: entry.id)
            app.toast.success("已彻底删除")
            successTick += 1
            app.dataChanged(domains: .entriesAccountsTags)
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            app.toast.error(APIError.message(error))
            errorTick += 1
        }
    }

    @MainActor func emptyAll(_ app: AppModel) async {
        // 筛选生效中绝不清空（界面已隐藏按钮，这里再兜底一层）：emptyTrash 清的是整个回收站，
        // 不是筛选结果，误触会把筛选外的账目一并永久删除
        guard !isBusy, !rows.isEmpty, !hasActiveFilter else { return }
        emptying = true
        defer { emptying = false }
        do {
            let outcome = try await app.services.entries.emptyTrash()
            selected = nil
            if outcome.skipped > 0 {
                app.toast.success("已删除 " + String(outcome.purged) + " 笔，"
                    + String(outcome.skipped) + " 笔被引用跳过")
            } else {
                app.toast.success("已清空 " + String(outcome.purged) + " 笔")
            }
            successTick += 1
            // 清空后全部行都没了：挂着的恢复指令整体作废；tags 一并广播
            commands.removeAll()
            app.dataChanged(domains: .entriesAccountsTags)
            await load(app)
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            app.toast.error(APIError.message(error))
            errorTick += 1
        }
    }
}

// MARK: - 视图

@MainActor struct TrashView: View {
    @Environment(AppModel.self) private var app
    @State private var model = TrashModel()
    @State private var showEmptyConfirm = false

    var body: some View {
        List {
            subtitleRow
            filterCardRow
            countRow
            contentRows
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Theme.pageBackground)
        .contentMargins(.bottom, 96, for: .scrollContent)
        .navigationTitle("回收站")
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.success, trigger: model.successTick)
        .sensoryFeedback(.error, trigger: model.errorTick)
        .task {
            await model.load(app)
        }
        .onChange(of: model.filterKey) { _, _ in
            Task { await model.load(app) }
        }
        .sheet(item: Binding(
            get: { model.selected },
            set: { if $0 == nil { model.closeDetail() } }
        )) { entry in
            TrashDetailSheet(model: model, entry: entry)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .confirmationDialog("清空回收站？", isPresented: $showEmptyConfirm, titleVisibility: .visible) {
            Button("清空", role: .destructive) {
                Task { await model.emptyAll(app) }
            }
            Button("再看看", role: .cancel) {}
        } message: {
            Text(emptyDialogMessage)
        }
    }

    // MARK: - 头部与筛选

    private var subtitleRow: some View {
        Text("误删的账目可随时恢复。")
            .font(.footnote)
            .foregroundColor(Theme.textMuted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 4, trailing: 16))
    }

    /// 三个筛选整合进一张圆角卡片，避免通栏白底的样式断裂
    private var filterCardRow: some View {
        VStack(spacing: 0) {
            pickerRow("收支类型") {
                Picker("收支类型", selection: Binding(
                    get: { model.typeSentinel },
                    set: { model.typeSentinel = $0 }
                )) {
                    Text("全部类型").tag(0)
                    Text("支出").tag(1)
                    Text("收入").tag(2)
                }
                .pickerStyle(.menu)
                .labelsHidden()
            }
            Divider()
            pickerRow("收付款人") {
                Picker("收付款人", selection: Binding(
                    get: { model.memberFilter },
                    set: { model.memberFilter = $0 }
                )) {
                    Text("全部成员").tag(0)
                    ForEach(app.session.members) { member in
                        Text(member.nickname).tag(member.id)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
            }
            Divider()
            pickerRow("删除人") {
                Picker("删除人", selection: Binding(
                    get: { model.deleterFilter },
                    set: { model.deleterFilter = $0 }
                )) {
                    Text("全部成员").tag(0)
                    ForEach(app.session.members) { member in
                        Text(member.nickname).tag(member.id)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .cardSurface()
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
    }

    private func pickerRow(_ title: String, @ViewBuilder picker: () -> some View) -> some View {
        HStack {
            Text(title)
                .font(.subheadline)
                .foregroundColor(Theme.text)
            Spacer(minLength: 12)
            picker()
        }
        .padding(.vertical, 8)
        .frame(minHeight: 40)
    }

    // MARK: - 计数行

    @ViewBuilder
    private var countRow: some View {
        if model.result != nil {
            HStack(alignment: .center, spacing: 10) {
                Text("共 " + String(model.total) + " 笔已删除的账目")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundColor(Theme.textMuted)
                Spacer(minLength: 12)
                // 任一筛选生效中隐藏「清空回收站」：emptyTrash 清的是整个回收站，不是筛选结果
                if !model.rows.isEmpty && !model.hasActiveFilter {
                    Button(model.emptying ? "清空中…" : "清空回收站") {
                        showEmptyConfirm = true
                    }
                    .buttonStyle(.plain)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(Theme.danger)
                    .frame(minHeight: 44)
                    // 恢复 / 彻底删除进行中也不允许开清空确认：emptyAll 与它们互斥
                    .disabled(model.isBusy)
                }
            }
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 6, trailing: 16))
        }
    }

    // MARK: - 列表主体 / 状态三件套

    @ViewBuilder
    private var contentRows: some View {
        if !model.error.isEmpty && model.rows.isEmpty {
            AsyncStateView(
                kind: .error,
                title: "回收站还没加载出来",
                message: model.error,
                actionTitle: "重新加载",
                action: {
                    Task { await model.load(app) }
                }
            )
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
        } else if model.isLoading && model.rows.isEmpty {
            SkeletonListView()
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
        } else if model.rows.isEmpty {
            AsyncStateView(
                kind: .empty,
                title: "回收站是空的",
                message: "删除的账目会在这里等你恢复。"
            )
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
        } else {
            if !model.error.isEmpty {
                // 有列表时错误以提示条叠加，不顶掉已加载的行；按最近一次失败的方式重试
                ErrorBanner(message: model.error,
                            actionTitle: "重试",
                            action: {
                                Task {
                                    if model.failedMore {
                                        await model.load(app, more: true)
                                    } else {
                                        await model.load(app)
                                    }
                                }
                            })
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 0, trailing: 16))
            }
            ForEach(model.rows) { row in
                Button {
                    Task { await model.openDetail(app, entry: row.entry) }
                } label: {
                    TrashRow(snapshot: row)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 4)
                        .cardSurface()
                }
                .buttonStyle(.plain)
                .foregroundColor(Theme.text)
                .disabled(model.detailLoadingID != nil)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
            }
            if model.hasMore {
                // 自动续拉：行出现且游标变化时拉下一页（裸 .task 只在行首挂时触发一次，
                // 同游标重挂不会再拉；失败后按文案点按重试）
                Button {
                    Task { await model.load(app, more: true) }
                } label: {
                    HStack(spacing: 8) {
                        if model.isLoadingMore {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(model.isLoadingMore ? "正在加载更多…"
                                : (model.error.isEmpty ? "加载更多" : "加载失败，点此重试"))
                            .font(.footnote)
                            .foregroundColor(model.error.isEmpty ? Theme.primary : Theme.danger)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(model.isLoadingMore || model.isLoading)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 16, trailing: 16))
                .task(id: model.result?.nextCursor ?? "") {
                    await model.load(app, more: true)
                }
            }
        }
    }

    // MARK: - 清空确认文案

    private var emptyDialogMessage: String {
        "共 " + String(model.total) + " 笔将被永久删除（被退款/报销/对账单引用的自动跳过），不可恢复。"
    }
}

// MARK: - 列表行

@MainActor struct TrashRow: View {
    let snapshot: TrashRowSnapshot

    var entry: TrashEntry { snapshot.entry }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            CategoryIconView(name: entry.categoryIcon, color: entry.categoryColor, size: 22)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .center, spacing: 6) {
                    Text(entry.categoryName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(Theme.textHeading)
                        .lineLimit(1)
                    if entry.businessKind != .normal {
                        StatusChip(entry.businessKind.label,
                                   background: Theme.primarySoft,
                                   foreground: Theme.primary)
                    }
                }
                Text(entry.occurredOn + " " + entry.timeText + " · " + (entry.noteText.isEmpty ? "无备注" : entry.noteText))
                    .font(.caption)
                    .foregroundColor(Theme.textMuted)
                    .lineLimit(2)
                Text(metaLine)
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundColor(Theme.textMuted)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            MoneyText(entry.amount,
                      sign: entry.type == .expense ? .expense : .income,
                      colorized: true,
                      font: .subheadline.weight(.semibold))
            Image(systemName: "chevron.right")
                .font(.caption2)
                .foregroundColor(Theme.textFaint)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }

    private var metaLine: String {
        // 简短删除时间；删除人为空时不再出现「·  删除于」的空段；时间已在快照里格式化好
        var text = entry.memberNickname
        if let deletedBy = entry.deletedByNickname, !deletedBy.isEmpty {
            text += " · " + deletedBy
        }
        if !snapshot.deletedAtShort.isEmpty {
            text += " 删除于 " + snapshot.deletedAtShort
        }
        return text
    }
}

// MARK: - 已删除账目详情弹层

@MainActor struct TrashDetailSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let model: TrashModel
    let entry: TrashEntry
    @State private var showRestoreConfirm = false
    @State private var showPurgeConfirm = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.spacing) {
                    hero
                    fieldsCard
                    EntryHistoryView(entryID: entry.id, active: true)
                    actionsFooter
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .background(Theme.pageBackground)
            .navigationTitle("已删除的账目")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        model.closeDetail()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .medium))
                    }
                    .disabled(model.restoringID != nil || model.purgingID != nil)
                    .accessibilityLabel("关闭")
                }
            }
        }
        .interactiveDismissDisabled(model.restoringID != nil || model.purgingID != nil)
        .confirmationDialog(
            entry.businessKind != .normal ? "恢复这笔退款？" : "恢复这笔账？",
            isPresented: $showRestoreConfirm,
            titleVisibility: .visible
        ) {
            Button("恢复") {
                Task { await model.restore(app, entry: entry) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(restoreDialogMessage)
        }
        .confirmationDialog("彻底删除？不可恢复", isPresented: $showPurgeConfirm, titleVisibility: .visible) {
            Button("彻底删除", role: .destructive) {
                Task { await model.purge(app, entry: entry) }
            }
            Button("保留", role: .cancel) {}
        } message: {
            Text(purgeDialogMessage)
        }
        .confirmationDialog("已有相似账目", isPresented: duplicateBinding, titleVisibility: .visible) {
            Button("仍要恢复") {
                Task { await model.confirmDuplicateRestore(app) }
            }
            Button("再看看", role: .cancel) {}
        } message: {
            Text("已存在金额、分类、付款人和日期都相同的账目。仍要恢复这笔吗？")
        }
    }

    private var duplicateBinding: Binding<Bool> {
        Binding(
            // 只认当前详情条目挂着的「疑似重复」目标：详情已切到别的条目时旧弹层不再弹出
            get: { model.duplicateTarget?.id == entry.id },
            set: { if !$0, model.duplicateTarget?.id == entry.id { model.duplicateTarget = nil } }
        )
    }

    // MARK: - 恢复 / 彻底删除确认文案（普通与特殊回款不同）
    // 规则 13：系统弹窗不吃 privacyRedacted，确认文案不含具体金额

    private var restoreDialogMessage: String {
        if entry.businessKind != .normal {
            return entry.businessKind.label + "（" + entry.occurredOn
                + "）将重新占用可退额度，并计入到账期间的消费统计。"
        }
        return entry.categoryName + "（" + entry.occurredOn
            + "）将恢复并计入发生日期所在期间的统计。"
    }

    private var purgeDialogMessage: String {
        return entry.categoryName + "（" + entry.occurredOn
            + "）及其操作历史将被永久删除，无法再恢复。"
    }

    // MARK: - Hero

    private var hero: some View {
        HStack(alignment: .center, spacing: 14) {
            CategoryIconView(name: entry.categoryIcon, color: entry.categoryColor, size: 26)
            VStack(alignment: .leading, spacing: 4) {
                MoneyText(
                    entry.amount,
                    sign: entry.type == .expense ? .expense : .income,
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
        var text = entry.categoryName + " · " + entry.type.label
        if entry.businessKind != .normal {
            text += " · " + entry.businessKind.label
        }
        return text
    }

    // MARK: - 字段区

    private var fieldColumns: [GridItem] {
        dynamicTypeSize.isAccessibilitySize
            ? [GridItem(.flexible(), spacing: 12)]
            : [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
    }

    private var fieldsCard: some View {
        LazyVGrid(columns: fieldColumns, alignment: .leading, spacing: 14) {
            fieldCell(
                entry.type == .expense ? "支出人" : "收款人",
                value: entry.memberNickname)
            if let discount = entry.discountAmount {
                fieldCellMoney("优惠券", value: discount)
            }
            if let sourceID = entry.sourceEntryId {
                fieldCell("关联支出", value: "#" + String(sourceID))
            }
            fieldCell("发生时间", value: entry.occurredOn + " " + entry.timeText)
            fieldCell("删除", value: deletedMetaText)
            fieldCell("录入", value: entry.createdByNickname)
            if !entry.noteText.isEmpty {
                fieldCell("备注", value: entry.noteText)
                    .gridCellColumns(fieldColumns.count)
            }
        }
        .padding(14)
        .cardSurface()
    }

    private var deletedAtText: String {
        if let deletedAt = entry.deletedAt {
            return LedgerDate.timestamp(deletedAt)
        }
        return ""
    }

    /// 删除人 + 删除时间：删除人为空时不再出现「·  」空段
    private var deletedMetaText: String {
        var text = entry.deletedByNickname ?? ""
        if !deletedAtText.isEmpty {
            if !text.isEmpty { text += " · " }
            text += deletedAtText
        }
        return text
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

    // MARK: - 操作区

    /// 两颗按钮互斥：任一进行中时另一颗同时禁用
    private var actionsFooter: some View {
        AdaptiveHStack(spacing: 10) {
            AsyncActionButton(
                title: model.purgingID == entry.id ? "删除中…" : "彻底删除",
                systemImage: "trash",
                style: .destructive,
                busy: model.purgingID == entry.id,
                disabled: model.purgingID != nil || model.restoringID == entry.id,
                action: { showPurgeConfirm = true }
            )
            AsyncActionButton(
                title: model.restoringID == entry.id ? "恢复中…" : "恢复这笔账",
                systemImage: "arrow.uturn.backward",
                busy: model.restoringID == entry.id,
                disabled: model.restoringID == entry.id || model.purgingID == entry.id,
                action: { showRestoreConfirm = true }
            )
        }
    }
}
