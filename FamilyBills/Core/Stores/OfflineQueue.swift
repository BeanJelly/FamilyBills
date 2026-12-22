import Foundation

enum QueuedKind: String, Codable, Hashable, Sendable { case entry, transfer }

/// 离线队列项的作用域：服务器源 + 家庭 + 用户。
/// 换账号 / 换服务器 / 换家庭都不清队列：只显示与重放「完全同作用域」的项，其余原地保留，
/// 切回去后恢复并继续同步（互不串账，也不互相挤占 100 条配额）。
struct OfflineQueueScope: Hashable, Sendable {
    let serverOrigin: String
    let familyId: Int
    let userId: Int

    /// serverOrigin 存入前归一化，保证「同一台服务器」只算一个作用域
    init(serverOrigin: String, familyId: Int, userId: Int) {
        self.serverOrigin = OfflineQueueScope.normalizeServerOrigin(serverOrigin)
        self.familyId = familyId
        self.userId = userId
    }

    /// 归一化服务器源：scheme://host[:port][/path]。scheme 与 host 小写、去掉默认端口（80/443）、
    /// 保留非空 base path——`https://host/a` 与 `https://host/b` 是不同服务器，队列不得混用。
    static func normalizeServerOrigin(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), !scheme.isEmpty,
              let host = url.host?.lowercased(), !host.isEmpty else {
            return trimmed.lowercased()
        }
        var origin = scheme + "://" + host
        if let port = url.port,
           !((scheme == "https" && port == 443) || (scheme == "http" && port == 80)) {
            origin += ":" + String(port)
        }
        var path = url.path
        while path.hasSuffix("/") {
            path = String(path.dropLast())
        }
        if !path.isEmpty && path != "/" {
            origin += path
        }
        return origin
    }

    /// 队列项是否属于这个作用域（serverOrigin / familyId 与入队快照完全一致，用户按 enqueuerId）
    func contains(_ item: QueuedWrite) -> Bool {
        serverOrigin == item.serverOrigin && familyId == item.familyId && userId == item.enqueuerId
    }
}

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
    /// 入队时的服务器源（归一化）；换服务器 / 换账号 / 换家庭后不重放别的作用域的项
    var serverOrigin: String = ""
    /// 入队时的家庭 id（同上，防止把账记进另一个家庭）
    var familyId: Int = 0

    init(kind: QueuedKind, queuedAt: Date, enqueuerId: Int, path: String, body: Data,
         requestId: String, entryType: String?, amount: String, note: String,
         serverOrigin: String = "", familyId: Int = 0) {
        self.kind = kind
        self.queuedAt = queuedAt
        self.enqueuerId = enqueuerId
        self.path = path
        self.body = body
        self.requestId = requestId
        self.entryType = entryType
        self.amount = amount
        self.note = note
        self.serverOrigin = serverOrigin
        self.familyId = familyId
    }

    private enum CodingKeys: String, CodingKey {
        case kind, queuedAt, enqueuerId, path, body, requestId, entryType, amount, note
        case serverOrigin, familyId
    }

    /// 旧版本落盘的 JSON 没有 serverOrigin / familyId（升级前入队的项）：解码补默认值，历史队列不丢。
    /// encode 仍走合成实现，全字段照写。
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(QueuedKind.self, forKey: .kind)
        let queuedAt = try container.decode(Date.self, forKey: .queuedAt)
        let enqueuerId = try container.decode(Int.self, forKey: .enqueuerId)
        let path = try container.decode(String.self, forKey: .path)
        let body = try container.decode(Data.self, forKey: .body)
        let requestId = try container.decode(String.self, forKey: .requestId)
        let entryType = try container.decodeIfPresent(String.self, forKey: .entryType)
        let amount = try container.decode(String.self, forKey: .amount)
        let note = try container.decode(String.self, forKey: .note)
        let serverOrigin = try container.decodeIfPresent(String.self, forKey: .serverOrigin) ?? ""
        let familyId = try container.decodeIfPresent(Int.self, forKey: .familyId) ?? 0
        self.init(kind: kind, queuedAt: queuedAt, enqueuerId: enqueuerId, path: path, body: body,
                  requestId: requestId, entryType: entryType, amount: amount, note: note,
                  serverOrigin: serverOrigin, familyId: familyId)
    }
}

