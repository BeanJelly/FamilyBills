import SwiftUI

// 任务 B8 · 月度对账单（移植 components/StatementDrawer.vue，根级 Sheet，AppSheet.statement(id:)）。
// 快照只读；摘要 / 分类占比 / 成员收支 / 待收回 / 删改提示 / 确认位 / 操作记录；
// 「确认无误 / 重新对账 / 有疑问」动作走 statements.event，成功后用返回的详情整单刷新。

// MARK: - 渲染快照（整单刷新时算好，body 零格式化 / 零除法）

/// 分类占比条：fraction 0–1 已预除
struct StatementCategoryBar: Identifiable {
    let category: StatementCategory
    let fraction: Double

    var id: String { category.id }
}

/// 确认位行：时间戳已格式化
struct StatementConfirmRow: Identifiable {
    let member: StatementDetailMember
    /// 「确认于 yyyy/MM/dd HH:mm:ss」或「还没确认」
    let stampText: String

    var id: Int { member.id }
}

/// 操作记录行：时间戳已格式化
struct StatementEventRow: Identifiable {
    let event: StatementEvent
    let stampText: String

    var id: Int { event.id }
}

struct StatementContent {
    let titleText: String
    let categoryBars: [StatementCategoryBar]
    let confirmRows: [StatementConfirmRow]
    let eventRows: [StatementEventRow]
}

// MARK: - 页面模型

@MainActor
@Observable
final class StatementSheetModel {
    let statementID: Int
    private(set) var detail: StatementDetail?
    /// detail 的渲染快照（标题 / 分类条宽 / 时间戳），与 detail 同步重建
    private(set) var content = StatementContent(titleText: "月度对账单",
                                                categoryBars: [], confirmRows: [], eventRows: [])
    private(set) var isLoading = false
    private(set) var error = ""
    /// 确认 / 重新对账 / 疑问提交进行中
    private(set) var busy = false
    /// 「有疑问」说明输入区展开（草稿由 StatementDisputeForm 自持）
    var disputing = false
    /// 动作成功 / 失败计数（触觉反馈）
    var successTick = 0
    var errorTick = 0

    @ObservationIgnored private var generation = 0

    init(statementID: Int) {
        self.statementID = statementID
    }

    /// detail 的两个变更点（load / act）之后调用
    private func rebuildContent() {
        guard let detail else { return }
        var title = "月度对账单"
        if LedgerDate.isValidMonth(detail.row.yearMonth) {
            title = String(LedgerDate.monthNumber(of: detail.row.yearMonth)) + " 月对账单"
        }
        let largest = detail.snapshot.categories.map { $0.amount }.max() ?? 0
        let maxAmount = max(largest, 1)
        let bars = detail.snapshot.categories.map { category in
            StatementCategoryBar(category: category,
                                 fraction: category.amount.doubleValue / maxAmount.doubleValue)
        }
        let confirms = detail.members.map { member in
            StatementConfirmRow(
                member: member,
                stampText: member.confirmedAt.map { "确认于 " + LedgerDate.timestamp($0) } ?? "还没确认")
        }
        let events = detail.events.map { event in
            StatementEventRow(event: event, stampText: LedgerDate.timestamp(event.createdAt))
        }
        content = StatementContent(titleText: title, categoryBars: bars,
                                   confirmRows: confirms, eventRows: events)
    }

    @MainActor func prepare(_ app: AppModel) async {
        // 功能开关与详情两笔请求并发，快的那笔先落地
        let featuresTask = Task { try await app.features.get() }
        let detailTask = Task { await load(app) }
        _ = try? await featuresTask.value
        await detailTask.value
    }

    @MainActor func load(_ app: AppModel) async {
        generation += 1
        let request = generation
        detail = nil
        content = StatementContent(titleText: "月度对账单",
                                   categoryBars: [], confirmRows: [], eventRows: [])
        error = ""
        disputing = false
        isLoading = true
        defer {
            if request == generation {
                isLoading = false
            }
        }
        do {
            let next = try await app.services.statements.detail(id: statementID)
            guard request == generation else { return }
            detail = next
            rebuildContent()
        } catch {
            guard request == generation else { return }
            if (error as? APIError)?.isCancelled == true { return }
            self.error = APIError.message(error)
        }
    }

