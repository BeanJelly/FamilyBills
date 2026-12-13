import CryptoKit
import Foundation

/// 缓存信封：内容 + 落盘时间（降级展示「缓存于 HH:mm」用）
struct CachedEnvelope<Value> {
    let savedAt: Date
    let data: Value
}

/// 离线写盘用的 Codable 包装（CachedEnvelope 本身保持纯值类型，不约束 Codable）
private struct StoreEnvelope<Payload: Encodable>: Encodable {
    let savedAt: Date
    let data: Payload
}

private struct LoadEnvelope<Payload: Decodable>: Decodable {
    let savedAt: Date
    let data: Payload
}

/// 内存层缓存条（同会话二次命中免读盘免 JSON 解码）
private struct MemoryCacheEntry {
    let savedAt: Date
    let value: Any
}

/// 离线只读缓存：将最近成功加载的账单月视图、账户余额、净资产、体重与统计快照存 Application Support，
/// 同时维护会话内内存层：SWR 秒出时同会话零读盘零解码，写盘走串行后台队列不卡主线程。
/// 登出时由 SessionStore.clear() 调 clearAll() 同步清内存并物理清空磁盘，避免共享设备残留。
@MainActor
final class OfflineCache {
    /// key → savedAt 毫秒（分组淘汰用）；index.json 持久化
    private var index: [String: Int] = [:]
    private var indexLoaded = false
    /// 同会话内存层缓存（key → MemoryCacheEntry）
    private var memory: [String: MemoryCacheEntry] = [:]
    /// 串行后台磁盘 I/O 队列（仅接收 Sendable 值，绝不触碰 MainActor，避免死锁与并发竞态）
    private let ioQueue = DispatchQueue(label: "com.familybills.offlinecache", qos: .utility)

    /// 同分组前缀（如 "stats:12:"）配合 maxGroupEntries 按时间淘汰最旧条目；maxGroupEntries <= 0 不淘汰
    func save<T: Encodable>(_ value: T, key: String, group: String? = nil, maxGroupEntries: Int = 0) {
        loadIndexIfNeeded()
        let savedAt = Date()
        memory[key] = MemoryCacheEntry(savedAt: savedAt, value: value)
        let envelope = StoreEnvelope(savedAt: savedAt, data: value)
        guard let payloadData = try? APIJSON.encoder.encode(envelope) else { return }

        index[key] = milliseconds(from: savedAt)
        // let + 两分支定值初始化：var 会被闭包捕获判定为可变捕获（SendableClosureCaptures 告警）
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
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                try payloadData.write(to: targetURL, options: .atomic)
                for url in evictedURLs {
                    try? fm.removeItem(at: url)
                }
                if let idxData {
                    try idxData.write(to: idxURL, options: .atomic)
                }
            } catch {
                // 存储不可用时静默放弃，离线降级只是增强能力
            }
        }
    }

    func load<T: Decodable>(_ type: T.Type, key: String) -> CachedEnvelope<T>? {
        if let hit = memory[key], let typed = hit.value as? T {
            return CachedEnvelope(savedAt: hit.savedAt, data: typed)
        }
        guard let data = try? Data(contentsOf: fileURL(for: key)) else { return nil }
        guard let envelope = try? APIJSON.decoder.decode(LoadEnvelope<T>.self, from: data) else { return nil }
        memory[key] = MemoryCacheEntry(savedAt: envelope.savedAt, value: envelope.data)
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
                try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
                try? idxData.write(to: idxURL, options: .atomic)
            }
        }
    }

    func clearAll() {
        memory = [:]
        index = [:]
        indexLoaded = true
        let dir = directory
        // 登出 / 401 时物理清空目录，确保敏感快照立即擦除。ioQueue 是串行队列：
        // async 排队的清理块一定在本轮登出前已入队的全部写盘之后执行（FIFO），
        // 之后 save() 新排的写盘又落在清理块之后不会被误删；用 async 而不是 sync，
        // 主线程不必等磁盘 I/O（登出动画不被读盘卡住）
        ioQueue.async {
            let fm = FileManager.default
            if let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                for file in files {
                    try? fm.removeItem(at: file)
                }
            }
        }
    }

    // MARK: - 内部实现

    private var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("FamilyBills/OfflineCache", isDirectory: true)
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
        guard let data = try? Data(contentsOf: indexURL),
              let loaded = try? APIJSON.decoder.decode([String: Int].self, from: data) else { return }
        index = loaded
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
