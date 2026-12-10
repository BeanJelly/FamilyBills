import SwiftUI

// 任务 B8 · 月度对账单（移植 components/StatementDrawer.vue，根级 Sheet，AppSheet.statement(id:)）。
// 快照只读；摘要 / 分类占比 / 成员收支 / 待收回 / 删改提示 / 确认位 / 操作记录；
// 「确认无误 / 重新对账 / 有疑问」动作走 statements.event，成功后用返回的详情整单刷新。

// MARK: - 页面模型

@MainActor
@Observable
final class StatementSheetModel {
    let statementID: Int
    private(set) var detail: StatementDetail?
    private(set) var isLoading = false
    private(set) var error = ""
    /// 确认 / 重新对账 / 疑问提交进行中
    private(set) var busy = false
    /// 「有疑问」说明输入区展开
    var disputing = false
    var disputeNote = ""

    @ObservationIgnored private var generation = 0

    init(statementID: Int) {
        self.statementID = statementID
    }

    @MainActor func prepare(_ app: AppModel) async {
        _ = try? await app.features.get()
        await load(app)
    }

    @MainActor func load(_ app: AppModel) async {
        generation += 1
        let request = generation
        detail = nil
        error = ""
        disputing = false
        disputeNote = ""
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
        } catch {
            guard request == generation else { return }
            if (error as? APIError)?.isCancelled == true { return }
            self.error = APIError.message(error)
        }
    }

    /// CONFIRM / REOPEN / DISPUTE：成功后用返回的详情刷新并提示（文案同 Web 端）
    @MainActor func act(_ app: AppModel, action: String) async {
        guard !busy else { return }
        let note = disputeNote.trimmingCharacters(in: .whitespacesAndNewlines)
        if action == "DISPUTE" && note.isEmpty {
            app.toast.show("写一句疑问说明，对方才知道哪里对不上")
            return
        }
        busy = true
        defer { busy = false }
        do {
            let next = try await app.services.statements.event(
                id: statementID,
                action: action,
                note: action == "DISPUTE" ? note : nil)
            detail = next
            app.dataChanged()
            app.toast.success(toastText(action, closed: next.row.status == APIConstants.statementClosed))
            disputing = false
            disputeNote = ""
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            app.toast.error(APIError.message(error))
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
                VStack(alignment: .leading, spacing: Theme.spacing) {
                    if model.isLoading && model.detail == nil {
                        loadingState
                    } else if !model.error.isEmpty && model.detail == nil {
                        ErrorBanner(message: model.error, actionTitle: "重试", action: {
                            Task { await model.load(app) }
                        })
                    } else if let detail = model.detail {
                        content(detail, row: detail.row, snapshot: detail.snapshot)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .background(Theme.pageBackground)
            .navigationTitle(titleText)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        app.sheets.dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .medium))
                    }
                    .accessibilityLabel("关闭对账单")
                }
            }
        }
        .presentationDetents([.large])
        .task {
            await model.prepare(app)
        }
    }

    private var titleText: String {
        if let month = model.detail?.row.yearMonth, LedgerDate.isValidMonth(month) {
            return String(LedgerDate.monthNumber(of: month)) + " 月对账单"
        }
        return "月度对账单"
    }

    private var loadingState: some View {
        HStack(spacing: 9) {
            ProgressView()
            Text("正在读取对账单…")
                .font(.footnote)
                .foregroundColor(Theme.textMuted)
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.vertical, 26)
    }

    // MARK: - 主体

    @ViewBuilder
    private func content(_ detail: StatementDetail, row: StatementRow,
                         snapshot: StatementSnapshot) -> some View {
        let closed = row.status == APIConstants.statementClosed
        if let diff = snapshot.reopenedDiff {
            reopenNote(diff)
        }
        summarySection(row, snapshot: snapshot)
        Divider()
        if !snapshot.categories.isEmpty {
            categoriesSection(snapshot)
            Divider()
        }
        membersSection(snapshot)
        Divider()
        if snapshot.receivables.openCount > 0 {
            receivablesSection(snapshot)
            Divider()
        }
        if snapshot.changes.deleted > 0 || snapshot.changes.restored > 0 {
            changesHint(snapshot)
            Divider()
        }
        confirmSection(detail, closed: closed)
        if app.features.current?.statement.confirm == true {
            actionsSection(closed: closed)
        }
        if !detail.events.isEmpty {
            eventsSection(detail)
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
            .foregroundColor(Theme.textSecondary)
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
        .padding(.bottom, 12)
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
        }
    }

    // MARK: - 分类占比

    private func categoriesSection(_ snapshot: StatementSnapshot) -> some View {
        let largest = snapshot.categories.map { $0.amount }.max() ?? 0
        let maxAmount = max(largest, 1)
        return VStack(alignment: .leading, spacing: 8) {
            sectionHeader("钱花在哪里")
            ForEach(snapshot.categories) { category in
                HStack(alignment: .center, spacing: 10) {
                    Text(category.name)
                        .font(.footnote)
                        .foregroundColor(Theme.text)
                        .lineLimit(1)
                        .frame(width: 64, alignment: .leading)
                    ProgressBar(progress: category.amount.doubleValue / maxAmount.doubleValue,
                                tint: Theme.primary, height: 7)
                    Text("¥" + Money.format(category.amount))
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundColor(Theme.textSecondary)
                        .frame(minWidth: 76, alignment: .trailing)
                        .privacyRedacted()
                }
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - 成员收支 / 待收回 / 删改提示

    private func membersSection(_ snapshot: StatementSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader("两个人的收支")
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
                }
                .padding(.vertical, 2)
            }
        }
        .padding(.vertical, 4)
    }

    private func receivablesSection(_ snapshot: StatementSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionHeader("还挂着的待收回")
            Text(receivablesHint(snapshot))
                .font(.caption)
                .foregroundColor(Theme.textMuted)
                .fixedSize(horizontal: false, vertical: true)
                .lineSpacing(3)
        }
        .padding(.vertical, 4)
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
            .foregroundColor(Theme.textMuted)
            .fixedSize(horizontal: false, vertical: true)
            .lineSpacing(3)
            .padding(.vertical, 4)
    }

    // MARK: - 确认位

    private func confirmSection(_ detail: StatementDetail, closed: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader(closed ? "已对清" : "等大家确认")
            ForEach(detail.members) { member in
                HStack(alignment: .center, spacing: 9) {
                    confirmBadge(member.confirmedAt != nil)
                    Text(member.nickname)
                        .font(.footnote)
                        .foregroundColor(Theme.text)
                    Spacer(minLength: 12)
                    Text(member.confirmedAt.map { "确认于 " + LedgerDate.timestamp($0) } ?? "还没确认")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundColor(Theme.textMuted)
                }
                .padding(.vertical, 2)
            }
        }
        .padding(.vertical, 4)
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
                                    busy: false, minHeight: 44) {
                        model.disputing.toggle()
                    }
                    primaryButton("确认无误", systemImage: "checkmark", busy: model.busy) {
                        Task { await model.act(app, action: "CONFIRM") }
                    }
                }
            }
            if model.disputing && !closed {
                disputeForm
            }
        }
        .padding(.top, 4)
    }

    /// 疑问说明（≤ 200 字）+ 发送
    private var disputeForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("疑问说明")
                .font(.footnote)
                .foregroundColor(Theme.text)
            TextField(
                "哪笔对不上、差在哪，写清楚对方才好处理",
                text: Binding(
                    get: { model.disputeNote },
                    set: { model.disputeNote = String($0.prefix(200)) }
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
                Task { await model.act(app, action: "DISPUTE") }
            }
        }
        .padding(.bottom, 6)
    }

    private func primaryButton(_ title: String, systemImage: String, busy: Bool,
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
        .disabled(busy)
    }

    private func secondaryButton(_ title: String, systemImage: String, busy: Bool,
                                 minHeight: CGFloat = 44,
                                 action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if busy {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: systemImage)
                        .font(.footnote)
                }
                Text(title)
            }
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: minHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(
            RoundedRectangle(cornerRadius: Theme.chipRadius)
                .fill(Theme.subtleBackground)
        )
        .foregroundColor(Theme.text)
        .disabled(busy)
    }

    // MARK: - 操作记录

    private func eventsSection(_ detail: StatementDetail) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader("操作记录")
            ForEach(detail.events) { event in
                HStack(alignment: .center, spacing: 9) {
                    Text(eventLabel(event.action))
                        .font(.caption)
                        .foregroundColor(Theme.text)
                        .frame(width: 60, alignment: .leading)
                    Text(event.actorNickname)
                        .font(.caption)
                        .foregroundColor(Theme.textSecondary)
                    Spacer(minLength: 12)
                    Text(LedgerDate.timestamp(event.createdAt))
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundColor(Theme.textMuted)
                }
                .padding(.vertical, 2)
            }
        }
        .padding(.vertical, 4)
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

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.footnote)
            .foregroundColor(Theme.textSecondary)
    }
}
