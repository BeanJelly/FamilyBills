import Foundation
import Testing
@testable import FamilyBills

/// 离线写队列的重放分类（FamilyBills/Core/Stores/OfflineQueue.swift）。
/// 分错的后果是不对称的：把「暂时失败」当成功会丢账，把它当「永久失败」则这笔账被移出队列、永远入不了账。
@Suite("离线写队列")
@MainActor
struct OfflineQueueTests {
    /// 每个用例用自己的一次性目录，不碰 App 真实的队列文件
    private func makeQueue(
        _ send: @escaping @MainActor (QueuedWrite) async throws -> Void
    ) -> OfflineQueue {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FamilyBillsTests-" + UUID().uuidString, isDirectory: true)
        return OfflineQueue(send: send, directory: directory)
    }

    private func write(_ id: String) -> QueuedWrite {
        QueuedWrite(kind: .entry, queuedAt: Date(), enqueuerId: 7, path: "/entries",
                    body: Data("{}".utf8), requestId: id, entryType: "EXPENSE",
                    amount: "12.00", note: "午饭")
    }

    private func apiError(_ status: Int, _ code: String) -> APIError {
        APIError(status: status, code: code, message: "服务端消息", existing: nil)
    }

    @Test("断网 / 401 / 429 / 5xx / 写锁被占：都是暂时的，保留队列下次再试")
    func transientFailuresKeepQueue() async throws {
        let transient = [
            APIError.network(writing: true),
            apiError(401, "UNAUTHENTICATED"),
            apiError(429, "TOO_MANY_REQUESTS"),
            apiError(500, "INTERNAL"),
            apiError(503, "UNAVAILABLE"),
            // 家庭写锁被对方占用：服务端原话是「操作繁忙，请稍后用同一请求重试」
            apiError(409, "OPERATION_BUSY"),
        ]
        for error in transient {
            let queue = makeQueue { _ in throw error }
            try queue.enqueue(write("a"))
            let outcome = await queue.replay()
            #expect(outcome.synced == 0, "-status \(error.status) \(error.code)")
            #expect(outcome.failures.isEmpty, "-status \(error.status) \(error.code)")
            #expect(queue.pendingCount == 1, "status \(error.status) \(error.code)")
            #expect(queue.failures.isEmpty, "status \(error.status) \(error.code)")
        }
    }

    @Test("校验类 4xx（分类被删 / 字段非法等）：重放不会再成功，移出队列进失败卡")
    func permanentFailuresMoveToFailures() async throws {
        let queue = makeQueue { _ in throw apiError(400, "CATEGORY_NOT_FOUND") }
        try queue.enqueue(write("a"))
        try queue.enqueue(write("b"))
        let outcome = await queue.replay()
        #expect(outcome.synced == 0)
        #expect(outcome.failures.count == 2)
        #expect(queue.pendingCount == 0)
        #expect(queue.failures.map(\.item.requestId) == ["a", "b"])
        #expect(queue.failures.first?.message == "服务端消息")
    }

    @Test("成功的出队；队列空了再重放什么也不做")
    func syncedItemsLeaveQueue() async throws {
        let queue = makeQueue { _ in }
        try queue.enqueue(write("a"))
        try queue.enqueue(write("b"))
        let first = await queue.replay()
        #expect(first.synced == 2)
        #expect(queue.pendingCount == 0)
        let again = await queue.replay()
        #expect(again.synced == 0)
        #expect(again.failures.isEmpty)
    }

    @Test("重放按入队顺序逐条发送")
    func replaysInOrder() async throws {
        var sent: [String] = []
        let queue = makeQueue { item in
            sent.append(item.requestId)
        }
        try queue.enqueue(write("1"))
        try queue.enqueue(write("2"))
        try queue.enqueue(write("3"))
        _ = await queue.replay()
        #expect(sent == ["1", "2", "3"])
    }

    @Test("暂时性失败之后的条目也不会被跳过处理：队列原样保留")
    func stopsAtTransientFailure() async throws {
        var attempts = 0
        let queue = makeQueue { _ in
            attempts += 1
            throw apiError(409, "OPERATION_BUSY")
        }
        try queue.enqueue(write("1"))
        try queue.enqueue(write("2"))
        _ = await queue.replay()
        // 第一条遇到暂时性失败就停：第二条还没轮到，两条都还在队列里
        #expect(attempts == 1)
        #expect(queue.pendingCount == 2)
    }

    @Test("队列绑定录入者：换账号后不能同步别人的队列")
    func queueBelongsToEnqueuer() throws {
        let queue = makeQueue { _ in }
        #expect(queue.belongsToCurrent(userId: 1))
        try queue.enqueue(write("a"))
        #expect(queue.belongsToCurrent(userId: 7))
        #expect(!queue.belongsToCurrent(userId: 8))
        #expect(!queue.belongsToCurrent(userId: nil))
    }

    @Test("队列落盘：重新打开后还在")
    func persistsAcrossReopen() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FamilyBillsTests-" + UUID().uuidString, isDirectory: true)
        do {
            let queue = OfflineQueue(send: { _ in }, directory: directory)
            try queue.enqueue(write("a"))
            try queue.enqueue(write("b"))
        }
        let reopened = OfflineQueue(send: { _ in }, directory: directory)
        #expect(reopened.pendingCount == 2)
        #expect(reopened.items.map(\.requestId) == ["a", "b"])
        #expect(reopened.pendingTotal == 24)
        let outcome = await reopened.replay()
        #expect(outcome.synced == 2)
    }

    @Test("失败卡攒满上限就停止出队：剩余队列保留，历史失败不被挤掉")
    func failureCapStopsDrainingQueue() async throws {
        let queue = makeQueue { _ in throw apiError(400, "CATEGORY_NOT_FOUND") }
        // 第一轮：攒 19 条历史失败（上限 20 还差 1 条，全部能出队进失败卡）
        for index in 0..<19 {
            try queue.enqueue(write("old" + String(index)))
        }
        let first = await queue.replay()
        #expect(first.synced == 0)
        #expect(first.failures.count == 19)
        #expect(queue.pendingCount == 0)

        // 第二轮：再入队 3 条。第 1 条出队进失败卡后达到上限，
        // 后 2 条必须原样保留——继续出队会在合并时把历史失败挤掉（永久丢账）
        try queue.enqueue(write("new1"))
        try queue.enqueue(write("new2"))
        try queue.enqueue(write("new3"))
        let second = await queue.replay()
        #expect(second.failures.count == 1)
        #expect(second.failures.first?.item.requestId == "new1")
        #expect(queue.pendingCount == 2)
        #expect(queue.failures.count == OfflineQueue.maxFailures)
        #expect(queue.failures.first?.item.requestId == "new1")
        // 19 条历史失败一条不少，且仍按原顺序排在队尾
        let oldIDs = queue.failures.map(\.item.requestId).filter { $0.hasPrefix("old") }
        #expect(oldIDs == (0..<19).map { "old" + String($0) })
    }
}
