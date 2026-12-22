import Foundation
import Testing
@testable import FamilyBills

/// 离线写队列的重放分类与作用域隔离（FamilyBills/Core/Stores/OfflineQueue.swift）。
/// 分错的后果是不对称的：把「暂时失败」当成功会丢账，把它当「永久失败」则这笔账被移出队列、永远入不了账；
/// 作用域分错则会把 A 账号的账重放进 B 账号 / B 家庭 / B 服务器。
@Suite("离线写队列")
@MainActor
struct OfflineQueueTests {
    /// 每个用例用自己的一次性目录，不碰 App 真实的队列文件；返回目录供 defer 清理
    private func makeQueue(
        _ send: @escaping @MainActor (QueuedWrite) async throws -> Void
    ) -> (OfflineQueue, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FamilyBillsTests-" + UUID().uuidString, isDirectory: true)
        return (OfflineQueue(send: send, directory: directory), directory)
    }

    /// 用例结束时删除一次性目录（配合 defer 调用）
    private func removeTempDir(_ directory: URL) {
        try? FileManager.default.removeItem(at: directory)
    }

    private func write(_ id: String, scope: OfflineQueueScope? = nil) -> QueuedWrite {
        QueuedWrite(kind: .entry, queuedAt: Date(), enqueuerId: scope?.userId ?? 7, path: "/entries",
                    body: Data("{}".utf8), requestId: id, entryType: "EXPENSE",
                    amount: "12.00", note: "午饭",
                    serverOrigin: scope?.serverOrigin ?? "", familyId: scope?.familyId ?? 0)
    }

    /// 三个互不相同的作用域：换用户 / 换家庭 / 换服务器各一
    private func makeScopes() -> (userA: OfflineQueueScope, userB: OfflineQueueScope, familyB: OfflineQueueScope) {
        (OfflineQueueScope(serverOrigin: "https://a.example.com", familyId: 1, userId: 7),
         OfflineQueueScope(serverOrigin: "https://a.example.com", familyId: 1, userId: 9),
         OfflineQueueScope(serverOrigin: "https://a.example.com", familyId: 2, userId: 7))
    }

    private func apiError(_ status: Int, _ code: String) -> APIError {
        APIError(status: status, code: code, message: "服务端消息", existing: nil)
    }

    @Test("断网 / 401 / 429 / 5xx / 写锁被占：都是暂时的，保留队列下次再试")
    func transientFailuresKeepQueue() async throws {
        let transient = [
            APIError.network(writing: true),
            apiError(401, "UNAUTHENTICATED"),
            apiError(408, "REQUEST_TIMEOUT"),
            apiError(429, "TOO_MANY_REQUESTS"),
            apiError(500, "INTERNAL"),
            apiError(503, "UNAVAILABLE"),
            // 家庭写锁被对方占用：服务端原话是「操作繁忙，请稍后用同一请求重试」
            apiError(409, "OPERATION_BUSY"),
        ]
        for error in transient {
            let (queue, queueDir) = makeQueue { _ in throw error }
            defer { removeTempDir(queueDir) }
            try queue.enqueue(write("a"))
            let outcome = await queue.replay()
            #expect(outcome.synced == 0, "-status \(String(error.status)) \(error.code)")
            #expect(outcome.failures.isEmpty, "-status \(String(error.status)) \(error.code)")
            #expect(queue.pendingCount == 1, "status \(String(error.status)) \(error.code)")
            #expect(queue.failures.isEmpty, "status \(String(error.status)) \(error.code)")
        }
    }

    @Test("校验类 4xx（分类被删 / 字段非法等）：重放不会再成功，移出队列进失败卡")
    func permanentFailuresMoveToFailures() async throws {
        let (queue, queueDir) = makeQueue { _ in throw apiError(400, "CATEGORY_NOT_FOUND") }
        defer { removeTempDir(queueDir) }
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
        let (queue, queueDir) = makeQueue { _ in }
        defer { removeTempDir(queueDir) }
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
        let (queue, queueDir) = makeQueue { item in
            sent.append(item.requestId)
        }
        defer { removeTempDir(queueDir) }
        try queue.enqueue(write("1"))
        try queue.enqueue(write("2"))
        try queue.enqueue(write("3"))
        _ = await queue.replay()
        #expect(sent == ["1", "2", "3"])
    }