enum QueueError: LocalizedError, Equatable, Sendable {
    case limitReached
    case storageFailed
    /// 入队请求本身不合法：requestId 为空或同作用域内重复（requestId 是幂等键，重复会让回滚误删别人的账）
    case invalidRequest

    var errorDescription: String? {
        switch self {
        case .limitReached:
            return "待同步离线记账已达上限（\(String(OfflineQueue.maxItems)) 笔），请联网同步后再记。"
        case .storageFailed:
            return "本地存储空间不足，无法暂存离线记账，请清理空间或联网后重试。"
        case .invalidRequest:
            return "这笔离线记账无法暂存（请求标识无效），请联网后重试。"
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
/// 隔离与保留：队列按 (服务器, 家庭, 用户) 分作用域，登出 / 换服务器 / 换家庭都不清队列，
/// 只重放当前作用域的项，其余原地保留，切回去后恢复同步。
@MainActor
@Observable
final class OfflineQueue {
    nonisolated static let maxItems = 100
    nonisolated static let maxFailures = 20

    /// 异步闭包类型必须显式标 @MainActor：闭包在主线程上下文创建，转成非隔离的 async 函数类型会「loses global actor」编译失败
    private let send: @MainActor (QueuedWrite) async throws -> Void
    /// 队列文件所在目录；nil = 默认的 Application Support 目录（单元测试指到临时目录，不碰真实队列）
    @ObservationIgnored private let directory: URL?
    /// 当前作用域提供者（AppModel 注入：api.baseURL + session）；nil = 未配置（单元测试走不区分作用域的旧语义）
    @ObservationIgnored var scopeProvider: (@MainActor () -> OfflineQueueScope?)?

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

    /// 当前作用域可见的待同步项（服务器 + 家庭 + 用户完全一致才显示，防止换号后泄露前账号金额与备注）
    var visibleItems: [QueuedWrite] {
        guard let provider = scopeProvider else { return items }
        guard let scope = provider() else { return [] }
        return items.filter { scope.contains($0) }
    }

    /// 升级前入队的遗留项数量（serverOrigin / familyId 快照缺失，无法可靠归属作用域）。
    /// 这些项绝不静默重放（scopeProvider 存在时 visibleItems / replay 都会跳过它们），
    /// 也不会被丢弃；界面可据此计数提示用户：换回原作用域账号 / 家庭后它们会自动恢复同步
    var legacyItemCount: Int {
        items.filter { $0.serverOrigin.isEmpty && $0.familyId == 0 }.count
    }

    /// 当前作用域可见的失败卡（换号后不能查看或误删别的账号的失败记录）
    var visibleFailures: [QueuedFailure] {
        guard let provider = scopeProvider else { return failures }
        guard let scope = provider() else { return [] }
        return failures.filter { scope.contains($0.item) }
    }

    /// 当前作用域的待同步笔数
    var pendingCount: Int { visibleItems.count }

    /// 当前作用域的待同步金额合计（只累计 entry 类型；转账不是收支，不计入）
    var pendingTotal: Decimal {
        Self.sumEntryAmount(visibleItems)
    }

    /// 当前作用域是否可立即重放：队列为空，或存在属于当前作用域的项
    /// （其它作用域的项会被 replay 原地跳过，不再阻塞当前账号 / 家庭 / 服务器的同步）
    var belongsToCurrent: Bool {
        guard let provider = scopeProvider else { return true }
        guard let scope = provider() else { return items.isEmpty }
        return items.isEmpty || items.contains { scope.contains($0) }
    }

    /// 入队：requestId 必须非空且同作用域内唯一（幂等键；重复会在失败回滚时误删别人的账）；
    /// 配额按作用域各 100 条（一个账号的滞留项不挤占别的账号）；落盘失败回滚内存并抛
    /// QueueError.storageFailed，杜绝静默丢账。
    /// 已配置作用域提供者时拒绝缺作用域快照的项：这类遗留项永远无法重放，入队只会白占配额
    func enqueue(_ item: QueuedWrite) throws {
        if scopeProvider != nil,
           item.serverOrigin.isEmpty || item.familyId == 0 || item.enqueuerId == 0 {
            throw QueueError.invalidRequest
        }
        guard !item.requestId.isEmpty else { throw QueueError.invalidRequest }
        guard !items.contains(where: { isSameScope($0, item) && $0.requestId == item.requestId }) else {
            throw QueueError.invalidRequest
        }
        let scopeCount = items.filter { isSameScope($0, item) }.count
        guard scopeCount < OfflineQueue.maxItems else { throw QueueError.limitReached }
        items.append(item)
        do {
            try persistItems()
        } catch {
            items.removeAll { isSameScope($0, item) && $0.requestId == item.requestId }
            throw QueueError.storageFailed
        }
    }

    func dismissFailure(id: String) {
        failures.removeAll { $0.id == id }
        try? persistFailures()
    }

    /// 串行重放入口：注入了作用域提供者时仅重放当前作用域的项（其它作用域原地保留）；
    /// 未注入（单元测试 / 旧调用方）保持全量重放。重入直接返回空结果。
    func replay() async -> ReplayResult {
        if isReplaying { return ReplayResult() }
        if scopeProvider == nil {
            isReplaying = true
            defer { isReplaying = false }
            return await replayCore(scope: nil)
        }
        guard let scope = scopeProvider?() else { return ReplayResult() }
        isReplaying = true
        defer { isReplaying = false }
        return await replayCore(scope: scope)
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

    /// 两个队列项是否属于同一作用域（服务器源 + 家庭 + 入队用户）
    private func isSameScope(_ lhs: QueuedWrite, _ rhs: QueuedWrite) -> Bool {
        lhs.serverOrigin == rhs.serverOrigin && lhs.familyId == rhs.familyId
            && lhs.enqueuerId == rhs.enqueuerId
    }

    /// 串行重放核心（FIFO）：scope 为 nil 时不区分作用域（未配置提供者的旧语义）。
    /// 成功/幂等命中 → 出队；4xx 校验类（400/409/422 等带服务端 code 的响应）→ 出队进失败卡片；
    /// 断网（status 0）/ 401 / 408 / 429 / 5xx / 403 / 404 / 405 / HTML 错误页 → 停止保队；
    /// 其它作用域的项原地跳过（不重放不删除，换回去再同步）；重放途中当前作用域被切换立即中止，
    /// 在途的项留在队列（requestId 幂等保证下次重放安全）。
    private func replayCore(scope: OfflineQueueScope?) async -> ReplayResult {
        var newFailures: [QueuedFailure] = []
        var synced = 0
        var dirtySincePersist = 0
        func matches(_ item: QueuedWrite) -> Bool {
            guard let scope else { return true }
            return scope.contains(item)
        }
        // index 只在「跳过别的作用域的项」时前进；处理过的项被移除后，下一项补到当前位置。
        // 跳过分支恒定前进，处理分支恒定移除，循环必然收敛
        var index = 0
        while index < items.count {
            let item = items[index]
            if !matches(item) {
                index += 1
                continue
            }
            do {
                try await send(item)
                // 重放途中登出 / 换服务器 / 换家庭：立即中止，成功与否都不再动这份作用域的队列
                if scopeProvider?() != scope { break }
                synced += 1
                removeMatched(item, scope: scope)
                dirtySincePersist += 1
                // 每 5 笔检查点落盘一次，避免 50 笔重放造成 50 次主线程同步写盘（requestId 幂等保证重复安全）
                if dirtySincePersist >= 5 {
                    try? persistItems()
                    dirtySincePersist = 0
                }
            } catch {
                // 请求发出去了才发现作用域被切换：同样立即中止，失败卡留给下次回原作用域再生成
                if scopeProvider?() != scope { break }
                let status = (error as? APIError)?.status ?? 0
                if status == 0 { break }
                let busy = (error as? APIError)?.code == "OPERATION_BUSY"
                // 408 请求超时与断网 / 401 / 429 / 5xx 同属瞬时故障：停止保队，下次联网再重放
                if status == 401 || status == 408 || status == 429 || status >= 500 || busy { break }
                // 403 / 404 / 405：权限或接口路径问题，重放必然再失败，且不是数据校验问题——
                // 保留在队列停止重放（升级客户端 / 换回有权限的账号后再同步），不进失败卡
                if status == 403 || status == 404 || status == 405 { break }
                // 非 JSON 的 4xx（REQUEST_FAILED 兜底码 = 网关错误页 / HTML 响应）：多半是网关在挡，
                // 保留在队列，等服务端真正给出校验结论再决定去留
                if let apiError = error as? APIError, (400..<500).contains(apiError.status),
                   apiError.code == "REQUEST_FAILED" { break }
                // 失败卡按作用域各自 maxFailures 张：满了只轮换当前作用域最旧的一张继续重放，
                // 而不是停下（否则一张旧失败卡就能堵死整个离线队列），别的账号 / 家庭的卡不受挤占。
                // 最旧的一张：历史卡排在前（发生更早）取匹配项的 last；本轮新卡按发生顺序取 first
                let historyInScope: Int
                if let scope {
                    historyInScope = failures.filter { scope.contains($0.item) }.count
                } else {
                    historyInScope = failures.count
                }
                if historyInScope + newFailures.count >= OfflineQueue.maxFailures {
                    if historyInScope > 0 {
                        if let scope {
                            if let oldest = failures.lastIndex(where: { scope.contains($0.item) }) {
                                failures.remove(at: oldest)
                            }
                        } else if !failures.isEmpty {
                            failures.removeLast()
                        }
                    } else if !newFailures.isEmpty {
                        newFailures.removeFirst()
                    }
                }
                let message = (error as? APIError)?.message ?? "同步失败"
                newFailures.append(QueuedFailure(index: failureCounter, item: item, message: message))
                failureCounter += 1
                removeMatched(item, scope: scope)
                dirtySincePersist += 1
            }
        }
        if !newFailures.isEmpty {
            // 失败卡先落盘、队列后落盘：中途被杀最多多重放一次（幂等），绝不丢卡
            mergeFailures(newFailures, scope: scope)
            try? persistFailures()
        }
        if dirtySincePersist > 0 {
            try? persistItems()
        }
        return ReplayResult(synced: synced, failures: newFailures)
    }

    /// 本轮新失败卡并入 failures（新卡在前、历史卡在后，同 Web 端顺序），按作用域各自截到上限：
    /// 只截当前作用域的卡，别的账号 / 家庭的历史卡原样保留。scope 为 nil（旧语义）维持全局截断
    private func mergeFailures(_ newFailures: [QueuedFailure], scope: OfflineQueueScope?) {
        if let scope {
            let others = failures.filter { !scope.contains($0.item) }
            let scopedMerged = Array((newFailures + failures.filter { scope.contains($0.item) })
                .prefix(OfflineQueue.maxFailures))
            failures = scopedMerged + others
        } else {
            failures = Array((newFailures + failures).prefix(OfflineQueue.maxFailures))
        }
    }

    /// 按 requestId 出队（仅改内存，调用方按检查点统一落盘）；空 requestId 兜底移除队首。
    /// 有作用域时只移除「同 requestId 且同作用域」的项，绝不会碰别的作用域的账
    private func removeMatched(_ item: QueuedWrite, scope: OfflineQueueScope?) {
        if item.requestId.isEmpty {
            // 兜底：requestId 为空时移除「当前作用域」的队首，不再盲目移除全局队首
            //（全局队首可能是别的作用域的账）；未配置作用域时保持旧的移除全局队首
            if let scope {
                if let scopeFirst = items.firstIndex(where: { scope.contains($0) }) {
                    items.remove(at: scopeFirst)
                }
            } else if !items.isEmpty {
                items.removeFirst()
            }
            return
        }
        if let scope {
            items.removeAll { $0.requestId == item.requestId && scope.contains($0) }
        } else {
            items.removeAll { $0.requestId == item.requestId }
        }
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
        readDecodable([QueuedWrite].self, from: url) ?? []
    }

    private static func readFailures(from url: URL) -> [QueuedFailure] {
        readDecodable([QueuedFailure].self, from: url) ?? []
    }

    /// 读盘 + 解码；文件存在但解码失败（非空数据）时先把原文件备份成 .corrupt 再返回 nil，
    /// 下一次持久化才不会悄悄覆盖掉还没同步出去的数据。
    /// 已有 .corrupt 备份时不覆盖（不再先删旧的）：换毫秒时间戳名字另存，反复损坏也保留现场
    private static func readDecodable<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard let loaded = try? APIJSON.decoder.decode(T.self, from: data) else {
            guard !data.isEmpty else { return nil }
            let backup = url.appendingPathExtension("corrupt")
            if (try? FileManager.default.copyItem(at: url, to: backup)) == nil {
                let stamped = url.appendingPathExtension("corrupt-" + String(Int(Date().timeIntervalSince1970 * 1000)))
                try? FileManager.default.copyItem(at: url, to: stamped)
            }
            return nil
        }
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
