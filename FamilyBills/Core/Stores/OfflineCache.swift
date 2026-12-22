import CryptoKit
import Foundation

/// 缓存信封：内容 + 落盘时间（降级展示「缓存于 HH:mm」用）
struct CachedEnvelope<Value> {
    let savedAt: Date
    let data: Value
}

/// 离线写盘用的 Codable 包装（带 schemaVersion，模型演进时自动淘汰不兼容旧缓存）。
/// generation = 写入时所处的 clearAll() 代数：同一秒内「清空 → 重存」也能靠代数区分新旧文件。
/// key / group 供 clearGroup 的孤儿文件扫描用（index.json 与磁盘漂移时按内容定向清理）
private struct StoreEnvelope<Payload: Encodable>: Encodable {
    let schemaVersion: Int
    let savedAt: Date
    let generation: Int
    let key: String
    let group: String?
    let data: Payload
}

private struct LoadEnvelope<Payload: Decodable>: Decodable {
    let schemaVersion: Int?
    let savedAt: Date
    /// 旧版本缓存没有这个字段（解码为 nil，走 savedAt 与 lastClearedAt 的兼容比较）
    let generation: Int?
    let data: Payload
}

/// clearGroup 孤儿扫描用的宽容信封（只关心 key / group / generation，其它字段不碰）
private struct SweepEnvelope: Decodable {
    let generation: Int?
    let key: String?
    let group: String?
}

/// 内存层缓存条（同会话二次命中免读盘免 JSON 解码）
private struct MemoryCacheEntry {
    let savedAt: Date
    let value: Any
}

/// 离线只读缓存：将最近成功加载的账单月视图、账户余额、净资产、体重与统计快照存 Application Support，
/// 同时维护有界会话内内存层：SWR 秒出时同会话零读盘零解码，写盘走串行后台队列并启用系统文件保护、排除 iCloud 备份。
/// 登出时由 SessionStore.clear() 调 clearAll() 同步清内存并物理清空磁盘，避免共享设备残留。
@MainActor
final class OfflineCache {
    nonisolated static let currentSchemaVersion = 2
    /// 默认缓存最长有效期（30 天）；过期后视为失效并清理磁盘文件
    nonisolated static let defaultTTL: TimeInterval = 30 * 24 * 3_600
    /// 内存层最多保留条数（防止长会话内存无限增长）
    nonisolated static let maxMemoryEntries = 80

    /// 可选自定义目录（单元测试指到临时目录，生产为 nil 使用 Application Support）
    private let customDirectory: URL?
    /// key → savedAt 毫秒（分组淘汰用）；index.json 持久化
    private var index: [String: Int] = [:]
    private var indexLoaded = false
    /// 同会话内存层缓存（key → MemoryCacheEntry）
    private var memory: [String: MemoryCacheEntry] = [:]
    /// clearAll() 代数：每次清空 +1；save() 把当前代数写进文件，load() 时代数对不上即视为已被清空的旧文件。
    /// （替代旧的 clearedAt 时间水位：Date 落盘按秒截断，同一秒内「清空 → 重存」会把新文件误删）
    /// epoch 同步持久化（UserDefaults，键按缓存目录路径区分）：kill-after-logout 后重启，
    /// 内存代数归零不再把上一账号清空前的旧缓存当「当代」复活；测试临时目录互不串扰
    private var epoch = 0
    /// 兼容旧缓存文件（无 generation 字段）的时间水位
    private var lastClearedAt: Date?
    /// 串行后台磁盘 I/O 队列（仅接收 Sendable 值，绝不触碰 MainActor，避免死锁与并发竞态）
    private let ioQueue = DispatchQueue(label: "com.familybills.offlinecache", qos: .utility)

    init(directory: URL? = nil) {
        self.customDirectory = directory
        // 同步读持久化代数（init 里不能访问实例成员，目录解析与键名都用 static 助手）：
        // kill-after-logout 后重启，内存代数归零不再把上一账号清空前的旧缓存当「当代」复活
        let key = OfflineCache.epochDefaultsKey(for: OfflineCache.resolvedDirectory(directory))
        self.epoch = UserDefaults.standard.integer(forKey: key)
    }

    /// 同分组前缀（如 "stats:12:"）配合 maxGroupEntries 按时间淘汰最旧条目；maxGroupEntries <= 0 不淘汰
    func save<T: Encodable>(_ value: T, key: String, group: String? = nil, maxGroupEntries: Int = 0) {
        loadIndexIfNeeded()
        let savedAt = Date()
        storeInMemory(key: key, entry: MemoryCacheEntry(savedAt: savedAt, value: value))
        let envelope = StoreEnvelope(schemaVersion: Self.currentSchemaVersion, savedAt: savedAt,
                                     generation: epoch, key: key, group: group, data: value)
        guard let payloadData = try? APIJSON.encoder.encode(envelope) else { return }

        index[key] = milliseconds(from: savedAt)
        let evictedURLs: [URL]
        if let group, maxGroupEntries >= 1 {
            evictedURLs = pruneGroup(group, maxEntries: maxGroupEntries)
        } else {
            evictedURLs = []
        }
        let dir = directory
        let targetURL = fileURL(for: key)
        let idxURL = indexURL
        let idxData = try? APIJSON.encoder.encode(index)

        ioQueue.async {
            let fm = FileManager.default
            do {
                try StorageProtection.ensureProtectedDirectory(at: dir)
                try payloadData.write(to: targetURL, options: StorageProtection.protectedWriteOptions)
                for url in evictedURLs {
                    try? fm.removeItem(at: url)
                }
                if let idxData {
                    try idxData.write(to: idxURL, options: StorageProtection.protectedWriteOptions)
                }
            } catch {
                // 存储不可用时静默放弃，离线降级只是增强能力
            }
        }
    }