    @Test("暂时性失败之后的条目也不会被跳过处理：队列原样保留")
    func stopsAtTransientFailure() async throws {
        var attempts = 0
        let (queue, queueDir) = makeQueue { _ in
            attempts += 1
            throw apiError(409, "OPERATION_BUSY")
        }
        defer { removeTempDir(queueDir) }
        try queue.enqueue(write("1"))
        try queue.enqueue(write("2"))
        _ = await queue.replay()
        // 第一条遇到暂时性失败就停：第二条还没轮到，两条都还在队列里
        #expect(attempts == 1)
        #expect(queue.pendingCount == 2)
    }

    @Test("当前作用域可重放性：队列为空或含本作用域的项；别的作用域的项不阻塞重放")
    func belongsToCurrentReflectsScope() throws {
        let scopes = makeScopes()
        let (queue, queueDir) = makeQueue { _ in }
        defer { removeTempDir(queueDir) }
        queue.scopeProvider = { scopes.userA }
        #expect(queue.belongsToCurrent)
        try queue.enqueue(write("a", scope: scopes.userA))
        #expect(queue.belongsToCurrent)
        try queue.enqueue(write("b", scope: scopes.userB))
        // 混入了别的作用域的项：仍可重放（replay 会把它们原地跳过）
        #expect(queue.belongsToCurrent)
        // 换到别的用户：A 的项不再可见，只看得到 B 自己的那笔
        queue.scopeProvider = { scopes.userB }
        #expect(queue.visibleItems.map(\.requestId) == ["b"])
        #expect(queue.pendingCount == 1)
        #expect(queue.pendingTotal == 12)
        #expect(queue.belongsToCurrent)
    }

    @Test("别的作用域的项不阻塞当前作用域重放：原地跳过不删除，切回去后恢复并继续同步")
    func foreignScopeItemsSkippedInPlace() async throws {
        let scopes = makeScopes()
        let (queue, queueDir) = makeQueue { _ in }
        defer { removeTempDir(queueDir) }
        queue.scopeProvider = { scopes.userB }
        try queue.enqueue(write("a1", scope: scopes.userA)) // 别的账号的账，排在队首
        try queue.enqueue(write("b1", scope: scopes.userB))
        try queue.enqueue(write("a2", scope: scopes.userA))
        try queue.enqueue(write("b2", scope: scopes.userB))
        let outcome = await queue.replay()
        // 只重放 B 的两笔；A 的项原地保留（换回 A 再同步），不会卡死在队首
        #expect(outcome.synced == 2)
        #expect(queue.items.map(\.requestId) == ["a1", "a2"])
        #expect(queue.pendingCount == 0)
        // 切回 A：换成 A 的作用域（直接换闭包，闭包不再捕获可变变量）
        queue.scopeProvider = { scopes.userA }
        let again = await queue.replay()
        // 切回 A：之前保留的项恢复并同步
        #expect(again.synced == 2)
        #expect(queue.items.isEmpty)
    }

    @Test("换家庭 / 换服务器同样隔离：familyId 或服务器源不同就不重放、不可见")
    func familyAndServerIsolation() async throws {
        let scopes = makeScopes()
        let (queue, queueDir) = makeQueue { _ in }
        defer { removeTempDir(queueDir) }
        queue.scopeProvider = { scopes.familyB }
        try queue.enqueue(write("family-a", scope: scopes.userA))
        try queue.enqueue(write("family-b", scope: scopes.familyB))
        let outcome = await queue.replay()
        #expect(outcome.synced == 1)
        #expect(queue.items.map(\.requestId) == ["family-a"])
        // 换服务器（同账号同家庭）：旧服务器的项不重放（直接换闭包，不捕获可变变量）
        let serverB = OfflineQueueScope(serverOrigin: "https://b.example.com", familyId: 1, userId: 7)
        queue.scopeProvider = { serverB }
        let again = await queue.replay()
        #expect(again.synced == 0)
        #expect(queue.items.map(\.requestId) == ["family-a"])
        #expect(queue.visibleItems.isEmpty)
    }

    @Test("重放途中切换作用域：立即中止，在途项保留，不生成半途的失败卡")
    func midReplayScopeChangeAborts() async throws {
        let scopes = makeScopes()
        var currentScope = scopes.userA
        var flipped = false
        let (queue, queueDir) = makeQueue { _ in
            // 第一笔发出后立即换账号（模拟重放期间登出 / 换号）；只翻一次，让第二轮重放能跑完
            if !flipped {
                flipped = true
                currentScope = scopes.userB
            }
        }
        defer { removeTempDir(queueDir) }
        queue.scopeProvider = { currentScope }
        try queue.enqueue(write("a1", scope: scopes.userA))
        try queue.enqueue(write("a2", scope: scopes.userA))
        try queue.enqueue(write("a3", scope: scopes.userA))
        let outcome = await queue.replay()
        // 第一笔发出后作用域已变：计数不计、队列原样保留（requestId 幂等保证下次重放安全）
        #expect(outcome.synced == 0)
        #expect(outcome.failures.isEmpty)
        #expect(queue.items.count == 3)
        // 换回 A：恢复并继续同步
        currentScope = scopes.userA
        let again = await queue.replay()
        #expect(again.synced == 3)
        #expect(queue.items.isEmpty)
    }

