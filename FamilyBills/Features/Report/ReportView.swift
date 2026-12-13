import SwiftUI

// 任务 B5 · 年度报告（移植 Web 端 views/ReportView.vue）
// 全年收支三卡 + 较去年对比 + 月度节奏 + TOP5 + 对账网格 + 成员贡献 + 一些数字；
// 「分享年度账单」用 ReportCardRenderer 把 ReportCardView 渲成 PNG 后走系统分享（本地 Sheet）。

/// 分享卡就绪后的本地 Sheet 数据（文件名 + 临时目录 URL）
struct ReportShareFile: Identifiable {
    let fileName: String
    let url: URL

    var id: String { fileName }
}

/// 月度节奏的单根柱（12 个月补零后的展示数据）
struct ReportMonthBar: Identifiable {
    let month: Int
    let expense: Decimal

    var id: Int { month }
}

/// 「较去年」对比数据（去年无收支数据时不产出）
struct ReportYearDeltas {
    let expensePct: Int?
    let incomePct: Int?
    let balanceDelta: Decimal
}

/// 年度对账网格的单格（该月无对账单 → row = nil）
struct ReportStatementCell: Identifiable {
    let month: Int
    let row: StatementRow?

    var id: Int { month }

    var isClosed: Bool {
        row?.status == APIConstants.statementClosed
    }

    var confirmedText: String? {
        guard let row else { return nil }
        return String(row.confirmedCount) + "/" + String(row.memberCount)
    }
}

/// 年报页三张数字卡的数据
struct ReportTotalCard: Identifiable {
    let label: String
    let value: Decimal
    let color: Color

    var id: String { label }
}

/// 对比 chip 的方向语义：positive = 对家庭有利（收入色）、negative = 不利（危险色）、neutral = 持平。
/// 注意方向 ≠ 涨跌：支出上升是不利（negative），收入上升才是有利（positive）。
enum ChipDirection: Hashable {
    case positive
    case negative
    case neutral
}

/// 「较去年」对比 chip（文本 + 方向）
struct ReportDeltaChip: Identifiable {
    let text: String
    let direction: ChipDirection

    var id: String { text }
}

/// TOP5 行（序号 + 分类；enumerated 的元组不能直接做 ForEach id，先落成行模型）
struct ReportRankRow: Identifiable {
    let index: Int
    let category: ReportData.TopCategory

    /// 同名分类可并存：拼上序号保证 id 唯一，避免 ForEach 复用错行
    var id: String { category.name + "#" + String(index) }
}

/// 成员贡献行（序号 + 成员）
struct ReportMemberRow: Identifiable {
    let index: Int
    let member: ReportData.MemberSummary

    /// 成员可重名：拼上序号保证 id 唯一
    var id: String { member.nickname + "#" + String(index) }
}

@MainActor
@Observable
final class ReportModel {
    let year: Int
    private(set) var data: ReportData?
    /// 去年数据（失败忽略，仅用于对比条）
    private(set) var previous: ReportData?
    private(set) var isLoading = false
    private(set) var loadError = ""
    private(set) var statementsEnabled = false
    private(set) var statements: [StatementRow] = []
    private(set) var isSharing = false
    /// 首次加载已发起：骨架态借它覆盖「进场第一帧」，避免骨架与错误态之间的空白闪帧
    private(set) var hasAttemptedLoad = false
    /// 分享成功计数（驱动触感反馈）
    var shareTick = 0
    var sharedFile: ReportShareFile?

    // —— 派生缓存（数据 / 对账单到达时重建一次，渲染不再逐帧拼 12 个月）——
    /// 12 根柱（服务端不足 12 个月的补零）
    private(set) var monthBars: [ReportMonthBar] = []
    /// 月度柱峰值（下限 1，避免除零；同原计算属性口径）
    private(set) var maxMonthExpense: Decimal = 1
    /// 支出最高的月份（并列取第一个；全部为 0 时 = nil）
    private(set) var topMonth: ReportMonthBar?
    /// 该年 12 个月的对账单格（无对账单 → row = nil）
    private(set) var yearStatementCells: [ReportStatementCell] = []

