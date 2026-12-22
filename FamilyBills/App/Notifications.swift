import SwiftUI
import UserNotifications

// 本地通知排期调度器（拆离自原 808 行 Notifications.swift，解除对 AppModel 的强耦合）。
// 关键修复：
// 1. 到期账单三路网络请求移出 runSerialized 之外并发拉取，不再阻塞聊天提醒与登出清理；
// 2. 按三路独立判定成功/失败：只更新成功通道的子前缀，断网/全失败时绝不清空已有账单提醒；
// 3. 预算预警仅在 UNUserNotificationCenter.add 成功后才写入去重键；
// 4. 顺延触发的到期提醒按天去重、统一上海时区，每日提醒增加配置快照比对避免无意义重排。

/// 每日提醒配置快照（未变化时跳过重复 remove + add）
private struct DailyReminderSnapshot: Equatable {
    let ledgerEnabled: Bool
    let ledgerMinutes: Int
    let weightEnabled: Bool
    let weightMinutes: Int
    let privacyOn: Bool
}

/// 单路账单通道拉取结果（成功列表或 nil 表示本路失败）
struct BillChannelFetchResult: Sendable {
    let recurring: [Recurring]?
    let creditBills: [CreditBill]?
    let receivables: [ReceivableListItem]?

    var anySucceeded: Bool {
        recurring != nil || creditBills != nil || receivables != nil
    }
}

@MainActor @Observable
final class NotificationScheduler {
    /// 系统通知授权状态（设置页展示；排期前检查）
    private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined
    /// 当前挂起（未触发）的本地通知条数
    private(set) var pendingCount = 0
    /// 排期写入串行链（仅序列化本地 UNUserNotificationCenter 读写，不含网络请求）
    @ObservationIgnored private var scheduleChain: Task<Void, Never>?
    @ObservationIgnored private var lastDailySnapshot: DailyReminderSnapshot?
    /// 排期代数：登出清理（performClearAllOnSignOut）时 +1。
    /// 网络拉取期间发生登出 / 清理时，晚到的 applyBillChannelResults 不再补写已清空的排期
    @ObservationIgnored private var generation = 0

    init() {}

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