    func load<T: Decodable>(_ type: T.Type, key: String, maxAge: TimeInterval = defaultTTL) -> CachedEnvelope<T>? {
        let now = Date()
        if let hit = memory[key], let typed = hit.value as? T {
            if maxAge > 0, now.timeIntervalSince(hit.savedAt) > maxAge {
                clear(key: key)
                return nil
            }
            return CachedEnvelope(savedAt: hit.savedAt, data: typed)
        }
        let targetURL = fileURL(for: key)
        guard let data = try? Data(contentsOf: targetURL) else { return nil }
        guard let envelope = try? APIJSON.decoder.decode(LoadEnvelope<T>.self, from: data),
              envelope.schemaVersion == Self.currentSchemaVersion else {
            // 旧版本或损坏的孤儿缓存文件立即清理
            removeFileAsync(targetURL)
            return nil
        }
        if let fileGeneration = envelope.generation {
            // clearAll() 之后写盘的文件代数必然等于当前代数；对不上就是已被清空的旧文件
            if fileGeneration != epoch {
                removeFileAsync(targetURL)
                return nil
            }
        } else if let clearedAt = lastClearedAt, envelope.savedAt <= clearedAt {
            // 仅旧版本文件（无 generation 字段）才走时间水位兼容判断
            removeFileAsync(targetURL)
            return nil
        }
        if maxAge > 0, now.timeIntervalSince(envelope.savedAt) > maxAge {
            clear(key: key)
            return nil
        }
        storeInMemory(key: key, entry: MemoryCacheEntry(savedAt: envelope.savedAt, value: envelope.data))
        return CachedEnvelope(savedAt: envelope.savedAt, data: envelope.data)
    }

    func clear(key: String) {
        loadIndexIfNeeded()
        memory.removeValue(forKey: key)
        index.removeValue(forKey: key)
        let targetURL = fileURL(for: key)
        let idxURL = indexURL
        let idxData = try? APIJSON.encoder.encode(index)
        let dir = directory
        ioQueue.async {
            let fm = FileManager.default
            try? fm.removeItem(at: targetURL)
            if let idxData {
                try? StorageProtection.ensureProtectedDirectory(at: dir)
                try? idxData.write(to: idxURL, options: StorageProtection.protectedWriteOptions)
            }
        }
    }