    /// CONFIRM / REOPEN / DISPUTE：成功后用返回的详情刷新并提示（文案同 Web 端）
    @MainActor func act(_ app: AppModel, action: String, note: String? = nil) async {
        guard !busy else { return }
        let trimmed = (note ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if action == "DISPUTE" && trimmed.isEmpty {
            app.toast.show("写一句疑问说明，对方才知道哪里对不上")
            errorTick += 1
            return
        }
        busy = true
        defer { busy = false }
        do {
            let next = try await app.services.statements.event(
                id: statementID,
                action: action,
                note: action == "DISPUTE" ? trimmed : nil)
            detail = next
            rebuildContent()
            app.dataChanged()
            app.toast.success(toastText(action, closed: next.row.status == APIConstants.statementClosed))
            disputing = false
            successTick += 1
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            app.toast.error(APIError.message(error))
            errorTick += 1
        }
    }

    private func toastText(_ action: String, closed: Bool) -> String {
        switch action {
        case "CONFIRM": return closed ? "已对清，这个月的账闭环了" : "已确认，等对方确认"
        case "REOPEN": return "已重新打开，快照按最新账目更新"
        default: return "疑问已发给对方"
        }
    }
}

// MARK: - 页面

@MainActor struct StatementSheet: View {
    @Environment(AppModel.self) private var app
    @State private var model: StatementSheetModel

    @ScaledMetric(relativeTo: .largeTitle) private var heroSize: CGFloat = 30

