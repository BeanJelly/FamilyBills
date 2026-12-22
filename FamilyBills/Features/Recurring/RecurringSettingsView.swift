import SwiftUI

// 任务 B6 · 周期账单管理页（移植 Web 端 RecurringManager.vue 列表与行操作）。
// 只显示 active 的规则；已完结的排在最后；立即记账 / 跳过本期 / 停用；
// 日历计算（下次扣款日 / 还款进度 / 计划）全部走 RecurringMath，本页只做 UI。

/// 行快照：数据加载时一次算好（状态 / 下次扣款日 / 倒计时 / 进度），渲染零重算
struct RecurringRowSnapshot: Identifiable {
    let item: Recurring
    let status: RecurringStatus
    let nextDue: String
    let daysUntil: Int
    let progress: RecurringProgress?

    var id: Int { item.id }
}

@MainActor
@Observable
final class RecurringRulesModel {
    private(set) var items: [Recurring] = []
    /// 行快照（items 变化时一次重建；已完结的排在最后）
    private(set) var rows: [RecurringRowSnapshot] = []
    private(set) var isLoading = false
    private(set) var loadError = ""
    /// 行级操作锁（立即记账 / 跳过本期进行中）
    private(set) var busyRuleID: Int?
    var successTick = 0
    var errorTick = 0
    /// 已加载到的 recurring 领域版本号：本页写操作后就地重载并同步它，页面不再为同一次变更重拉两遍
    @ObservationIgnored private(set) var loadedRevision = -1

    @ObservationIgnored private var generation = 0

    /// true = 拿到在线新数据且仍是最新一代请求；失败 / 被顶掉 → false（调用方不盖版本号，让 task(id:) 重试）
    @discardableResult
    @MainActor func load(_ app: AppModel) async -> Bool {
        generation += 1
        let request = generation
        let targetRevision = app.revisions.recurring
        isLoading = true
        loadError = ""
        defer {
            if request == generation {
                isLoading = false
            }
        }
        do {
            let list = try await app.services.recurring.list()
            guard request == generation else { return false }
            rebuildRows(list.filter { $0.active })
            loadedRevision = targetRevision
            return true
        } catch {
            guard request == generation else { return false }
            if (error as? APIError)?.isCancelled == true { return false }
            loadError = APIError.message(error)
            errorTick += 1
            return false
        }
    }

    // MARK: - 行快照

    /// 一次重建行快照：单次取今天，逐行算好状态 / 下次扣款日 / 倒计时 / 进度；
    /// 已完结的规则排在最后（生效中 / 未开始在前，历史规则沉底但仍可见，同 Web 端稳定排序语义）
    private func rebuildRows(_ activeItems: [Recurring]) {
        items = activeItems
        let today = LedgerDate.today()
        let snapshots = activeItems.map { item -> RecurringRowSnapshot in
            let status = RecurringMath.status(item, today: today)
            return RecurringRowSnapshot(
                item: item,
                status: status,
                nextDue: RecurringMath.nextDue(item, today: today),
                daysUntil: RecurringMath.daysUntilNextDue(item, today: today),
                progress: RecurringMath.progress(item, today: today))
        }
        rows = snapshots.filter { $0.status != .completed } + snapshots.filter { $0.status == .completed }
    }

    /// 立即记账：本期已到但未生成（如停机漏记）时补记一笔
    /// 补记会新增账目并推进规则的下一期：账单页、通知提醒与「我的」计数都要跟着刷新
    @MainActor func generateNow(_ app: AppModel, _ item: Recurring) async {
        guard busyRuleID == nil else { return }
        busyRuleID = item.id
        defer { busyRuleID = nil }
        do {
            try await app.services.recurring.generateNow(id: item.id)
            app.usage.track(.recurringAdvance)
            // 先就地重载再广播：dataChanged 重触发 task(id:) 时比对 loadedRevision 跳过，
            // 同一次变更不再连发两遍列表请求；刷新失败不盖版本号，留给 task(id:) 重试
            let refreshed = await load(app)
            app.dataChanged(domains: .entriesAccountsRecurring)
            if refreshed {
                loadedRevision = app.revisions.recurring
            }
            successTick += 1
            app.toast.success("已补记本期账目")
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            app.toast.show(APIError.message(error))
            errorTick += 1
        }
    }

