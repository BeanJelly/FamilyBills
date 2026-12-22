import SwiftUI

// 任务 B7 · 储蓄目标（移植 Web 端 views/settings/GoalSettingsView.vue）
// 记录式进度追踪：只记「为这个目标存了多少」，不动资金流水；达成 = 累计存入 ≥ 目标金额。

/// 单个目标的预计算快照：达成态 / 进度百分比 / 倒计时在列表重建时算好，body 零除法零日期差
struct GoalRowSnapshot: Identifiable {
    let goal: SavingsGoal
    let achieved: Bool
    /// 0–100（目标为 0 时按 1 算，避免除零）
    let progressPct: Double
    /// 目标日倒计时（按 Asia/Shanghai 的日历日）；无目标日为 nil
    let daysLeft: Int?

    init(goal: SavingsGoal, today: Date) {
        self.goal = goal
        // 目标金额必须 > 0 才谈达成：targetAmount = 0 时 0 >= 0 会把新目标误标成「已达成」
        self.achieved = goal.targetAmount > 0 && goal.contributedTotal >= goal.targetAmount
        let target = goal.targetAmount == 0 ? Decimal(1) : goal.targetAmount
        let pct = goal.contributedTotal / target * 100
        // 负存入（修正错账）会把进度算成负数：钳到 0–100
        self.progressPct = min(max(pct.doubleValue, 0), 100)
        if let targetOn = goal.targetOn, let targetDate = LedgerDate.parse(targetOn) {
            self.daysLeft = LedgerDate.shanghaiCalendar.dateComponents([.day], from: today, to: targetDate).day
        } else {
            self.daysLeft = nil
        }
    }

    var id: Int { goal.id }
}

@MainActor
@Observable
final class GoalsModel {
    var goals: [SavingsGoal] = []
    /// 预计算派生列表：body 直接读，渲染时不再过滤 / 求倒数
    private(set) var activeGoals: [GoalRowSnapshot] = []
    private(set) var archivedGoals: [SavingsGoal] = []
    var isLoading = false
    var loadError = ""
    var busy = false
    var successTick = 0
    var errorTick = 0
    @ObservationIgnored private var gate = GenerationGate()
    @ObservationIgnored private var loadedRevision = -1
    /// 至少成功加载过一次：真实的空列表（0 个目标）不再被 isEmpty 误判成「还没加载」而反复重拉
    @ObservationIgnored private(set) var hasLoaded = false

    /// goals 的三个变更点（load / replaceGoal / delete）之后调用
    private func rebuildDerived() {
        let today = LedgerDate.parse(LedgerDate.today()) ?? Date()
        activeGoals = goals.filter { !$0.archived }.map { GoalRowSnapshot(goal: $0, today: today) }
        archivedGoals = goals.filter { $0.archived }
    }

    /// 本地写操作已就地更新 goals 后调用：广播领域变更并同步 loadedRevision，避免本页自身再次全量重拉
    private func broadcastLocalMutation(_ app: AppModel) {
        app.dataChanged(domains: .goals)
        loadedRevision = app.revisions.goals
    }

    @MainActor func load(_ app: AppModel, force: Bool = true) async {
        if !force, loadedRevision == app.revisions.goals, hasLoaded { return }
        let targetRev = app.revisions.goals
        let request = gate.next()
        isLoading = true
        loadError = ""
        defer {
            if gate.isCurrent(request) {
                isLoading = false
            }
        }
        do {
            let loaded = try await app.services.savings.list()
            guard gate.isCurrent(request) else { return }
            goals = loaded
            loadedRevision = targetRev
            hasLoaded = true
            rebuildDerived()
        } catch {
            guard gate.isCurrent(request) else { return }
            if (error as? APIError)?.isCancelled == true { return }
            errorTick += 1
            loadError = APIError.message(error)
        }
    }

    /// 用接口返回的目标替换列表项
    @MainActor func replaceGoal(_ updated: SavingsGoal) {
        if let index = goals.firstIndex(where: { $0.id == updated.id }) {
            goals[index] = updated
            rebuildDerived()
        }
    }