    @Test("配额按作用域各 100 条：一个账号的滞留项不挤占别的账号")
    func perScopeQuota() throws {
        let scopes = makeScopes()
        let (queue, queueDir) = makeQueue { _ in }
        defer { removeTempDir(queueDir) }
        for index in 0..<OfflineQueue.maxItems {
            try queue.enqueue(write("a" + String(index), scope: scopes.userA))
        }
        // A 已占满 100 条：B 的第一笔仍能入队
        try queue.enqueue(write("b1", scope: scopes.userB))
        #expect(queue.items.count == OfflineQueue.maxItems + 1)
        #expect(throws: QueueError.limitReached) {
            try queue.enqueue(write("a-extra", scope: scopes.userA))
        }
    }

    @Test("入队校验：requestId 为空或同作用域内重复直接拒绝（防回滚误删别人的账）")
    func enqueueRejectsInvalidRequestID() throws {
        let scopes = makeScopes()
        let (queue, queueDir) = makeQueue { _ in }
        defer { removeTempDir(queueDir) }
        #expect(throws: QueueError.invalidRequest) {
            try queue.enqueue(write("", scope: scopes.userA))
        }
        try queue.enqueue(write("dup", scope: scopes.userA))
        #expect(throws: QueueError.invalidRequest) {
            try queue.enqueue(write("dup", scope: scopes.userA))
        }
        // 重复 requestId 只在「同作用域」内拒绝：不同账号 / 家庭的幂等键互不相干
        try queue.enqueue(write("dup", scope: scopes.userB))
        #expect(queue.items.count == 2)
    }

    @Test("队列落盘：重新打开后还在")
    func persistsAcrossReopen() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FamilyBillsTests-" + UUID().uuidString, isDirectory: true)
        defer { removeTempDir(directory) }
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

    @Test("旧版本落盘的队列 JSON（没有 serverOrigin / familyId）能解码，历史账目不丢")
    func legacyJSONDecodesWithDefaults() throws {
        let json = """
        [{"kind":"entry","queuedAt":"2026-01-02T03:04:05.000+08:00","enqueuerId":7,"path":"/entries",
          "body":"e30=","requestId":"legacy-1","entryType":"EXPENSE","amount":"12.00","note":"午饭"}]
        """
        let decoded = try APIJSON.makeDecoder().decode([QueuedWrite].self, from: Data(json.utf8))
        #expect(decoded.count == 1)
        #expect(decoded[0].requestId == "legacy-1")
        #expect(decoded[0].serverOrigin == "")
        #expect(decoded[0].familyId == 0)
        #expect(decoded[0].enqueuerId == 7)
    }

    @Test("新字段编解码往返：serverOrigin 归一化后保留，familyId 不丢")
    func roundTripKeepsScope() throws {
        let scope = OfflineQueueScope(serverOrigin: "HTTPS://A.Example.COM:443/", familyId: 3, userId: 7)
        let item = write("rt", scope: scope)
        let data = try APIJSON.makeEncoder().encode([item])
        let decoded = try APIJSON.makeDecoder().decode([QueuedWrite].self, from: data)
        #expect(decoded[0].serverOrigin == "https://a.example.com")
        #expect(decoded[0].familyId == 3)
        #expect(decoded[0].enqueuerId == 7)
    }

    @Test("服务器源归一化：大小写与默认端口折算一致；base path 不同的服务器不混用")
    func normalizesServerOrigin() {
        #expect(OfflineQueueScope.normalizeServerOrigin("HTTPS://A.Example.COM:443/") == "https://a.example.com")
        #expect(OfflineQueueScope.normalizeServerOrigin("http://a.example.com:80/api") == "http://a.example.com/api")
        #expect(OfflineQueueScope.normalizeServerOrigin("https://a.example.com:8443/api") == "https://a.example.com:8443/api")
        #expect(OfflineQueueScope.normalizeServerOrigin("https://a.example.com")
                != OfflineQueueScope.normalizeServerOrigin("https://a.example.com:8443"))
        #expect(OfflineQueueScope.normalizeServerOrigin("https://a.example.com/app")
                != OfflineQueueScope.normalizeServerOrigin("https://a.example.com"))
    }

    @Test("失败卡攒满后继续出队：每进一张新卡就轮换掉最旧的一张，后面的账目照常处理")
    func failureCapRotatesOldestAndKeepsDraining() async throws {
        let (queue, queueDir) = makeQueue { _ in throw apiError(400, "CATEGORY_NOT_FOUND") }
        defer { removeTempDir(queueDir) }
        // 第一轮：攒 19 条历史失败（上限 20 还差 1 条，全部能出队进失败卡）
        for index in 0..<19 {
            try queue.enqueue(write("old" + String(index)))
        }
        let first = await queue.replay()
        #expect(first.synced == 0)
        #expect(first.failures.count == 19)
        #expect(queue.pendingCount == 0)

        // 第二轮：再入队 3 条，全部永久失败。new1 进卡后正好到上限；
        // new2 / new3 进卡时各轮换掉一张最旧的（old18、old17），重放不停、队列清空。
        // 这里不照 Web 的「满即停止」：停下会让队头一张永久失败的账目堵死后面的账目（代价是最旧的失败卡被挤掉）
        try queue.enqueue(write("new1"))
        try queue.enqueue(write("new2"))
        try queue.enqueue(write("new3"))
        let second = await queue.replay()
        #expect(second.synced == 0)
        #expect(second.failures.map(\.item.requestId) == ["new1", "new2", "new3"])
        #expect(queue.pendingCount == 0)
        // 失败卡保持上限：3 张新卡在前，其后是最新的 17 张历史失败（old0 … old16）
        #expect(queue.failures.count == OfflineQueue.maxFailures)
        #expect(queue.failures.map(\.item.requestId)
            == ["new1", "new2", "new3"] + (0..<17).map { "old" + String($0) })
    }

    @Test("失败卡攒满轮换最旧的出去：排在永久失败后面的有效账目不被队头阻塞")
    func failureRotationDoesNotBlockValidItems() async throws {
        var sent: [String] = []
        // 第一轮全是 old*（全部失败），第二轮只有「bad」失败、「good」成功：
        // 闭包直接按 requestId 判定，不捕获可变变量（避开 sendable 捕获后再改写的警告）
        let (queue, queueDir) = makeQueue { item in
            if item.requestId.hasPrefix("old") || item.requestId == "bad" {
                throw apiError(400, "CATEGORY_NOT_FOUND")
            }
            sent.append(item.requestId)
        }
        defer { removeTempDir(queueDir) }

        // 第一轮：攒满 20 张失败卡（maxFailures 上限）
        for index in 0..<OfflineQueue.maxFailures {
            try queue.enqueue(write("old" + String(index)))
        }
        let first = await queue.replay()
        #expect(first.synced == 0)
        #expect(queue.failures.count == OfflineQueue.maxFailures)
        #expect(queue.pendingCount == 0)

        // 第二轮：1 条永久失败 + 1 条正常账目。第 21 张失败卡触发轮换，
        // 重放继续推进，「good」不被队头阻塞、照常出账
        try queue.enqueue(write("bad"))
        try queue.enqueue(write("good"))
        let second = await queue.replay()
        #expect(sent == ["good"])
        #expect(second.failures.count == 1)
        #expect(second.failures.first?.item.requestId == "bad")
        #expect(queue.pendingCount == 0)
        #expect(queue.failures.count == OfflineQueue.maxFailures)
        // 轮换恰好腾出一张旧卡：bad 的卡在内，旧卡剩 maxFailures - 1 张
        let oldRemaining = queue.failures.map(\.item.requestId).filter { $0.hasPrefix("old") }
        #expect(oldRemaining.count == OfflineQueue.maxFailures - 1)
        #expect(queue.failures.contains { $0.item.requestId == "bad" })
    }

    @Test("失败卡按作用域各自轮换：B 攒卡挤掉的是 B 自己的，不碰 A 的历史卡")
    func perScopeFailureRotation() async throws {
        let scopes = makeScopes()
        let (queue, queueDir) = makeQueue { _ in throw apiError(400, "CATEGORY_NOT_FOUND") }
        defer { removeTempDir(queueDir) }
        queue.scopeProvider = { scopes.userA }

        // 第一轮（A）：攒 19 张 A 的失败卡（离上限 20 还差 1 张）
        for index in 0..<19 {
            try queue.enqueue(write("a" + String(index), scope: scopes.userA))
        }
        let aResult = await queue.replay()
        #expect(aResult.synced == 0)
        #expect(queue.failures.count == 19)

        // 第二轮（B）：B 的 3 条全部永久失败。B 作用域里没有历史卡，3 张远不到上限——
        // 不触发轮换，A 的 19 张原样保留（B 的失败不能挤占 A 的失败卡）；
        // 切作用域直接换闭包（不捕获可变变量）
        queue.scopeProvider = { scopes.userB }
        for index in 0..<3 {
            try queue.enqueue(write("b" + String(index), scope: scopes.userB))
        }
        let bResult = await queue.replay()
        #expect(bResult.synced == 0)
        #expect(queue.failures.count == 22)
        let aCards = queue.failures.filter { $0.item.enqueuerId == scopes.userA.userId }
        let bCards = queue.failures.filter { $0.item.enqueuerId == scopes.userB.userId }
        #expect(aCards.count == 19)
        #expect(bCards.map(\.item.requestId) == ["b0", "b1", "b2"])

        // 第三轮（回到 A）：再失败 2 条触发 A 的轮换。挤掉的必须是 A 自己的卡（a18），
        // B 的 3 张一张不动
        queue.scopeProvider = { scopes.userA }
        try queue.enqueue(write("a19", scope: scopes.userA))
        try queue.enqueue(write("a20", scope: scopes.userA))
        let again = await queue.replay()
        #expect(again.synced == 0)
        #expect(queue.failures.count == 23)
        let aAfter = queue.failures.filter { $0.item.enqueuerId == scopes.userA.userId }
        #expect(aAfter.count == 20)
        #expect(!aAfter.contains { $0.item.requestId == "a18" })
        #expect(aAfter.contains { $0.item.requestId == "a0" })
        #expect(aAfter.contains { $0.item.requestId == "a20" })
        #expect(queue.failures.filter { $0.item.enqueuerId == scopes.userB.userId }.map(\.item.requestId)
            == ["b0", "b1", "b2"])
    }

    @Test("403 / 404 / 405：权限或路径问题停在队列里保队，不进失败卡")
    func authzAndRoutingErrorsPauseAndKeep() async throws {
        for status in [403, 404, 405] {
            let (queue, queueDir) = makeQueue { _ in throw apiError(status, "NOT_ALLOWED") }
            defer { removeTempDir(queueDir) }
            try queue.enqueue(write("first"))
            try queue.enqueue(write("second"))
            let outcome = await queue.replay()
            // 重放必然再失败：停止保队而不是刷失败卡——升级客户端 / 换回有权限的账号后还能同步
            #expect(outcome.synced == 0, "status \(String(status))")
            #expect(outcome.failures.isEmpty, "status \(String(status))")
            #expect(queue.pendingCount == 2, "status \(String(status))")
            #expect(queue.failures.isEmpty, "status \(String(status))")
        }
    }

    @Test("没有历史失败卡时一次重放里 25 条全部永久失败：只留最新 20 张，轮换掉的是最旧的 5 张")
    func rotationKeepsNewestWhenNoStoredFailures() async throws {
        let (queue, queueDir) = makeQueue { _ in throw apiError(400, "CATEGORY_NOT_FOUND") }
        defer { removeTempDir(queueDir) }
        // 离线队列单作用域上限 100 条，25 条可以一次入队
        for index in 0..<25 {
            try queue.enqueue(write("f" + String(index)))
        }
        let result = await queue.replay()
        #expect(result.synced == 0)
        // 重放结果里的失败卡也是轮换之后的：不会超过上限
        #expect(result.failures.count == OfflineQueue.maxFailures)
        #expect(queue.pendingCount == 0)
        // 留下的是最新的 20 张（f5 … f24），按发生顺序排列；最旧的 f0 … f4 被轮换掉
        #expect(queue.failures.count == OfflineQueue.maxFailures)
        #expect(queue.failures.map(\.item.requestId) == (5..<25).map { "f" + String($0) })
    }

    @Test("落盘文件损坏：先备份成 .corrupt 再按空队列重建，数据不静默丢失")
    func corruptQueueFileBackedUpAsCorrupt() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FamilyBillsTests-" + UUID().uuidString, isDirectory: true)
        defer { removeTempDir(directory) }
        let queueURL = directory.appendingPathComponent("pending-writes.json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("not-json{{".utf8).write(to: queueURL)

        let queue = OfflineQueue(send: { _ in }, directory: directory)
        #expect(queue.items.isEmpty)
        #expect(queue.pendingCount == 0)
        let backup = queueURL.appendingPathExtension("corrupt")
        #expect(FileManager.default.fileExists(atPath: backup.path))
        // 备份内容就是原损坏文件
        #expect(try Data(contentsOf: backup) == Data("not-json{{".utf8))
    }
}
