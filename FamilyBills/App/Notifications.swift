import SwiftUI
import UserNotifications

// iOS 26/27 现代通知与提醒系统（docs/specs/ios-notifications-spec.md）。
// 全部走本地通知（无签名 IPA 即可用）：日常习惯循环提醒、到期账单排期、预算预警、
// 家庭聊天横幅与角标。文案构造器是纯函数（便于单测）；UNUserNotificationCenter 只在
// NotificationScheduler / NotificationCenterDelegate 里出现。
// 远程推送（APNs）需要正式签名与后端支持，这里刻意不碰 registerForRemoteNotifications。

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
    static let budgetPrefix = "fb.budget."
    /// 预算预警的 UserDefaults 去重键前缀：fb.budget.sent.<yyyy-MM>.<档位>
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
    /// 优先按操作按钮标识；点击正文时按 Category + userInfo 里的路由；都不认识返回 nil（忽略）。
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
        default:
            return fallback
        }
    }
}

// MARK: - 纯文案构造（可单测，不碰 UNUserNotificationCenter）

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

/// 通知文案构造器：全部纯函数；privacyOn = true 时隐藏金额、金额口径与聊天正文预览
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

    /// 周期账单：下一期扣款日（仅生效中的规则）
    static func buildRecurringDueCandidate(rule: Recurring, today: String, privacyOn: Bool) -> BillReminderCandidate? {
        guard rule.active, RecurringMath.status(rule, today: today) == .active else { return nil }
        let due = RecurringMath.nextDue(rule, today: today)
        guard LedgerDate.isValidDate(due), due >= today else { return nil }
        let body = privacyOn
            ? "「" + rule.categoryName + "」有一笔周期账单明天到期，记得确认。"
            : "「" + rule.categoryName + "」明天到期 " + Money.format(rule.amount) + "，记得确认扣款。"
        return BillReminderCandidate(
            identifier: NotificationKeys.billRecurringPrefix + String(rule.id),
            dueDate: due,
            title: "周期账单明天到期",
            body: body,
            destination: .openRecurring,
            thread: NotificationThreadID.bills)
    }

    /// 信用卡还款：还有待还金额的下一期账单
    static func buildCreditBillDueCandidate(bill: CreditBill, today: String, privacyOn: Bool) -> BillReminderCandidate? {
        guard bill.outstanding > 0 else { return nil }
        let due = bill.dueDate
        guard LedgerDate.isValidDate(due), due >= today else { return nil }
        let body = privacyOn
            ? "「" + bill.name + "」的还款明天到期，记得还款。"
            : "「" + bill.name + "」明天到期，待还 " + Money.format(bill.outstanding) + "，记得还款。"
        return BillReminderCandidate(
            identifier: NotificationKeys.billCreditPrefix + String(bill.accountId),
            dueDate: due,
            title: "信用卡还款明天到期",
            body: body,
            destination: .openAccounts,
            thread: NotificationThreadID.bills)
    }

    /// 待收回（报销 / 代垫）：约定期就在明天且还有尾款的
    static func buildReceivableDueCandidate(item: ReceivableListItem, today: String, privacyOn: Bool) -> BillReminderCandidate? {
        guard item.active, item.outstandingAmount > 0 else { return nil }
        guard let expected = item.expectedOn, LedgerDate.isValidDate(expected), expected >= today else { return nil }
        let body = privacyOn
            ? "「" + item.counterparty + "」的待收回明天到期，记得跟进。"
            : "「" + item.counterparty + "」明天到期，待收 " + Money.format(item.outstandingAmount) + "，记得跟进。"
        return BillReminderCandidate(
            identifier: NotificationKeys.billReceivablePrefix + String(item.id),
            dueDate: expected,
            title: "待收回明天到期",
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
        let capped = limit > 0 ? Array(sorted.prefix(limit)) : []
        return capped
    }

    // MARK: 预算预警

    /// 预算预警的 UserDefaults 去重键：按「家庭 + 月份 + 档位」，
    /// 换家庭（结婚 / 加入新家庭）后同一月份可以重新预警
    static func budgetSentKey(familyId: Int, month: String, level: BudgetAlertLevel) -> String {
        NotificationKeys.budgetSentPrefix + String(familyId) + "." + month + "." + level.rawValue
    }

    /// 可用预算（budget + carry）已用比例：< 80% → nil；80%–99% → .warn80；≥ 100% → .over100
    static func evaluateBudgetAlertLevel(budget: Decimal, carry: Decimal, spent: Decimal) -> BudgetAlertLevel? {
        guard budget > 0 else { return nil }
        let available = budget + carry
        guard available > 0 else { return nil }
        if spent >= available { return .over100 }
        // 80% 用乘法比较，避开 Decimal 除法取整：spent / available >= 0.8 ⟺ spent * 10 >= available * 8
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

    /// 隐私模式 / 无正文时只提示「收到一条新的家庭消息」，不带发送者与内容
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

    /// 分钟数 → 当天时刻；越界一律收敛到 0..<1440
    static func minutesToHourMinute(_ minutes: Int) -> (hour: Int, minute: Int) {
        let clamped = min(max(minutes, 0), 1_439)
        return (hour: clamped / 60, minute: clamped % 60)
    }
}

// MARK: - 点击桥接（与 QuickActionBridge 同一套「先暂存、就绪后消费」模型）

@MainActor @Observable
final class NotificationCoordinator {
    static let shared = NotificationCoordinator()

    /// 点击通知 / 操作按钮后暂存的目标：冷启动、应用锁、未登录期间先攒着
    private(set) var pendingDestination: NotificationDestination?
    /// 聊天面板打开时，前台收到聊天类通知不再弹横幅（消息已经在眼前了）
    var isChatSheetOpen = false

    private init() {}

    func enqueue(_ destination: NotificationDestination) {
        pendingDestination = destination
    }

    func takePending() -> NotificationDestination? {
        let destination = pendingDestination
        pendingDestination = nil
        return destination
    }

    func clear() {
        pendingDestination = nil
    }

    /// 前台收到通知时是否不展示横幅：正开着聊天 Sheet 时抑制聊天类横幅
    func shouldSuppressForegroundBanner(categoryIdentifier: String) -> Bool {
        isChatSheetOpen && categoryIdentifier == NotificationCategoryID.chat
    }
}

// MARK: - 系统委托（Swift 6 严格并发：无可变状态，只实现现代 async 方法）

/// 注意：这个类不能标 @MainActor，也不能加存储状态——UNUserNotificationCenterDelegate 的
/// 协议要求是 nonisolated 的；需要主线程状态时一律 await NotificationCoordinator.shared…。
final class NotificationCenterDelegate: NSObject, UNUserNotificationCenterDelegate, Sendable {
    /// App 在前台收到通知：默认仍弹横幅（banner + 通知中心 + 声音）；聊天面板开着时抑制聊天横幅
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        let category = notification.request.content.categoryIdentifier
        if await NotificationCoordinator.shared.shouldSuppressForegroundBanner(categoryIdentifier: category) {
            return []
        }
        return [.banner, .list, .sound]
    }

    /// 点击通知正文 / 长按操作按钮：解析为跳转目标入队，等应用就绪后消费
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let content = response.notification.request.content
        guard let destination = NotificationDestination.resolve(
            actionIdentifier: response.actionIdentifier,
            routeRaw: content.userInfo[NotificationKeys.routeUserInfoKey] as? String,
            categoryIdentifier: content.categoryIdentifier
        ) else { return }
        await NotificationCoordinator.shared.enqueue(destination)
    }
}