    init(year: Int) {
        // 年份合法范围 2000…当前年：未来年不进年度报告（副标题会错标「全年记录」），
        // 越界一律收敛到上界（同 Web 端 year computed 的收敛思路）
        let upper = max(2000, LedgerDate.currentYear())
        self.year = (2000...upper).contains(year) ? year : upper
    }

    func load(_ app: AppModel) async {
        hasAttemptedLoad = true
        isLoading = true
        loadError = ""
        defer { isLoading = false }
        do {
            // 两年并发请求。不用 Swift 的并发绑定（async-let）：它的子任务是 @Sendable 非隔离闭包，捕获不了 MainActor 隔离的 app；
            // Task { } 继承当前的主线程隔离，请求挂起在网络 await 上，两年仍是并行的。
            let currentTask = Task { try await app.services.statistics.report(year: year) }
            let lastTask = Task { try await app.services.statistics.report(year: year - 1) }
            let current = try await currentTask.value
            // 去年失败忽略：只影响「较去年」对比条
            let last = try? await lastTask.value
            data = current
            previous = last
            rebuildDerived()
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            loadError = APIError.message(error)
        }
    }

    /// 月度对账时间线：仅 features.statement.read 开启时拉取，过滤出本年 12 个月
    func prepareStatements(_ app: AppModel) async {
        if let features = try? await app.features.get() {
            statementsEnabled = features.statement.read
        }
        guard statementsEnabled else { return }
        let rows = (try? await app.services.statements.list()) ?? []
        statements = rows.filter { $0.yearMonth.hasPrefix(String(year)) }
        rebuildDerived()
    }

    /// 渲染分享长图 → PNG 写临时目录 → 本地 Sheet 分享；失败 toast（不打断页面）。
    /// 视图光栅化在主线程，PNG 编码与落盘在后台（ReportCardRenderer.render 内部完成）。
    func share(_ app: AppModel) async {
        guard let report = data, !isSharing else { return }
        isSharing = true
        defer { isSharing = false }
        if let url = await ReportCardRenderer.render(report: report, year: year) {
            sharedFile = ReportShareFile(fileName: "小家账本_\(String(year))年度账单.png", url: url)
            shareTick += 1
        } else {
            app.toast.show("当前设备无法生成图片")
        }
    }

    // MARK: - 派生数据

    var isCurrentYear: Bool {
        year == LedgerDate.currentYear()
    }

    var currentMonthNumber: Int {
        LedgerDate.monthNumber(of: LedgerDate.currentMonth())
    }

    /// 数据 / 对账单变化后重建月度柱、峰值、最高月与对账网格（一次遍历）
    private func rebuildDerived() {
        var byMonth: [Int: ReportData.MonthExpense] = [:]
        for item in data?.months ?? [] {
            byMonth[item.month] = item
        }
        let bars = (1...12).map { month in
            ReportMonthBar(month: month, expense: byMonth[month]?.expense ?? 0)
        }
        monthBars = bars
        let peak = max(bars.map(\.expense).max() ?? 0, 1)
        maxMonthExpense = peak
        topMonth = bars.first(where: { $0.expense == peak })

        var rowByMonth: [Int: StatementRow] = [:]
        for row in statements {
            rowByMonth[Int(row.yearMonth.suffix(2)) ?? 0] = row
        }
        yearStatementCells = (1...12).map { month in
            ReportStatementCell(month: month, row: rowByMonth[month])
        }
    }

    var yearDeltas: ReportYearDeltas? {
        guard let last = previous, let now = data,
              !(last.totals.expense <= 0 && last.totals.income <= 0) else { return nil }
        func pct(_ nowValue: Decimal, _ lastValue: Decimal) -> Int? {
            guard lastValue > 0 else { return nil }
            return ((nowValue - lastValue) / lastValue * 100).rounded(toPlaces: 0).intValue
        }
        return ReportYearDeltas(
            expensePct: pct(now.totals.expense, last.totals.expense),
            incomePct: pct(now.totals.income, last.totals.income),
            balanceDelta: now.totals.balance - last.totals.balance
        )
    }
}

