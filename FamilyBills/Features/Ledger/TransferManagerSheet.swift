import SwiftUI

// 任务 B1 · 转账管理根级 Sheet（移植 components/TransferManager.vue）。
// 按账单页当前范围分页列出内部转账（不计入收支）；编辑 → replace 编辑器；删除需确认。

@MainActor
@Observable
final class TransferManagerModel {
    let month: String
    let start: String
    let end: String

    private(set) var transfers: [Transfer] = []
    private(set) var totalAmount: Decimal = 0
    private(set) var total = 0
    @ObservationIgnored private var page = 0
    private(set) var isLoading = false
    private(set) var isLoadingMore = false
    private(set) var error = ""
    private(set) var accountError = ""
    /// 未归档账户数（nil = 还没查到）
    private(set) var activeAccountCount: Int?
    private(set) var deletingTransferID: Int?
    // 触觉反馈计数（删除 / 失败）
    private(set) var successTick = 0
    private(set) var errorTick = 0

    @ObservationIgnored private var generation = 0
    /// 删除成功后由 dataChanged 引发的 revision 变化：本地已同步，跳过一次整表重载（保持列表位置）
    @ObservationIgnored private var suppressRevisionReload = false
    /// 服务端翻页异常兜底：空页 / 净增长为零 / 已翻过 total 时停住，防止无限「加载更多」
    @ObservationIgnored private var reachedEnd = false

    /// 是否还有下一页（footer 的「查看更多转账」按它显隐）
    var hasNext: Bool { !reachedEnd && transfers.count < total }

    /// 供视图查询并复位：true = 本次 revision 变化来自本页自身的删除
    @MainActor func consumeSuppressedRevisionReload() -> Bool {
        defer { suppressRevisionReload = false }
        return suppressRevisionReload
    }

    init(month: String, start: String, end: String) {
        self.month = month
        self.start = start
        self.end = end
    }

    /// 账单页传入的区间优先；缺失时回退整月
    var range: (start: String, end: String) {
        if !start.isEmpty && !end.isEmpty {
            return (start, end)
        }
        let full = LedgerDate.monthRange(month)
        return (full.start, full.end)
    }

    @MainActor func load(_ app: AppModel, more: Bool = false) async {
        if more {
            guard !isLoading, !isLoadingMore, !reachedEnd, transfers.count < total else { return }
        }
        generation += 1
        let request = generation
        var nextPage = 1
        if more {
            isLoadingMore = true
            nextPage = page + 1
        } else {
            isLoading = true
            isLoadingMore = false
        }
        error = ""
        defer {
            if request == generation {
                isLoading = false
                isLoadingMore = false
            }
        }
        do {
            let data = try await app.services.accounts.transfers(
                start: range.start, end: range.end, page: nextPage, size: 20)
            guard request == generation else { return }
            let growthBase = transfers.count
            let merged = more ? OrderedPageMerger.merge(existing: transfers, incoming: data.items)
                              : data.items
            // 删除后游标归零再续拉、或服务端翻页有偏移时，去重合并会把新页追加到旧顺序后面：
            // 统一按（发生日期、时刻、id）倒序排回时间线，列表顺序不再依赖页与页的拼接顺序
            transfers = Self.sortTransfers(merged)
            totalAmount = data.totalAmount
            total = data.total
            page = data.page
            // 服务端翻页异常兜底：空页、或「已翻过 total 却没有净增长」时标记到头；
            // 单纯的一页重复项（删除后条目前移补页）不算到头，翻页还能继续
            if more {
                if data.items.isEmpty
                    || (data.page * data.size >= data.total && transfers.count <= growthBase) {
                    reachedEnd = true
                }
            } else {
                reachedEnd = false
            }
        } catch {
            guard request == generation else { return }
            if (error as? APIError)?.isCancelled == true { return }
            self.error = APIError.message(error)
            errorTick += 1
        }
    }

    /// 纯函数排序：日期降序 → 时刻降序 → id 降序（同刻转账稳定可重复排序）
    nonisolated static func sortTransfers(_ items: [Transfer]) -> [Transfer] {
        items.sorted { a, b in
            if a.occurredOn != b.occurredOn { return a.occurredOn > b.occurredOn }
            let atime = a.occurredTime ?? ""
            let btime = b.occurredTime ?? ""
            if atime != btime { return atime > btime }
            return a.id > b.id
        }
    }

    @MainActor func checkAccounts(_ app: AppModel) async {
        accountError = ""
        do {
            let options = try await app.services.accounts.options()
            activeAccountCount = options.filter { !$0.archived }.count
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            accountError = APIError.message(error)
        }
    }

