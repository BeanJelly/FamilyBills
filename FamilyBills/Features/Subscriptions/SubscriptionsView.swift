import SwiftUI

// 任务 B8 · 订阅与财务日历（移植 views/SubscriptionsView.vue，Route.subscriptions 目的地）。
// 上半页 = 周期规则聚合（固定成本总览 / 即将扣款，后端实时算）；
// 下半页 = 财务日历（周一起始；周期扣款 / 信用卡账单日与还款日 / 储蓄目标日；
// 扣款日只列严格晚于今天的未来日期，日历本身可翻到未来月查看 upcoming 周期）。

// MARK: - 日历事件（纯数据）

/// kind：recurring 周期扣款 / statement 账单日 / due 还款日 / goal 储蓄目标日
/// 金额放在 amountText 里、与 label 分离：渲染时金额单独做隐私遮罩，事件主文本保持干净
struct FinanceCalendarEvent: Hashable {
    let date: String
    let kind: String
    let label: String
    let amountText: String
    let colorHex: String?
}

/// 财务日历快照：数据或月份变化时重建一次，渲染只读、零重算
struct CalendarMonthSnapshot {
    /// 日期 → 当日事件（已按日期升序）
    let eventsByDate: [String: [FinanceCalendarEvent]]
    /// 本月事件列表（按 label 去重、保持出现顺序）
    let dedupedEvents: [FinanceCalendarEvent]
    /// 1 号前面留空格数（周一起始）
    let lead: Int
    /// 当月天数
    let days: Int
    /// 重建时的今天（yyyy-MM-dd）
    let today: String
}

/// 两位日期（1 → "01"）
private func paddedDay(_ day: Int) -> String {
    day >= 10 ? String(day) : "0" + String(max(day, 0))
}

/// ISO 星期（周一 = 1 … 周日 = 7）
private func isoWeekday(_ date: String) -> Int {
    let names = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]
    return (names.firstIndex(of: LedgerDate.weekdayLabel(date)) ?? 0) + 1
}

/// 周一 = 0 … 周日 = 6
private func weekdayIndex(_ date: String) -> Int {
    isoWeekday(date) - 1
}

/// 生效中规则在指定月份的扣款日。与 RecurringMath.plan 同口径
/// （扣款日须严格晚于今天、落在首期到末期区间内），
/// 但直接在月份内推算候选日，不再逐期生成 200 条计划再按月过滤。
/// 未填起始 / 截止的长期订阅按无限期（"0000-01-01" / "9999-12-31"）参与日历，不再被隐藏
private func recurringDues(in rule: Recurring, month: String, today: String) -> [String] {
    guard rule.active else { return [] }
    let start = rule.startDate ?? "0000-01-01"
    let end = rule.endDate ?? "9999-12-31"
    let monthStart = month + "-01"
    var dues: [String] = []

    switch rule.frequency {
    case APIConstants.frequencyWeekly:
        // 该月第一个扣款星期（落在 1–7 号），之后每 7 天一个
        let wanted = rule.dayOfWeek ?? 1
        var due = LedgerDate.shiftDays(monthStart, (wanted - isoWeekday(monthStart) + 7) % 7)
        while due.hasPrefix(month) {
            if due > today, due >= start, due <= end {
                dues.append(due)
            }
            due = LedgerDate.shiftDays(due, 7)
        }
    case APIConstants.frequencyYearly:
        if LedgerDate.monthNumber(of: month) == (rule.monthOfYear ?? 1) {
            let day = rule.dayOfMonth ?? 1
            if day >= 1, day <= LedgerDate.daysInMonth(month) {
                let due = month + "-" + paddedDay(day)
                if due > today, due >= start, due <= end {
                    dues.append(due)
                }
            }
        }
    case APIConstants.frequencyInterval:
        // 与 RecurringMath.nextDue 同锚点：lastGeneratedOn ?? startDate ?? today；
        // 先把游标除法快进到今天之后，再整周期跳到目标月份（跨月导航不逐期循环）
        let anchor = rule.lastGeneratedOn ?? rule.startDate ?? today
        let days = max(rule.intervalDays ?? 2, 1)
        var due = anchor
        if let parsedAnchor = LedgerDate.parse(anchor), let parsedToday = LedgerDate.parse(today) {
            var gregorian = Calendar(identifier: .gregorian)
            gregorian.timeZone = LedgerDate.shanghai
            let diffToToday = gregorian.dateComponents([.day], from: parsedAnchor, to: parsedToday).day ?? 0
            if diffToToday >= 0 {
                // 第一个严格晚于今天的扣款日（恰好在今天的当期视为已扣）
                due = LedgerDate.shiftDays(anchor, (diffToToday / days + 1) * days)
            }
            if let parsedDue = LedgerDate.parse(due), let parsedMonthStart = LedgerDate.parse(monthStart),
               parsedDue < parsedMonthStart {
                // 游标还在目标月份之前：整周期跳进当月再逐期走
                let diffToMonth = gregorian.dateComponents([.day], from: parsedDue, to: parsedMonthStart).day ?? 0
                due = LedgerDate.shiftDays(due, (diffToMonth / days + 1) * days)
            }
        }
        while due.hasPrefix(month) {
            if due > today, due >= start, due <= end {
                dues.append(due)
            }
            due = LedgerDate.shiftDays(due, days)
        }
    default:
        // MONTHLY：扣款日 1–28 无月末收敛问题；超出当月天数的极小概率配置不计
        let day = rule.dayOfMonth ?? 1
        if day >= 1, day <= LedgerDate.daysInMonth(month) {
            let due = month + "-" + paddedDay(day)
            if due > today, due >= start, due <= end {
                dues.append(due)
            }
        }
    }
    return dues
}

