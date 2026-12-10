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

/// 离线只读缓存：将最近成功加载的账单月视图、账户余额、净资产与统计快照存 Application Support，
/// 断网/接口失败时降级展示 + 标注缓存时间；写路径仍要求在线（或走离线写队列）。
/// 登出时由 SessionStore.clear() 调 clearAll() 统一清除，避免共享设备残留。
@MainActor
@Observable
final class OfflineCache {
    /// key → savedAt 毫秒（分组淘汰用）；index.json 持久化
    @ObservationIgnored private var index: [String: Int] = [:]
    @ObservationIgnored private var indexLoaded = false

    /// 同分组前缀（如 "stats:12:"）配合 maxGroupEntries 按时间淘汰最旧条目；maxGroupEntries <= 0 不淘汰
    func save<T: Encodable>(_ value: T, key: String, group: String? = nil, maxGroupEntries: Int = 0) {
        loadIndexIfNeeded()
        let envelope = StoreEnvelope(savedAt: Date(), data: value)
        guard let data = try? APIJSON.encoder.encode(envelope) else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: fileURL(for: key), options: .atomic)
        } catch {
            // 存储不可用时静默放弃，离线降级只是增强能力
            return
        }
        index[key] = milliseconds(from: Date())
        writeIndex()
        if let group, maxGroupEntries >= 1 {
            pruneGroup(group, maxEntries: maxGroupEntries)
        }
    }

    func load<T: Decodable>(_ type: T.Type, key: String) -> CachedEnvelope<T>? {
        guard let data = try? Data(contentsOf: fileURL(for: key)) else { return nil }
        guard let envelope = try? APIJSON.decoder.decode(LoadEnvelope<T>.self, from: data) else { return nil }
        return CachedEnvelope(savedAt: envelope.savedAt, data: envelope.data)
    }

    func clear(key: String) {
        loadIndexIfNeeded()
        try? FileManager.default.removeItem(at: fileURL(for: key))
        index.removeValue(forKey: key)
        writeIndex()
    }

    func clearAll() {
        let fileManager = FileManager.default
        if let files = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            for file in files {
                try? fileManager.removeItem(at: file)
            }
        }
        index = [:]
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

    private func writeIndex() {
        guard let data = try? APIJSON.encoder.encode(index) else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: indexURL, options: .atomic)
        } catch {
            // 同上，静默放弃
        }
    }

    /// 同分组前缀按 savedAt 降序保留前 maxEntries 条，其余删除
    private func pruneGroup(_ group: String, maxEntries: Int) {
        let entries = index.filter { $0.key.hasPrefix(group) }
        guard entries.count > maxEntries else { return }
        let sorted = entries.sorted { lhs, rhs in lhs.value > rhs.value }
        for entry in sorted.dropFirst(maxEntries) {
            try? FileManager.default.removeItem(at: fileURL(for: entry.key))
            index.removeValue(forKey: entry.key)
        }
        writeIndex()
    }

    private func milliseconds(from date: Date) -> Int {
        Int(date.timeIntervalSince1970 * 1000)
    }
}
