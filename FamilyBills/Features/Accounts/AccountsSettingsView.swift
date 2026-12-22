import SwiftUI

// 任务 B6 · 资金账户管理页（移植 Web 端 AccountManager.vue 列表 / 行操作 / 信用卡账单区）。
// 失败回退缓存 accounts:<familyId>；写操作成功后重载并 app.dataChanged()。

/// 离线缓存结构（键 accounts:<familyId>；仅本文件内使用）
private struct AccountsCacheFile: Codable {
    let accounts: [Account]
    let bills: [CreditBill]
}

@MainActor
@Observable
final class AccountsModel {
    private(set) var accounts: [Account] = []
    private(set) var bills: [CreditBill] = []
    private(set) var isLoading = false
    private(set) var hasAttemptedLoad = false
    private(set) var hasData = false
    /// 离线降级数据的时间；nil = 当前展示在线数据
    private(set) var offlineSince: Date?
    /// 无缓存可用时的加载失败信息（空列表 + loadError → 错误态 + 重试）
    private(set) var loadError = ""

    var isInitialPending: Bool {
        !hasData && (isLoading || !hasAttemptedLoad)
    }
    var successTick = 0
    var errorTick = 0
    /// 删除 / 恢复进行中的行级互斥锁（双击不再连发两个请求）
    private(set) var isMutating = false
    /// 已带着最新数据返回时记录的「accounts:entries」revision 键：
    /// deleteOrRestore 成功后 dataChanged 会再 bump 一次 revision，task(id:) 重触发时
    /// 比对它跳过重复拉取（同一变化不再连发两遍请求）
    @ObservationIgnored var loadedRevisionKey = ""

    @ObservationIgnored private var generation = 0

    /// 账户合计（净额）缓存：信用卡欠款为负数自动冲抵；加载时算好，body 零 reduce
    private(set) var totalBalance = Decimal(0)
    /// 每账户副标题（账单日 / 期初 + 对账时间短格式）缓存：加载时算好，body 零格式化
    private(set) var subtitles: [Int: String] = [:]

    /// accounts 变更后的派生缓存（在线与离线两条路径都要调用）
    private func rebuildDerived() {
        totalBalance = accounts.reduce(0) { $0 + $1.balance }
        var nextSubtitles: [Int: String] = [:]
        for account in accounts {
            nextSubtitles[account.id] = subtitle(for: account)
        }
        subtitles = nextSubtitles
    }

    /// 「账单日 x 日 · 还款日 y 日」或「期初 ¥…」+「对账 {时间}」
    private func subtitle(for account: Account) -> String {
        var parts: [String] = []
        if account.type == .credit, let statementDay = account.statementDay {
            var cycle = "账单日 " + String(statementDay) + " 日"
            // 未设还款日的信用卡只显示账单日，不再出现「还款日 0 日」
            if let dueDay = account.dueDay {
                cycle += " · 还款日 " + String(dueDay) + " 日"
            }
            parts.append(cycle)
        } else {
            parts.append("期初 " + Money.signed(account.initialBalance))
        }
        if let reconciledAt = account.lastReconciledAt {
            // 简短对账时间（今年 → "12-11 14:06"），完整时间戳会挤掉账单日信息
            parts.append("对账 " + LedgerDate.shortStamp(reconciledAt))
        }
        return parts.joined(separator: " · ")
    }

    /// 从离线缓存同步预填账户与账单（SWR：进页即显，后台静默刷新）
    @MainActor func hydrateFromCache(_ app: AppModel) {
        guard !hasData, let familyId = app.session.family?.id else { return }
        guard let cached = app.offlineCache.load(AccountsCacheFile.self, key: "accounts:\(String(familyId))") else {
            return
        }
        accounts = cached.data.accounts
        bills = cached.data.bills
        hasData = true
        offlineSince = nil
        rebuildDerived()
    }