    /// 跳过本期：本期不再自动生成，下一期照常
    @MainActor func skipPeriod(_ app: AppModel, _ item: Recurring) async {
        guard busyRuleID == nil else { return }
        busyRuleID = item.id
        defer { busyRuleID = nil }
        do {
            try await app.services.recurring.skip(id: item.id)
            // 下期扣款日变了：先就地重载再广播（订阅日历、到期提醒随之刷新）；刷新失败不盖版本号
            let refreshed = await load(app)
            app.dataChanged(domains: .recurring)
            if refreshed {
                loadedRevision = app.revisions.recurring
            }
            successTick += 1
            app.toast.success("本期已跳过")
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            app.toast.show(APIError.message(error))
            errorTick += 1
        }
    }

    /// 停用（确认文案按频率如实描述，在视图层组装）
    @MainActor func disable(_ app: AppModel, _ item: Recurring) async {
        guard busyRuleID == nil else { return }
        busyRuleID = item.id
        defer { busyRuleID = nil }
        do {
            try await app.services.recurring.disable(id: item.id)
            // 生效规则数变了：先就地重载再广播（订阅总览、「我的」周期账单计数随之刷新）；刷新失败不盖版本号
            let refreshed = await load(app)
            app.dataChanged(domains: .recurring)
            if refreshed {
                loadedRevision = app.revisions.recurring
            }
            successTick += 1
            app.toast.success("已停用")
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            app.toast.show(APIError.message(error))
            errorTick += 1
        }
    }
}

