import SwiftUI

// 任务 B5 · 账户流水明细（移植 Web 端 views/AccountFlowView.vue）
// 月视图合并展示该账户的收支账目与转入转出——余额 = 期初 + 收入 − 支出 + 转入 − 转出。
// 只读信息页：行点击不展开（账目详情在账单页）；收支 / 转账各取前 100 条，超出给截断提示。

/// 流水合并行（收支 + 转账）
struct FlowRow: Identifiable, Hashable {
    let key: String
    let date: String
    let time: String
    let label: String
    let sub: String
    /// 收支行 = 分类图标键；转支行 = nil
    let icon: String?
    /// 收支行 = 分类颜色；转支行 = nil
    let color: String?
    let amount: Decimal
    let positive: Bool
    let isTransfer: Bool

    var id: String { key }
}

/// 按日分组（日期倒序；分组时算好日期展示标签，渲染不再逐组调 LedgerDate）
struct FlowDayGroup: Identifiable {
    let date: String
    let label: String
    let rows: [FlowRow]

    var id: String { date }
}

@MainActor
@Observable
final class AccountFlowModel {
    let accountID: Int
    var month: String
    private(set) var account: Account?
    private(set) var dayGroups: [FlowDayGroup] = []
    /// 服务端按账户过滤的收支合计（不受 100 条截断影响）
    private(set) var entryTotals: Totals?
    private(set) var transferIn: Decimal = 0
    private(set) var transferOut: Decimal = 0
    /// 转账超过单页 100 条：转入 / 转出合计只算了已列出的部分，四格与脚注要如实标「≥」
    private(set) var transferSumTruncated = false
    private(set) var isTruncated = false
    private(set) var isLoading = false
    private(set) var loadError = ""
    /// 已加载流水对应的月份：切月先清旧数据，避免上个月的流水在新月份标题下闪现
    private(set) var loadedMonth = ""

    @ObservationIgnored private var generation = 0

    init(accountID: Int) {
        self.accountID = accountID
        self.month = LedgerDate.currentMonth()
    }

    var title: String {
        "流水 · " + (account?.name ?? "账户")
    }

    var balanceLabel: String {
        guard let account else { return "" }
        return (account.balance < 0 ? "当前欠款" : "当前余额") + " ¥" + Money.format(account.balance.absolute)
    }

    /// 首帧 .task 尚未启动或正在加载目标月份时均保持骨架态，避免首帧闪现空态文案
    var isPending: Bool {
        (isLoading || loadedMonth != month) && loadError.isEmpty && dayGroups.isEmpty
    }

    /// refreshAccount：下拉刷新时顺带重取账户余额（平时只在首次进页取一次）。
    /// month 在 await 期间可能被切月：进函数先固定 targetMonth，每个 await 后复核，过期响应一律丢弃
    func load(_ app: AppModel, refreshAccount: Bool = false) async {
        generation += 1
        let request = generation
        let targetMonth = month
        isLoading = true
        loadError = ""
        if targetMonth != loadedMonth {
            // 切月先清掉旧月份的流水与合计：骨架接管，旧数据不在新月份下闪现
            dayGroups = []
            entryTotals = nil
            transferIn = 0
            transferOut = 0
            transferSumTruncated = false
            isTruncated = false
        }
        defer {
            if request == generation {
                isLoading = false
            }
        }
        do {
            let needAccount = account == nil || refreshAccount
            let range = LedgerDate.monthRange(targetMonth)
            let accountsTask: Task<[Account], any Error>? = needAccount
                ? Task { try await app.services.accounts.list() }
                : nil
            let entryTask = Task {
                try await app.services.entries.list(
                    EntryListQuery(start: range.start, end: range.end, accountId: accountID, size: 100)
                )
            }
            let transferTask = Task {
                try await app.services.accounts.transfers(
                    start: range.start, end: range.end, accountID: accountID, size: 100
                )
            }
            defer {
                accountsTask?.cancel()
                entryTask.cancel()
                transferTask.cancel()
            }
            if let accountsTask {
                let list = try await accountsTask.value
                guard request == generation, targetMonth == month else { return }
                account = list.first { $0.id == accountID }
                if account == nil {
                    loadError = "账户不存在或已被删除"
                    return
                }
            }
            let entries = try await entryTask.value
            let transfers = try await transferTask.value
            guard request == generation, targetMonth == month else { return }
            apply(entries: entries, transfers: transfers, month: targetMonth)
        } catch {
            guard request == generation, targetMonth == month else { return }
            if (error as? APIError)?.isCancelled == true { return }
            loadError = APIError.message(error)
        }
    }