    init(statementID: Int) {
        _model = State(initialValue: StatementSheetModel(statementID: statementID))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                // 惰性容器：整单只物化可见段落
                LazyVStack(alignment: .leading, spacing: Theme.spacing) {
                    if model.isLoading && model.detail == nil {
                        AsyncStateView(kind: .loading, title: "正在读取对账单…")
                    } else if !model.error.isEmpty && model.detail == nil {
                        ErrorBanner(message: model.error, actionTitle: "重试", action: {
                            Task { await model.load(app) }
                        })
                    } else if let detail = model.detail {
                        content(row: detail.row, snapshot: detail.snapshot)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .background(Theme.pageBackground)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(model.content.titleText)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        app.sheets.dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .medium))
                    }
                    .disabled(model.busy)
                    .accessibilityLabel("关闭对账单")
                }
            }
        }
        .presentationDetents([.large])
        .interactiveDismissDisabled(model.busy)
        .sensoryFeedback(.success, trigger: model.successTick)
        .sensoryFeedback(.error, trigger: model.errorTick)
        .task {
            await model.prepare(app)
        }
    }

    // MARK: - 主体

    @ViewBuilder
    private func content(row: StatementRow, snapshot: StatementSnapshot) -> some View {
        let closed = row.status == APIConstants.statementClosed
        if let diff = snapshot.reopenedDiff {
            reopenNote(diff)
        }
        PanelCard {
            summarySection(row, snapshot: snapshot)
        }
        if !snapshot.categories.isEmpty {
            PanelCard(title: "钱花在哪里") {
                categoriesSection(model.content.categoryBars)
            }
        }
        PanelCard(title: "两个人的收支") {
            membersSection(snapshot)
        }
        if snapshot.receivables.openCount > 0 {
            PanelCard(title: "还挂着的待收回") {
                receivablesSection(snapshot)
            }
        }
        if snapshot.changes.deleted > 0 || snapshot.changes.restored > 0 {
            PanelCard(title: "删改提示") {
                changesHint(snapshot)
            }
        }
        PanelCard(title: closed ? "已对清" : "等大家确认") {
            confirmSection(closed: closed)
            if app.features.current?.statement.confirm == true {
                actionsSection(closed: closed)
            }
        }
        if !model.content.eventRows.isEmpty {
            PanelCard(title: "操作记录") {
                eventsSection()
            }
        }
    }

    /// 重新对账后的快照差异提示条（暖色底）
    private func reopenNote(_ diff: ReopenDiff) -> some View {
        let countText = diff.expenseCountDelta >= 0 ? "多" : "少"
        let moneyText = diff.netExpenseDelta >= 0 ? "增加" : "减少"
        let text = "重新对账后的快照：比上一版" + countText
            + " " + String(abs(diff.expenseCountDelta)) + " 笔、净支出" + moneyText
            + " ¥" + Money.format(diff.netExpenseDelta.absolute) + "。"
        return Text(text)
            .font(.caption)
            .monospacedDigit()
            .foregroundColor(Theme.textSecondary)
            .privacyRedacted()
            .fixedSize(horizontal: false, vertical: true)
            .lineSpacing(3)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Theme.chipRadius)
                    .fill(Theme.warmBackground)
            )
    }

    // MARK: - 摘要

    private func summarySection(_ row: StatementRow, snapshot: StatementSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("净支出（消费口径）")
                .font(.caption)
                .foregroundColor(Theme.textMuted)
            Text(Money.signed(snapshot.totals.netExpense))
                .font(.system(size: heroSize, weight: .semibold))
                .monospacedDigit()
                .foregroundColor(Theme.textHeading)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .privacyRedacted()
            if snapshot.reopenedDiff != nil {
                Text("第 " + String(row.version) + " 版快照")
                    .font(.caption2)
                    .foregroundColor(Theme.textMuted)
            }
            HStack(alignment: .top, spacing: 26) {
                // privacyRedacted 由 pairCell 内部统一加（这里加了类型就不是 Text，传不进 value 参数）
                pairCell("收入", value: Text(Money.signed(snapshot.totals.income)))
                pairCell("结余", value: Text(Money.signed(snapshot.totals.surplus)),
                         negative: snapshot.totals.surplus < 0)
                pairCell("笔数", value: Text(String(snapshot.totals.expenseCount)))
            }
            .padding(.top, 10)
            Text("资金流参考：原始消费 " + Money.signed(snapshot.totals.grossExpense)
                    + "，退款已抵 " + Money.signed(snapshot.totals.refundReduction) + "。").privacyRedacted()
                .font(.caption2)
                .foregroundColor(Theme.textMuted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
        }
    }

    private func pairCell(_ label: String, value: Text, negative: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundColor(Theme.textMuted)
            value
                .font(.footnote.weight(.semibold))
                .monospacedDigit()
                .foregroundColor(negative ? Theme.danger : Theme.text)
                .privacyRedacted()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

    // MARK: - 分类占比

    private func categoriesSection(_ bars: [StatementCategoryBar]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(bars) { bar in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(bar.category.name)
                            .font(.footnote)
                            .foregroundColor(Theme.text)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Text("¥" + Money.format(bar.category.amount))
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundColor(Theme.textSecondary)
                            .privacyRedacted()
                    }
                    ProgressBar(progress: bar.fraction,
                                tint: Theme.primary, height: 7)
                }
            }
        }
    }

    // MARK: - 成员收支 / 待收回 / 删改提示

    private func membersSection(_ snapshot: StatementSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(snapshot.members) { member in
                HStack(alignment: .center, spacing: 10) {
                    Text(member.nickname)
                        .font(.footnote)
                        .foregroundColor(Theme.text)
                    Spacer(minLength: 12)
                    Text("支出 ¥" + Money.format(member.expense) + " · 收入 ¥" + Money.format(member.income))
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundColor(Theme.textSecondary)
                        .privacyRedacted()
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func receivablesSection(_ snapshot: StatementSnapshot) -> some View {
        Text(receivablesHint(snapshot))
            .font(.caption)
            .monospacedDigit()
            .foregroundColor(Theme.textMuted)
            .privacyRedacted()
            .fixedSize(horizontal: false, vertical: true)
            .lineSpacing(3)
    }

    private func receivablesHint(_ snapshot: StatementSnapshot) -> String {
        var text = String(snapshot.receivables.openCount) + " 笔未清事项，合计 ¥"
            + Money.format(snapshot.receivables.outstanding)
        if snapshot.receivables.overdueOutstanding > 0 {
            text += "，其中逾期 ¥" + Money.format(snapshot.receivables.overdueOutstanding)
        }
        text += "。月底了，该结的结，该记的记。"
        return text
    }

    private func changesHint(_ snapshot: StatementSnapshot) -> some View {
        Text("这个月删过 " + String(snapshot.changes.deleted) + " 笔、恢复过 "
                + String(snapshot.changes.restored) + " 笔——对账时留意。")
            .font(.caption)
            .monospacedDigit()
            .foregroundColor(Theme.textMuted)
            .fixedSize(horizontal: false, vertical: true)
            .lineSpacing(3)
    }

    // MARK: - 确认位

    private func confirmSection(closed: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(model.content.confirmRows) { confirm in
                HStack(alignment: .center, spacing: 9) {
                    confirmBadge(confirm.member.confirmedAt != nil)
                    Text(confirm.member.nickname)
                        .font(.footnote)
                        .foregroundColor(Theme.text)
                    Spacer(minLength: 12)
                    Text(confirm.stampText)
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundColor(Theme.textMuted)
                }
                .padding(.vertical, 2)
            }
        }
    }

    /// 已确认 = 主色实心圆 + 对勾；未确认 = 虚线圆
    private func confirmBadge(_ confirmed: Bool) -> some View {
        ZStack {
            if confirmed {
                Circle()
                    .fill(Theme.primary)
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(Theme.onPrimary)
            } else {
                Circle()
                    .strokeBorder(Theme.borderStrong, style: StrokeStyle(lineWidth: 1.5, dash: [3]))
            }
        }
        .frame(width: 22, height: 22)
    }

    // MARK: - 操作区

    @ViewBuilder
    private func actionsSection(closed: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if closed {
                secondaryButton("重新对账", systemImage: "arrow.triangle.2.circlepath",
                                busy: model.busy) {
                    Task { await model.act(app, action: "REOPEN") }
                }
            } else {
                HStack(alignment: .center, spacing: 10) {
                    secondaryButton("有疑问", systemImage: "exclamationmark.bubble",
                                    busy: model.busy, minHeight: 44) {
                        model.disputing.toggle()
                    }
                    primaryButton("确认无误", systemImage: "checkmark", busy: model.busy) {
                        Task { await model.act(app, action: "CONFIRM") }
                    }
                }
            }
            if model.disputing && !closed {
                StatementDisputeForm(model: model)
            }
        }
    }

    // MARK: - 操作记录

    private func eventsSection() -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(model.content.eventRows) { row in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(eventLabel(row.event.action))
                        .font(.caption)
                        .foregroundColor(Theme.text)
                    Text(row.event.actorNickname)
                        .font(.caption)
                        .foregroundColor(Theme.textSecondary)
                    Spacer(minLength: 12)
                    Text(row.stampText)
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundColor(Theme.textMuted)
                }
                .padding(.vertical, 2)
            }
        }
    }

    /// CONFIRM 确认 / REOPEN 重新对账 / DISPUTE 疑问
    private func eventLabel(_ action: String) -> String {
        switch action {
        case "CONFIRM": return "确认"
        case "REOPEN": return "重新对账"
        case "DISPUTE": return "疑问"
        default: return action
        }
    }
}