    /// true = 本次拿到了在线新数据（且仍是最新一代请求）；离线降级 / 失败 / 被更新请求顶掉 → false。
    /// 调用方只有拿到 true 才能盖版本号（loadedRevisionKey），否则 task(id:) 会重试
    @discardableResult
    @MainActor func load(_ app: AppModel) async -> Bool {
        generation += 1
        let request = generation
        hydrateFromCache(app)
        isLoading = true
        loadError = ""
        defer {
            if request == generation {
                isLoading = false
                hasAttemptedLoad = true
            }
        }
        var cacheKey: String?
        if let familyId = app.session.family?.id { cacheKey = "accounts:\(String(familyId))" }
        do {
            let nextAccounts = try await app.services.accounts.list()
            guard request == generation else { return false }
            var nextBills: [CreditBill] = []
            if nextAccounts.contains(where: { $0.type == .credit }) {
                do {
                    nextBills = try await app.services.accounts.creditBills()
                } catch {
                    if (error as? APIError)?.isCancelled == true { return false }
                    // 账单请求失败不整体降级：沿用缓存里的旧账单（同 Web 端 catch），
                    // 但只保留仍有效（未归档）信用卡的账单——已删除 / 已归档卡的旧账单
                    // 若原样回填并写缓存，会变成永远刷不掉的「僵尸账单」
                    if let cacheKey, let cached = app.offlineCache.load(AccountsCacheFile.self, key: cacheKey) {
                        let activeCreditIDs = Set(nextAccounts
                            .filter { !$0.archived && $0.type == .credit }
                            .map(\.id))
                        let cachedBills = cached.data.bills
                        nextBills = cachedBills.filter { bill in
                            activeCreditIDs.contains(bill.accountId)
                        }
                    }
                }
            }
            guard request == generation else { return false }
            accounts = nextAccounts
            bills = nextBills
            hasData = true
            offlineSince = nil
            rebuildDerived()
            if let cacheKey {
                app.offlineCache.save(AccountsCacheFile(accounts: nextAccounts, bills: nextBills), key: cacheKey)
            }
            return true
        } catch {
            guard request == generation else { return false }
            if (error as? APIError)?.isCancelled == true { return false }
            if let cacheKey, let cached = app.offlineCache.load(AccountsCacheFile.self, key: cacheKey) {
                accounts = cached.data.accounts
                bills = cached.data.bills
                hasData = true
                offlineSince = cached.savedAt
                rebuildDerived()
            } else {
                offlineSince = nil
                // 无缓存兜底：把失败写进 loadError，视图据此展示错误态 + 重试（不再只弹一条会消失的 toast）
                loadError = APIError.message(error)
                errorTick += 1
            }
            return false
        }
    }

    /// 删除（无流水物理删除、有流水转归档）/ 恢复；成功后重载 + dataChanged
    @MainActor func deleteOrRestore(_ app: AppModel, _ account: Account) async {
        guard !isMutating else { return }
        isMutating = true
        defer { isMutating = false }
        do {
            if account.archived {
                _ = try await app.services.accounts.restore(id: account.id)
            } else {
                try await app.services.accounts.delete(id: account.id)
            }
            let refreshed = await load(app)
            app.dataChanged(domains: .accounts)
            // dataChanged 刚 bump 过 revision：只有确实带着新数据返回才记录当前键，
            // 让 task(id:) 的这轮重触发直接跳过；刷新失败时不盖版本号，交给 task(id:) 重试
            if refreshed {
                loadedRevisionKey = String(app.revisions.accounts) + ":" + String(app.revisions.entries)
            }
            successTick += 1
            // 归档 / 删除只能凭「本次刷新成功后的列表」判断：列表还停在旧缓存时
            // 不再凭旧数据误报「已归档 / 已删除」，改弹中性的刷新失败提示
            if refreshed {
                if account.archived {
                    app.toast.success("已恢复")
                } else if accounts.contains(where: { $0.id == account.id && $0.archived }) {
                    app.toast.success("已归档")
                } else {
                    app.toast.success("已删除")
                }
            } else {
                app.toast.show("操作已生效，列表暂时没刷新出来，稍后会自动重试")
            }
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            app.toast.show(APIError.message(error))
            errorTick += 1
        }
    }
}

