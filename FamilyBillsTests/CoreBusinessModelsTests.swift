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
    @Test("OfflineQueue 按用户 ID 过滤可见队列与失败卡，防止跨账号泄露")
    func offlineQueueUserIsolation() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FamilyBillsQueueIsolation-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let queue = OfflineQueue(send: { @MainActor _ in
            throw APIError(status: 400, code: "INVALID", message: "校验失败", existing: nil)
        }, directory: dir)

        try queue.enqueue(QueuedWrite(
            kind: .entry, queuedAt: Date(), enqueuerId: 101, path: "/entries",
            body: Data("{}".utf8), requestId: "r1", entryType: "EXPENSE", amount: "50.00", note: "A 的账"
        ))
        try queue.enqueue(QueuedWrite(
            kind: .entry, queuedAt: Date(), enqueuerId: 202, path: "/entries",
            body: Data("{}".utf8), requestId: "r2", entryType: "EXPENSE", amount: "80.00", note: "B 的账"
        ))

        #expect(queue.visibleItems(for: 101).map(\.requestId) == ["r1"])
        #expect(queue.pendingCount(for: 101) == 1)
        #expect(queue.pendingTotal(for: 101) == 50)
        #expect(queue.visibleItems(for: 202).map(\.requestId) == ["r2"])
        #expect(queue.visibleItems(for: 999).isEmpty)

        _ = await queue.replay()
        #expect(queue.visibleFailures(for: 101).count == 1)
        #expect(queue.visibleFailures(for: 202).count == 1)
        #expect(queue.visibleFailures(for: 999).isEmpty)
    }

    @Test("Money.compactFormatted 省略整数 .00 保留千分位与小数")
    func compactFormattedMoney() {
        #expect(Money.compactFormatted(1200) == "1,200")
        #expect(Money.compactFormatted(Decimal(string: "1234.50", locale: nil) ?? 0) == "1,234.50")
    }

    @Test("通知顺延触发标记与去重键，以及 HealthKit 同步标识稳定")
    func notificationScheduleAndHealthSyncID() {
        let pastDue = "2026-01-02"
        let now = LedgerDate.parse("2026-01-01")?.addingTimeInterval(10 * 3_600) ?? Date()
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