    private func apply(entries: EntriesPage, transfers: TransferPage, month targetMonth: String) {
        loadedMonth = targetMonth
        entryTotals = entries.totals
        isTruncated = entries.total > entries.items.count || transfers.total > transfers.items.count

        var sumIn = Decimal(0)
        var sumOut = Decimal(0)
        func formatSub(_ base: String, time: String) -> String {
            guard !time.isEmpty else { return base }
            let formatted = LedgerDate.timeLabel(time)
            return formatted.isEmpty ? base : base + " · " + formatted
        }

        var rows: [FlowRow] = entries.items.map { entry in
            let joined = [entry.note, entry.memberNickname]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
                .joined(separator: " · ")
            let baseSub = joined.isEmpty ? (entry.type == .expense ? "日常支出" : "一份收入") : joined
            let time = entry.occurredTime ?? ""
            return FlowRow(
                key: "e\(entry.id)",
                date: entry.occurredOn,
                time: time,
                label: entry.categoryName,
                sub: formatSub(baseSub, time: time),
                icon: entry.categoryIcon,
                color: entry.categoryColor,
                amount: entry.amount,
                positive: entry.type == .income,
                isTransfer: false
            )
        }
        for transfer in transfers.items {
            let isIn = transfer.inAccountId == accountID
            let isOut = transfer.outAccountId == accountID
            let isSelfTransfer = isIn && isOut
            if isSelfTransfer {
                // 自转（转入转出是同一账户）：净效果只有手续费，金额不再同时虚增进出两栏合计
                sumOut += transfer.feeAmount ?? 0
            } else {
                if isIn { sumIn += transfer.amount }
                if isOut { sumOut += transfer.amount + (transfer.feeAmount ?? 0) }
            }
            let joined = [transfer.note, transfer.memberNickname]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
                .joined(separator: " · ")
            let fallback = (isOut && transfer.feeAmount != nil) ? "含手续费" : "账户间转账"
            let time = transfer.occurredTime ?? ""
            rows.append(FlowRow(
                key: "t\(transfer.id)",
                date: transfer.occurredOn,
                time: time,
                label: isSelfTransfer
                    ? "账户内转账"
                    : (isOut ? "转至 " + transfer.inAccountName : "来自 " + transfer.outAccountName),
                sub: formatSub(joined.isEmpty ? fallback : joined, time: time),
                icon: nil,
                color: nil,
                amount: isSelfTransfer
                    ? (transfer.feeAmount ?? 0)
                    : (isOut ? transfer.amount + (transfer.feeAmount ?? 0) : transfer.amount),
                positive: isIn && !isSelfTransfer,
                isTransfer: true
            ))
        }
        transferIn = sumIn
        transferOut = sumOut
        transferSumTruncated = transfers.total > transfers.items.count
        // 日期倒序、同日按时刻倒序
        rows.sort { lhs, rhs in
            if lhs.date != rhs.date {
                return lhs.date > rhs.date
            }
            return lhs.time > rhs.time
        }
        // 分组一次成型（原来每组一次 `last.rows + [row]` 全量拷贝 → O(k²)），
        // 日期展示标签同场算好
        var groups: [FlowDayGroup] = []
        var currentRows: [FlowRow] = []
        var currentDate = ""
        for row in rows {
            if row.date != currentDate {
                if !currentRows.isEmpty {
                    groups.append(FlowDayGroup(date: currentDate,
                                               label: LedgerDate.dayLabel(currentDate),
                                               rows: currentRows))
                }
                currentDate = row.date
                currentRows = []
            }
            currentRows.append(row)
        }
        if !currentRows.isEmpty {
            groups.append(FlowDayGroup(date: currentDate,
                                       label: LedgerDate.dayLabel(currentDate),
                                       rows: currentRows))
        }
        dayGroups = groups
    }
}

