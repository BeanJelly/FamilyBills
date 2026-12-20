import Foundation
import UserNotifications

// 本地通知类型、常量与纯文案构造器（不碰 UNUserNotificationCenter，便于单测）。

// MARK: - 标识符常量

/// 通知 Category（长按操作按钮在 NotificationScheduler.registerCategories 注册）
enum NotificationCategoryID {
    static let dailyLedger = "fb.cat.dailyLedger"
    static let dailyWeight = "fb.cat.dailyWeight"
    static let billDue = "fb.cat.billDue"
    static let budget = "fb.cat.budget"
    static let chat = "fb.cat.chat"
}

/// 通知操作按钮标识
enum NotificationActionID {
    static let addEntry = "fb.act.addEntry"
    static let billAddEntry = "fb.act.billAddEntry"
    static let recordWeight = "fb.act.recordWeight"
    static let viewDetail = "fb.act.viewDetail"
    static let viewBudget = "fb.act.viewBudget"
    static let openChat = "fb.act.openChat"
}

/// 通知分组线程（同一线程在锁屏 / 摘要里归堆）
enum NotificationThreadID {
    static let daily = "familybills.daily"
    static let bills = "familybills.bills"
    static let budget = "familybills.budget"
    static let chat = "familybills.chat"
}

/// 通知请求标识 / userInfo 键（统一 fb. 前缀，按前缀精准清理，不留僵尸通知）
enum NotificationKeys {
    static let dailyLedger = "fb.daily.ledger"
    static let dailyWeight = "fb.daily.weight"
    /// 周期账单 / 信用卡 / 待收回 的公共前缀
    static let billPrefix = "fb.bill."
    static let billRecurringPrefix = "fb.bill.recurring."
    static let billCreditPrefix = "fb.bill.credit."
    static let billReceivablePrefix = "fb.bill.receivable."
    /// 顺延触发的同日去重键前缀：fb.bill.deferred.<today>.<identifier>
    static let billDeferredPrefix = "fb.bill.deferred."
    static let budgetPrefix = "fb.budget."
    /// 预算预警的 UserDefaults 去重键前缀：fb.budget.sent.<familyId>.<yyyy-MM>.<档位>
    static let budgetSentPrefix = "fb.budget.sent."
    static let chat = "fb.chat"
    static let test = "fb.test"
    /// userInfo 里带的跳转路由（NotificationDestination.rawValue）
    static let routeUserInfoKey = "route"
}

/// 排期数量治理：到期提醒只取未来 30 天内最近的最多 24 条（iOS 挂起上限 64 条）
enum NotificationLimits {
    static let maxBillReminders = 24
    static let billHorizonDays = 30
}

// MARK: - 点击目标

/// 通知点击 / 操作按钮解析出的跳转目标（AppModel.performNotification 执行）
enum NotificationDestination: String, Hashable, Sendable, CaseIterable {
    case addEntry
    case recordWeight
    case openChat
    case openRecurring
    case openAccounts
    case openReceivables
    case openBudget
    case openSubscriptions

    /// 把「点了通知正文 / 点了某个操作按钮」解析成跳转目标。
    static func resolve(actionIdentifier: String, routeRaw: String?,
                        categoryIdentifier: String) -> NotificationDestination? {
        switch actionIdentifier {
        case NotificationActionID.addEntry, NotificationActionID.billAddEntry:
            return .addEntry
        case NotificationActionID.recordWeight:
            return .recordWeight
        case NotificationActionID.viewBudget:
            return .openBudget
        case NotificationActionID.openChat:
            return .openChat
        case NotificationActionID.viewDetail:
            return billRoute(routeRaw: routeRaw, fallback: .openRecurring)
        case UNNotificationDefaultActionIdentifier:
            switch categoryIdentifier {
            case NotificationCategoryID.dailyLedger:
                return .addEntry
            case NotificationCategoryID.dailyWeight:
                return .recordWeight
            case NotificationCategoryID.billDue:
                return billRoute(routeRaw: routeRaw, fallback: .openRecurring)
            case NotificationCategoryID.budget:
                return .openBudget
            case NotificationCategoryID.chat:
                return .openChat
            default:
                return nil
            }
        default:
            return nil
        }
    }

    /// 「查看详情」按钮与到期正文只认三种账单路由，其它一律回退
    private static func billRoute(routeRaw: String?, fallback: NotificationDestination?) -> NotificationDestination? {
        guard let routeRaw else { return fallback }
        switch routeRaw {
        case NotificationDestination.openRecurring.rawValue:
            return .openRecurring
        case NotificationDestination.openAccounts.rawValue:
            return .openAccounts
        case NotificationDestination.openReceivables.rawValue:
            return .openReceivables
        case NotificationDestination.openSubscriptions.rawValue:
            return .openSubscriptions
        default:
            return fallback
        }
    }
}

// MARK: - 纯文案与排期纯函数