    /// 按前缀定向失效一整组缓存（如写操作后失效某家庭的 ledger/stats 缓存）。
    /// index.json 与磁盘可能漂移（写盘在后台队列，崩溃会留下索引里没有的文件）：
    /// 除按索引清理外，再按文件内容扫描一遍孤儿文件（信封里带着 key / group），漏网的全删
    func clearGroup(_ prefix: String) {
        guard !prefix.isEmpty else { return }
        loadIndexIfNeeded()
        let memoryKeys = memory.keys.filter { $0.hasPrefix(prefix) }
        for key in memoryKeys {
            memory.removeValue(forKey: key)
        }
        let indexKeys = index.keys.filter { $0.hasPrefix(prefix) }
        let targets = indexKeys.map { fileURL(for: $0) }
        for key in indexKeys {
            index.removeValue(forKey: key)
        }
        let idxURL = indexURL
        let idxData = try? APIJSON.encoder.encode(index)
        let dir = directory
        let epochValue = epoch
        ioQueue.async {
            let fm = FileManager.default
            for url in targets {
                try? fm.removeItem(at: url)
            }
            // 漂移兜底：索引之外落在同组的文件按内容识别（信封 key / group 匹配前缀），一并清掉。
            // 解码用本闭包自建的解码器：APIJSON.decoder 是主线程隔离的静态属性，
            // 后台队列访问不了（makeDecoder 是 nonisolated）
            let sweepDecoder = APIJSON.makeDecoder()
            if let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                for file in files {
                    guard file.lastPathComponent != "index.json",
                          file.pathExtension.hasPrefix("json") else { continue }
                    guard let data = try? Data(contentsOf: file),
                          let envelope = try? sweepDecoder.decode(SweepEnvelope.self, from: data) else {
                        continue
                    }
                    let matchesGroup = (envelope.group?.hasPrefix(prefix) ?? false)
                        || (envelope.key?.hasPrefix(prefix) ?? false)
                    let isStaleEpoch = (envelope.generation ?? epochValue) != epochValue
                    if matchesGroup || isStaleEpoch {
                        try? fm.removeItem(at: file)
                    }
                }
            }
            if let idxData {
                try? StorageProtection.ensureProtectedDirectory(at: dir)
                try? idxData.write(to: idxURL, options: StorageProtection.protectedWriteOptions)
            }
        }
    }

    /// 释放内存层（不删磁盘；收到内存告警时调用）
    func trimMemory() {
        memory = [:]
    }

    func clearAll() {
        memory = [:]
        index = [:]
        indexLoaded = true
        epoch += 1
        // 代数先同步落盘、再排队删文件：进程在删除完成前被杀（kill-after-logout），
        // 下次启动读到的代数也已经把残留旧文件判死——User A 的缓存绝不在 User B 面前复活
        persistEpoch()
        lastClearedAt = Date()
        let dir = directory
        ioQueue.async {
            let fm = FileManager.default
            if let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                for file in files {
                    try? fm.removeItem(at: file)
                }
            }
        }
    }

    /// 测试辅助：等待后台写盘/清理队列全部落盘完成
    func flushForTesting() async {
        await withCheckedContinuation { continuation in
            ioQueue.async {
                continuation.resume()
            }
        }
    }

    /// 测试辅助：当前内存缓存层条数（验证内存告警裁剪与磁盘回填用）
    var memoryEntryCountForTesting: Int {
        memory.count
    }

    // MARK: - 内部实现

    private var directory: URL {
        OfflineCache.resolvedDirectory(customDirectory)
    }

    /// 缓存目录解析（static：init 里读持久化代数时还没有可用的实例）
    private nonisolated static func resolvedDirectory(_ custom: URL?) -> URL {
        if let custom { return custom }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("FamilyBills/OfflineCache", isDirectory: true)
    }

    /// epoch 持久化键：按缓存目录路径区分（生产是稳定的 Application Support 路径；
    /// 单元测试各自的一次性临时目录互不串扰，也不污染真实缓存）
    private nonisolated static func epochDefaultsKey(for cacheDirectory: URL) -> String {
        "familybills.offlinecache.epoch." + cacheDirectory.path
    }

    private func persistEpoch() {
        UserDefaults.standard.set(epoch, forKey: OfflineCache.epochDefaultsKey(for: directory))
    }

    /// 文件名 = key 的 SHA-256 十六进制（key 里可能有 ":@" 等字符，不适合直接做文件名）
    private func fileURL(for key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(hex + ".json")
    }

    private var indexURL: URL {
        directory.appendingPathComponent("index.json")
    }

    private func loadIndexIfNeeded() {
        guard !indexLoaded else { return }
        indexLoaded = true
        guard let data = try? Data(contentsOf: indexURL) else { return }
        guard !data.isEmpty, let loaded = try? APIJSON.decoder.decode([String: Int].self, from: data) else {
            // index.json 损坏：清点文件已不可信，孤儿缓存从此躲过 clearGroup（最多拖满 30 天 TTL）。
            // 立即清掉全部缓存文件与内存层，让降级展示从头重建
            wipeOrphanedCacheFiles()
            return
        }
        index = loaded
    }

    /// index.json 损坏时的兜底：删掉缓存目录下全部文件（含损坏的 index 本身），下次按全新缓存启动。
    /// 全部文件作废 = 旧代数整体失效：代数同样 +1 并同步落盘，防删除途中被杀后复活
    private func wipeOrphanedCacheFiles() {
        memory = [:]
        epoch += 1
        persistEpoch()
        let dir = directory
        ioQueue.async {
            let fm = FileManager.default
            guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
            for file in files {
                try? fm.removeItem(at: file)
            }
        }
    }

    private func storeInMemory(key: String, entry: MemoryCacheEntry) {
        memory[key] = entry
        if memory.count > Self.maxMemoryEntries {
            let overflow = memory.count - Self.maxMemoryEntries
            let oldestKeys = memory.sorted { $0.value.savedAt < $1.value.savedAt }
                .prefix(overflow)
                .map(\.key)
            for oldKey in oldestKeys {
                memory.removeValue(forKey: oldKey)
            }
        }
    }

    private func removeFileAsync(_ url: URL) {
        ioQueue.async {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// 同分组前缀按 savedAt 降序保留前 maxEntries 条，返回待删除文件 URL（与本次 index 合并一次写盘）
    private func pruneGroup(_ group: String, maxEntries: Int) -> [URL] {
        let entries = index.filter { $0.key.hasPrefix(group) }
        guard entries.count > maxEntries else { return [] }
        let sorted = entries.sorted { lhs, rhs in lhs.value > rhs.value }
        var evicted: [URL] = []
        for entry in sorted.dropFirst(maxEntries) {
            evicted.append(fileURL(for: entry.key))
            index.removeValue(forKey: entry.key)
            memory.removeValue(forKey: entry.key)
        }
        return evicted
    }

    private func milliseconds(from date: Date) -> Int {
        Int(date.timeIntervalSince1970 * 1000)
    }
}
