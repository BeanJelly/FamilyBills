import Testing
import UserNotifications
@testable import FamilyBills

// 通知系统纯逻辑单测（docs/specs/ios-notifications-spec.md）：
// 点击目标解析、隐私打码、到期提醒筛选排序截断、预算阈值判定、点击桥接器。
// 纯函数构造器不碰 UNUserNotificationCenter，可在无授权环境下直接测。

@Suite("通知与提醒", .serialized)
struct NotificationTests {
    // MARK: - 点击目标解析

    @Test("操作按钮与正文点击解析为跳转目标")
    func resolveDestinations() {
        // 操作按钮优先于 Category
        #expect(NotificationDestination.resolve(
            actionIdentifier: NotificationActionID.addEntry, routeRaw: nil,
            categoryIdentifier: NotificationCategoryID.billDue) == .addEntry)
        #expect(NotificationDestination.resolve(
            actionIdentifier: NotificationActionID.billAddEntry, routeRaw: nil,
            categoryIdentifier: NotificationCategoryID.billDue) == .addEntry)
        #expect(NotificationDestination.resolve(
            actionIdentifier: NotificationActionID.recordWeight, routeRaw: nil,
            categoryIdentifier: "") == .recordWeight)
        #expect(NotificationDestination.resolve(
            actionIdentifier: NotificationActionID.viewBudget, routeRaw: nil,
            categoryIdentifier: "") == .openBudget)
        #expect(NotificationDestination.resolve(
            actionIdentifier: NotificationActionID.openChat, routeRaw: nil,
            categoryIdentifier: "") == .openChat)

        // 「查看详情」只认三种账单路由，其余回退到周期账单页
        #expect(NotificationDestination.resolve(
            actionIdentifier: NotificationActionID.viewDetail,
            routeRaw: NotificationDestination.openAccounts.rawValue,
            categoryIdentifier: NotificationCategoryID.billDue) == .openAccounts)
        #expect(NotificationDestination.resolve(
            actionIdentifier: NotificationActionID.viewDetail,
            routeRaw: NotificationDestination.openReceivables.rawValue,
            categoryIdentifier: NotificationCategoryID.billDue) == .openReceivables)
        #expect(NotificationDestination.resolve(
            actionIdentifier: NotificationActionID.viewDetail, routeRaw: "bogus",
            categoryIdentifier: NotificationCategoryID.billDue) == .openRecurring)
        #expect(NotificationDestination.resolve(
            actionIdentifier: NotificationActionID.viewDetail, routeRaw: nil,
            categoryIdentifier: NotificationCategoryID.billDue) == .openRecurring)

        // 点击正文（默认动作）按 Category 解析
        #expect(NotificationDestination.resolve(
            actionIdentifier: UNNotificationDefaultActionIdentifier, routeRaw: nil,
            categoryIdentifier: NotificationCategoryID.dailyLedger) == .addEntry)
        #expect(NotificationDestination.resolve(
            actionIdentifier: UNNotificationDefaultActionIdentifier, routeRaw: nil,
            categoryIdentifier: NotificationCategoryID.dailyWeight) == .recordWeight)
        #expect(NotificationDestination.resolve(
            actionIdentifier: UNNotificationDefaultActionIdentifier, routeRaw: nil,
            categoryIdentifier: NotificationCategoryID.budget) == .openBudget)
        #expect(NotificationDestination.resolve(
            actionIdentifier: UNNotificationDefaultActionIdentifier, routeRaw: nil,
            categoryIdentifier: NotificationCategoryID.chat) == .openChat)
        #expect(NotificationDestination.resolve(
            actionIdentifier: UNNotificationDefaultActionIdentifier,
            routeRaw: NotificationDestination.openSubscriptions.rawValue,
            categoryIdentifier: NotificationCategoryID.billDue) == .openSubscriptions)

        // 未知动作与未知类别：忽略
        #expect(NotificationDestination.resolve(
            actionIdentifier: "fb.act.unknown", routeRaw: nil,
            categoryIdentifier: NotificationCategoryID.billDue) == nil)
        #expect(NotificationDestination.resolve(
            actionIdentifier: UNNotificationDefaultActionIdentifier, routeRaw: nil,
            categoryIdentifier: "fb.cat.unknown") == nil)
    }

    // MARK: - 隐私打码

    @Test("隐私模式隐藏三类到期提醒的金额")
    func billReminderPrivacyMasking() {
        let rule = makeRecurring(amount: 128)
        let plain = NotificationPayloadBuilder.buildRecurringDueCandidate(
            rule: rule, today: "2026-12-10", privacyOn: false)
        let masked = NotificationPayloadBuilder.buildRecurringDueCandidate(
            rule: rule, today: "2026-12-10", privacyOn: true)
        #expect(plain != nil)
        if let plain {
            #expect(plain.body.contains(Money.format(rule.amount)))
            #expect(plain.identifier == NotificationKeys.billRecurringPrefix + "1")
            #expect(plain.destination == .openRecurring)
        }
        #expect(masked != nil)
        if let masked {
            #expect(!masked.body.contains(Money.format(rule.amount)))
        }

        let bill = makeCreditBill(outstanding: 3_200)
        let plainBill = NotificationPayloadBuilder.buildCreditBillDueCandidate(
            bill: bill, today: "2026-12-10", privacyOn: false)
        let maskedBill = NotificationPayloadBuilder.buildCreditBillDueCandidate(
            bill: bill, today: "2026-12-10", privacyOn: true)
        #expect(plainBill?.body.contains(Money.format(bill.outstanding)) == true)
        #expect(maskedBill?.body.contains(Money.format(bill.outstanding)) == false)

        let item = makeReceivable(outstanding: 200)
        let plainItem = NotificationPayloadBuilder.buildReceivableDueCandidate(
            item: item, today: "2026-12-10", privacyOn: false)
        let maskedItem = NotificationPayloadBuilder.buildReceivableDueCandidate(
            item: item, today: "2026-12-10", privacyOn: true)
        #expect(plainItem?.body.contains(Money.format(item.outstandingAmount)) == true)
        #expect(maskedItem?.body.contains(Money.format(item.outstandingAmount)) == false)
    }

    @Test("隐私模式隐藏预算与聊天通知的金额与内容")
    func budgetAndChatPrivacyMasking() {
        let maskedBudget = NotificationPayloadBuilder.buildBudgetContent(
            level: .warn80, month: "2026-12", spent: 800, available: 1000, privacyOn: true)
        #expect(maskedBudget.title == "12 月预算预警")
        #expect(!maskedBudget.body.contains("800"))
        #expect(!maskedBudget.body.contains("1000"))

        let maskedChat = NotificationPayloadBuilder.buildChatContent(
            unreadCount: 1, senderName: "妈妈", preview: "买了个电饭煲", privacyOn: true)
        #expect(!maskedChat.body.contains("妈妈"))
        #expect(!maskedChat.body.contains("电饭煲"))

        let chat = NotificationPayloadBuilder.buildChatContent(
            unreadCount: 3, senderName: "妈妈", preview: nil, privacyOn: false)
        #expect(chat.body.contains("2"))
        let single = NotificationPayloadBuilder.buildChatContent(
            unreadCount: 1, senderName: "妈妈", preview: "买了个电饭煲", privacyOn: false)
        #expect(single.body == "买了个电饭煲")
    }

    // MARK: - 到期候选构造

    @Test("停用与过期候选不构造")
    func candidateGuards() {
        #expect(NotificationPayloadBuilder.buildRecurringDueCandidate(
            rule: makeRecurring(active: false), today: "2026-12-10", privacyOn: false) == nil)
        #expect(NotificationPayloadBuilder.buildCreditBillDueCandidate(
            bill: makeCreditBill(outstanding: 0), today: "2026-12-10", privacyOn: false) == nil)
        #expect(NotificationPayloadBuilder.buildCreditBillDueCandidate(
            bill: makeCreditBill(dueDate: "2026-12-01"), today: "2026-12-10", privacyOn: false) == nil)
        #expect(NotificationPayloadBuilder.buildReceivableDueCandidate(
            item: makeReceivable(outstanding: 0), today: "2026-12-10", privacyOn: false) == nil)
        #expect(NotificationPayloadBuilder.buildReceivableDueCandidate(
            item: makeReceivable(expectedOn: nil), today: "2026-12-10", privacyOn: false) == nil)
        // 下期扣款日严格晚于今天：每月 11 日 → 2026-12-11
        let candidate = NotificationPayloadBuilder.buildRecurringDueCandidate(
            rule: makeRecurring(), today: "2026-12-10", privacyOn: false)
        #expect(candidate?.dueDate == "2026-12-11")
    }

    @Test("到期提醒筛选：跳过过期与 30 天外，按到期日升序，最多 24 条")
    func selectUpcomingBillReminders() {
        let candidates = [
            makeCandidate(identifier: "fb.bill.recurring.1", dueDate: "2027-02-01"),
            makeCandidate(identifier: "fb.bill.recurring.2", dueDate: "2026-12-05"),
            makeCandidate(identifier: "fb.bill.credit.3", dueDate: "2026-12-20"),
            makeCandidate(identifier: "fb.bill.receivable.4", dueDate: "2026-12-11"),
            makeCandidate(identifier: "fb.bill.recurring.5", dueDate: "2026-12-20")
        ]
        let selected = NotificationPayloadBuilder.selectUpcomingBillReminders(
            candidates: candidates, today: "2026-12-10")
        #expect(selected.map { $0.identifier }
            == ["fb.bill.receivable.4", "fb.bill.credit.3", "fb.bill.recurring.5"])

        // 同日候选按标识稳定排序，且不超过上限
        var many: [BillReminderCandidate] = []
        for index in 0...29 {
            let suffix = index < 10 ? "0" + String(index) : String(index)
            many.append(makeCandidate(identifier: "fb.bill.recurring." + suffix, dueDate: "2026-12-15"))
        }
        let capped = NotificationPayloadBuilder.selectUpcomingBillReminders(
            candidates: many, today: "2026-12-10")
        #expect(capped.count == NotificationLimits.maxBillReminders)
        #expect(capped.first?.identifier == "fb.bill.recurring.00")
    }

    // MARK: - 预算阈值

    @Test("预算预警档位：80% 与 100% 边界")
    func budgetAlertLevels() {
        // 未到 80%：不提醒
        #expect(NotificationPayloadBuilder.evaluateBudgetAlertLevel(
            budget: 1000, carry: 0, spent: 799) == nil)
        // 恰好 80%：预警（乘法比较，无除法取整误差）
        #expect(NotificationPayloadBuilder.evaluateBudgetAlertLevel(
            budget: 1000, carry: 0, spent: 800) == .warn80)
        // 80%–99%：预警
        #expect(NotificationPayloadBuilder.evaluateBudgetAlertLevel(
            budget: 1000, carry: 0, spent: 999) == .warn80)
        // 满 100%：超支
        #expect(NotificationPayloadBuilder.evaluateBudgetAlertLevel(
            budget: 1000, carry: 0, spent: 1000) == .over100)
        // 可用 = 预算 + 上月结转
        #expect(NotificationPayloadBuilder.evaluateBudgetAlertLevel(
            budget: 800, carry: 200, spent: 800) == .warn80)
        #expect(NotificationPayloadBuilder.evaluateBudgetAlertLevel(
            budget: 800, carry: 200, spent: 1000) == .over100)
        // 没设预算 / 可用非正：不提醒
        #expect(NotificationPayloadBuilder.evaluateBudgetAlertLevel(
            budget: 0, carry: 0, spent: 100) == nil)
        #expect(NotificationPayloadBuilder.evaluateBudgetAlertLevel(
            budget: 100, carry: -200, spent: 100) == nil)
    }

    // MARK: - 预算去重键

    @Test("预算预警去重键按家庭 + 月份 + 档位隔离")
    func budgetSentKeyScopes() {
        #expect(NotificationPayloadBuilder.budgetSentKey(
            familyId: 3, month: "2026-12", level: .warn80) == "fb.budget.sent.3.2026-12.warn80")
        #expect(NotificationPayloadBuilder.budgetSentKey(
            familyId: 3, month: "2026-12", level: .over100) == "fb.budget.sent.3.2026-12.over100")
        // 换家庭：同一月份同档位是不同的键，加入新家庭后可以重新预警
        #expect(NotificationPayloadBuilder.budgetSentKey(
            familyId: 4, month: "2026-12", level: .warn80)
            != NotificationPayloadBuilder.budgetSentKey(
                familyId: 3, month: "2026-12", level: .warn80))
        // 换月份同理
        #expect(NotificationPayloadBuilder.budgetSentKey(
            familyId: 3, month: "2027-01", level: .warn80)
            != NotificationPayloadBuilder.budgetSentKey(
                familyId: 3, month: "2026-12", level: .warn80))
    }

    // MARK: - 时间换算

    @Test("分钟数换算与越界收敛")
    func minutesToHourMinuteClamping() {
        #expect(NotificationPayloadBuilder.minutesToHourMinute(1260) == (hour: 21, minute: 0))
        #expect(NotificationPayloadBuilder.minutesToHourMinute(510) == (hour: 8, minute: 30))
        #expect(NotificationPayloadBuilder.minutesToHourMinute(0) == (hour: 0, minute: 0))
        #expect(NotificationPayloadBuilder.minutesToHourMinute(-5) == (hour: 0, minute: 0))
        #expect(NotificationPayloadBuilder.minutesToHourMinute(1_439) == (hour: 23, minute: 59))
        #expect(NotificationPayloadBuilder.minutesToHourMinute(1_500) == (hour: 23, minute: 59))
    }

    // MARK: - 点击桥接器

    @MainActor
    @Test("通知点击桥接：入队、一次性消费与清空")
    func coordinatorEnqueueTakeAndClear() {
        let coordinator = NotificationCoordinator.shared
        // 断言中途失败也不能把 shared 的待处理目标泄漏给后续用例
        defer { coordinator.clear() }
        coordinator.clear()
        #expect(coordinator.pendingDestination == nil)

        coordinator.enqueue(.openBudget)
        #expect(coordinator.pendingDestination == .openBudget)

        // 新目标覆盖旧的待处理目标
        coordinator.enqueue(.addEntry)
        #expect(coordinator.pendingDestination == .addEntry)

        // takePending() 取出后自动置 nil，不重复消费
        let taken = coordinator.takePending()
        #expect(taken == .addEntry)
        #expect(coordinator.pendingDestination == nil)
        #expect(coordinator.takePending() == nil)

        coordinator.enqueue(.recordWeight)
        coordinator.clear()
        #expect(coordinator.pendingDestination == nil)
    }

    @MainActor
    @Test("聊天面板打开时抑制前台聊天横幅")
    func suppressChatBannerWhenSheetOpen() {
        let coordinator = NotificationCoordinator.shared
        // 无论断言结果如何，结束都恢复 shared 的聊天面板开关
        defer { coordinator.isChatSheetOpen = false }
        coordinator.isChatSheetOpen = false
        #expect(!coordinator.shouldSuppressForegroundBanner(categoryIdentifier: NotificationCategoryID.chat))
        coordinator.isChatSheetOpen = true
        #expect(coordinator.shouldSuppressForegroundBanner(categoryIdentifier: NotificationCategoryID.chat))
        // 其它类别的横幅不受聊天面板影响
        #expect(!coordinator.shouldSuppressForegroundBanner(categoryIdentifier: NotificationCategoryID.budget))
        coordinator.isChatSheetOpen = false
    }

    // MARK: - 夹具

    private func makeRecurring(active: Bool = true, dayOfMonth: Int = 11,
                               amount: Decimal = 128) -> Recurring {
        Recurring(
            id: 1, type: .expense, amount: amount, categoryId: 2, categoryName: "房贷",
            categoryIcon: "house", categoryColor: "#FF0000", memberId: 1, memberNickname: "我",
            frequency: APIConstants.frequencyMonthly, dayOfMonth: dayOfMonth, dayOfWeek: nil,
            monthOfYear: nil, intervalDays: nil, note: nil, active: active,
            startDate: nil, endDate: nil, lastGeneratedOn: nil)
    }

    private func makeCreditBill(outstanding: Decimal = 3_200,
                                dueDate: String = "2026-12-20") -> CreditBill {
        CreditBill(
            accountId: 7, name: "招行信用卡", icon: "creditcard", statementDay: 5, dueDay: 20,
            statementDate: "2026-12-05", periodStart: "2026-11-06", dueDate: dueDate,
            daysUntilDue: 10, billed: 3_200, repaid: 0, outstanding: outstanding,
            unbilled: 120, balance: -3_320)
    }

    private func makeReceivable(outstanding: Decimal = 200,
                                expectedOn: String? = "2026-12-12") -> ReceivableListItem {
        ReceivableListItem(
            id: 3, version: 1, sourceEntryId: 9, kind: "REIMBURSE", counterparty: "同事小王",
            expectedAmount: 300, receivedAmount: 100, outstandingAmount: outstanding,
            expectedOn: expectedOn, note: nil, active: true, overdue: false, progress: "open",
            createdAt: Date(timeIntervalSince1970: 0), sourceAmount: 300,
            sourceCategoryName: "差旅", sourceOccurredOn: "2026-12-01",
            sourceMemberId: 1, sourceMemberNickname: "我")
    }

    private func makeCandidate(identifier: String, dueDate: String) -> BillReminderCandidate {
        BillReminderCandidate(
            identifier: identifier, dueDate: dueDate, title: "测试提醒", body: "测试正文",
            destination: .openRecurring, thread: NotificationThreadID.bills)
    }
}