/// 通知标题 + 正文（纯值，便于单测）
struct NotificationText: Hashable, Sendable {
    let title: String
    let body: String
}

/// 预算预警档位：可用预算（预算 + 结转）已用 80%–99% / 满 100%
enum BudgetAlertLevel: String, Hashable, Sendable {
    case warn80
    case over100
}

/// 一条「到期前 1 天 09:00」的财务提醒候选（纯值；实际排期在 NotificationScheduler）
struct BillReminderCandidate: Hashable, Sendable, Identifiable {
    let identifier: String
    /// 到期日 "yyyy-MM-dd"
    let dueDate: String
    let title: String
    let body: String
    let destination: NotificationDestination
    let thread: String

    var id: String { identifier }
}

/// 到期提醒触发时间计算结果（纯值，便于单测）
struct BillTriggerSchedule: Hashable, Sendable {
    let components: DateComponents
    /// true 表示原定「到期前一天 09:00」已过，顺延到 2 分钟后（需按天去重防止反复轰炸）
    let isDeferred: Bool
}

/// 通知文案与排期纯函数构造器：privacyOn = true 时隐藏金额与聊天正文预览
enum NotificationPayloadBuilder {
    // MARK: 日常习惯

    static func buildDailyLedgerContent(privacyOn: Bool) -> NotificationText {
        if privacyOn {
            return NotificationText(title: "该记账啦", body: "今天有一笔花销还没记，打开 App 补一笔。")
        }
        return NotificationText(title: "该记账啦", body: "花掉的钱及时记下来，今晚的账今晚清。")
    }

    static func buildDailyWeightContent(privacyOn: Bool) -> NotificationText {
        if privacyOn {
            return NotificationText(title: "该称重啦", body: "上秤记录今天的体重，趋势才看得出来。")
        }
        return NotificationText(title: "该称重啦", body: "每天同一时刻上秤，体重曲线更准确。")
    }

    // MARK: 到期账单候选

    /// 到期日文案：今天到期 / 明天到期（候选已保证 due >= today；到期当天原定触发点已过时会顺延补发，文案不该还写「明天」）
    static func dueDayText(due: String, today: String) -> String {
        due == today ? "今天" : "明天"
    }

    static func buildRecurringDueCandidate(rule: Recurring, today: String, privacyOn: Bool) -> BillReminderCandidate? {
        guard rule.active, RecurringMath.status(rule, today: today) == .active else { return nil }
        let due = RecurringMath.nextDue(rule, today: today)
        guard LedgerDate.isValidDate(due), due >= today else { return nil }
        let dueText = dueDayText(due: due, today: today)
        let body = privacyOn
            ? "「" + rule.categoryName + "」有一笔周期账单" + dueText + "到期，记得确认。"
            : "「" + rule.categoryName + "」" + dueText + "到期 " + Money.format(rule.amount) + "，记得确认扣款。"
        return BillReminderCandidate(
            identifier: NotificationKeys.billRecurringPrefix + String(rule.id),
            dueDate: due,
            title: "周期账单" + dueText + "到期",
            body: body,
            destination: .openRecurring,
            thread: NotificationThreadID.bills)
    }

    static func buildCreditBillDueCandidate(bill: CreditBill, today: String, privacyOn: Bool) -> BillReminderCandidate? {
        guard bill.outstanding > 0 else { return nil }
        let due = bill.dueDate
        guard LedgerDate.isValidDate(due), due >= today else { return nil }
        let dueText = dueDayText(due: due, today: today)
        let body = privacyOn
            ? "「" + bill.name + "」的还款" + dueText + "到期，记得还款。"
            : "「" + bill.name + "」" + dueText + "到期，待还 " + Money.format(bill.outstanding) + "，记得还款。"
        return BillReminderCandidate(
            identifier: NotificationKeys.billCreditPrefix + String(bill.accountId),
            dueDate: due,
            title: "信用卡还款" + dueText + "到期",
            body: body,
            destination: .openAccounts,
            thread: NotificationThreadID.bills)
    }

    static func buildReceivableDueCandidate(item: ReceivableListItem, today: String, privacyOn: Bool) -> BillReminderCandidate? {
        guard item.active, item.outstandingAmount > 0 else { return nil }
        guard let expected = item.expectedOn, LedgerDate.isValidDate(expected), expected >= today else { return nil }
        let dueText = dueDayText(due: expected, today: today)
        let body = privacyOn
            ? "「" + item.counterparty + "」的待收回" + dueText + "到期，记得跟进。"
            : "「" + item.counterparty + "」" + dueText + "到期，待收 " + Money.format(item.outstandingAmount) + "，记得跟进。"
        return BillReminderCandidate(
            identifier: NotificationKeys.billReceivablePrefix + String(item.id),
            dueDate: expected,
            title: "待收回" + dueText + "到期",
            body: body,
            destination: .openReceivables,
            thread: NotificationThreadID.bills)
    }