// MARK: - 页面模型

@MainActor
@Observable
final class SubscriptionsModel {
    private(set) var overview: SubscriptionsOverview?
    private(set) var rules: [Recurring] = []
    private(set) var accounts: [Account] = []
    private(set) var goals: [GoalBrief] = []
    private(set) var isLoading = false
    private(set) var error = ""
    /// 财务日历当前月份（yyyy-MM；允许翻到未来月查看周期扣款 / 账单还款日 / 目标日，
    /// 受 1900-01 … 9999-12 约束）
    var calendarMonth = LedgerDate.currentMonth()
    /// 即将扣款：daysUntil >= 0 的前 8 条（服务端已按倒计时排序）；overview 更新时缓存
    private(set) var upcoming: [SubscriptionItem] = []
    /// 日历快照：rules / accounts / goals / calendarMonth 变化时重建
    private(set) var calendarSnapshot = CalendarMonthSnapshot(
        eventsByDate: [:], dedupedEvents: [], lead: 0, days: 0, today: "")

    @ObservationIgnored private var generation = 0

    init() {
        rebuildSnapshot()
    }

    /// 并发加载：订阅总览（失败 = 整页错误）+ 周期规则 / 账户 / 储蓄目标（失败按空数组）
    @MainActor func load(_ app: AppModel) async {
        generation += 1
        let request = generation
        isLoading = true
        error = ""
        defer {
            if request == generation {
                isLoading = false
            }
        }
        do {
            // 并发发起四个请求。不用 Swift 的并发绑定（async-let）：它的子任务是 @Sendable 非隔离闭包，捕获不了 MainActor 隔离的 app；
            // Task { } 会继承当前的主线程隔离，请求真正挂起在网络 await 上，四个请求仍是并行的。
            let subsTask = Task { try await app.services.entries.subscriptionsOverview() }
            let ruleTask = Task { try await app.services.recurring.list() }
            let accountTask = Task { try await app.services.accounts.list() }
            let goalTask = Task { try await app.services.savings.list() }
            let overviewValue = try await subsTask.value
            let rulesValue = (try? await ruleTask.value) ?? []
            let accountsValue = (try? await accountTask.value) ?? []
            let goalsValue = (try? await goalTask.value) ?? []
            guard request == generation else { return }
            overview = overviewValue
            upcoming = Array(overviewValue.items.filter { $0.daysUntil >= 0 }.prefix(8))
            rules = rulesValue
            accounts = accountsValue
            goals = goalsValue.map { goal in
                GoalBrief(id: goal.id, name: goal.name, targetOn: goal.targetOn)
            }
            rebuildSnapshot()
        } catch {
            guard request == generation else { return }
            if (error as? APIError)?.isCancelled == true { return }
            self.error = APIError.message(error)
        }
    }