// MARK: - 按钮（页面主体与疑问表单共用）

@MainActor private func primaryButton(_ title: String, systemImage: String, busy: Bool,
                                      action: @escaping () -> Void) -> some View {
    Button(action: action) {
        HStack(spacing: 6) {
            if busy {
                ProgressView()
                    .controlSize(.small)
                    .tint(Theme.onPrimary)
            } else {
                Image(systemName: systemImage)
                    .font(.footnote)
            }
            Text(title)
                .foregroundStyle(Theme.onPrimary)
        }
        .font(.subheadline.weight(.semibold))
        .frame(maxWidth: .infinity, minHeight: 44)
        .contentShape(Rectangle())
    }
    .buttonStyle(.glassProminent)
    .tint(Theme.primary)
    .disabled(busy)
}

@MainActor private func secondaryButton(_ title: String, systemImage: String, busy: Bool,
                                        minHeight: CGFloat = 44,
                                        action: @escaping () -> Void) -> some View {
    Button(action: action) {
        HStack(spacing: 6) {
            if busy {
                ProgressView()
                    .controlSize(.small)
                    .tint(Theme.primary)
            } else {
                Image(systemName: systemImage)
                    .font(.footnote)
            }
            Text(title)
                .foregroundStyle(Theme.text)
        }
        .font(.subheadline.weight(.semibold))
        .frame(maxWidth: .infinity, minHeight: minHeight)
        .contentShape(Rectangle())
    }
    .buttonStyle(.glass)
    .disabled(busy)
}

/// 疑问说明表单（≤ 200 字）：草稿由表单自持，键入只重渲染这张表单，
/// 不再逐字符重算整个对账单。
@MainActor
private struct StatementDisputeForm: View {
    let model: StatementSheetModel

    @Environment(AppModel.self) private var app
    @State private var note = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("疑问说明")
                .font(.footnote)
                .foregroundColor(Theme.text)
            TextField(
                "哪笔对不上、差在哪，写清楚对方才好处理",
                text: Binding(
                    get: { note },
                    set: { note = String($0.prefix(200)) }
                ),
                axis: .vertical
            )
            .lineLimit(2...4)
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: Theme.chipRadius)
                    .fill(Theme.insetBackground)
            )
            secondaryButton("把疑问发给对方", systemImage: "exclamationmark.bubble",
                            busy: model.busy) {
                Task { await model.act(app, action: "DISPUTE", note: note) }
            }
        }
        .padding(.bottom, 6)
    }
}