// MARK: - 排期与状态

@MainActor @Observable
final class NotificationScheduler {
    /// 系统通知授权状态（设置页展示；排期前检查）
    private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined
    /// 当前挂起（未触发）的本地通知条数
    private(set) var pendingCount = 0
    /// 排期写入串行链（多路并发触发时逐个排队，见 runSerialized）
    @ObservationIgnored private var scheduleChain: Task<Void, Never>?

    init() {}

    /// 排期写入串行化：回前台 / 记账 / 隐私开关 / 登出多路同时进来时，
    /// 先等上一轮跑完再执行下一轮，避免 A 路的 removePendingNotificationRequests
    /// 与 B 路的 add 交错，出现漏排或旧排期盖掉新排期
    private func runSerialized(_ work: @MainActor @escaping () async -> Void) async {
        let previous = scheduleChain
        let task = Task {
            await previous?.value
            await work()
        }
        scheduleChain = task
        await task.value
    }

    /// authorized / 预授权 / 临时授权 都算可用
    var isAuthorized: Bool {
        switch authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return true
        default:
            return false
        }
    }

    // MARK: 类别注册

    /// 在 AppDelegate didFinishLaunching 里调用一次：全部 Category + 长按操作按钮（带 SF Symbol 图标）
    static func registerCategories() {
        let addEntry = UNNotificationAction(
            identifier: NotificationActionID.addEntry,
            title: "记一笔",
            options: [.foreground],
            icon: UNNotificationActionIcon(systemImageName: "plus.circle"))
        let recordWeight = UNNotificationAction(
            identifier: NotificationActionID.recordWeight,
            title: "记体重",
            options: [.foreground],
            icon: UNNotificationActionIcon(systemImageName: "scalemass"))
        let billAddEntry = UNNotificationAction(
            identifier: NotificationActionID.billAddEntry,
            title: "去记账",
            options: [.foreground],
            icon: UNNotificationActionIcon(systemImageName: "plus.circle"))
        let viewDetail = UNNotificationAction(
            identifier: NotificationActionID.viewDetail,
            title: "查看详情",
            options: [.foreground],
            icon: UNNotificationActionIcon(systemImageName: "list.bullet"))
        let viewBudget = UNNotificationAction(
            identifier: NotificationActionID.viewBudget,
            title: "查看预算",
            options: [.foreground],
            icon: UNNotificationActionIcon(systemImageName: "wallet.pass"))
        let openChat = UNNotificationAction(
            identifier: NotificationActionID.openChat,
            title: "打开聊天",
            options: [.foreground],
            icon: UNNotificationActionIcon(systemImageName: "bubble.left.and.bubble.right"))
        let dailyLedger = UNNotificationCategory(
            identifier: NotificationCategoryID.dailyLedger,
            actions: [addEntry], intentIdentifiers: [], options: [])
        let dailyWeight = UNNotificationCategory(
            identifier: NotificationCategoryID.dailyWeight,
            actions: [recordWeight], intentIdentifiers: [], options: [])
        let billDue = UNNotificationCategory(
            identifier: NotificationCategoryID.billDue,
            actions: [billAddEntry, viewDetail], intentIdentifiers: [], options: [])
        let budget = UNNotificationCategory(
            identifier: NotificationCategoryID.budget,
            actions: [viewBudget], intentIdentifiers: [], options: [])
        let chat = UNNotificationCategory(
            identifier: NotificationCategoryID.chat,
            actions: [openChat], intentIdentifiers: [], options: [])
        UNUserNotificationCenter.current().setNotificationCategories(
            [dailyLedger, dailyWeight, billDue, budget, chat])
    }

    // MARK: 状态

    /// 读系统授权状态与挂起条数（设置页 task / 回前台 / 排期后刷新）
    func refreshStatus() async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        authorizationStatus = settings.authorizationStatus
        let pending = await center.pendingNotificationRequests()
        pendingCount = pending.count
    }

    /// 弹系统授权弹窗（已授权 / 已拒绝时不会重复弹，直接返回当前结果）
    @discardableResult
    func requestAuthorization() async -> Bool {
        let center = UNUserNotificationCenter.current()
        var granted = false
        do {
            granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
        } catch {
            granted = false
        }
        await refreshStatus()
        return granted
    }

    // MARK: 日常习惯提醒

    /// 每日记账 / 每日称重：先移除旧请求再按开关重排（UNCalendarNotificationTrigger 每天循环）
    func syncDailyReminders(settings: AppSettings) async {
        await runSerialized { await self.performSyncDailyReminders(settings: settings) }
    }

    private func performSyncDailyReminders(settings: AppSettings) async {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(
            withIdentifiers: [NotificationKeys.dailyLedger, NotificationKeys.dailyWeight])
        if settings.dailyLedgerReminderEnabled {
            let time = NotificationPayloadBuilder.minutesToHourMinute(settings.dailyLedgerReminderMinutes)
            let request = repeatingDailyRequest(
                identifier: NotificationKeys.dailyLedger,
                hour: time.hour, minute: time.minute,
                text: NotificationPayloadBuilder.buildDailyLedgerContent(privacyOn: settings.privacyOn),
                category: NotificationCategoryID.dailyLedger)
            try? await center.add(request)
        }
        if settings.dailyWeightReminderEnabled {
            let time = NotificationPayloadBuilder.minutesToHourMinute(settings.dailyWeightReminderMinutes)
            let request = repeatingDailyRequest(
                identifier: NotificationKeys.dailyWeight,
                hour: time.hour, minute: time.minute,
                text: NotificationPayloadBuilder.buildDailyWeightContent(privacyOn: settings.privacyOn),
                category: NotificationCategoryID.dailyWeight)
            try? await center.add(request)
        }
        await refreshPendingCount()
    }

    // MARK: 到期账单提醒

    /// 周期账单 / 信用卡还款 / 待收回：仅登录、非示例、已授权且开关开启时排期；
    /// 三笔请求并发拉取（Task { }.value，见 worker 规则 8），开关关闭或未授权时清空全部 fb.bill.*。
    func syncBillReminders(app: AppModel) async {
        await runSerialized { await self.performSyncBillReminders(app: app) }
    }

    private func performSyncBillReminders(app: AppModel) async {
        guard app.settings.billDueReminderEnabled,
              app.session.phase == .signedIn,
              !app.demo else {
            await removeAllBillRequests()
            await refreshPendingCount()
            return
        }
        await refreshStatus()
        guard isAuthorized else {
            await removeAllBillRequests()
            await refreshPendingCount()
            return
        }
        let today = LedgerDate.today()
        let privacyOn = app.settings.privacyOn
        let recurringTask = Task { try await app.services.recurring.list() }
        let creditTask = Task { try await app.services.accounts.creditBills() }
        let receivableTask = Task { try await app.services.settlement.receivables(progress: "open", size: 50) }
        let recurringList = try? await recurringTask.value
        let creditBills = try? await creditTask.value
        let receivablePage = try? await receivableTask.value

        var candidates: [BillReminderCandidate] = []
        if let list = recurringList {
            for rule in list {
                if let candidate = NotificationPayloadBuilder.buildRecurringDueCandidate(
                    rule: rule, today: today, privacyOn: privacyOn) {
                    candidates.append(candidate)
                }
            }
        }
        if let bills = creditBills {
            for bill in bills {
                if let candidate = NotificationPayloadBuilder.buildCreditBillDueCandidate(
                    bill: bill, today: today, privacyOn: privacyOn) {
                    candidates.append(candidate)
                }
            }
        }
        if let page = receivablePage {
            for item in page.items {
                if let candidate = NotificationPayloadBuilder.buildReceivableDueCandidate(
                    item: item, today: today, privacyOn: privacyOn) {
                    candidates.append(candidate)
                }
            }
        }

        let selected = NotificationPayloadBuilder.selectUpcomingBillReminders(candidates: candidates)
        await removeAllBillRequests()
        let center = UNUserNotificationCenter.current()
        for candidate in selected {
            guard let components = billTriggerComponents(dueDate: candidate.dueDate) else { continue }
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            let request = UNNotificationRequest(
                identifier: candidate.identifier,
                content: billContent(candidate),
                trigger: trigger)
            try? await center.add(request)
        }
        await refreshPendingCount()
    }

    // MARK: 预算预警

    /// 当月净支出达到预算 80% / 100% 各触发一次：UserDefaults 按「家庭 + 月份 + 档位」去重，
    /// 绝不刷屏。先查授权再记去重键——没授权时不当成「已发过」，授权后还会补上。
    func checkBudgetAlert(familyId: Int, month: String, budget: Decimal, carry: Decimal,
                          spent: Decimal, settings: AppSettings) async {
        await runSerialized {
            await self.performCheckBudgetAlert(
                familyId: familyId, month: month, budget: budget, carry: carry,
                spent: spent, settings: settings)
        }
    }

    private func performCheckBudgetAlert(familyId: Int, month: String, budget: Decimal,
                                         carry: Decimal, spent: Decimal, settings: AppSettings) async {
        guard settings.budgetAlertEnabled else { return }
        await refreshStatus()
        guard isAuthorized else { return }
        guard let level = NotificationPayloadBuilder.evaluateBudgetAlertLevel(
            budget: budget, carry: carry, spent: spent) else { return }
        let defaults = UserDefaults.standard
        let sentKey = NotificationPayloadBuilder.budgetSentKey(familyId: familyId, month: month, level: level)
        guard defaults.object(forKey: sentKey) == nil else { return }
        defaults.set(true, forKey: sentKey)
        let text = NotificationPayloadBuilder.buildBudgetContent(
            level: level, month: month, spent: spent,
            available: budget + carry, privacyOn: settings.privacyOn)
        let content = UNMutableNotificationContent()
        content.title = text.title
        content.body = text.body
        content.sound = .default
        content.categoryIdentifier = NotificationCategoryID.budget
        content.threadIdentifier = NotificationThreadID.budget
        content.interruptionLevel = .active
        content.relevanceScore = 0.85
        content.userInfo = [NotificationKeys.routeUserInfoKey: NotificationDestination.openBudget.rawValue]
        let request = UNNotificationRequest(
            identifier: NotificationKeys.budgetPrefix + month + "." + level.rawValue,
            content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
        await refreshPendingCount()
    }

    // MARK: 家庭聊天

    /// 新消息本地横幅：聊天面板开着时不发（消息已在眼前），同标识覆盖不会堆积
    func notifyIncomingChat(unreadCount: Int, settings: AppSettings) async {
        await runSerialized { await self.performNotifyIncomingChat(unreadCount: unreadCount, settings: settings) }
    }

    private func performNotifyIncomingChat(unreadCount: Int, settings: AppSettings) async {
        guard unreadCount > 0, settings.chatNotificationEnabled else { return }
        await refreshStatus()
        guard isAuthorized else { return }
        guard !NotificationCoordinator.shared.isChatSheetOpen else { return }
        let text = NotificationPayloadBuilder.buildChatContent(
            unreadCount: unreadCount, senderName: "", preview: nil, privacyOn: settings.privacyOn)
        let content = UNMutableNotificationContent()
        content.title = text.title
        content.body = text.body
        content.sound = .default
        content.categoryIdentifier = NotificationCategoryID.chat
        content.threadIdentifier = NotificationThreadID.chat
        content.interruptionLevel = .active
        content.relevanceScore = 0.9
        let request = UNNotificationRequest(identifier: NotificationKeys.chat, content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
        await refreshPendingCount()
    }

    // MARK: 角标

    /// 主屏未读角标（iOS 17+ 现代接口；绝不用已弃用的 applicationIconBadgeNumber）。
    /// 不依赖可能尚未水合的内存缓存 authorizationStatus（冷启动默认 .notDetermined）：
    /// 直接问系统当前授权，授权了就更新角标
    func updateBadge(count: Int) async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            try? await UNUserNotificationCenter.current().setBadgeCount(max(0, count))
        default:
            break
        }
    }

    // MARK: 测试与清理

    /// 3 秒后的测试通知（日常记账类别，可试横幅、声音、长按操作按钮与点击跳转）
    @discardableResult
    func sendTestNotification(privacyOn: Bool) async -> Bool {
        await refreshStatus()
        guard isAuthorized else { return false }
        let text = NotificationPayloadBuilder.buildDailyLedgerContent(privacyOn: privacyOn)
        let content = UNMutableNotificationContent()
        content.title = text.title
        content.body = text.body
        content.sound = .default
        content.categoryIdentifier = NotificationCategoryID.dailyLedger
        content.threadIdentifier = NotificationThreadID.daily
        content.interruptionLevel = .active
        content.relevanceScore = 0.55
        let request = UNNotificationRequest(
            identifier: NotificationKeys.test,
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 3, repeats: false))
        do {
            try await UNUserNotificationCenter.current().add(request)
        } catch {
            return false
        }
        await refreshPendingCount()
        return true
    }

    /// 退出登录 / 登录过期：清空账单、预算、聊天相关的挂起与已送达通知，角标归零，
    /// 并清掉预算预警的 UserDefaults 去重键（换账号后按新家庭重新判断）
    func clearAllOnSignOut() async {
        await runSerialized { await self.performClearAllOnSignOut() }
    }

    private func performClearAllOnSignOut() async {
        let center = UNUserNotificationCenter.current()
        let prefixes = [NotificationKeys.billPrefix, NotificationKeys.budgetPrefix, NotificationKeys.chat]
        let pending = await center.pendingNotificationRequests()
        let pendingIDs = pending
            .map { request in request.identifier }
            .filter { identifier in prefixes.contains { prefix in identifier.hasPrefix(prefix) } }
        center.removePendingNotificationRequests(withIdentifiers: pendingIDs)
        let delivered = await center.deliveredNotifications()
        let deliveredIDs = delivered
            .map { notification in notification.request.identifier }
            .filter { identifier in prefixes.contains { prefix in identifier.hasPrefix(prefix) } }
        center.removeDeliveredNotifications(withIdentifiers: deliveredIDs)
        // 角标清零前直接查系统授权（内存缓存的 authorizationStatus 可能还没水合）
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            try? await center.setBadgeCount(0)
        default:
            break
        }
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys
        where key.hasPrefix(NotificationKeys.budgetSentPrefix) {
            defaults.removeObject(forKey: key)
        }
        await refreshPendingCount()
    }

    // MARK: - 内部

    private func refreshPendingCount() async {
        let pending = await UNUserNotificationCenter.current().pendingNotificationRequests()
        pendingCount = pending.count
    }

    /// 每天循环的日常提醒请求（relevanceScore 0.55，按通知摘要友好度排后）
    private func repeatingDailyRequest(identifier: String, hour: Int, minute: Int,
                                       text: NotificationText, category: String) -> UNNotificationRequest {
        var components = DateComponents()
        components.hour = hour
        components.minute = minute
        let content = UNMutableNotificationContent()
        content.title = text.title
        content.body = text.body
        content.sound = .default
        content.categoryIdentifier = category
        content.threadIdentifier = NotificationThreadID.daily
        content.interruptionLevel = .active
        content.relevanceScore = 0.55
        return UNNotificationRequest(
            identifier: identifier,
            content: content,
            trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: true))
    }

    /// 到期通知的内容（到期前 1 天 09:00 触发，body 里带点击路由）
    private func billContent(_ candidate: BillReminderCandidate) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = candidate.title
        content.body = candidate.body
        content.sound = .default
        content.categoryIdentifier = NotificationCategoryID.billDue
        content.threadIdentifier = candidate.thread
        content.interruptionLevel = .active
        content.relevanceScore = 0.85
        content.userInfo = [NotificationKeys.routeUserInfoKey: candidate.destination.rawValue]
        return content
    }

    /// 触发时刻：到期日前 1 天 09:00（已过则顺延到 2 分钟后；同一标识重排会覆盖，不会重复弹）。
    /// 过期（到期日已过）的候选在 selectUpcomingBillReminders 里已过滤，不补发。
    private func billTriggerComponents(dueDate: String) -> DateComponents? {
        guard LedgerDate.isValidDate(dueDate) else { return nil }
        let triggerDay = LedgerDate.shiftDays(dueDate, -1)
        guard let year = Int(triggerDay.prefix(4)),
              let month = Int(triggerDay.dropFirst(5).prefix(2)),
              let day = Int(triggerDay.suffix(2)) else { return nil }
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = 9
        components.minute = 0
        if let fire = Calendar.current.date(from: components), fire <= Date() {
            components = Calendar.current.dateComponents(
                [.year, .month, .day, .hour, .minute],
                from: Date().addingTimeInterval(120))
        }
        return components
    }

    /// 移除全部挂起的 fb.bill.* 请求（重排前精准清理，不留僵尸通知）
    private func removeAllBillRequests() async {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        let ids = pending
            .map { request in request.identifier }
            .filter { identifier in identifier.hasPrefix(NotificationKeys.billPrefix) }
        center.removePendingNotificationRequests(withIdentifiers: ids)
    }
}
