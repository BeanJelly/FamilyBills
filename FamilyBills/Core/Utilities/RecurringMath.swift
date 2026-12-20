import Foundation

/// 周期账单状态。未开始（下一期扣款日早于起始日，次年房租）/ 生效中 / 已完结（下一期扣款日超过截止日，如房贷到期）/ 已停用（手动停用）
enum RecurringStatus: String, Hashable, Sendable {
    case pending, active, completed, stopped

    var label: String {
        switch self {
        case .pending: return "未开始"
        case .active: return "生效中"
        case .completed: return "已完结"
        case .stopped: return "已停用"
        }
    }
}

struct RecurringProgress: Hashable, Sendable {
    let totalPeriods: Int
    let paidPeriods: Int
    let remainingPeriods: Int
    let paidAmount: Decimal
    let remainingAmount: Decimal
    /// 0–100 整数
    let pct: Int
}

struct RecurringPlanEntry: Hashable, Sendable, Identifiable {
    let due: String
    let index: Int
    var id: Int { index }
}

struct RecurringPlan: Hashable, Sendable {
    let total: Int
    let paid: Int
    let upcoming: [RecurringPlanEntry]
    let truncated: Bool
}

/// 周期账单日历计算（逐函数移植 lib/recurring.ts，与后端 RecurringGenerator 同口径）。
/// 全部日期是 "yyyy-MM-dd" 字符串，按 Asia/Shanghai 年月日比较与运算。
enum RecurringMath {
    private static let weekdayNames = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]

    // MARK: - 下期扣款日

    /// 严格晚于今天的下一期扣款日（月频扣款日 1–28 无月末收敛问题；INTERVAL 锚点恰为今天时返回今天，同 Web）
    static func nextDue(_ item: Recurring, today: String = LedgerDate.today()) -> String {
        let todayYear = year(ofDate: today)
        switch item.frequency {
        case APIConstants.frequencyWeekly:
            let isoToday = isoWeekday(of: today)
            let wanted = item.dayOfWeek ?? 1
            let gap = ((wanted - isoToday + 6) % 7) + 1
            return LedgerDate.shiftDays(today, gap)
        case APIConstants.frequencyYearly:
            let month = item.monthOfYear ?? 1
            let day = item.dayOfMonth ?? 1
            let thisYear = makeDate(year: todayYear, month: month, day: day)
            if thisYear > today { return thisYear }
            return makeDate(year: todayYear + 1, month: month, day: day)
        case APIConstants.frequencyInterval:
            // 锚点 = 上次生成/跳过的扣款日；无锚点 = 起始日（缺省今天）
            let anchor = item.lastGeneratedOn ?? item.startDate ?? today
            if anchor > today { return anchor }
            // intervalDays 配成 0 / 负数时按 1 天兜底，避免除零与原地踏步
            let days = max(item.intervalDays ?? 2, 1)
            guard let diff = daysBetween(anchor, today) else { return LedgerDate.shiftDays(anchor, days) }
            // 今天这一期已经生成过（lastGeneratedOn == today）：下一期从 anchor + days 起，
            // 不再返回今天重复扣款（与 recurringDues 的「严格晚于今天」口径一致）
            if diff == 0, item.lastGeneratedOn != nil {
                return LedgerDate.shiftDays(anchor, days)
            }
            let gap = ((diff + days - 1) / days) * days
            return LedgerDate.shiftDays(anchor, gap)
        default:
            // MONTHLY：本月扣款日，已过则下月
            let day = item.dayOfMonth ?? 1
            let month = monthNumber(ofDate: today)
            let thisMonth = makeDate(year: todayYear, month: month, day: day)
            if thisMonth > today { return thisMonth }
            return makeDate(year: todayYear, month: month + 1, day: day)
        }
    }

    // MARK: - 状态

    static func status(_ item: Recurring, today: String = LedgerDate.today()) -> RecurringStatus {
        if !item.active { return .stopped }
        // 未来才开始（次年房租等）：起始日没到就显示「未开始」，不算「生效中」
        if let start = item.startDate, start > today { return .pending }
        let next = nextDue(item, today: today)
        if let start = item.startDate, start > next { return .pending }
        if let end = item.endDate, end < next { return .completed }
        return .active
    }

    // MARK: - 还款进度

    /// 起始 + 截止齐全才可算（缺起始不知从哪期起算）。
    /// 口径与后端 RecurringGenerator 一致：起始日 ≤ 本期扣款日 ≤ 截止日 才计入一期；扣款日 ≤ 今天的期数视为已还。
    static func progress(_ item: Recurring, today: String = LedgerDate.today()) -> RecurringProgress? {
        guard let range = periodRange(item, today: today) else { return nil }
        if range.totalPeriods == 0 {
            return RecurringProgress(totalPeriods: 0, paidPeriods: 0, remainingPeriods: 0,
                                     paidAmount: 0, remainingAmount: 0, pct: 0)
        }
        let remainingPeriods = range.totalPeriods - range.paidPeriods
        let paidAmount = (item.amount * Decimal(range.paidPeriods)).rounded(toPlaces: 2)
        let remainingAmount = (item.amount * Decimal(remainingPeriods)).rounded(toPlaces: 2)
        let pct = Int((Double(range.paidPeriods) / Double(range.totalPeriods) * 100).rounded())
        return RecurringProgress(totalPeriods: range.totalPeriods, paidPeriods: range.paidPeriods,
                                 remainingPeriods: remainingPeriods, paidAmount: paidAmount,
                                 remainingAmount: remainingAmount, pct: pct)
    }

    // MARK: - 展示

    /// 剩余期数的时长描述：月频直接按月折年，周频按每周 7 天折月
    static func remainingDuration(_ item: Recurring, remainingPeriods: Int) -> String {
        if item.frequency == APIConstants.frequencyYearly {
            return remainingPeriods == 1 ? "约 1 年" : "约 \(String(remainingPeriods)) 年"
        }
        if item.frequency == APIConstants.frequencyInterval {
            return "约 \(String(remainingPeriods * max(item.intervalDays ?? 2, 1))) 天"
        }
        let months = item.frequency == APIConstants.frequencyWeekly
            ? Int((Double(remainingPeriods) * 7 / 30.4).rounded())
            : remainingPeriods
        let years = months / 12
        let rest = months % 12
        if years != 0 && rest != 0 { return "约 \(String(years)) 年 \(String(rest)) 个月" }
        if years != 0 { return "约 \(String(years)) 年" }
        return "约 \(String(months)) 个月"
    }

    /// 还款计划：剩余期次明细（第 paid+1 期起按扣款日升序；超过 200 期截断展示）
    static func plan(_ item: Recurring, today: String = LedgerDate.today()) -> RecurringPlan? {
        guard let range = periodRange(item, today: today), range.totalPeriods > 0 else { return nil }
        var upcoming: [RecurringPlanEntry] = []
        var cursor = shiftPeriod(range.first, item: item, periods: range.paidPeriods)
        var index = range.paidPeriods + 1
        while index <= range.totalPeriods && upcoming.count < 200 {
            upcoming.append(RecurringPlanEntry(due: cursor, index: index))
            cursor = shiftPeriod(cursor, item: item, periods: 1)
            index += 1
        }
        let truncated = range.totalPeriods - range.paidPeriods > upcoming.count
        return RecurringPlan(total: range.totalPeriods, paid: range.paidPeriods,
                             upcoming: upcoming, truncated: truncated)
    }

    /// 距下次扣款日还有几天（1 = 明天）。仅生效中规则的下一期会真正生成。
    static func daysUntilNextDue(_ item: Recurring, today: String = LedgerDate.today()) -> Int {
        let next = nextDue(item, today: today)
        return daysBetween(today, next) ?? 0
    }

    /// 倒计时文案：0 →「今天」，1 →「明天」，其余「N 天后」（周期账单列表与订阅日历共用）
    static func countdownLabel(_ days: Int) -> String {
        if days <= 0 { return "今天" }
        if days == 1 { return "明天" }
        return String(days) + " 天后"
    }

    /// "每月 5 日" / "每周一" / "每年 3 月 5 日" / "每 3 天"
    static func frequencyLabel(_ item: Recurring) -> String {
        switch item.frequency {
        case APIConstants.frequencyWeekly:
            let iso = (item.dayOfWeek ?? 1) - 1
            let name = weekdayNames.indices.contains(iso) ? weekdayNames[iso] : weekdayNames[0]
            return "每周" + name
        case APIConstants.frequencyYearly:
            return "每年 \(String(item.monthOfYear ?? 1)) 月 \(String(item.dayOfMonth ?? 1)) 日"
        case APIConstants.frequencyInterval:
            return "每 \(String(item.intervalDays ?? 2)) 天"
        default:
            return "每月 \(String(item.dayOfMonth ?? 1)) 日"
        }
    }

    /// 规则在指定月份（"yyyy-MM"）内所有严格晚于 today 且落在 [startDate, endDate] 内的扣款日列表（升序）。
    /// 供财务日历（SubscriptionsView）等场景复用，全部复用 LedgerDate.shanghaiCalendar。
    static func recurringDues(for rule: Recurring, in month: String,
                              today: String = LedgerDate.today()) -> [String] {
        guard LedgerDate.isValidMonth(month) else { return [] }
        let start = rule.startDate ?? "0000-01-01"
        let end = rule.endDate ?? "9999-12-31"
        let monthStart = month + "-01"
        let daysInMonth = LedgerDate.daysInMonth(month)
        let monthEnd = makeDate(year: LedgerDate.year(of: month),
                                month: LedgerDate.monthNumber(of: month),
                                day: daysInMonth)
        guard start <= monthEnd, end >= monthStart else { return [] }

        var dues: [String] = []
        switch rule.frequency {
        case APIConstants.frequencyWeekly:
            let wanted = rule.dayOfWeek ?? 1
            let firstWeekday = isoWeekday(of: monthStart)
            let offset = (wanted - firstWeekday + 7) % 7
            var day = 1 + offset
            while day <= daysInMonth {
                let due = makeDate(year: LedgerDate.year(of: month),
                                   month: LedgerDate.monthNumber(of: month),
                                   day: day)
                if due > today, due >= start, due <= end {
                    dues.append(due)
                }
                day += 7
            }
        case APIConstants.frequencyYearly:
            let ruleMonth = rule.monthOfYear ?? 1
            let ruleDay = rule.dayOfMonth ?? 1
            if ruleMonth == LedgerDate.monthNumber(of: month), ruleDay >= 1, ruleDay <= daysInMonth {
                let due = makeDate(year: LedgerDate.year(of: month), month: ruleMonth, day: ruleDay)
                if due > today, due >= start, due <= end {
                    dues.append(due)
                }
            }
        case APIConstants.frequencyInterval:
            // 与 nextDue 同锚点：lastGeneratedOn ?? startDate ?? today；
            // 先把游标快进到严格晚于今天，再向上取整整周期跳到 >= monthStart（不会跳过恰好落在 1 号的扣款日）
            let anchor = rule.lastGeneratedOn ?? rule.startDate ?? today
            let days = max(rule.intervalDays ?? 2, 1)
            var due = anchor
            if let diffToToday = daysBetween(anchor, today), diffToToday >= 0 {
                due = LedgerDate.shiftDays(anchor, (diffToToday / days + 1) * days)
            }
            if due < monthStart, let diffToMonth = daysBetween(due, monthStart), diffToMonth > 0 {
                let steps = (diffToMonth + days - 1) / days
                due = LedgerDate.shiftDays(due, steps * days)
            }
            while due.hasPrefix(month) {
                if due > today, due >= start, due <= end, LedgerDate.isValidDate(due) {
                    dues.append(due)
                }
                // 锚点畸形（解析失败 shiftDays 原样返回）时游标不再前进：必须兜底跳出，否则死循环
                let next = LedgerDate.shiftDays(due, days)
                guard next > due else { break }
                due = next
            }
        default:
            let day = rule.dayOfMonth ?? 1
            if day >= 1, day <= daysInMonth {
                let due = makeDate(year: LedgerDate.year(of: month),
                                   month: LedgerDate.monthNumber(of: month),
                                   day: day)
                if due > today, due >= start, due <= end {
                    dues.append(due)
                }
            }
        }
        return dues
    }

    // MARK: - 周期区间（lib/recurring.ts periodRange）

    private struct PeriodRange {
        let first: String
        let last: String
        let totalPeriods: Int
        let paidPeriods: Int
    }

    private static func periodRange(_ item: Recurring, today: String) -> PeriodRange? {
        guard let start = item.startDate, let end = item.endDate else { return nil }
        // INTERVAL 周期锚定于 startDate，不能对 end/today 用四舍五入，必须按整周期向下取整对齐
        if item.frequency == APIConstants.frequencyInterval {
            guard start <= end else {
                return PeriodRange(first: start, last: end, totalPeriods: 0, paidPeriods: 0)
            }
            let step = max(item.intervalDays ?? 2, 1)
            guard let totalDays = daysBetween(start, end), totalDays >= 0 else {
                return PeriodRange(first: start, last: start, totalPeriods: 0, paidPeriods: 0)
            }
            let lastSteps = totalDays / step
            let last = LedgerDate.shiftDays(start, lastSteps * step)
            let totalPeriods = lastSteps + 1
            let paidPeriods: Int
            if today < start {
                paidPeriods = 0
            } else if today >= last {
                paidPeriods = totalPeriods
            } else if let elapsedDays = daysBetween(start, today), elapsedDays >= 0 {
                paidPeriods = min(elapsedDays / step + 1, totalPeriods)
            } else {
                paidPeriods = 0
            }
            return PeriodRange(first: start, last: last, totalPeriods: totalPeriods, paidPeriods: paidPeriods)
        }
        // 首期：起始日所在周期的扣款日，早于起始日则顺延一周期；末期：截止日所在周期的扣款日，晚于截止日则提前一周期
        var first = dueOfPeriod(start, item: item)
        if first < start { first = shiftPeriod(first, item: item, periods: 1) }
        var last = dueOfPeriod(end, item: item)
        if last > end { last = shiftPeriod(last, item: item, periods: -1) }
        if first > last {
            return PeriodRange(first: first, last: last, totalPeriods: 0, paidPeriods: 0)
        }
        let totalPeriods = periodsBetween(first, last, item: item) + 1
        // 最近一个已过去的扣款日（所在周期扣款日在今天及以前 = 本期已过，否则上一期）
        var latest = dueOfPeriod(today, item: item)
        if latest > today { latest = shiftPeriod(latest, item: item, periods: -1) }
        if latest > last { latest = last }
        let paidPeriods = latest >= first ? periodsBetween(first, latest, item: item) + 1 : 0
        return PeriodRange(first: first, last: last, totalPeriods: totalPeriods, paidPeriods: paidPeriods)
    }

    /// 该日期所在周期的扣款日（周频 = 本周一 + 星期几 - 1；月频 = 当月扣款日，1–28 无月末问题）
    private static func dueOfPeriod(_ date: String, item: Recurring) -> String {
        switch item.frequency {
        case APIConstants.frequencyWeekly:
            let iso = isoWeekday(of: date)
            let wanted = item.dayOfWeek ?? 1
            return LedgerDate.shiftDays(date, -(iso - 1) + (wanted - 1))
        case APIConstants.frequencyYearly:
            return makeDate(year: year(ofDate: date), month: item.monthOfYear ?? 1, day: item.dayOfMonth ?? 1)
        case APIConstants.frequencyInterval:
            return date
        default:
            return makeDate(year: year(ofDate: date), month: monthNumber(ofDate: date), day: item.dayOfMonth ?? 1)
        }
    }

    private static func shiftPeriod(_ date: String, item: Recurring, periods: Int) -> String {
        switch item.frequency {
        case APIConstants.frequencyWeekly:
            return LedgerDate.shiftDays(date, periods * 7)
        case APIConstants.frequencyYearly:
            return makeDate(year: year(ofDate: date) + periods, month: item.monthOfYear ?? 1, day: item.dayOfMonth ?? 1)
        case APIConstants.frequencyInterval:
            // intervalDays 畸形（0 / 负数）按 1 天兜底：periodRange 里已同步钳制，这里防止计划表游标原地踏步
            return LedgerDate.shiftDays(date, periods * max(item.intervalDays ?? 2, 1))
        default:
            return makeDate(year: year(ofDate: date), month: monthNumber(ofDate: date) + periods, day: item.dayOfMonth ?? 1)
        }
    }

    private static func periodsBetween(_ from: String, _ to: String, item: Recurring) -> Int {
        switch item.frequency {
        case APIConstants.frequencyWeekly:
            guard let days = daysBetween(from, to), days >= 0 else { return 0 }
            return days / 7
        case APIConstants.frequencyYearly:
            return year(ofDate: to) - year(ofDate: from)
        case APIConstants.frequencyInterval:
            guard let days = daysBetween(from, to), days >= 0 else { return 0 }
            return days / max(item.intervalDays ?? 2, 1)
        default:
            return (year(ofDate: to) * 12 + monthNumber(ofDate: to))
                - (year(ofDate: from) * 12 + monthNumber(ofDate: from))
        }
    }

    // MARK: - 日期小工具（yyyy-MM-dd 字符串）

    /// ISO 星期（周一 = 1 … 周日 = 7）；复用 LedgerDate.shanghaiCalendar，不再每次新建 Calendar
    private static func isoWeekday(of date: String) -> Int {
        guard let parsed = LedgerDate.parse(date) else { return 1 }
        let weekday = LedgerDate.shanghaiCalendar.component(.weekday, from: parsed)
        return (weekday + 5) % 7 + 1
    }

    /// "yyyy-MM-dd" → 年
    private static func year(ofDate date: String) -> Int {
        guard date.count >= 4, let value = Int(date.prefix(4)) else { return 0 }
        return value
    }

    /// "yyyy-MM-dd" → 月
    private static func monthNumber(ofDate date: String) -> Int {
        guard date.count >= 7, let value = Int(date[date.index(date.startIndex, offsetBy: 5)..<date.index(date.startIndex, offsetBy: 7)]) else { return 0 }
        return value
    }

    /// 构造日期字符串；越界的日月（2 月 30 日）按日历顺延，与 JS `new Date(y, m, d)` 行为一致
    private static func makeDate(year: Int, month: Int, day: Int) -> String {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = 12
        if let date = LedgerDate.shanghaiCalendar.date(from: components) {
            return LedgerDate.string(from: date)
        }
        let monthText = month >= 10 ? String(month) : "0" + String(max(month, 0))
        let dayText = day >= 10 ? String(day) : "0" + String(max(day, 0))
        return String(max(year, 0)) + "-" + monthText + "-" + dayText
    }

    /// 两个 "yyyy-MM-dd" 之间的整天数（都按 Asia/Shanghai 零点，无 DST 抖动）
    private static func daysBetween(_ from: String, _ to: String) -> Int? {
        guard let start = LedgerDate.parse(from), let end = LedgerDate.parse(to) else { return nil }
        return LedgerDate.shanghaiCalendar.dateComponents([.day], from: start, to: end).day
    }
}