@MainActor
struct ReportView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var model: ReportModel

    init(year: Int) {
        _model = State(initialValue: ReportModel(year: year))
    }

    var body: some View {
        @Bindable var model = model
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.spacing) {
                if (!model.hasAttemptedLoad || model.isLoading) && model.data == nil {
                    SkeletonListView(rows: 6)
                        .cardSurface()
                } else if !model.loadError.isEmpty && model.data == nil {
                    AsyncStateView(kind: .error, title: "报告暂时没加载出来", message: model.loadError,
                                   actionTitle: "重新加载",
                                   action: { Task { await model.load(app) } })
                } else if let data = model.data {
                    hero
                    if let deltas = model.yearDeltas {
                        deltasRow(deltas)
                    }
                    totalsCards(data.totals)
                    if !data.months.isEmpty {
                        monthsPanel
                    }
                    if !data.topCategories.isEmpty {
                        rankingPanel(data.topCategories)
                    }
                    if model.statementsEnabled && !model.statements.isEmpty {
                        statementsPanel
                    }
                    if !data.members.isEmpty {
                        membersPanel(data.members)
                    }
                    funFactsPanel(data)
                    footer
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
        }
        .background(Theme.pageBackground)
        .navigationTitle("年度报告")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                shareButton
            }
        }
        .task(id: model.year) {
            await model.load(app)
            await model.prepareStatements(app)
        }
        .refreshable {
            await model.load(app)
            // 下拉刷新同样补拉对账状态，开关切换 / 新对账单都能跟上
            await model.prepareStatements(app)
        }
        .contentMargins(.bottom, 96, for: .scrollContent)
        .sheet(item: $model.sharedFile) { file in
            ReportShareSheet(file: file)
        }
        .sensoryFeedback(.success, trigger: model.shareTick)
    }

    // MARK: - 分享入口

    private var shareButton: some View {
        Button {
            Task { await model.share(app) }
        } label: {
            HStack(spacing: 6) {
                if model.isSharing {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "square.and.arrow.up")
                }
                // 短文案「分享」：375pt 屏不再挤压 navigationTitle（完整语义进无障碍标签）
                Text(model.isSharing ? "生成中…" : "分享")
            }
            .font(.footnote.weight(.semibold))
        }
        .disabled(model.isSharing || model.data == nil)
        .accessibilityLabel("分享年度账单")
    }

    // MARK: - Hero 与对比条

    private var hero: some View {
        VStack(spacing: 6) {
            Text("我们的 \(String(model.year))")
                .font(.largeTitle.weight(.bold))
                .foregroundColor(Theme.textHeading)
            Text(model.isCurrentYear ? "截至 \(String(model.currentMonthNumber)) 月" : "全年记录")
                .font(.subheadline)
                .foregroundColor(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
    }

    private func deltasRow(_ deltas: ReportYearDeltas) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 6) {
                Text("较 \(String(model.year - 1)) 年：")
                    .font(.caption)
                    .foregroundColor(Theme.textMuted)
                deltaChips(deltas)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("较 \(String(model.year - 1)) 年：")
                    .font(.caption)
                    .foregroundColor(Theme.textMuted)
                HStack(alignment: .center, spacing: 6) {
                    deltaChips(deltas)
                }
            }
        }
    }

    private func deltaChips(_ deltas: ReportYearDeltas) -> some View {
        ForEach(deltaChipData(deltas)) { chip in
            deltaChip(chip.text, direction: chip.direction)
        }
    }

    /// chip 文本与方向（positive = 收入色、negative = 危险色、neutral = 中性）：
    /// 支出涨 = 不利、收入涨 = 有利、结余涨 = 有利，不能按涨跌方向统一配色
    private func deltaChipData(_ deltas: ReportYearDeltas) -> [ReportDeltaChip] {
        var chips: [ReportDeltaChip] = []
        if let expensePct = deltas.expensePct {
            chips.append(ReportDeltaChip(
                text: "支出 " + (expensePct > 0 ? "+" : "") + String(expensePct) + "%",
                direction: expensePct > 0 ? .negative : (expensePct < 0 ? .positive : .neutral)
            ))
        }
        if let incomePct = deltas.incomePct {
            chips.append(ReportDeltaChip(
                text: "收入 " + (incomePct > 0 ? "+" : "") + String(incomePct) + "%",
                direction: incomePct > 0 ? .positive : (incomePct < 0 ? .negative : .neutral)
            ))
        }
        chips.append(ReportDeltaChip(
            text: "结余 " + (deltas.balanceDelta >= 0 ? "+¥" : "−¥")
                + Money.format(deltas.balanceDelta.absolute),
            direction: deltas.balanceDelta > 0 ? .positive
                : (deltas.balanceDelta < 0 ? .negative : .neutral)
        ))
        return chips
    }

    private func deltaChip(_ text: String, direction: ChipDirection) -> some View {
        Text(text)
            .privacyRedacted()
            .font(.caption)
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Theme.subtleBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Theme.borderLight, lineWidth: 1)
            )
            .foregroundColor(direction == .positive ? Theme.income
                             : (direction == .negative ? Theme.danger : Theme.textSecondary))
    }

    // MARK: - 三张数字卡（上方通栏「全年支出」+ 下方等宽双列；大字号保持单列）

    private func totalsCards(_ totals: ReportData.ReportTotals) -> some View {
        let expense = ReportTotalCard(label: "全年支出", value: totals.expense, color: Theme.textHeading)
        let income = ReportTotalCard(label: "全年收入", value: totals.income, color: Theme.income)
        let balance = ReportTotalCard(label: "收支结余", value: totals.balance,
                                      color: totals.balance < 0 ? Theme.danger : Theme.primary)
        return Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 10) {
                    totalCardView(expense)
                    totalCardView(income)
                    totalCardView(balance)
                }
            } else {
                VStack(spacing: 10) {
                    totalCardView(expense)
                    HStack(alignment: .center, spacing: 10) {
                        totalCardView(income)
                        totalCardView(balance)
                    }
                }
            }
        }
    }

    private func totalCardView(_ card: ReportTotalCard) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(card.label)
                .font(.caption)
                .foregroundColor(Theme.textSecondary)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                if card.value < 0 {
                    Text("−")
                        .font(.body.weight(.semibold))
                        .foregroundColor(card.color)
                }
                Text("¥")
                    .font(.caption)
                    .foregroundColor(card.color)
                AnimatedMoneyText(value: card.value.absolute, font: .title3.weight(.semibold))
                    .foregroundColor(card.color)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .privacyRedacted()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface(radius: Theme.cardRadius)
    }

    // MARK: - 月度节奏（12 根柱，纯 SwiftUI）

    private var monthsPanel: some View {
        let peak = model.maxMonthExpense
        return PanelCard(title: "月度节奏", caption: "1–12 月支出") {
            HStack(alignment: .bottom, spacing: 6) {
                ForEach(model.monthBars) { bar in
                    monthBarColumn(bar, peak: peak)
                }
            }
            .frame(maxWidth: .infinity)
            // 12 根柱子太窄，柱顶放不下金额：最高的月份写在柱子下面（数据到达时已算好）
            if let top = model.topMonth {
                Text("最高 " + String(top.month) + " 月 · ¥" + Money.format(top.expense))
                    .privacyRedacted()
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(Theme.textMuted)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func monthBarColumn(_ bar: ReportMonthBar, peak: Decimal) -> some View {
        let ratio = peak > 0 ? bar.expense.doubleValue / peak.doubleValue : 0
        let isPeak = bar.expense == peak && bar.expense > 0
        return VStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 3)
                .fill(isPeak ? Theme.primaryDark : Theme.primary.opacity(0.38))
                .frame(height: max(ratio * 110, bar.expense > 0 ? 6 : 2))
            Text(String(bar.month))
                .font(.caption2)
                .monospacedDigit()
                .foregroundColor(isPeak ? Theme.primaryDark : Theme.textSecondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        // 隐私模式下读屏只报「有无支出 / 是否最高」，金额不进无障碍标签
        .accessibilityLabel(app.settings.privacyOn
            ? (bar.expense > 0
               ? String(bar.month) + "月有支出" + (isPeak ? "，全年最高" : "")
               : String(bar.month) + "月没有支出")
            : String(bar.month) + "月支出 ¥" + Money.format(bar.expense) + (isPeak ? "，全年最高" : ""))
    }

    // MARK: - 钱花在哪里（TOP5）

    private func rankingPanel(_ categories: [ReportData.TopCategory]) -> some View {
        let topAmount = max(categories.first?.amount ?? 0, 1)
        let rows = categories.prefix(5).enumerated().map { row in
            ReportRankRow(index: row.offset, category: row.element)
        }
        return PanelCard(title: "钱花在哪里", caption: "TOP 5 支出分类") {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(rows) { row in
                    if row.index > 0 {
                        Rectangle()
                            .fill(Theme.borderLight)
                            .frame(height: 1)
                    }
                    rankRow(row.index, row.category, topAmount: topAmount)
                }
            }
        }
    }

    private func rankRow(_ index: Int, _ category: ReportData.TopCategory, topAmount: Decimal) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 10) {
                if let icon = category.icon {
                    CategoryIconView(name: icon, color: category.color, size: 17)
                } else {
                    Text(String(index + 1))
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundColor(Theme.textSecondary)
                        .frame(width: 29, height: 29)
                        .background(
                            RoundedRectangle(cornerRadius: Theme.chipRadius)
                                .fill(Theme.subtleBackground)
                        )
                }
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    // 无图标时排名已由前面的序号徽标展示，这里不再重复一遍数字
                    if category.icon != nil {
                        Text(String(index + 1))
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundColor(Theme.textMuted)
                    }
                    Text(category.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(Theme.textHeading)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text("¥" + Money.format(category.amount))
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundColor(Theme.textHeading)
                        .privacyRedacted()
                    Text(String(category.count) + " 笔")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundColor(Theme.textMuted)
                }
            }
            ProgressBar(progress: relativeRatio(category.amount, topAmount),
                        tint: Theme.categoryColor(category.color), height: 6)
        }
        // 金额已单独脱敏：分类名与笔数保持可读
        .accessibilityElement(children: .combine)
    }

    /// value / max 的展示比例（0…1，上限 1）
    private func relativeRatio(_ value: Decimal, _ maxAmount: Decimal) -> Double {
        guard maxAmount > 0 else { return 0 }
        return min(max((value / maxAmount).doubleValue, 0), 1)
    }

    // MARK: - 月度对账（12 格网格）

    private var statementsPanel: some View {
        PanelCard(title: "月度对账", caption: "每月账目的确认状态 · 点击查看对账单") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 8)], spacing: 8) {
                ForEach(model.yearStatementCells) { cell in
                    statementCell(cell)
                }
            }
        }
    }

    private func statementCell(_ cell: ReportStatementCell) -> some View {
        Button {
            if let row = cell.row {
                app.sheets.present(.statement(id: row.id))
            }
        } label: {
            VStack(spacing: 4) {
                Text(String(cell.month) + " 月")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundColor(Theme.textSecondary)
                if cell.row != nil {
                    if cell.isClosed {
                        Image(systemName: "checkmark")
                            .font(.caption2.weight(.bold))
                            .foregroundColor(Theme.primary)
                        Text("已对清")
                            .font(.caption2)
                            .foregroundColor(Theme.primary)
                    } else {
                        Text("待确认 " + (cell.confirmedText ?? ""))
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundColor(Theme.warning)
                    }
                } else {
                    Text("—")
                        .font(.caption2)
                        .foregroundColor(Theme.textFaint)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(6)
            .frame(maxWidth: .infinity, minHeight: 62)
            .background(
                RoundedRectangle(cornerRadius: Theme.chipRadius)
                    .fill(cell.isClosed ? Theme.primarySoft : (cell.row != nil ? Theme.subtleBackground : Theme.insetBackground))
            )
            // 无对账单的格子补一圈细描边，避免显得「缺了一块」
            .overlay(
                RoundedRectangle(cornerRadius: Theme.chipRadius)
                    .strokeBorder(Theme.borderLight, lineWidth: 1)
                    .opacity(cell.row == nil ? 1 : 0)
            )
        }
        .buttonStyle(.plain)
        .disabled(cell.row == nil)
        // 格子只有月份与确认状态、无金额：隐私模式不再整格打码
        .accessibilityLabel(cell.row == nil
                            ? String(cell.month) + " 月没有对账单"
                            : String(cell.month) + " 月对账单，" + (cell.isClosed ? "已对清" : "待确认 " + (cell.confirmedText ?? "")))
    }

    // MARK: - 两个人的贡献

    private func membersPanel(_ members: [ReportData.MemberSummary]) -> some View {
        let rows = members.enumerated().map { row in
            ReportMemberRow(index: row.offset, member: row.element)
        }
        return PanelCard(title: "两个人的贡献", caption: "按成员统计的全年收支") {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(rows) { row in
                    memberRow(row.index, row.member)
                }
            }
        }
    }

    private func memberRow(_ index: Int, _ member: ReportData.MemberSummary) -> some View {
        HStack(alignment: .center, spacing: 12) {
            AvatarView(name: member.nickname, tone: index == 0 ? .owner : .partner, size: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text(member.nickname)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(Theme.textHeading)
                    .lineLimit(1)
                Text("支出 ¥" + Money.format(member.expense) + " · 收入 ¥" + Money.format(member.income))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundColor(Theme.textMuted)
                    .privacyRedacted()
            }
            Spacer(minLength: 8)
            Text(String(member.entryCount) + " 笔")
                .font(.caption)
                .monospacedDigit()
                .foregroundColor(Theme.textSecondary)
        }
        // 金额行已单独脱敏：昵称与笔数保持可读
        .accessibilityElement(children: .combine)
    }

    // MARK: - 这一年的一些数字

    private func funFactsPanel(_ data: ReportData) -> some View {
        PanelCard(title: "这一年的一些数字", caption: "记账天数、总笔数与最大一笔支出") {
            VStack(alignment: .leading, spacing: 10) {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 10) {
                        factView(String(data.activeDays), label: "记账天数")
                        factView(String(data.entryCount), label: "总笔数")
                        factView("¥" + Money.format(data.avgDailyExpense), label: "日均支出", redactsValue: true)
                        biggestFact(data)
                    }
                } else {
                    HStack(alignment: .top, spacing: 10) {
                        factView(String(data.activeDays), label: "记账天数")
                        factView(String(data.entryCount), label: "总笔数")
                        factView("¥" + Money.format(data.avgDailyExpense), label: "日均支出", redactsValue: true)
                    }
                    biggestFact(data)
                }
            }
        }
    }

    private func biggestFact(_ data: ReportData) -> some View {
        Group {
            if let biggest = data.biggest {
                let noteText = biggest.note.flatMap { $0.isEmpty ? nil : $0 } ?? "支出"
                factView("¥" + Money.format(biggest.amount),
                         label: "最大一笔：" + noteText + "（" + biggest.occurredOn + "）",
                         redactsValue: true)
            }
        }
    }

    /// redactsValue：金额类数字在隐私模式下打码；天数 / 笔数不是敏感金额，保持可读
    private func factView(_ value: String, label: String, redactsValue: Bool = false) -> some View {
        let valueText = Text(value)
            .font(.title3.weight(.bold))
            .monospacedDigit()
            .foregroundColor(Theme.textHeading)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
        return VStack(alignment: .leading, spacing: 4) {
            Group {
                if redactsValue {
                    valueText.privacyRedacted()
                } else {
                    valueText
                }
            }
            Text(label)
                .font(.caption)
                .foregroundColor(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.chipRadius)
                .fill(Theme.insetBackground)
        )
    }

    // MARK: - 页脚

    private var footer: some View {
        Text("小家账本 · \(String(model.year)) 年度记录")
            .font(.caption)
            .foregroundColor(Theme.textFaint)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 10)
    }
}

/// 分享就绪本地 Sheet：文件名 + 系统分享（存储到「文件」、AirDrop、微信…）
@MainActor
struct ReportShareSheet: View {
    let file: ReportShareFile
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: "photo")
                        .foregroundColor(Theme.primary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("年度账单图片已生成")
                            .font(.headline)
                            .foregroundColor(Theme.textHeading)
                        Text(file.fileName)
                            .font(.footnote)
                            .monospacedDigit()
                            .foregroundColor(Theme.textSecondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                }
                ShareLink(item: file.url) {
                    Text("分享 / 存储到「文件」")
                        .frame(maxWidth: .infinity)
                        .foregroundStyle(Theme.onPrimary)
                }
                .buttonStyle(.glassProminent)
                .tint(Theme.primary)
            }
            .padding(18)
            .background(Theme.pageBackground)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .medium))
                    }
                    .accessibilityLabel("关闭分享")
                }
            }
        }
        .presentationDetents([.medium])
    }
}