    /// 存入（日期 ≤ 今天）；校验失败 → false + toast
    @MainActor func contribute(_ app: AppModel, goal: SavingsGoal,
                               amount: String, date: Date, note: String) async -> Bool {
        let trimmed = amount.trimmingCharacters(in: .whitespaces)
        guard Money.isValidAmount(trimmed) else {
            app.toast.show("存入金额须为大于 0 的金额，最多两位小数", style: .warning)
            return false
        }
        guard !busy else { return false }
        busy = true
        // 开跑即作废在途 load：否则慢一步的旧列表响应会盖掉刚存入的进度
        gate.invalidate()
        defer { busy = false }
        do {
            let updated = try await app.services.savings.contribute(
                goalID: goal.id,
                ContributionInput(amount: trimmed,
                                  contributedOn: LedgerDate.string(from: date),
                                  note: note.trimmingCharacters(in: .whitespacesAndNewlines)))
            replaceGoal(updated)
            broadcastLocalMutation(app)
            successTick += 1
            app.toast.success("已存入，离目标更近一步")
            return true
        } catch {
            if (error as? APIError)?.isCancelled == true { return false }
            errorTick += 1
            app.toast.error(APIError.message(error))
            return false
        }
    }

    /// 撤销一笔存入（进度相应减少）
    @MainActor func removeContribution(_ app: AppModel, goal: SavingsGoal,
                                       contribution: SavingsContribution) async {
        guard !busy else { return }
        busy = true
        gate.invalidate()
        defer { busy = false }
        do {
            let updated = try await app.services.savings.removeContribution(
                goalID: goal.id, contributionID: contribution.id)
            replaceGoal(updated)
            broadcastLocalMutation(app)
            successTick += 1
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            errorTick += 1
            app.toast.error(APIError.message(error))
        }
    }

    @MainActor func archive(_ app: AppModel, goal: SavingsGoal) async {
        guard !busy else { return }
        busy = true
        gate.invalidate()
        defer { busy = false }
        do {
            replaceGoal(try await app.services.savings.archive(id: goal.id, version: goal.version))
            broadcastLocalMutation(app)
            successTick += 1
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            errorTick += 1
            app.toast.error(APIError.message(error))
        }
    }

    @MainActor func restore(_ app: AppModel, goal: SavingsGoal) async {
        guard !busy else { return }
        busy = true
        gate.invalidate()
        defer { busy = false }
        do {
            replaceGoal(try await app.services.savings.restore(id: goal.id, version: goal.version))
            broadcastLocalMutation(app)
            successTick += 1
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            errorTick += 1
            app.toast.error(APIError.message(error))
        }
    }

    /// 彻底删除（仅归档态，不可恢复）
    @MainActor func delete(_ app: AppModel, goal: SavingsGoal) async {
        guard !busy else { return }
        busy = true
        gate.invalidate()
        defer { busy = false }
        do {
            try await app.services.savings.delete(id: goal.id)
            goals.removeAll { $0.id == goal.id }
            rebuildDerived()
            broadcastLocalMutation(app)
            successTick += 1
            app.toast.success("目标已删除")
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            errorTick += 1
            app.toast.error(APIError.message(error))
        }
    }
}

/// 本地 Sheet 的打开目标（goal 为 nil = 新建）
struct GoalFormTarget: Identifiable, Hashable {
    let goal: SavingsGoal?

    var id: String { goal.map { "goal-" + String($0.id) } ?? "new" }
}