@MainActor
struct AccountFlowView: View {
    @Environment(AppModel.self) private var app
    @State private var model: AccountFlowModel

    init(accountID: Int) {
        _model = State(initialValue: AccountFlowModel(accountID: accountID))
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.spacing) {
                headerCard
                if !model.loadError.isEmpty {
                    AsyncStateView(kind: .error, title: "流水还没加载出来", message: model.loadError,
                                   actionTitle: "重新加载",
                                   action: { Task { await model.load(app) } })
                } else if model.isPending {
                    SkeletonListView(rows: 5)
                        .cardSurface()
                } else if model.dayGroups.isEmpty {
                    AsyncStateView(title: "这个月该账户没有流水", message: "收入、支出和转账都会出现在这里。")
                } else {
                    flowList
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
        }
        .background(Theme.pageBackground)
        .navigationTitle(model.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // 月份胶囊放导航栏中间（与账单 / 复盘页一致），头部卡不再浪费一整行
            ToolbarItem(placement: .principal) {
                MonthPicker(month: $model.month, allowFuture: false)
            }
        }
        .task(id: model.month) {
            await model.load(app)
        }
        .refreshable {
            // 下拉刷新顺带重取账户余额：他处转入转出后余额不再滞后
            await model.load(app, refreshAccount: true)
        }
        .onChange(of: String(app.revisions.accounts) + ":" + String(app.revisions.entries)) { _, _ in
            Task { await model.load(app, refreshAccount: true) }
        }
        .contentMargins(.bottom, 96, for: .scrollContent)
    }

