import Foundation

enum QueuedKind: String, Codable, Hashable, Sendable { case entry, transfer }

struct QueuedWrite: Codable, Identifiable, Hashable, Sendable {
    var id: String { requestId }
    let kind: QueuedKind
    let queuedAt: Date
    /// 入队时的登录用户 id（requestId 幂等键含 created_by，换账号不得重放）
    let enqueuerId: Int
    /// "/entries" 或 "/transfers"
    let path: String
    /// 首次提交的原始 JSON；重放时原样 POST（Codable 对 Data 默认 base64 编解码）
    let body: Data
    let requestId: String
    /// 以下三项仅用于列表展示
    let entryType: String?
    let amount: String
    let note: String
}

enum QueueError: LocalizedError, Equatable, Sendable {
    case limitReached
    case storageFailed

    var errorDescription: String? {
        switch self {
        case .limitReached:
            return "待同步离线记账已达上限（\(String(OfflineQueue.maxItems)) 笔），请联网同步后再记。"
        case .storageFailed:
            return "本地存储空间不足，无法暂存离线记账，请清理空间或联网后重试。"
        }
    }
}

struct QueuedFailure: Identifiable, Hashable, Sendable {
    var id: String { item.requestId + "-" + String(index) }
    let index: Int
    let item: QueuedWrite
    let message: String
}

/// 失败卡需要持久化到 Application Support（契约未标 Codable，成员全部 Codable，合成即可）
extension QueuedFailure: Codable {}

struct ReplayResult: Hashable, Sendable {
    var synced: Int = 0
    var failures: [QueuedFailure] = []
}

/// 离线写队列：断网时新增的收支/转账暂存 Application Support，联网后按 FIFO 串行重放——
/// 幂等由后端 requestId 通道保证（账目 UNIQUE(family,created_by,request_id) / transfer_submission 主键），
/// 重放成功出队、重复重放命中唯一键不重复入账、单项校验失败（4xx）出队进失败卡片人工裁决。
/// 范围收敛：仅离线「新增」；编辑/删除带乐观锁 version 必然失配，不进队列。
@MainActor
@Observable
final class OfflineQueue {
    nonisolated static let maxItems = 100
    nonisolated static let maxFailures = 20

    /// 异步闭包类型必须显式标 @MainActor：闭包在主线程上下文创建，转成非隔离的 async 函数类型会「loses global actor」编译失败
    private let send: @MainActor (QueuedWrite) async throws -> Void
    /// 队列文件所在目录；nil = 默认的 Application Support 目录（单元测试指到临时目录，不碰真实队列）
    @ObservationIgnored private let directory: URL?

    private(set) var items: [QueuedWrite] = []
    private(set) var failures: [QueuedFailure] = []
    private(set) var isReplaying = false

    @ObservationIgnored private var failureCounter = 0

    /// send：实际发起请求（由 AppModel 注入，调用 api.requestEmpty(.post, item.path, body: item.body)）
    init(send: @escaping @MainActor (QueuedWrite) async throws -> Void, directory: URL? = nil) {
        self.send = send
        self.directory = directory
        items = OfflineQueue.readItems(from: queueURL)
        failures = OfflineQueue.readFailures(from: failuresURL)
        failureCounter = (failures.map { $0.index }.max() ?? -1) + 1
    }

    /// 全部待同步笔数
    var pendingCount: Int { items.count }

    /// 全部待同步金额合计（只累计 entry 类型；转账不是收支，不计入）
    var pendingTotal: Decimal {
        Self.sumEntryAmount(items)
    }

    /// 仅返回归属指定用户的待同步项（防止切换账号后界面暴露前账号的金额与备注）
    func visibleItems(for userId: Int?) -> [QueuedWrite] {
        guard let userId else { return [] }
        return items.filter { $0.enqueuerId == userId }
    }

    /// 仅返回归属指定用户的失败卡（防止换账号后查看或误删前账号的失败记录）
    func visibleFailures(for userId: Int?) -> [QueuedFailure] {
        guard let userId else { return [] }
        return failures.filter { $0.item.enqueuerId == userId }
    }

    func pendingCount(for userId: Int?) -> Int {
        visibleItems(for: userId).count
    }

    func pendingTotal(for userId: Int?) -> Decimal {
        Self.sumEntryAmount(visibleItems(for: userId))
    }