@MainActor
struct GoalSettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var model = GoalsModel()

    // —— 表单 Sheet（goal 为 nil = 新建）——
    @State private var formTarget: GoalFormTarget?

    // —— 行内存入表单打开状态（草稿由 GoalContributeForm 自持，键入只重渲染表单本身）——
    @State private var contributingID: Int?

    // —— 存入历史展开状态 ——
    @State private var historyOpen: Set<Int> = []

    // —— 确认弹层目标 ——
    @State private var archiving: SavingsGoal?
    @State private var deletingGoal: SavingsGoal?
    @State private var undoing: (goal: SavingsGoal, contribution: SavingsContribution)?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.spacing) {
                hintBar
                if model.isLoading && model.goals.isEmpty {
                    SkeletonListView(rows: 3)
                        .cardSurface()
                } else if !model.loadError.isEmpty && model.goals.isEmpty {
                    ErrorBanner(message: model.loadError,
                                actionTitle: "重试",
                                action: { Task { await model.load(app) } })
                } else if model.goals.isEmpty {
                    AsyncStateView(kind: .empty,
                                   title: "还没有共同目标",
                                   message: "旅行、装修、买大件……定一个金额，每次存一点，进度条看得见的踏实。",
                                   actionTitle: "定第一个目标",
                                   action: { formTarget = GoalFormTarget(goal: nil) })
                        .cardSurface()
                } else {
                    // 每个进行中的目标单独成张圆角卡片
                    ForEach(model.activeGoals) { row in
                        goalItem(row)
                            .padding(16)
                            .cardSurface()
                    }
                    archivedPanel()
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
        }
        .background(Theme.pageBackground)
        .contentMargins(.bottom, 96, for: .scrollContent)
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(Route.goals.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                newGoalButton
            }
        }
        .task(id: app.revisions.goals) {
            await model.load(app, force: false)
        }
        .sensoryFeedback(.success, trigger: model.successTick)
        .sensoryFeedback(.error, trigger: model.errorTick)
        .sheet(item: $formTarget) { target in
            GoalFormSheet(goal: target.goal)
        }
        .confirmationDialog(
            archiving.map { "归档「\($0.name)」？" } ?? "归档目标？",
            isPresented: Binding(
                get: { archiving != nil },
                set: { if !$0 { archiving = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("归档") {
                if let archiving {
                    Task { await model.archive(app, goal: archiving) }
                }
                self.archiving = nil
            }
            Button("取消", role: .cancel) { archiving = nil }
        } message: {
            Text("归档后从主列表移除，可在「已归档」中查看与恢复。")
        }
        .confirmationDialog(
            deletingGoal.map { "彻底删除「\($0.name)」？" } ?? "彻底删除目标？",
            isPresented: Binding(
                get: { deletingGoal != nil },
                set: { if !$0 { deletingGoal = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("彻底删除", role: .destructive) {
                if let deletingGoal {
                    Task { await model.delete(app, goal: deletingGoal) }
                }
                self.deletingGoal = nil
            }
            Button("取消", role: .cancel) { deletingGoal = nil }
        } message: {
            if let goal = deletingGoal {
                Text(deleteMessage(goal))
            }
        }
        .confirmationDialog("撤销这笔存入？", isPresented: Binding(
            get: { undoing != nil },
            set: { if !$0 { undoing = nil } }
        ), titleVisibility: .visible) {
            Button("撤销存入", role: .destructive) {
                if let undoing {
                    Task { await model.removeContribution(app, goal: undoing.goal,
                                                          contribution: undoing.contribution) }
                }
                self.undoing = nil
            }
            Button("取消", role: .cancel) { undoing = nil }
        } message: {
            Text("撤销后目标进度会相应减少。")
        }
    }

    // MARK: - 引导提示条

    /// 轻量引导：说明「只记进度不动钱」，不再占用一张大标题卡
    private var hintBar: some View {
        Text("只在这里记「为这个目标存了多少」作为进度追踪；真正的资金移动（比如转去储蓄卡）请照常用「转账」记账，两边互不影响。")
            .font(.caption)
            .foregroundStyle(Theme.textMuted)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Theme.chipRadius)
                    .fill(Theme.subtleBackground)
            )
    }

    // MARK: - 头部「新建目标」

    private var newGoalButton: some View {
        Button {
            formTarget = GoalFormTarget(goal: nil)
        } label: {
            Label("新建目标", systemImage: "plus")
        }
    }

    // MARK: - 目标项

    @ViewBuilder
    private func goalItem(_ row: GoalRowSnapshot) -> some View {
        let goal = row.goal
        // 未达成时进度显示封顶 99%：99.6% 舍入成 100% 会与「已达成」徽章矛盾
        let shownPct = row.achieved ? 100 : min(Int(row.progressPct.rounded()), 99)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                HStack(spacing: 8) {
                    Text(goal.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.textHeading)
                        .lineLimit(1)
                    if row.achieved {
                        StatusChip("已达成", background: Theme.primarySoft, foreground: Theme.primary)
                    }
                }
                Spacer(minLength: 8)
                HStack(spacing: 2) {
                    Button {
                        formTarget = GoalFormTarget(goal: goal)
                    } label: {
                        Image(systemName: "pencil")
                            .font(.footnote)
                            .foregroundStyle(Theme.textSecondary)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("编辑目标")
                    Button {
                        archiving = goal
                    } label: {
                        Image(systemName: "archivebox")
                            .font(.footnote)
                            .foregroundStyle(Theme.textSecondary)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(model.busy)
                    .accessibilityLabel("归档目标")
                }
            }
            ProgressBar(progress: row.progressPct / 100,
                        tint: row.achieved ? Theme.memberOwner : Theme.primary)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    MoneyText(goal.contributedTotal, showsCurrency: true,
                              font: .subheadline.weight(.semibold))
                    Text("/")
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                    MoneyText(goal.targetAmount, showsCurrency: true, font: .subheadline)
                    Text(String(shownPct) + "%")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(Theme.textMuted)
                }
                if let targetOn = goal.targetOn, let days = row.daysLeft, !row.achieved {
                    Text(targetDateLine(targetOn, days: days))
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                }
                if row.achieved {
                    Text("目标已达成，继续存入也照常累计。")
                        .font(.caption)
                        .foregroundStyle(Theme.primary)
                }
            }
            if let note = goal.note, !note.isEmpty {
                Text(note)
                    .font(.caption2)
                    .foregroundStyle(Theme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            foot(goal)
            if contributingID == goal.id {
                GoalContributeForm(model: model, goal: goal) {
                    contributingID = nil
                }
            }
            if historyOpen.contains(goal.id), let contributions = goal.contributions,
               !contributions.isEmpty {
                historyList(goal, contributions: contributions)
            }
        }
    }

    // MARK: - 底部操作（记一笔存入 / 存入历史）

    private func foot(_ goal: SavingsGoal) -> some View {
        HStack(alignment: .center, spacing: 8) {
            if contributingID != goal.id {
                Button {
                    contributingID = goal.id
                } label: {
                    Label("记一笔存入", systemImage: "plus.circle.fill")
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(Theme.primarySoft))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.primary)
                .disabled(model.busy)
            }
            if let contributions = goal.contributions, !contributions.isEmpty {
                Spacer(minLength: 8)
                Button {
                    toggleHistory(goal)
                } label: {
                    HStack(spacing: 4) {
                        Text("存入历史（\(String(contributions.count))）")
                        Image(systemName: "chevron.down")
                            .font(.caption2)
                            .rotationEffect(.degrees(historyOpen.contains(goal.id) ? 180 : 0))
                    }
                    .font(.caption)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.textSecondary)
            }
        }
    }

    // MARK: - 存入历史

    private func historyList(_ goal: SavingsGoal,
                             contributions: [SavingsContribution]) -> some View {
        // 惰性容器：长历史只物化可见行
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(contributions) { item in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(item.contributedOn)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(Theme.textMuted)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            MoneyText(item.amount, showsCurrency: true, font: .caption)
                            if let note = item.note, !note.isEmpty {
                                Text("· " + note)
                                    .font(.caption2)
                                    .foregroundStyle(Theme.textMuted)
                                    .lineLimit(1)
                            }
                        }
                        Text(item.createdByNickname)
                            .font(.caption2)
                            .foregroundStyle(Theme.textMuted)
                    }
                    Spacer(minLength: 8)
                    Button {
                        undoing = (goal: goal, contribution: item)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2)
                            .foregroundStyle(Theme.textSecondary)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(model.busy)
                    .accessibilityLabel("撤销存入 " + item.contributedOn)
                }
                .padding(.vertical, 7)
                .overlay(alignment: .top) {
                    Rectangle()
                        .fill(Theme.borderLight)
                        .frame(height: 1)
                }
            }
        }
    }

    // MARK: - 已归档

    @ViewBuilder
    private func archivedPanel() -> some View {
        if !model.archivedGoals.isEmpty {
            PanelCard(title: "已归档（\(String(model.archivedGoals.count))）") {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(model.archivedGoals) { goal in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(alignment: .center, spacing: 8) {
                                Text(goal.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Theme.textHeading)
                                    .lineLimit(1)
                                Spacer(minLength: 8)
                                Button {
                                    deletingGoal = goal
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.footnote)
                                        .foregroundStyle(Theme.danger)
                                        .frame(minWidth: 44, minHeight: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(model.busy)
                                .accessibilityLabel("删除目标")
                                Button("恢复") {
                                    Task { await model.restore(app, goal: goal) }
                                }
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Theme.primary)
                                .buttonStyle(.plain)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                                .disabled(model.busy)
                            }
                            HStack(alignment: .firstTextBaseline, spacing: 4) {
                                MoneyText(goal.contributedTotal, showsCurrency: true, font: .caption)
                                Text("/")
                                    .font(.caption2)
                                    .foregroundStyle(Theme.textSecondary)
                                MoneyText(goal.targetAmount, showsCurrency: true, font: .caption)
                            }
                            .opacity(0.65)
                        }
                    }
                }
            }
        }
    }

    // MARK: - 派生值

    /// 「目标日期 12 月 31 日 · 还有 n 天 / · 今天到期 / · 已到期」
    private func targetDateLine(_ targetOn: String, days: Int) -> String {
        let parts = targetOn.split(separator: "-")
        let dateText: String
        if parts.count == 3, let month = Int(parts[1]), let day = Int(parts[2]) {
            dateText = "目标日期 \(month) 月 \(day) 日"
        } else {
            dateText = "目标日期 " + targetOn
        }
        if days > 0 {
            return dateText + " · 还有 \(String(days)) 天"
        }
        if days == 0 {
            return dateText + " · 今天到期"
        }
        return dateText + " · 已到期"
    }

    /// 「目标与其 全部存入记录 / 记录 将一起删除，不可恢复。」
    /// 规则 13：系统弹窗不吃 privacyRedacted，这里不出现具体金额
    private func deleteMessage(_ goal: SavingsGoal) -> String {
        let detail = goal.contributedTotal > 0 ? "全部存入记录" : "记录"
        return "目标与其 " + detail + "将一起删除，不可恢复。"
    }

    // MARK: - 行内表单开关

    private func toggleHistory(_ goal: SavingsGoal) {
        if historyOpen.contains(goal.id) {
            historyOpen.remove(goal.id)
        } else {
            historyOpen.insert(goal.id)
        }
    }
}