    /// 过滤 + 排序 + 截断：跳过过期与 30 天外的，按到期日升序，最多取 limit 条
    static func selectUpcomingBillReminders(candidates: [BillReminderCandidate],
                                            limit: Int = NotificationLimits.maxBillReminders,
                                            today: String = LedgerDate.today()) -> [BillReminderCandidate] {
        let horizon = LedgerDate.shiftDays(today, NotificationLimits.billHorizonDays)
        let valid = candidates.filter { $0.dueDate >= today && $0.dueDate <= horizon }
        let sorted = valid.sorted { lhs, rhs in
            if lhs.dueDate != rhs.dueDate { return lhs.dueDate < rhs.dueDate }
            return lhs.identifier < rhs.identifier
        }
        return limit > 0 ? Array(sorted.prefix(limit)) : []
    }

    /// 到期提醒触发时刻（统一按 Asia/Shanghai 时区计算）：
    /// 到期日前 1 天 09:00；若已过则顺延到 now + 120s 并标记 isDeferred = true
    static func billTriggerSchedule(dueDate: String, now: Date = Date()) -> BillTriggerSchedule? {
        guard LedgerDate.isValidDate(dueDate) else { return nil }
        let triggerDay = LedgerDate.shiftDays(dueDate, -1)
        guard let year = Int(triggerDay.prefix(4)),
              let month = Int(triggerDay.dropFirst(5).prefix(2)),
              let day = Int(triggerDay.suffix(2)) else { return nil }
        let calendar = LedgerDate.shanghaiCalendar
        var components = DateComponents()
        components.timeZone = LedgerDate.shanghai
        components.year = year
        components.month = month
        components.day = day
        components.hour = 9
        components.minute = 0
        if let fire = calendar.date(from: components), fire <= now {
            var deferred = calendar.dateComponents(
                [.year, .month, .day, .hour, .minute, .second],
                from: now.addingTimeInterval(120))
            deferred.timeZone = LedgerDate.shanghai
            return BillTriggerSchedule(components: deferred, isDeferred: true)
        }
        return BillTriggerSchedule(components: components, isDeferred: false)
    }

    /// 顺延触发的同日去重键：同一天同一到期账单只顺延补发一次，避免切前后台或隐私模式反复 +120s 轰炸
    static func billDeferredKey(identifier: String, dueDate: String, today: String) -> String {
        NotificationKeys.billDeferredPrefix + today + "." + dueDate + "." + identifier
    }

    // MARK: 预算预警

    static func budgetSentKey(familyId: Int, month: String, level: BudgetAlertLevel) -> String {
        NotificationKeys.budgetSentPrefix + String(familyId) + "." + month + "." + level.rawValue
    }

    static func evaluateBudgetAlertLevel(budget: Decimal, carry: Decimal, spent: Decimal) -> BudgetAlertLevel? {
        guard budget > 0 else { return nil }
        let available = budget + carry
        guard available > 0 else { return nil }
        if spent >= available { return .over100 }
        if spent * 10 >= available * 8 { return .warn80 }
        return nil
    }

    static func buildBudgetContent(level: BudgetAlertLevel, month: String,
                                   spent: Decimal, available: Decimal, privacyOn: Bool) -> NotificationText {
        let monthText = String(LedgerDate.monthNumber(of: month))
        let title: String
        let body: String
        switch level {
        case .warn80:
            title = monthText + " 月预算预警"
            body = privacyOn
                ? "本月预算已用掉八成，接下来的花销悠着点。"
                : "本月净支出 " + Money.format(spent) + "，可用预算 " + Money.format(available) + "，已用掉八成。"
        case .over100:
            title = monthText + " 月预算超支"
            body = privacyOn
                ? "本月预算已经用完，超出的部分记得留意。"
                : "本月净支出 " + Money.format(spent) + "，已超出可用预算 " + Money.format(available) + "。"
        }
        return NotificationText(title: title, body: body)
    }

    // MARK: 家庭聊天

    static func buildChatContent(unreadCount: Int, senderName: String, preview: String?, privacyOn: Bool) -> NotificationText {
        if privacyOn {
            return NotificationText(title: "家庭消息", body: "收到一条新的家庭消息，打开查看。")
        }
        let sender = senderName.isEmpty ? "家人" : senderName
        let title = sender + " 发来了新消息"
        if unreadCount > 1 {
            return NotificationText(title: title, body: "还有 " + String(unreadCount - 1) + " 条未读消息，点开查看。")
        }
        if let preview, !preview.isEmpty {
            return NotificationText(title: title, body: preview)
        }
        return NotificationText(title: title, body: "点开查看消息内容。")
    }

    // MARK: 时间换算

    static func minutesToHourMinute(_ minutes: Int) -> (hour: Int, minute: Int) {
        let clamped = min(max(minutes, 0), 1_439)
        return (hour: clamped / 60, minute: clamped % 60)
    }
}