    /// 入队：超上限抛 QueueError.limitReached；落盘失败回滚内存并抛 QueueError.storageFailed，杜绝静默丢账
    func enqueue(_ item: QueuedWrite) throws {
        guard items.count < OfflineQueue.maxItems else { throw QueueError.limitReached }
        items.append(item)
        do {
            try persistItems()
        } catch {
            items.removeAll { $0.requestId == item.requestId }
            throw QueueError.storageFailed
        }
    }

    /// 队列为空或全部属于当前用户：换账号后不重放（提示换回原账号同步）
    func belongsToCurrent(userId: Int?) -> Bool {
        items.isEmpty || items.allSatisfy { $0.enqueuerId == userId }
    }

    func dismissFailure(id: String) {
        failures.removeAll { $0.id == id }
        try? persistFailures()
    }

    /// 串行重放（FIFO）：成功/幂等命中 → 出队；4xx 校验类 → 出队进失败卡片；
    /// 断网（status 0）/ 401 / 429 / 5xx → 停止保队；重入直接返回空结果。
    func replay() async -> ReplayResult {
        if isReplaying { return ReplayResult() }
        isReplaying = true
        defer { isReplaying = false }
        var newFailures: [QueuedFailure] = []
        var synced = 0
        var dirtySincePersist = 0
        while !items.isEmpty {
            let item = items[0]
            do {
                try await send(item)
                synced += 1
                removeByRequestIDInMemory(item.requestId)
                dirtySincePersist += 1
                // 每 5 笔检查点落盘一次，避免 50 笔重放造成 50 次主线程同步写盘（requestId 幂等保证重复安全）
                if dirtySincePersist >= 5 {
                    try? persistItems()
                    dirtySincePersist = 0
                }
            } catch {
                let status = (error as? APIError)?.status ?? 0
                if status == 0 { break }
                let busy = (error as? APIError)?.code == "OPERATION_BUSY"
                if status == 401 || status == 429 || status >= 500 || busy { break }
                if failures.count + newFailures.count >= OfflineQueue.maxFailures { break }
                let message = (error as? APIError)?.message ?? "同步失败"
                newFailures.append(QueuedFailure(index: failureCounter, item: item, message: message))
                failureCounter += 1
                removeByRequestIDInMemory(item.requestId)
                dirtySincePersist += 1
            }
        }
        if dirtySincePersist > 0 {
            try? persistItems()
        }
        if !newFailures.isEmpty {
            failures = Array((newFailures + failures).prefix(OfflineQueue.maxFailures))
            try? persistFailures()
        }
        return ReplayResult(synced: synced, failures: newFailures)
    }

    func clear() {
        items = []
        failures = []
        try? FileManager.default.removeItem(at: queueURL)
        try? FileManager.default.removeItem(at: failuresURL)
    }

    // MARK: - 内部实现

    private static func sumEntryAmount(_ list: [QueuedWrite]) -> Decimal {
        list.filter { $0.kind == .entry }
            .reduce(Decimal(0)) { total, item in total + (Money.parse(item.amount) ?? 0) }
    }

    /// 按 requestId 出队（仅改内存，调用方按检查点统一落盘）
    private func removeByRequestIDInMemory(_ requestId: String) {
        if requestId.isEmpty {
            if !items.isEmpty { items.removeFirst() }
            return
        }
        items.removeAll { $0.requestId == requestId }
    }

    private static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("FamilyBills/OfflineQueue", isDirectory: true)
    }

    private var queueURL: URL {
        (directory ?? OfflineQueue.defaultDirectory).appendingPathComponent("pending-writes.json")
    }

    private var failuresURL: URL {
        (directory ?? OfflineQueue.defaultDirectory).appendingPathComponent("failed-writes.json")
    }

    private static func readItems(from url: URL) -> [QueuedWrite] {
        guard let data = try? Data(contentsOf: url),
              let loaded = try? APIJSON.decoder.decode([QueuedWrite].self, from: data) else { return [] }
        return loaded
    }

    private static func readFailures(from url: URL) -> [QueuedFailure] {
        guard let data = try? Data(contentsOf: url),
              let loaded = try? APIJSON.decoder.decode([QueuedFailure].self, from: data) else { return [] }
        return loaded
    }

    private func persistItems() throws {
        try write(items, to: queueURL)
    }

    private func persistFailures() throws {
        try write(failures, to: failuresURL)
    }

    private func write(_ value: some Encodable, to url: URL) throws {
        let data = try APIJSON.encoder.encode(value)
        try StorageProtection.ensureProtectedDirectory(at: url.deletingLastPathComponent())
        try data.write(to: url, options: StorageProtection.protectedWriteOptions)
    }
}