/// 行内存入表单：草稿金额 / 日期 / 备注由表单自持，键入只重渲染这张表单，
/// 不再逐字符重算整页目标卡片。
@MainActor
private struct GoalContributeForm: View {
    let model: GoalsModel
    let goal: SavingsGoal
    let onClose: () -> Void

    @Environment(AppModel.self) private var app
    @State private var amount = ""
    @State private var date: Date
    @State private var note = ""

    init(model: GoalsModel, goal: SavingsGoal, onClose: @escaping () -> Void) {
        self.model = model
        self.goal = goal
        self.onClose = onClose
        // 默认存入日期 = 今天 00:00（Asia/Shanghai 口径）；State 初值只在首次插入时生效
        _date = State(initialValue: LedgerDate.parse(LedgerDate.today()) ?? Date())
    }

    /// 存入日期可选范围：1900-01-01 … 今天。max 兜住系统时钟被拨到 1900 年前的极端情况
    /// （today < start 时 ClosedRange 构造直接崩溃）
    private var dateRange: ClosedRange<Date> {
        let today = LedgerDate.parse(LedgerDate.today()) ?? Date()
        let start = LedgerDate.parse("1900-01-01") ?? today
        return start ... max(start, today)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            AmountField("金额", text: $amount)
            DateField("日期", date: $date, in: dateRange)
            HStack {
                Text("备注")
                    .foregroundStyle(Theme.text)
                Spacer(minLength: 12)
                TextField("选填，如这个月的结余", text: $note)
                    .multilineTextAlignment(.trailing)
                    .onChange(of: note) { _, newValue in
                        if newValue.count > 200 {
                            note = String(newValue.prefix(200))
                        }
                    }
            }
            HStack(spacing: 10) {
                Spacer(minLength: 8)
                Button {
                    onClose()
                } label: {
                    Text("取消")
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.textSecondary)
                .buttonStyle(.plain)
                .disabled(model.busy)
                Button {
                    Task {
                        if await model.contribute(app, goal: goal, amount: amount,
                                                  date: date, note: note) {
                            onClose()
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        if model.busy {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(model.busy ? "存入中…" : "确认存入")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Theme.onPrimary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                }
                .buttonStyle(.glassProminent)
                .tint(Theme.primary)
                .disabled(model.busy)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: Theme.chipRadius)
                .fill(Theme.subtleBackground)
        )
    }
}