@MainActor
struct AccountsSettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var model = AccountsModel()
    @State private var showForm = false
    @State private var editingAccount: Account?
    @State private var reconcileTarget: Account?
    @State private var deleteTarget: Account?

    var body: some View {
        List {
            if let offlineSince = model.offlineSince {
                Section {
                    ErrorBanner(message: "当前为离线数据 · 缓存于 " + LedgerDate.clockTime(offlineSince) + "，可能不是最新。",
                                actionTitle: "重新加载",
                                action: { Task { await model.load(app) } })
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 0, trailing: 16))
            }
            if model.isInitialPending {
                Section {
                    SkeletonListView(rows: 4)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 0, trailing: 16))
            } else if model.accounts.isEmpty {
                Section {
                    if !model.loadError.isEmpty {
                        // 无缓存且加载失败：错误态 + 重试（不再是空态文案误导「还没有账户」）
                        AsyncStateView(kind: .error, title: "账户还没加载出来",
                                       message: model.loadError,
                                       actionTitle: "重试",
                                       action: { Task { await model.load(app) } })
                    } else {
                        AsyncStateView(kind: .empty, title: "还没有资金账户",
                                       message: "把常用的微信、支付宝、储蓄卡加进来，记账时可以选择，也能记录账户间转账。",
                                       actionTitle: "添加账户",
                                       action: {
                                           editingAccount = nil
                                           showForm = true
                                       })
                    }
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            } else {
                Section {
                    ForEach(model.accounts) { account in
                        accountRow(account)
                    }
                } header: {
                    Text("微信、支付宝、银行卡…按账户看余额")
                        .font(.caption)
                        .foregroundStyle(Theme.textMuted)
                } footer: {
                    totalFooter
                }
            }
            if !model.bills.isEmpty {
                Section("信用卡账单") {
                    ForEach(model.bills) { bill in
                        CreditBillCard(bill: bill) {
                            app.sheets.present(.editor(.newTransfer(TransferSeed(inAccountID: bill.accountId, note: "信用卡还款"))))
                        }
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(Route.accounts.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    editingAccount = nil
                    showForm = true
                } label: {
                    Label("添加", systemImage: "plus")
                }
            }
        }
        .onAppear {
            model.hydrateFromCache(app)
        }
        .task(id: String(app.revisions.accounts) + ":" + String(app.revisions.entries)) {
            // deleteOrRestore 已带着 revision 同步后的数据返回：这一轮重触发无需再拉
            if model.loadedRevisionKey == String(app.revisions.accounts) + ":" + String(app.revisions.entries) {
                return
            }
            await model.load(app)
        }
        .sensoryFeedback(.success, trigger: model.successTick)
        .sensoryFeedback(.error, trigger: model.errorTick)
        .sheet(isPresented: $showForm) {
            AccountFormSheet(account: nil)
        }
        .sheet(item: $editingAccount) { account in
            AccountFormSheet(account: account)
        }
        .sheet(item: $reconcileTarget) { account in
            ReconcileSheet(account: account)
        }
        .confirmationDialog(deleteTitle, isPresented: deletePresented, titleVisibility: .visible) {
            deleteButtons
        } message: {
            Text(deleteMessage)
        }
    }

    // MARK: - 账户行

    private func accountRow(_ account: Account) -> some View {
        Button {
            app.router.open(.accountFlow(accountID: account.id))
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 12) {
                    CategoryIconView(name: account.icon)
                    HStack(spacing: 6) {
                        Text(account.name)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(account.archived ? Theme.textMuted : Theme.text)
                            .lineLimit(1)
                        if account.type == .credit {
                            StatusChip("信用卡", background: Theme.creditTagBackground, foreground: Theme.creditTag)
                        }
                        if account.archived {
                            StatusChip("已归档")
                        }
                    }
                    Spacer(minLength: 8)
                    accountBalance(account)
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(Theme.textFaint)
                }
                // 副标题（含对账时间短格式）已在模型加载时算好。单独占一行、横跨整行：
                // 夹在图标和余额之间时宽度不够，会把「对账 12-01 17:30」的尾巴折到下一行（2026-12-21 看截图发现的）。
                // 左边缩进到名称的起点（图标 34pt + 间距 12pt）。
                Text(model.subtitles[account.id] ?? "")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(Theme.textMuted)
                    .lineLimit(2)
                    .privacyRedacted()
                    .padding(.leading, 46)
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            Button {
                app.router.open(.accountFlow(accountID: account.id))
            } label: {
                Label("流水", systemImage: "list.bullet.rectangle")
            }
            .tint(Theme.primary)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button {
                editingAccount = account
            } label: {
                Label("编辑", systemImage: "pencil")
            }
            .tint(Theme.primary)
            Button {
                reconcileTarget = account
            } label: {
                Label("对账", systemImage: "scalemass")
            }
            .tint(Theme.warning)
            Button {
                deleteTarget = account
            } label: {
                Label(account.archived ? "恢复" : "删除",
                      systemImage: account.archived ? "arrow.uturn.backward" : "trash")
            }
            .tint(account.archived ? Theme.primary : Theme.danger)
        }
        .contextMenu {
            Button {
                app.router.open(.accountFlow(accountID: account.id))
            } label: {
                Label("流水", systemImage: "list.bullet.rectangle")
            }
            Button {
                reconcileTarget = account
            } label: {
                Label("对账", systemImage: "scalemass")
            }
            Button {
                editingAccount = account
            } label: {
                Label("编辑", systemImage: "pencil")
            }
            Button(role: account.archived ? nil : .destructive) {
                deleteTarget = account
            } label: {
                Label(account.archived ? "恢复" : "删除",
                      systemImage: account.archived ? "arrow.uturn.backward" : "trash")
            }
        }
    }

    /// 欠款「欠款 ¥…」危险色；归档「归档」；其余「余额」signed
    private func accountBalance(_ account: Account) -> some View {
        Group {
            if account.type == .credit && account.balance < 0 {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text("欠款")
                        .font(.caption2)
                        .foregroundStyle(Theme.danger)
                    Text("¥" + Money.format(account.balance.absolute))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(Theme.danger)
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(account.archived ? "归档" : "余额")
                        .font(.caption2)
                        .foregroundStyle(Theme.textMuted)
                    Text(Money.signed(account.balance))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(account.balance < 0 ? Theme.danger : Theme.textHeading)
                }
            }
        }
        // 整块统一脱敏（两个分支的金额都在内），不再逐个 Text 重复套
        .privacyRedacted()
    }

    // MARK: - 合计

    private var totalFooter: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("账户合计（净额）")
                    .font(.footnote)
                    .foregroundStyle(Theme.textSecondary)
                Text(Money.signed(model.totalBalance))
                    .font(.footnote.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(model.totalBalance < 0 ? Theme.danger : Theme.textHeading)
            }
            .privacyRedacted()
            Text("= 期初 + 收入 − 支出 + 转入 − 转出（信用卡欠款为负数自动冲抵）")
                .font(.caption2)
                .foregroundStyle(Theme.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 2)
    }

    // MARK: - 删除 / 恢复确认

    private var deletePresented: Binding<Bool> {
        Binding(
            get: { deleteTarget != nil },
            set: { if !$0 { deleteTarget = nil } }
        )
    }

    private var deleteTitle: String {
        deleteTarget?.archived == true ? "恢复这个账户？" : "删除这个账户？"
    }

    private var deleteMessage: String {
        if deleteTarget?.archived == true {
            return "「" + (deleteTarget?.name ?? "") + "」恢复后可重新在记账时选择。"
        }
        return "没有关联流水的账户会被直接删除；已有流水的账户会转为归档（保留余额历史，记账时不再出现）。"
    }

    @ViewBuilder
    private var deleteButtons: some View {
        if let target = deleteTarget {
            if target.archived {
                Button("恢复") {
                    deleteTarget = nil
                    Task { await model.deleteOrRestore(app, target) }
                }
                Button("取消", role: .cancel) {}
            } else {
                Button("删除", role: .destructive) {
                    deleteTarget = nil
                    Task { await model.deleteOrRestore(app, target) }
                }
                Button("取消", role: .cancel) {}
            }
        }
    }
}