    /// 财务日历翻页校验（纯函数）：目标月须是合法年月且落在 1900-01 … 9999-12。
    /// 财务日历用于查看未来周期扣款 / 账单还款日 / 储蓄目标日，允许翻到未来月
    nonisolated static func canShiftCalendar(_ month: String, by offset: Int) -> Bool {
        guard LedgerDate.isValidMonth(month) else { return false }
        let total = LedgerDate.year(of: month) * 12 + (LedgerDate.monthNumber(of: month) - 1) + offset
        let minTotal = MonthPickerMath.lowerYear * 12
        let maxTotal = MonthPickerMath.upperYear * 12 + 11
        return total >= minTotal && total <= maxTotal
    }

    /// 把年月收敛到 1900-01 … 9999-12（纯函数）；按整数年份比较，避免 5 位年份字符串字典序误判
    nonisolated static func clampedCalendarMonth(_ month: String) -> String {
        let parts = month.split(separator: "-")
        guard parts.count == 2,
              let year = Int(parts[0]),
              let number = Int(parts[1]),
              (1...12).contains(number) else {
            return LedgerDate.currentMonth()
        }
        return MonthPickerMath.clamp(year: year, monthNumber: number,
                                     allowFuture: true,
                                     currentMonth: LedgerDate.currentMonth())
    }

    /// 月份切换：允许翻到未来月（查看未来周期的扣款 / 账单 / 目标日），受 1900-01 … 9999-12 约束
    @MainActor func shiftCalendar(_ offset: Int) {
        guard SubscriptionsModel.canShiftCalendar(calendarMonth, by: offset) else { return }
        let next = MonthPickerMath.step(calendarMonth, by: offset,
                                        allowFuture: true,
                                        currentMonth: LedgerDate.currentMonth())
        if next != calendarMonth {
            calendarMonth = next
            rebuildSnapshot()
        }
    }

    /// 年月浮层点选目标月：须是合法年月且落在 1900-01 … 9999-12；变更时重建快照
    @MainActor func selectCalendarMonth(_ next: String) {
        guard LedgerDate.isValidMonth(next),
              next >= MonthPickerMath.lowerBound, next <= MonthPickerMath.upperBoundAll,
              next != calendarMonth else { return }
        calendarMonth = Self.clampedCalendarMonth(next)
        rebuildSnapshot()
    }

    // MARK: - 日历快照

    /// 一次性算好当月事件：生效中周期规则的扣款日 + 未归档信用卡的账单日 / 还款日 + 落在当月的储蓄目标日
    private func rebuildSnapshot() {
        let month = calendarMonth
        let today = LedgerDate.today()
        var events: [FinanceCalendarEvent] = []

        for rule in rules where rule.active {
            for due in recurringDues(in: rule, month: month, today: today) {
                var label = rule.categoryName
                if !rule.noteText.isEmpty {
                    label += " · " + rule.noteText
                }
                events.append(FinanceCalendarEvent(
                    date: due, kind: "recurring", label: label,
                    amountText: Money.format(rule.amount), colorHex: rule.categoryColor))
            }
        }
        let days = LedgerDate.daysInMonth(month)
        for account in accounts where !account.archived && account.type == .credit {
            if let statementDay = account.statementDay, statementDay >= 1 {
                events.append(FinanceCalendarEvent(
                    date: month + "-" + paddedDay(min(statementDay, days)),
                    kind: "statement", label: account.name + " 账单日",
                    amountText: "", colorHex: nil))
            }
            if let dueDay = account.dueDay, dueDay >= 1 {
                events.append(FinanceCalendarEvent(
                    date: month + "-" + paddedDay(min(dueDay, days)),
                    kind: "due", label: account.name + " 还款日",
                    amountText: "", colorHex: nil))
            }
        }
        for goal in goals {
            if let targetOn = goal.targetOn, targetOn.hasPrefix(month) {
                events.append(FinanceCalendarEvent(
                    date: targetOn, kind: "goal",
                    label: "目标「" + goal.name + "」到期",
                    amountText: "", colorHex: nil))
            }
        }
        events.sort { $0.date < $1.date }

        var byDate: [String: [FinanceCalendarEvent]] = [:]
        var seen: Set<String> = []
        var deduped: [FinanceCalendarEvent] = []
        for event in events {
            byDate[event.date, default: []].append(event)
            // 去重键包含金额文本（label 已不含金额），保持「同名事件只列一条」的原语义
            if seen.insert(event.label + " " + event.amountText).inserted {
                deduped.append(event)
            }
        }

        calendarSnapshot = CalendarMonthSnapshot(
            eventsByDate: byDate,
            dedupedEvents: deduped,
            lead: weekdayIndex(month + "-01"),
            days: days,
            today: today)
    }
}

