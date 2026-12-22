import Foundation
import Testing
@testable import FamilyBills

private struct MockOrderedRow: Identifiable, Equatable, Sendable {
    let id: Int
    let title: String
}

/// 核心公共原语与跨账号安全隔离测试
@Suite("核心原语与跨账号隔离")
struct CoreBusinessModelsTests {
    @Test("GenerationGate 正确递增与判定最新令牌")
    func generationGateBehavior() {
        var gate = GenerationGate()
        let first = gate.next()
        #expect(gate.isCurrent(first))
        let second = gate.next()
        #expect(!gate.isCurrent(first))
        #expect(gate.isCurrent(second))
        gate.invalidate()
        #expect(!gate.isCurrent(second))
    }

    @Test("OrderedPageMerger 遇重复 ID 原地更新并保持原有顺序")
    func orderedPageMergerUpdatesInPlace() {
        let existing = [MockOrderedRow(id: 1, title: "旧1"), MockOrderedRow(id: 2, title: "旧2")]
        let incoming = [MockOrderedRow(id: 2, title: "新2"), MockOrderedRow(id: 3, title: "新3")]
        let merged = OrderedPageMerger.merge(existing: existing, incoming: incoming)
        #expect(merged == [
            MockOrderedRow(id: 1, title: "旧1"),
            MockOrderedRow(id: 2, title: "新2"),
            MockOrderedRow(id: 3, title: "新3"),
        ])
    }

    @MainActor
    @Test("DataRevisions 按领域定向递增，不干扰无关领域")
    func dataRevisionsTargetedBump() {
        let revisions = DataRevisions()
        revisions.bump(.budget)
        #expect(revisions.all == 1)
        #expect(revisions.budget == 1)
        #expect(revisions.entries == 0)
        #expect(revisions.goals == 0)

        revisions.bump(.entriesAndAccounts)
        #expect(revisions.all == 2)
        #expect(revisions.entries == 1)
        #expect(revisions.accounts == 1)
        #expect(revisions.budget == 1)
    }

    @MainActor
    @Test("OfflineQueue 按 (服务器, 家庭, 用户) 作用域过滤可见队列与失败卡，防止跨账号泄露")
    func offlineQueueUserIsolation() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FamilyBillsQueueIsolation-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let scopeA = OfflineQueueScope(serverOrigin: "https://a.example.com", familyId: 1, userId: 101)
        let scopeB = OfflineQueueScope(serverOrigin: "https://a.example.com", familyId: 1, userId: 202)
        let queue = OfflineQueue(send: { @MainActor _ in
            throw APIError(status: 400, code: "INVALID", message: "校验失败", existing: nil)
        }, directory: dir)
        queue.scopeProvider = { scopeA }

        try queue.enqueue(QueuedWrite(
            kind: .entry, queuedAt: Date(), enqueuerId: 101, path: "/entries",
            body: Data("{}".utf8), requestId: "r1", entryType: "EXPENSE", amount: "50.00", note: "A 的账",
            serverOrigin: scopeA.serverOrigin, familyId: scopeA.familyId
        ))
        try queue.enqueue(QueuedWrite(
            kind: .entry, queuedAt: Date(), enqueuerId: 202, path: "/entries",
            body: Data("{}".utf8), requestId: "r2", entryType: "EXPENSE", amount: "80.00", note: "B 的账",
            serverOrigin: scopeB.serverOrigin, familyId: scopeB.familyId
        ))

        #expect(queue.visibleItems.map(\.requestId) == ["r1"])
        #expect(queue.pendingCount == 1)
        #expect(queue.pendingTotal == 50)

        // 只重放当前作用域的项：A 的进失败卡，B 的原地保留
        _ = await queue.replay()
        #expect(queue.visibleFailures.count == 1)
        #expect(queue.items.map(\.requestId) == ["r2"])

        queue.scopeProvider = { scopeB }
        #expect(queue.visibleItems.map(\.requestId) == ["r2"])
        #expect(queue.pendingCount == 1)
        #expect(queue.pendingTotal == 80)
        #expect(queue.visibleFailures.isEmpty)

        // 未登录（提供者返回 nil）：什么都不显示，也不误清任何作用域的账
        queue.scopeProvider = { nil }
        #expect(queue.visibleItems.isEmpty)
        #expect(queue.visibleFailures.isEmpty)
        #expect(queue.items.count == 1)
    }

    @Test("Money.compactFormatted 省略整数 .00 保留千分位与小数")
    func compactFormattedMoney() {
        #expect(Money.compactFormatted(1200) == "1,200")
        #expect(Money.compactFormatted(Decimal(string: "1234.50", locale: nil) ?? 0) == "1,234.50")
        // 0 与小数值：".00" 一律剥掉，非整小数位原样保留
        #expect(Money.compactFormatted(0) == "0")
        #expect(Money.compactFormatted(Decimal(string: "0.004", locale: nil) ?? 0) == "0")
        #expect(Money.compactFormatted(Decimal(string: "-0.004", locale: nil) ?? 0) == "0")
        #expect(Money.compactFormatted(Decimal(string: "12.5", locale: nil) ?? 0) == "12.50")
        // 负数：负号在千分位串之前，整数负数同样剥掉 ".00"
        #expect(Money.compactFormatted(Decimal(string: "-1234.5", locale: nil) ?? 0) == "-1,234.50")
        #expect(Money.compactFormatted(-1200) == "-1,200")
        // 四舍五入口径（NSDecimalRound .plain：正好一半远离零）在格式化之前发生
        #expect(Money.compactFormatted(Decimal(string: "1234.567", locale: nil) ?? 0) == "1,234.57")
        #expect(Money.compactFormatted(Decimal(string: "2.675", locale: nil) ?? 0) == "2.68")
        #expect(Money.compactFormatted(Decimal(string: "-2.675", locale: nil) ?? 0) == "-2.68")
        // 千分位分组在大数值上照常工作
        #expect(Money.compactFormatted(1234567) == "1,234,567")
        // NaN 兜底成 0（roundedParts 对 NaN / 无穷返回 0 串）
        #expect(Money.compactFormatted(Decimal.nan) == "0")
    }

    @Test("余额文本严格解析：千分位 / 科学计数法 / nan / 多位小数一律拒绝，防静默截断")
    func balanceTextStrictParsing() {
        #expect(AccountService.parseBalanceText("1234.56") == Money.parse("1234.56"))
        #expect(AccountService.parseBalanceText(" -3.5 ") == Money.parse("-3.5"))
        #expect(AccountService.parseBalanceText("0") == 0)
        #expect(AccountService.parseBalanceText("") == nil)
        #expect(AccountService.parseBalanceText("1,234.56") == nil)
        #expect(AccountService.parseBalanceText("100abc") == nil)
        #expect(AccountService.parseBalanceText("nan") == nil)
        #expect(AccountService.parseBalanceText("1e5") == nil)
        #expect(AccountService.parseBalanceText("1.234") == nil)
    }

    @Test("通知顺延触发标记与去重键，以及 HealthKit 同步标识稳定")
    func notificationScheduleAndHealthSyncID() throws {
        let pastDue = "2026-01-02"
        let now = try #require(LedgerDate.parse("2026-01-01")?.addingTimeInterval(10 * 3_600))
        let schedule = NotificationPayloadBuilder.billTriggerSchedule(dueDate: pastDue, now: now)
        #expect(schedule?.isDeferred == true)

        let futureSchedule = NotificationPayloadBuilder.billTriggerSchedule(dueDate: "2026-01-05", now: now)
        #expect(futureSchedule?.isDeferred == false)
        #expect(futureSchedule?.components.day == 4)
        #expect(futureSchedule?.components.hour == 9)

        let deferredKey = NotificationPayloadBuilder.billDeferredKey(
            identifier: "fb.bill.recurring.1", dueDate: "2026-01-02", today: "2026-01-01")
        #expect(deferredKey == "fb.bill.deferred.2026-01-01.2026-01-02.fb.bill.recurring.1")
        #expect(HealthWeightService.syncIdentifier(for: "2026-05-01") == "familybills.weight.2026-05-01")
    }
}