    /// 删除（乐观锁 version；成功后两个账户余额相应回退）
    @MainActor func remove(_ app: AppModel, transfer: Transfer) async {
        guard deletingTransferID == nil else { return }
        deletingTransferID = transfer.id
        defer { deletingTransferID = nil }
        do {
            try await app.services.accounts.deleteTransfer(id: transfer.id, version: transfer.version)
            app.toast.success("已删除")
            successTick += 1
            // 本地同步移除并修正计数 / 汇总，并跳过 revision 触发的整表重载：
            // 重载会把分页打回第一页，列表位置随之跳走
            transfers.removeAll { $0.id == transfer.id }
            total = max(0, total - 1)
            totalAmount = max(0, totalAmount - transfer.amount)
            // 分页游标归零：删除会让后续条目前移（如第 20 笔从第 2 页滑进第 1 页），
            // 沿用旧页号「加载更多」会永久漏掉它并无限显示按钮。游标清零后下一次加载更多
            // 从第 1 页重取，与现有条目按 id 去重合并——补上空缺也不会重复
            page = 0
            suppressRevisionReload = true
            app.dataChanged(domains: .accounts)
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            app.toast.error(APIError.message(error))
            errorTick += 1
            await load(app)
        }
    }
}

@MainActor struct TransferManagerSheet: View {
    @Environment(AppModel.self) private var app
    @State private var model: TransferManagerModel
    @State private var pendingDelete: Transfer?

    init(month: String, start: String, end: String) {
        _model = State(initialValue: TransferManagerModel(month: month, start: start, end: end))
    }