    // MARK: - 头部卡

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                if let account = model.account {
                    CategoryIconView(name: account.icon, size: 22)
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .center, spacing: 6) {
                        Text(model.account?.name ?? "…")
                            .font(.body.weight(.semibold))
                            .foregroundColor(Theme.textHeading)
                            .lineLimit(1)
                        if model.account?.type == .credit {
                            StatusChip("信用卡", background: Theme.creditTagBackground, foreground: Theme.creditTag)
                        }
                        if model.account?.archived == true {
                            // 显式写出默认色（subtleBackground / textSecondary），与真实声明的默认值一致
                            StatusChip("已归档", background: Theme.subtleBackground, foreground: Theme.textSecondary)
                        }
                    }
                    if !model.balanceLabel.isEmpty {
                        Text(model.balanceLabel)
                            .font(.footnote)
                            .monospacedDigit()
                            .foregroundColor(Theme.textSecondary)
                            .privacyRedacted()
                    }
                }
                Spacer(minLength: 8)
            }
            // 余额文字已单独脱敏：账户名与标签保持可读
            summaryGrid
            if model.transferSumTruncated {
                // 转账超 100 条：转入 / 转出合计只计已列出的部分，脚注如实说明不再静默少算
                Text("转账较多，转入 / 转出合计仅计前 100 笔转账。")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundColor(Theme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .cardSurface()
    }

    /// 四格：本月支出 / 本月收入 / 本月转入 / 本月转出
    private var summaryGrid: some View {
        // 合计未到达前显示占位「—」，不误报 ¥0.00
        let dash = "—"
        let cells: [(String, String, Color)] = [
            ("本月支出", model.entryTotals == nil ? dash : "¥" + Money.format(model.entryTotals?.expense ?? 0), Theme.text),
            ("本月收入", model.entryTotals == nil ? dash : "¥" + Money.format(model.entryTotals?.income ?? 0), Theme.income),
            ("本月转入", model.entryTotals == nil ? dash : transferCellText(positive: true), Theme.income),
            ("本月转出", model.entryTotals == nil ? dash : transferCellText(positive: false), Theme.text),
        ]
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 8) {
                ForEach(cells.indices, id: \.self) { index in
                    summaryCell(cells[index].0, value: cells[index].1, color: cells[index].2)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 8) {
                    summaryCell(cells[0].0, value: cells[0].1, color: cells[0].2)
                    summaryCell(cells[1].0, value: cells[1].1, color: cells[1].2)
                }
                HStack(alignment: .top, spacing: 8) {
                    summaryCell(cells[2].0, value: cells[2].1, color: cells[2].2)
                    summaryCell(cells[3].0, value: cells[3].1, color: cells[3].2)
                }
            }
        }
    }

    /// 转入 / 转出格子文本：超过 100 条时合计前缀「≥」，如实表达「至少这么多」
    private func transferCellText(positive: Bool) -> String {
        let prefix = model.transferSumTruncated ? "≥" : ""
        let sign = positive ? "+¥" : "−¥"
        let value = positive ? model.transferIn : model.transferOut
        return prefix + sign + Money.format(value)
    }

    private func summaryCell(_ label: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.caption2)
                .foregroundColor(Theme.textMuted)
            Text(value)
                .font(.footnote.weight(.semibold))
                .monospacedDigit()
                .foregroundColor(color)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .privacyRedacted()
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.chipRadius)
                .fill(Theme.insetBackground)
        )
    }

    // MARK: - 流水列表

    /// 日分组直接作为外层 LazyVStack 的子节点：~200 行真正懒加载进屏才构建
    /// （原来一整个非懒 VStack + cardSurface 包住全部行，进场即全量构建）
    @ViewBuilder
    private var flowList: some View {
        ForEach(model.dayGroups) { group in
            dayGroupView(group)
        }
        if model.isTruncated {
            Text("本月流水较多，仅展示最近 100 条收支与 100 条转账；完整列表可用账单页的账户筛选查看。")
                .font(.caption)
                .foregroundColor(Theme.textMuted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, alignment: .center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func dayGroupView(_ group: FlowDayGroup) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(group.label)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(Theme.textSecondary)
                Text(group.date)
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundColor(Theme.textMuted)
            }
            .padding(.vertical, 6)
            ForEach(Array(group.rows.enumerated()), id: \.element.id) { index, row in
                flowRowView(row, showSeparator: index > 0)
            }
        }
    }

    private func flowRowView(_ row: FlowRow, showSeparator: Bool) -> some View {
        HStack(alignment: .center, spacing: 12) {
            flowIcon(row)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.label)
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(Theme.textHeading)
                    .lineLimit(1)
                Text(row.sub)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundColor(Theme.textMuted)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Text((row.positive ? "+" : "−") + Money.format(row.amount.absolute))
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundColor(row.positive ? Theme.income : Theme.text)
                .privacyRedacted()
        }
        .padding(.vertical, 9)
        // 行间细分隔线：左缩进到文字起点（图标 18×1.7 + 间距 12 ≈ 43）
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Theme.borderLight)
                .frame(height: 1)
                .padding(.leading, 43)
                .opacity(showSeparator ? 1 : 0)
        }
        // 金额已单独脱敏：分类 / 备注 / 时刻保持读屏可读
        .accessibilityElement(children: .combine)
    }

    /// 收支行 = 彩色分类图标；转支行 = 中性底双向箭头
    private func flowIcon(_ row: FlowRow) -> some View {
        Group {
            if let icon = row.icon {
                CategoryIconView(name: icon, color: row.color, size: 18)
            } else {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(Theme.textSecondary)
                    .frame(width: 18 * 1.7, height: 18 * 1.7)
                    .background(
                        RoundedRectangle(cornerRadius: 18 * 0.32)
                            .fill(Theme.subtleBackground)
                    )
            }
        }
    }
}