    func refreshStatus() async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        authorizationStatus = settings.authorizationStatus
        let pending = await center.pendingNotificationRequests()
        pendingCount = pending.count
    }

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

    /// 每日记账 / 每日称重：配置快照未变化时跳过重复重排（force = true 时强制重排）。
    /// 只有「已授权且全部 add 成功」才记快照；未授权 / 注册失败时清掉快照，
    /// 保证拿到授权后（或下次重试）一定会重建排期。
    /// 快照值原样传进 performSyncDailyReminders：拉授权状态期间开关被切换时，
    /// 已注册的触发器与缓存快照仍然一致（不会「注册了旧值却缓存了新值」）
    func syncDailyReminders(settings: AppSettings, force: Bool = false) async {
        let snapshot = DailyReminderSnapshot(
            ledgerEnabled: settings.dailyLedgerReminderEnabled,
            ledgerMinutes: settings.dailyLedgerReminderMinutes,
            weightEnabled: settings.dailyWeightReminderEnabled,
            weightMinutes: settings.dailyWeightReminderMinutes,
            privacyOn: settings.privacyOn)
        await runSerialized {
            if !force, self.lastDailySnapshot == snapshot { return }
            let applied = await self.performSyncDailyReminders(
                ledgerEnabled: snapshot.ledgerEnabled,
                ledgerMinutes: snapshot.ledgerMinutes,
                weightEnabled: snapshot.weightEnabled,
                weightMinutes: snapshot.weightMinutes,
                privacyOn: snapshot.privacyOn)
            self.lastDailySnapshot = applied ? snapshot : nil
        }
    }

    /// 返回是否已授权且全部排期写入成功（入参是调用方在发起前拍下的配置快照）
    private func performSyncDailyReminders(ledgerEnabled: Bool, ledgerMinutes: Int,
                                           weightEnabled: Bool, weightMinutes: Int,
                                           privacyOn: Bool) async -> Bool {
        let center = UNUserNotificationCenter.current()
        await refreshStatus()
        guard isAuthorized else {
            // 未授权：清掉可能残留的旧排期（授权状态变化前不重复排）
            center.removePendingNotificationRequests(
                withIdentifiers: [NotificationKeys.dailyLedger, NotificationKeys.dailyWeight])
            await refreshPendingCount()
            return false
        }
        // 已授权但开关被关掉时也要移除旧排期：先无条件清一次，再按开关重排
        center.removePendingNotificationRequests(
            withIdentifiers: [NotificationKeys.dailyLedger, NotificationKeys.dailyWeight])
        var allSucceeded = true
        if ledgerEnabled {
            let time = NotificationPayloadBuilder.minutesToHourMinute(ledgerMinutes)
            let request = repeatingDailyRequest(
                identifier: NotificationKeys.dailyLedger,
                hour: time.hour, minute: time.minute,
                text: NotificationPayloadBuilder.buildDailyLedgerContent(privacyOn: privacyOn),
                category: NotificationCategoryID.dailyLedger)
            do {
                try await center.add(request)
            } catch {
                allSucceeded = false
            }
        }
        if weightEnabled {
            let time = NotificationPayloadBuilder.minutesToHourMinute(weightMinutes)
            let request = repeatingDailyRequest(
                identifier: NotificationKeys.dailyWeight,
                hour: time.hour, minute: time.minute,
                text: NotificationPayloadBuilder.buildDailyWeightContent(privacyOn: privacyOn),
                category: NotificationCategoryID.dailyWeight)
            do {
                try await center.add(request)
            } catch {
                allSucceeded = false
            }
        }
        await refreshPendingCount()
        return allSucceeded
    }

    // MARK: 到期账单提醒

    /// 便捷入口：保留对外签名兼容；内部先并发拉取网络再串行写本地排期。返回是否至少有一路成功同步。
    /// verifyLive 里复核会话作用域：拉取期间换号 / 换家庭时，旧作用域的账单不再写进排期
    @discardableResult
    func syncBillReminders(app: AppModel) async -> Bool {
        let privacySnapshot = app.settings.privacyOn
        let startScope = app.session.scope
        return await syncBillReminders(
            enabled: app.settings.billDueReminderEnabled,
            signedIn: app.session.phase == .signedIn,
            demo: app.demo,
            privacyOn: privacySnapshot,
            fetchRecurring: { try await app.services.recurring.list() },
            fetchCreditBills: { try await app.services.accounts.creditBills() },
            fetchReceivables: { try await app.services.settlement.receivables(progress: "open", size: 50).items },
            // 拉取期间开关可能被切换（隐私模式 / 关提醒 / 进示例 / 换作用域）：写排期前按最新状态复核
            verifyLive: {
                app.settings.billDueReminderEnabled
                    && app.session.phase == .signedIn
                    && app.session.scope == startScope
                    && app.settings.privacyOn == privacySnapshot
                    && !app.demo
            }
        )
    }

    /// 彻底解耦版本：网络请求在 runSerialized 之外并发执行，按通道独立清理重排，断网绝不清空已有提醒。
    /// 拉取结束后在 runSerialized 里复核代数与最新开关状态：期间登出 / 关提醒 / 开隐私模式时不再写排期
    @discardableResult
    func syncBillReminders(
        enabled: Bool,
        signedIn: Bool,
        demo: Bool,
        privacyOn: Bool,
        fetchRecurring: @MainActor @escaping () async throws -> [Recurring],
        fetchCreditBills: @MainActor @escaping () async throws -> [CreditBill],
        fetchReceivables: @MainActor @escaping () async throws -> [ReceivableListItem],
        verifyLive: (@MainActor () async -> Bool)? = nil
    ) async -> Bool {
        // 示例模式（预览真实账号的数据）绝不清空已登录用户的真实账单提醒
        if demo { return false }
        let fetchGeneration = generation
        guard enabled, signedIn else {
            await runSerialized {
                guard self.generation == fetchGeneration else { return }
                await self.removeBillRequests(matchingPrefixes: [NotificationKeys.billPrefix])
                await self.refreshPendingCount()
            }
            return true
        }
        await refreshStatus()
        guard isAuthorized else {
            await runSerialized {
                guard self.generation == fetchGeneration else { return }
                await self.removeBillRequests(matchingPrefixes: [NotificationKeys.billPrefix])
                await self.refreshPendingCount()
            }
            return false
        }

        // 网络 I/O 放在串行排期链之外，避免慢网阻塞聊天横幅与登出清理。
        // defer 兜底取消：本函数提前返回（如全部失败）时残留的拉取任务不再空转占连接
        let recurringTask = Task { try await fetchRecurring() }
        let creditTask = Task { try await fetchCreditBills() }
        let receivableTask = Task { try await fetchReceivables() }
        defer {
            recurringTask.cancel()
            creditTask.cancel()
            receivableTask.cancel()
        }
        let fetched = BillChannelFetchResult(
            recurring: try? await recurringTask.value,
            creditBills: try? await creditTask.value,
            receivables: try? await receivableTask.value)

        // 三路全部网络失败：保留已有提醒不动，等待下次重试
        guard fetched.anySucceeded else { return false }

        let today = LedgerDate.today()
        var applied = true
        await runSerialized {
            // 拉取期间发生过登出清理（generation 已变）或开关状态反转：放弃本轮结果
            guard self.generation == fetchGeneration else {
                applied = false
                return
            }
            if let verifyLive {
                guard await verifyLive() else {
                    applied = false
                    return
                }
            }
            await self.applyBillChannelResults(fetched, today: today, privacyOn: privacyOn)
        }
        return applied
    }

    private func applyBillChannelResults(_ fetched: BillChannelFetchResult,
                                         today: String, privacyOn: Bool) async {
        var prefixesToReplace: [String] = []
        var candidates: [BillReminderCandidate] = []

        if let list = fetched.recurring {
            prefixesToReplace.append(NotificationKeys.billRecurringPrefix)
            for rule in list {
                if let candidate = NotificationPayloadBuilder.buildRecurringDueCandidate(
                    rule: rule, today: today, privacyOn: privacyOn) {
                    candidates.append(candidate)
                }
            }
        }
        if let bills = fetched.creditBills {
            prefixesToReplace.append(NotificationKeys.billCreditPrefix)
            for bill in bills {
                if let candidate = NotificationPayloadBuilder.buildCreditBillDueCandidate(
                    bill: bill, today: today, privacyOn: privacyOn) {
                    candidates.append(candidate)
                }
            }
        }
        if let items = fetched.receivables {
            prefixesToReplace.append(NotificationKeys.billReceivablePrefix)
            for item in items {
                if let candidate = NotificationPayloadBuilder.buildReceivableDueCandidate(
                    item: item, today: today, privacyOn: privacyOn) {
                    candidates.append(candidate)
                }
            }
        }

        // 仅清理本次成功拉取的通道前缀，失败通道的旧排期原样保留。
        // pending 快照只取一次：remove 与「剩余其它账单条数」都基于同一份快照计算，
        // 避免 remove 之后再次跨 XPC 拉取时，期间新增/移除的请求让额度统计与实际不符
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        let idsToRemove = pending
            .map { request in request.identifier }
            .filter { identifier in prefixesToReplace.contains { identifier.hasPrefix($0) } }
        if !idsToRemove.isEmpty {
            center.removePendingNotificationRequests(withIdentifiers: idsToRemove)
        }
        let remainingOtherBills = pending
            .filter { request in
                request.identifier.hasPrefix(NotificationKeys.billPrefix)
                    && !prefixesToReplace.contains { request.identifier.hasPrefix($0) }
            }
            .count
        let budgetSlots = max(NotificationLimits.maxBillReminders - remainingOtherBills, 0)
        let selected = NotificationPayloadBuilder.selectUpcomingBillReminders(
            candidates: candidates, limit: budgetSlots, today: today)

        let defaults = UserDefaults.standard
        // 顺延去重键带当天日期前缀：顺手清掉非今天前缀的历史残留键，否则它们会永久堆积
        let todayDeferredPrefix = NotificationKeys.billDeferredPrefix + today + "."
        for key in defaults.dictionaryRepresentation().keys
        where key.hasPrefix(NotificationKeys.billDeferredPrefix) && !key.hasPrefix(todayDeferredPrefix) {
            defaults.removeObject(forKey: key)
        }
        let now = Date()
        for candidate in selected {
            guard let schedule = NotificationPayloadBuilder.billTriggerSchedule(
                dueDate: candidate.dueDate, now: now) else { continue }
            let deferredKey = NotificationPayloadBuilder.billDeferredKey(
                identifier: candidate.identifier, dueDate: candidate.dueDate, today: today)
            if schedule.isDeferred, defaults.object(forKey: deferredKey) != nil {
                continue
            }
            let trigger = UNCalendarNotificationTrigger(dateMatching: schedule.components, repeats: false)
            let request = UNNotificationRequest(
                identifier: candidate.identifier,
                content: billContent(candidate),
                trigger: trigger)
            do {
                try await center.add(request)
                if schedule.isDeferred {
                    defaults.set(true, forKey: deferredKey)
                }
            } catch {
                // 单条注册失败不影响其余排期
            }
        }
        await refreshPendingCount()
    }

    // MARK: 预算预警

    /// 当月净支出达到预算 80% / 100% 各触发一次：仅在 UNUserNotificationCenter.add 成功后再写去重键
    @discardableResult
    func checkBudgetAlert(familyId: Int, month: String, budget: Decimal, carry: Decimal,
                          spent: Decimal, settings: AppSettings) async -> Bool {
        var evaluated = false
        await runSerialized {
            evaluated = await self.performCheckBudgetAlert(
                familyId: familyId, month: month, budget: budget, carry: carry,
                spent: spent, settings: settings)
        }
        return evaluated
    }

    private func performCheckBudgetAlert(familyId: Int, month: String, budget: Decimal,
                                         carry: Decimal, spent: Decimal, settings: AppSettings) async -> Bool {
        guard settings.budgetAlertEnabled else { return false }
        await refreshStatus()
        guard isAuthorized else { return false }
        guard let level = NotificationPayloadBuilder.evaluateBudgetAlertLevel(
            budget: budget, carry: carry, spent: spent) else { return true }
        let defaults = UserDefaults.standard
        let sentKey = NotificationPayloadBuilder.budgetSentKey(familyId: familyId, month: month, level: level)
        guard defaults.object(forKey: sentKey) == nil else { return true }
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
        do {
            try await UNUserNotificationCenter.current().add(request)
            defaults.set(true, forKey: sentKey)
        } catch {
            return false
        }
        await refreshPendingCount()
        return true
    }

    // MARK: 家庭聊天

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

    func clearAllOnSignOut() async {
        await runSerialized { await self.performClearAllOnSignOut() }
    }

    private func performClearAllOnSignOut() async {
        lastDailySnapshot = nil
        // 代数 +1：拉取账单列表期间登出时，晚到的 applyBillChannelResults 不再补写已清空的排期
        generation += 1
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
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            try? await center.setBadgeCount(0)
        default:
            break
        }
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys
        where key.hasPrefix(NotificationKeys.budgetSentPrefix) || key.hasPrefix(NotificationKeys.billDeferredPrefix) {
            defaults.removeObject(forKey: key)
        }
        await refreshPendingCount()
    }

    // MARK: - 内部

    private func refreshPendingCount() async {
        let pending = await UNUserNotificationCenter.current().pendingNotificationRequests()
        pendingCount = pending.count
    }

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

    /// 按前缀列表精准清理挂起的账单通知
    private func removeBillRequests(matchingPrefixes prefixes: [String]) async {
        guard !prefixes.isEmpty else { return }
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        let ids = pending
            .map { request in request.identifier }
            .filter { identifier in prefixes.contains { prefix in identifier.hasPrefix(prefix) } }
        if !ids.isEmpty {
            center.removePendingNotificationRequests(withIdentifiers: ids)
        }
    }
}