    var body: some View {
        NavigationStack {
            List {
                headerRow
                if !model.accountError.isEmpty {
                    errorRow(model.accountError, retryLabel: "重试加载账户") {
                        Task { await model.checkAccounts(app) }
                    }
                }
                if !model.error.isEmpty {
                    errorRow(model.error, retryLabel: "重试") {
                        Task { await model.load(app) }
                    }
                }
                if model.isLoading && model.transfers.isEmpty {
                    loadingRow
                } else if model.transfers.isEmpty {
                    emptyRows
                } else {
                    ForEach(model.transfers) { transfer in
                        transferRow(transfer)
                    }
                    footerRows
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Theme.pageBackground)
            .navigationTitle("内部转账")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        app.sheets.dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .medium))
                    }
                    .accessibilityLabel("关闭转账管理")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        app.sheets.replace(with: .editor(.newTransfer(nil)))
                    } label: {
                        Label("转账", systemImage: "plus")
                    }
                    .disabled(model.isLoading || (model.activeAccountCount ?? 0) < 2)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .sensoryFeedback(.success, trigger: model.successTick)
        .sensoryFeedback(.error, trigger: model.errorTick)
        .task(id: app.revisions.accounts) {
            if model.consumeSuppressedRevisionReload() {
                // 本次变化来自本页删除：列表已在本地同步，整表重载只会让滚动位置跳回第一页
                return
            }
            let loadTask = Task { await model.load(app) }
            let accountsTask = Task { await model.checkAccounts(app) }
            defer {
                loadTask.cancel()
                accountsTask.cancel()
            }
            await loadTask.value
            await accountsTask.value
        }
        .confirmationDialog("删除这笔转账？", isPresented: deleteBinding, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let transfer = pendingDelete {
                    Task { await model.remove(app, transfer: transfer) }
                }
                pendingDelete = nil
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: {
            Text(deleteMessage)
        }
    }

    // MARK: - 顶部说明

    private var headerRow: some View {
        Text(model.range.start + " 至 " + model.range.end + " · 不计入收支")
            .font(.caption)
            .monospacedDigit()
            .foregroundColor(Theme.textMuted)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 4, trailing: 16))
    }

    private func errorRow(_ message: String, retryLabel: String,
                          action: @escaping () -> Void) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Text(message)
                .font(.footnote)
                .foregroundColor(Theme.danger)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(retryLabel, action: action)
                .buttonStyle(.plain)
                .font(.footnote.weight(.semibold))
                .foregroundColor(Theme.primary)
        }
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
    }

    private var loadingRow: some View {
        HStack(spacing: 10) {
            ProgressView()
            Text("正在加载转账…")
                .font(.footnote)
                .foregroundColor(Theme.textMuted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16))
    }

    // MARK: - 空态（账户不足 2 个 → 引导去设置）

    private var emptyRows: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("当前范围还没有转账。")
                .font(.footnote)
                .foregroundColor(Theme.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            if let count = model.activeAccountCount, count < 2 {
                // 提示与入口纵向分层：375pt 屏上一行塞不下会截断
                VStack(alignment: .leading, spacing: 8) {
                    Text("需要至少两个可用账户，")
                        .font(.footnote)
                        .foregroundColor(Theme.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    Button {
                        app.sheets.dismiss()
                        app.router.open(.accounts)
                    } label: {
                        Label("去设置添加账户", systemImage: "wallet.pass")
                            .font(.footnote.weight(.semibold))
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(Theme.primary)
                }
            } else {
                Text("储蓄卡还信用卡、给对方转零花钱，都可以在这里记。")
                    .font(.footnote)
                    .foregroundColor(Theme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // 与右上角「+」的可用条件保持一致：账户数未确认或不足两个时不给入口
            if !model.isLoading, (model.activeAccountCount ?? 0) >= 2 {
                Button {
                    app.sheets.replace(with: .editor(.newTransfer(nil)))
                } label: {
                    Label("记一笔转账", systemImage: "plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .disabled(model.isLoading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 20)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
    }

    // MARK: - 转账行

    private func transferRow(_ item: Transfer) -> some View {
        HStack(alignment: .center, spacing: 12) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Theme.primarySoft)
                .frame(width: 34, height: 34)
                .overlay {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(Theme.primary)
                }
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .center, spacing: 5) {
                    Text(item.outAccountName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(Theme.textHeading)
                        .lineLimit(1)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(Theme.textFaint)
                    Text(item.inAccountName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(Theme.textHeading)
                        .lineLimit(1)
                }
                // 副标题拆两行：时间 + 经手人在第一行，备注（如有）在第二行，中文词组不再被拦腰拆断
                Text(subtitleMeta(item))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundColor(Theme.textMuted)
                    .lineLimit(1)
                if let note = item.note, !note.isEmpty {
                    Text(note)
                        .font(.caption)
                        .foregroundColor(Theme.textMuted)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 3) {
                MoneyText(item.amount, showsCurrency: true, font: .subheadline.weight(.semibold))
                if let fee = item.feeAmount {
                    Text("+费 ¥" + Money.format(fee)).privacyRedacted()
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundColor(Theme.textMuted)
                }
                HStack(alignment: .center, spacing: 8) {
                    Button {
                        app.sheets.replace(with: .editor(.editTransfer(item)))
                    } label: {
                        Image(systemName: "pencil")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(Theme.textSecondary)
                            .frame(width: 36, height: 36)
                            .background(
                                RoundedRectangle(cornerRadius: Theme.chipRadius)
                                    .fill(Theme.subtleBackground)
                            )
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(model.deletingTransferID != nil)
                    .accessibilityLabel("编辑转账")
                    Button {
                        pendingDelete = item
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(Theme.danger)
                            .frame(width: 36, height: 36)
                            .background(
                                RoundedRectangle(cornerRadius: Theme.chipRadius)
                                    .fill(Theme.dangerBackground)
                            )
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(model.deletingTransferID != nil)
                    .accessibilityLabel("删除转账")
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
        .contentShape(Rectangle())
    }

    /// 副标题第一行：「yyyy-MM-dd HH:mm · 昵称 经手」
    private func subtitleMeta(_ item: Transfer) -> String {
        var text = item.occurredOn
        let time = LedgerDate.timeLabel(item.occurredTime)
        if !time.isEmpty { text += " " + time }
        text += " · " + item.memberNickname + " 经手"
        return text
    }

    // MARK: - 底部：汇总与加载更多

    private var footerRows: some View {
        Group {
            Text(footerSummary)
                .font(.caption)
                .monospacedDigit()
                .privacyRedacted()
                .foregroundColor(Theme.textMuted)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 10)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
            if model.hasNext {
                Button {
                    Task { await model.load(app, more: true) }
                } label: {
                    HStack(spacing: 8) {
                        if model.isLoadingMore {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(model.isLoadingMore ? "正在加载…" : "查看更多转账")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.plain)
                .font(.footnote.weight(.semibold))
                .foregroundColor(Theme.primary)
                .disabled(model.isLoading || model.isLoadingMore)
                .padding(.vertical, 6)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 16, trailing: 16))
            }
        }
    }

    private var footerSummary: String {
        "已展示 \(String(model.transfers.count)) / \(String(model.total)) 笔 · 当前范围共转出 ¥"
            + Money.format(model.totalAmount)
    }

    // MARK: - 删除确认

    private var deleteBinding: Binding<Bool> {
        Binding(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }
        )
    }

    private var deleteMessage: String {
        guard let item = pendingDelete else { return "" }
        var text = item.occurredOn + " · " + item.outAccountName + " → " + item.inAccountName
        // 隐私模式下不回显金额
        if !app.settings.privacyOn {
            text += " ¥" + Money.format(item.amount)
        }
        text += "\n删除后两个账户的余额会相应回退。"
        return text
    }
}