@MainActor
struct RecurringSettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var model = RecurringRulesModel()
    @State private var showForm = false
    @State private var editingRule: Recurring?
    @State private var planRule: Recurring?
    @State private var skipTarget: Recurring?
    @State private var disableTarget: Recurring?

    var body: some View {
        List {
            if !model.loadError.isEmpty && model.items.isEmpty {
                Section {
                    AsyncStateView(kind: .error, title: "周期账单还没加载出来", message: model.loadError,
                                   actionTitle: "重试", action: { Task { await model.load(app) } })
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                }
            } else if model.isLoading && model.items.isEmpty {
                Section {
                    SkeletonListView(rows: 4)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                }
            } else if model.items.isEmpty {
                Section {
                    AsyncStateView(kind: .empty, title: "还没有周期账单",
                                   message: "把每月固定的房贷、车贷加进来，到了扣款日会自动记一笔。")
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                }
            } else {
                if !model.loadError.isEmpty {
                    // 列表还在时错误以提示条置顶，不整段顶掉列表
                    Section {
                        ErrorBanner(message: model.loadError,
                                    actionTitle: "重试",
                                    action: { Task { await model.load(app) } })
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    }
                }
                Section {
                    ForEach(model.rows) { row in
                        ruleRow(row)
                    }
                } footer: {
                    Text("房贷、车贷等每月固定收支，到点自动记")
                        .font(.caption)
                        .foregroundStyle(Theme.textMuted)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(Route.recurring.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    editingRule = nil
                    showForm = true
                } label: {
                    // iOS 26 导航栏自带玻璃圆钮控制尺寸（同 AccountsSettingsView），不再自加 44×44
                    Label("添加", systemImage: "plus")
                }
            }
        }
        .task {
            // 分类预载（同 Web 端 onMounted loadCategories(true)，失败不打断本页）
            await app.session.loadCategories(force: true)
        }
        .task(id: app.revisions.recurring) {
            // 只补外部变更：本页自己的写操作已就地重载
            guard model.loadedRevision != app.revisions.recurring else { return }
            await model.load(app)
        }
        .sensoryFeedback(.success, trigger: model.successTick)
        .sensoryFeedback(.error, trigger: model.errorTick)
        .sheet(isPresented: $showForm) {
            RecurringFormSheet(rule: nil)
        }
        .sheet(item: $editingRule) { rule in
            RecurringFormSheet(rule: rule)
        }
        .sheet(item: $planRule) { rule in
            RepaymentPlanSheet(rule: rule)
        }
        .confirmationDialog("跳过本期？", isPresented: skipPresented, titleVisibility: .visible) {
            Button("跳过本期", role: .destructive) {
                if let target = skipTarget {
                    skipTarget = nil
                    Task { await model.skipPeriod(app, target) }
                }
            }
            Button("取消", role: .cancel) { skipTarget = nil }
        } message: {
            Text("「" + dialogTitle(skipTarget) + "」本期不再自动记账，下一期照常。")
        }
        .confirmationDialog("停用这条周期账单？", isPresented: disablePresented, titleVisibility: .visible) {
            Button("停用", role: .destructive) {
                if let target = disableTarget {
                    disableTarget = nil
                    Task { await model.disable(app, target) }
                }
            }
            Button("取消", role: .cancel) { disableTarget = nil }
        } message: {
            if let target = disableTarget {
                Text("「" + dialogTitle(target) + "」" + RecurringMath.frequencyLabel(target)
                     + "不再自动记账。已生成的历史账目会保留。")
            }
        }
    }

    // MARK: - 规则行

    private func ruleRow(_ row: RecurringRowSnapshot) -> some View {
        let item = row.item
        // 左图标、右内容：副标题与标题左对齐，不再顶在图标下方
        return HStack(alignment: .top, spacing: 12) {
            CategoryIconView(name: item.categoryIcon, color: item.categoryColor, size: 20)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(displayTitle(item))
                        .font(.body.weight(.semibold))
                        .foregroundStyle(row.status == .completed ? Theme.textMuted : Theme.text)
                        .lineLimit(1)
                    if item.type == .income {
                        Text("收入")
                            .font(.caption)
                            .foregroundStyle(Theme.income)
                    }
                    if row.status == .pending {
                        StatusChip("未开始", background: Theme.primarySoft, foreground: Theme.primary)
                    }
                    if row.status == .completed {
                        StatusChip("已完结")
                    }
                    Spacer(minLength: 8)
                    amountText(item)
                }
                // 不在整行 HStack 上挂 lineLimit(1)：标题已单独限行，整行限行会把
                // 「收入」徽标 / 状态 chip / 金额一起压成单行裁掉
                cycleLine(row)
                datesLine(row)
                if let progress = row.progress {
                    progressBlock(item, progress)
                }
            }
        }
        .padding(.vertical, 2)
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            dueActions(row, item: item)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            manageActions(item)
        }
        .contextMenu {
            dueActions(row, item: item)
            manageActions(item)
        }
    }

    /// 「立即记账 / 跳过本期」：左滑与长按菜单共用，仅生效中的规则可用。
    /// 禁用条件与 manageActions 对齐（busyRuleID != nil，任一行操作中都禁），
    /// 避免 A 行记账中 B 行还能开跳过确认
    @ViewBuilder
    private func dueActions(_ row: RecurringRowSnapshot, item: Recurring) -> some View {
        if row.status == .active {
            Button {
                Task { await model.generateNow(app, item) }
            } label: {
                Label("立即记账", systemImage: "bolt.fill")
            }
            .tint(Theme.primary)
            .disabled(model.busyRuleID != nil)
            Button {
                skipTarget = item
            } label: {
                Label("跳过本期", systemImage: "forward.end")
            }
            .tint(Theme.warning)
            .disabled(model.busyRuleID != nil)
        }
    }

    /// 「编辑 / 停用」：右滑与长按菜单共用
    @ViewBuilder
    private func manageActions(_ item: Recurring) -> some View {
        // 立即记账 / 跳过本期进行中时禁用（busyRuleID 行级锁），避免同一条规则并发两个写操作
        Button {
            editingRule = item
        } label: {
            Label("编辑", systemImage: "pencil")
        }
        .tint(Theme.primary)
        .disabled(model.busyRuleID != nil)
        Button(role: .destructive) {
            disableTarget = item
        } label: {
            Label("停用", systemImage: "stop.circle")
        }
        .disabled(model.busyRuleID != nil)
    }

    private func displayTitle(_ item: Recurring) -> String {
        item.noteText.isEmpty ? item.categoryName : item.noteText
    }

    private var skipPresented: Binding<Bool> {
        Binding(
            get: { skipTarget != nil },
            set: { if !$0 { skipTarget = nil } }
        )
    }

    private var disablePresented: Binding<Bool> {
        Binding(
            get: { disableTarget != nil },
            set: { if !$0 { disableTarget = nil } }
        )
    }

    private func dialogTitle(_ item: Recurring?) -> String {
        guard let item else { return "" }
        return displayTitle(item)
    }

    /// 金额「¥x /月|周|年|N天」
    private func amountText(_ item: Recurring) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 1) {
            Text("¥" + Money.format(item.amount))
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
            Text(frequencySuffix(item))
                .font(.caption2)
                .foregroundStyle(Theme.textMuted)
        }
        .foregroundStyle(Theme.textHeading)
        .privacyRedacted()
        .fixedSize()
    }

    private func frequencySuffix(_ item: Recurring) -> String {
        if item.frequency == APIConstants.frequencyWeekly { return "/周" }
        if item.frequency == APIConstants.frequencyYearly { return "/年" }
        if item.frequency == APIConstants.frequencyInterval {
            return "/" + String(item.intervalDays ?? 2) + "天"
        }
        return "/月"
    }

    /// 频率 · 付款人 · 下次扣款日（仅生效中；7 天内附倒计时，3 天内主色强调）；
    /// 数值全部读行快照，渲染零重算。
    /// iOS 26 起弃用 Text + Text 拼接：整句合成单条 Text 插值（iOS 27 SDK 移除了
    /// Text.weight，强调段用 Text.bold()，它仍在）。
    private func cycleLine(_ row: RecurringRowSnapshot) -> some View {
        let item = row.item
        let dot = Text(" · ").foregroundColor(Theme.textFaint)
        let head = Text("\(Text(RecurringMath.frequencyLabel(item)).foregroundColor(Theme.textMuted))\(dot)\(Text(item.memberNickname + " 付款").foregroundColor(Theme.textMuted))")
        var duePart = Text("")
        if row.status == .active {
            let days = row.daysUntil
            var emphasis = Text("")
            if days <= 3 {
                emphasis = Text("（" + RecurringMath.countdownLabel(days) + "）").bold().foregroundColor(Theme.primary)
            } else if days <= 7 {
                emphasis = Text("（" + RecurringMath.countdownLabel(days) + "）").foregroundColor(Theme.textSecondary)
            }
            duePart = Text("\(dot)\(Text("下次 " + row.nextDue).foregroundColor(Theme.textMuted))\(emphasis)")
        }
        return Text("\(head)\(duePart)")
            .font(.caption)
            .monospacedDigit()
            .fixedSize(horizontal: false, vertical: true)
    }

    /// 起止日期（压缩为年月）与「还剩 n 期（约 …）」
    private func datesLine(_ row: RecurringRowSnapshot) -> some View {
        let item = row.item
        var line = ""
        if let start = item.startDate, let end = item.endDate {
            line = String(start.prefix(7)) + " 至 " + String(end.prefix(7))
            if let progress = row.progress, progress.remainingPeriods > 0 {
                line += " · 还剩 " + String(progress.remainingPeriods)
                    + " 期（" + RecurringMath.remainingDuration(item, remainingPeriods: progress.remainingPeriods) + "）"
            }
        } else if let start = item.startDate {
            line = String(start.prefix(7)) + " 起"
        } else if let end = item.endDate {
            line = "至 " + String(end.prefix(7))
        }
        return Group {
            if !line.isEmpty {
                Text(line)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(Theme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// 还款进度（点击开计划）：细进度条 + 两行摘要
    /// 第一行「已还 ¥…（a/b 期）+ pct% ›」，第二行「剩 ¥…」；.system(size: 9) 的极小字号不再使用。
    /// 金额文本各自 .privacyRedacted()（期数 / 百分比不属于金额，不必遮）
    private func progressBlock(_ item: Recurring, _ progress: RecurringProgress) -> some View {
        let paidVerb = item.type == .income ? "已收" : "已还"
        let remainVerb = item.type == .income ? "待收" : "剩"
        return Button {
            planRule = item
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                ProgressBar(progress: Double(progress.pct) / 100,
                            tint: item.type == .income ? Theme.income : Theme.primary,
                            height: 6)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(paidVerb + " ¥" + Money.compactFormatted(progress.paidAmount))
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(Theme.textHeading)
                        .privacyRedacted()
                    Text("（" + String(progress.paidPeriods) + "/" + String(progress.totalPeriods) + " 期）")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(Theme.textMuted)
                    Spacer(minLength: 4)
                    Text(String(progress.pct) + "%")
                        .font(.caption2.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(item.type == .income ? Theme.income : Theme.primary)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Theme.textFaint)
                }
                Text(remainVerb + " ¥" + Money.compactFormatted(progress.remainingAmount))
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(Theme.textSecondary)
                    .privacyRedacted()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