// MARK: - 页面

@MainActor struct SubscriptionsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var model = SubscriptionsModel()

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.spacing) {
                if !model.error.isEmpty {
                    ErrorBanner(message: model.error, actionTitle: "重试", action: {
                        Task { await model.load(app) }
                    })
                }
                if let overview = model.overview {
                    overviewPanel(overview)
                    upcomingPanel
                    FinanceCalendar(model: model)
                } else if model.isLoading {
                    SkeletonListView(rows: 4)
                } else if model.error.isEmpty {
                    AsyncStateView(
                        kind: .empty,
                        title: "还没有固定支出数据",
                        message: "去「周期账单」添加房租/订阅等固定支出后，这里会给出总览与日历。"
                    )
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
        .background(Theme.pageBackground)
        .contentMargins(.bottom, 96, for: .scrollContent)
        .navigationTitle(Route.subscriptions.title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await model.load(app)
        }
    }

    // MARK: - 固定成本总览

    private func overviewPanel(_ overview: SubscriptionsOverview) -> some View {
        PanelCard(title: "固定成本总览", caption: "周期账单实时聚合 · 月化为近似口径") {
            let expenseColumn = VStack(alignment: .leading, spacing: 2) {
                Text("每月固定支出")
                    .font(.caption)
                    .foregroundColor(Theme.textMuted)
                Text("¥" + Money.format(overview.monthlyExpense))
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .foregroundColor(Theme.primaryDark)
                    .privacyRedacted()
                Text("年合计 ¥" + Money.format(overview.yearlyExpense))
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundColor(Theme.textMuted)
                    .privacyRedacted()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            let incomeColumn = VStack(alignment: .leading, spacing: 2) {
                Text("周期收入")
                    .font(.caption)
                    .foregroundColor(Theme.textMuted)
                Text("¥" + Money.format(overview.monthlyIncome))
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .foregroundColor(Theme.textHeading)
                    .privacyRedacted()
                Text("月化等价")
                    .font(.caption2)
                    .foregroundColor(Theme.textMuted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            let rulesColumn = VStack(alignment: .leading, spacing: 2) {
                Text("生效规则")
                    .font(.caption)
                    .foregroundColor(Theme.textMuted)
                Text(String(overview.activeCount))
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .foregroundColor(Theme.textHeading)
                Text("条周期账单")
                    .font(.caption2)
                    .foregroundColor(Theme.textMuted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // 无障碍大字号：三列改纵向堆叠，数字不再被压扁
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 12) {
                    expenseColumn
                    incomeColumn
                    rulesColumn
                }
            } else {
                HStack(alignment: .top, spacing: 12) {
                    expenseColumn
                    incomeColumn
                    rulesColumn
                }
            }
        }
    }

    // MARK: - 即将扣款

    private var upcomingPanel: some View {
        PanelCard(title: "即将扣款",
                  caption: "按倒计时排序 · 共 " + String(model.upcoming.count) + " 条",
                  systemImage: "repeat") {
            if model.upcoming.isEmpty {
                Text("还没有生效的周期账单。去「周期账单」添加房租/订阅等固定支出。")
                    .font(.footnote)
                    .foregroundColor(Theme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(Array(model.upcoming.enumerated()), id: \.element.id) { index, item in
                        if index > 0 {
                            Rectangle()
                                .fill(Theme.borderLight)
                                .frame(height: 1)
                        }
                        upcomingRow(item)
                    }
                }
            }
        }
    }

    private func upcomingRow(_ item: SubscriptionItem) -> some View {
        HStack(alignment: .center, spacing: 12) {
            CategoryIconView(name: item.categoryIcon, color: item.categoryColor, size: 18)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Text(item.categoryName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(Theme.textHeading)
                    if let note = item.note, !note.isEmpty {
                        Text(" · " + note)
                            .font(.caption)
                            .foregroundColor(Theme.textMuted)
                    }
                }
                .lineLimit(1)
                Text((item.nextDue ?? "") + " · " + frequencyLabel(item))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundColor(Theme.textMuted)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text("¥" + Money.format(item.amount))
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundColor(Theme.textHeading)
                    .privacyRedacted()
                Text(countdownLabel(item.daysUntil))
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundColor(item.daysUntil <= 3 ? Theme.danger : Theme.textMuted)
            }
        }
    }

    // MARK: - 频率 / 倒计时文案

    /// 每月 / 每周 / 每年 / 每 N 天
    private func frequencyLabel(_ item: SubscriptionItem) -> String {
        if item.frequency == APIConstants.frequencyWeekly { return "每周" }
        if item.frequency == APIConstants.frequencyYearly { return "每年" }
        if item.frequency == APIConstants.frequencyInterval {
            return "每 " + (item.intervalDays.map(String.init) ?? "?") + " 天"
        }
        return "每月"
    }

    private func countdownLabel(_ days: Int) -> String {
        if days == 0 { return "今天" }
        if days == 1 { return "明天" }
        return String(days) + " 天后"
    }
}

// MARK: - 财务日历（文件内私有视图）

@MainActor
private struct FinanceCalendar: View {
    let model: SubscriptionsModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var showMonthPopover = false

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 4), count: 7)
    }

    var body: some View {
        // 无障碍大字号：标题行放不下切换器，改为独立一行放到卡片内容最上方
        if dynamicTypeSize.isAccessibilitySize {
            calendarCard(action: nil)
        } else {
            calendarCard(action: switcher)
        }
    }

    private func calendarCard(action: (any View)?) -> some View {
        PanelCard(title: "财务日历", caption: "扣款 · 账单/还款 · 目标日",
                  systemImage: "calendar", action: action) {
            VStack(alignment: .leading, spacing: 8) {
                if dynamicTypeSize.isAccessibilitySize {
                    switcher
                }
                weekHeader
                grid
                legend
                eventList
            }
        }
    }

    // MARK: - 月份切换

    private var prevDisabled: Bool {
        model.calendarMonth <= MonthPickerMath.lowerBound
    }

    private var nextDisabled: Bool {
        model.calendarMonth >= MonthPickerMath.upperBoundAll
    }

    /// ‹ [yyyy-MM ▾] ›：点中间胶囊弹出年月浮层（快速选年 / 选月 / 一键回到本月）。
    /// 箭头收紧为 28×36，不再用两个 44×44 挤爆 PanelCard 标题栏；
    /// 禁用态显式用 Theme.textFaint（.buttonStyle(.plain) 不会自动弱化）
    private var switcher: some View {
        HStack(alignment: .center, spacing: 2) {
            Button {
                model.shiftCalendar(-1)
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(prevDisabled ? Theme.textFaint : Theme.textSecondary)
                    .frame(width: 28, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(prevDisabled)
            .accessibilityLabel("上个月")

            Button {
                showMonthPopover = true
            } label: {
                HStack(spacing: 2) {
                    Text(model.calendarMonth)
                        .font(.footnote.weight(.semibold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(Theme.textHeading)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                }
                .padding(.horizontal, 4)
                .frame(minHeight: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .layoutPriority(1)
            .accessibilityLabel("选择年月")
            .accessibilityValue(model.calendarMonth)
            .popover(isPresented: $showMonthPopover, arrowEdge: .top) {
                MonthPickerPopover(selectedMonth: model.calendarMonth, allowFuture: true) { picked in
                    showMonthPopover = false
                    model.selectCalendarMonth(picked)
                }
                .presentationCompactAdaptation(.popover)
            }

            Button {
                model.shiftCalendar(1)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(nextDisabled ? Theme.textFaint : Theme.textSecondary)
                    .frame(width: 28, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(nextDisabled)
            .accessibilityLabel("下个月")
        }
        .layoutPriority(1)
    }

    // MARK: - 网格

    private var weekHeader: some View {
        LazyVGrid(columns: columns, spacing: 4) {
            ForEach(["一", "二", "三", "四", "五", "六", "日"], id: \.self) { name in
                Text(name)
                    .font(.caption2)
                    .foregroundColor(Theme.textSecondary)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private var grid: some View {
        let snapshot = model.calendarSnapshot
        return LazyVGrid(columns: columns, spacing: 4) {
            ForEach(0..<(snapshot.lead + snapshot.days), id: \.self) { index in
                cell(index, month: model.calendarMonth, lead: snapshot.lead,
                     byDate: snapshot.eventsByDate, today: snapshot.today)
            }
        }
    }

    @ViewBuilder
    private func cell(_ index: Int, month: String, lead: Int,
                      byDate: [String: [FinanceCalendarEvent]], today: String) -> some View {
        if index < lead {
            Text("")
                .font(.caption2)
                .frame(maxWidth: .infinity, minHeight: 44)
        } else {
            let day = index - lead + 1
            let date = month + "-" + paddedDay(day)
            let dayEvents = byDate[date] ?? []
            // 数字与圆点居中：不再挤在左上角；今日加粗 + 主色高亮
            VStack(alignment: .center, spacing: 4) {
                Text(String(day))
                    .font(.caption2.weight(date == today ? .bold : .regular))
                    .monospacedDigit()
                    .foregroundColor(date == today ? Theme.primary : Theme.textHeading)
                HStack(alignment: .center, spacing: 2.5) {
                    ForEach(Array(dayEvents.prefix(3).enumerated()), id: \.offset) { _, event in
                        Circle()
                            .fill(dotColor(event))
                            .frame(width: 5, height: 5)
                    }
                }
            }
            .padding(4)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .center)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(date == today ? Theme.primary.opacity(0.1) : Theme.insetBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(date == today ? Theme.primary : Color.clear, lineWidth: 1.5)
            )
        }
    }

    /// 周期扣款 = 分类色（缺省主色）；目标日 = 收入色；账单日 / 还款日 = 危险色
    private func dotColor(_ event: FinanceCalendarEvent) -> Color {
        switch event.kind {
        case "recurring": return Theme.categoryColor(event.colorHex)
        case "goal": return Theme.income
        default: return Theme.danger
        }
    }

    // MARK: - 图例与本月事件

    private var legend: some View {
        HStack(alignment: .center, spacing: 12) {
            legendItem(color: Theme.primary, label: "周期扣款")
            legendItem(color: Theme.danger, label: "信用卡")
            legendItem(color: Theme.income, label: "储蓄目标")
            Spacer(minLength: 0)
        }
        .padding(.top, 4)
    }

    private func legendItem(color: Color, label: String) -> some View {
        HStack(alignment: .center, spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text(label)
                .font(.caption2)
                .foregroundColor(Theme.textMuted)
        }
    }

    private var eventList: some View {
        let events = model.calendarSnapshot.dedupedEvents
        return Group {
            if !events.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Divider()
                    ForEach(events, id: \.self) { event in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Circle()
                                .fill(dotColor(event))
                                .frame(width: 7, height: 7)
                            Text(dayLabel(event.date))
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundColor(Theme.textMuted)
                                .frame(width: 36, alignment: .leading)
                            Text(event.label)
                                .font(.caption)
                                .foregroundColor(Theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            // 金额独立渲染：隐私遮罩只作用于数字，事件名保持可读
                            if !event.amountText.isEmpty {
                                Text("¥" + event.amountText)
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundColor(Theme.textSecondary)
                                    .privacyRedacted()
                            }
                        }
                    }
                }
            }
        }
    }

    /// "2026-12-05" → "5 日"
    private func dayLabel(_ date: String) -> String {
        let day = Int(date.suffix(2)) ?? 0
        return String(day) + " 日"
    }
}
