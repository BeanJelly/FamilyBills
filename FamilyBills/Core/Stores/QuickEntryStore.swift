import CryptoKit
import Foundation

struct RecentTemplate: Hashable, Sendable, Identifiable {
    var id: String { key }
    let type: EntryType
    let amount: String
    let categoryID: Int
    let note: String
    let at: Date
    let pinned: Bool
    /// 组合唯一键（类型 + 金额 + 分类 + 备注），供去重、置顶与删除共用
    var key: String { "\(type.rawValue)|\(amount)|\(String(categoryID))|\(note)" }
}

/// 读盘与写盘共用的宽容行结构；校验在读取侧逐条做（类型 / 金额字符串 / 分类 id / 时间戳 / pinned）
private struct RawTemplate: Codable {
    let type: String
    let amount: String
    let categoryId: Int
    let note: String
    let at: Double
    let pinned: Bool?
}

/// 同一作用域的受保护落盘结构：合并分类频次与最近模板，写盘启用系统文件保护并排除 iCloud 备份
private struct QuickEntryPayload: Codable {
    var frequencies: [String: [String: Int]]
    var templates: [RawTemplate]
}

/// 极速记账：按家庭/用户隔离分类频次与最近组合；最近组合有容量上限。
/// 数据落盘于 Application Support/FamilyBills/QuickEntry 下的独立受保护文件，
/// 首次读取时自动平滑迁移旧 UserDefaults 键并清除明文残留；登出 / 401 时按当前作用域清理。
@MainActor
@Observable
final class QuickEntryStore {
    static let maxTemplates = 20
    static let freqKeyPrefix = "jz_cat_freq_v1"
    static let recentKeyPrefix = "jz_recent_entries_v1"

    /// scopeProvider 返回 SessionStore.scope
    @ObservationIgnored private let scopeProvider: () -> String
    /// 可选自定义存储目录（单元测试指到临时目录，生产为 nil 使用 Application Support/FamilyBills/QuickEntry）
    @ObservationIgnored private let customDirectory: URL?
    /// 仅用于兼容迁移旧 UserDefaults 键并在迁移 / 登出后清除明文残留
    @ObservationIgnored private let legacyDefaults: UserDefaults
    /// 同作用域的内存层缓存：编辑器每次刷新都读 topCategory / recentTemplates / allTemplates，
    /// 避免每次都同步读盘 + JSON 解码；写路径写穿更新，清理时失效
    @ObservationIgnored private var payloadCache: (scope: String, payload: QuickEntryPayload)?

    init(
        scopeProvider: @escaping () -> String,
        directory: URL? = nil,
        legacyDefaults: UserDefaults? = nil
    ) {
        self.scopeProvider = scopeProvider
        self.customDirectory = directory
        self.legacyDefaults = legacyDefaults ?? .standard
    }

    // MARK: - 分类频次

    /// 每次保存成功后累计（type → categoryId → 次数），用于打开时预选最常用分类。
    /// 未登录时短路，不读写任何文件或键。
    func bumpCategory(_ type: EntryType, categoryID: Int) {
        let scope = scopeProvider()
        guard !scope.isEmpty, categoryID > 0 else { return }
        var payload = loadPayload(for: scope)
        // 与 categoryCounts 相同的口径：id 必须是正整数、次数 > 0，其余丢弃后再累计
        var byType: [String: Int] = [:]
        for (id, count) in payload.frequencies[type.rawValue] ?? [:] where count > 0 {
            if let parsedID = Int(id), parsedID > 0 {
                byType[id] = count
            }
        }
        let idText = String(categoryID)
        byType[idText] = (byType[idText] ?? 0) + 1
        payload.frequencies[type.rawValue] = byType
        savePayload(payload, for: scope)
    }

    /// 该类型下最常用的分类（无记录返回 nil，由调用方回退到首个分类）
    func topCategory(_ type: EntryType) -> Int? {
        let scope = scopeProvider()
        guard !scope.isEmpty else { return nil }
        let counts = categoryCounts(type, scope: scope)
        let best = counts.sorted { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value > rhs.value }
            return lhs.key < rhs.key
        }
        return best.first?.key
    }

    // MARK: - 最近组合

    /// 保存成功后累计最近组合；已有置顶状态保留（pushRecent 不改变 pinned）
    func pushRecent(type: EntryType, amount: String, categoryID: Int, note: String) {
        let scope = scopeProvider()
        guard !scope.isEmpty, categoryID > 0 else { return }
        var payload = loadPayload(for: scope)
        let list = Self.parseTemplates(payload.templates)
        let key = Self.templateKey(type: type, amount: amount, categoryID: categoryID, note: note)
        let existing = list.first { $0.key == key }
        let updated = RecentTemplate(type: type, amount: amount, categoryID: categoryID, note: note,
                                     at: Date(), pinned: existing?.pinned == true)
        let next = QuickEntryStore.capTemplates([updated] + list.filter { $0.key != key })
        payload.templates = Self.encodeTemplates(next)
        savePayload(payload, for: scope)
    }

    /// 编辑器「最近」胶囊：全部置顶 + 最近未置顶（默认 8 条，置顶超 8 条则全部展示）
    func recentTemplates(limit: Int = 8) -> [RecentTemplate] {
        let scope = scopeProvider()
        guard !scope.isEmpty else { return [] }
        let list = recent(scope)
        let pinnedCount = list.filter { $0.pinned }.count
        return Array(list.prefix(max(limit, pinnedCount)))
    }

    /// 管理面板里的全部组合（最多 20 条，置顶优先）
    func allTemplates() -> [RecentTemplate] {
        let scope = scopeProvider()
        guard !scope.isEmpty else { return [] }
        return recent(scope)
    }

    /// 切换置顶状态：置顶后常驻最前且不会被新记账挤掉；取消置顶回到原时间位
    func togglePinTemplate(key: String) {
        let scope = scopeProvider()
        guard !scope.isEmpty else { return }
        var payload = loadPayload(for: scope)
        let list = Self.parseTemplates(payload.templates)
        let next = QuickEntryStore.capTemplates(list.map { item -> RecentTemplate in
            guard item.key == key else { return item }
            // 置顶 / 取消都不动 at：置顶靠 pinned 排序常驻最前，取消置顶回到原时间位
            // （旧实现置顶时覆盖成 Date()，取消置顶回不到原来的使用时间）
            return RecentTemplate(type: item.type, amount: item.amount, categoryID: item.categoryID,
                                  note: item.note, at: item.at, pinned: !item.pinned)
        })
        payload.templates = Self.encodeTemplates(next)
        savePayload(payload, for: scope)
    }

    /// 删除指定组合
    func removeTemplate(key: String) {
        let scope = scopeProvider()
        guard !scope.isEmpty else { return }
        var payload = loadPayload(for: scope)
        let next = Self.parseTemplates(payload.templates).filter { $0.key != key }
        payload.templates = Self.encodeTemplates(next)
        savePayload(payload, for: scope)
    }

    // MARK: - 清理（登出 / 401）

    /// 清除指定作用域的受保护文件与旧 UserDefaults 键（不伤及同一设备其它作用域数据）
    func clear(scope: String) {
        guard !scope.isEmpty else { return }
        if payloadCache?.scope == scope {
            payloadCache = nil
        }
        try? FileManager.default.removeItem(at: fileURL(forScope: scope))
        removeLegacyKeys(for: scope)
    }

    /// 清除当前登录作用域的常用模板与分类频次（登出 / 401 清理路径调用）
    func clearCurrentScope() {
        clear(scope: scopeProvider())
    }

    /// 指定作用域对应的受保护文件路径（SHA-256 哈希命名，避免 scope 中 ":" 引发路径问题并隐藏明文 ID）
    func fileURL(forScope scope: String) -> URL {
        let digest = SHA256.hash(data: Data(scope.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return storageDirectory.appendingPathComponent("quick-entry-" + hex + ".json")
    }

    // MARK: - 内部实现

    private var storageDirectory: URL {
        if let customDirectory { return customDirectory }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("FamilyBills/QuickEntry", isDirectory: true)
    }

    private func legacyFreqKey(for scope: String) -> String {
        QuickEntryStore.freqKeyPrefix + ":" + scope
    }

    private func legacyRecentKey(for scope: String) -> String {
        QuickEntryStore.recentKeyPrefix + ":" + scope
    }

    /// 每类型的有效分类频次（id 必须是正整数、次数 > 0，其余丢弃）
    private func categoryCounts(_ type: EntryType, scope: String) -> [Int: Int] {
        let payload = loadPayload(for: scope)
        guard let byType = payload.frequencies[type.rawValue] else { return [:] }
        var result: [Int: Int] = [:]
        for (id, count) in byType where count > 0 {
            if let categoryID = Int(id), categoryID > 0 {
                result[categoryID] = count
            }
        }
        return result
    }

    /// 读取已保存组合（置顶优先，按最近使用倒序，最多 20 条）；
    /// 旧无身份键无法可靠归属，不能迁移给当前账号；损坏缓存按空缓存降级。
    private func recent(_ scope: String) -> [RecentTemplate] {
        let payload = loadPayload(for: scope)
        return Self.parseTemplates(payload.templates)
    }

    private func loadPayload(for scope: String) -> QuickEntryPayload {
        if let cached = payloadCache, cached.scope == scope {
            return cached.payload
        }
        let url = fileURL(forScope: scope)
        let loaded: QuickEntryPayload
        if FileManager.default.fileExists(atPath: url.path) {
            if let data = try? Data(contentsOf: url),
               let decoded = try? APIJSON.decoder.decode(QuickEntryPayload.self, from: data) {
                loaded = decoded
            } else {
                loaded = QuickEntryPayload(frequencies: [:], templates: [])
            }
        } else {
            loaded = migrateLegacyPayloadIfNeeded(for: scope, targetURL: url)
                ?? QuickEntryPayload(frequencies: [:], templates: [])
        }
        payloadCache = (scope, loaded)
        return loaded
    }

    /// 平滑兼容迁移：目标受保护文件尚不存在而旧 UserDefaults 键有历史数据时，
    /// 读取并写入受保护文件，写盘成功后立即删除旧 UserDefaults 明文键。
    private func migrateLegacyPayloadIfNeeded(for scope: String, targetURL: URL) -> QuickEntryPayload? {
        let freqKey = legacyFreqKey(for: scope)
        let recentKey = legacyRecentKey(for: scope)
        let hasLegacyFreq = legacyDefaults.object(forKey: freqKey) != nil
        let hasLegacyRecent = legacyDefaults.object(forKey: recentKey) != nil
        guard hasLegacyFreq || hasLegacyRecent else { return nil }

        let migratedFrequencies: [String: [String: Int]]
        if let freqData = legacyDefaults.data(forKey: freqKey),
           let decoded = try? APIJSON.decoder.decode([String: [String: Int]].self, from: freqData) {
            migratedFrequencies = Self.sanitizeFrequencies(decoded)
        } else {
            migratedFrequencies = [:]
        }

        let migratedTemplates: [RawTemplate]
        if let recentData = legacyDefaults.data(forKey: recentKey),
           let decoded = try? APIJSON.decoder.decode([RawTemplate].self, from: recentData) {
            migratedTemplates = Self.encodeTemplates(Self.parseTemplates(decoded))
        } else {
            migratedTemplates = []
        }

        let migrated = QuickEntryPayload(frequencies: migratedFrequencies, templates: migratedTemplates)
        if migratedFrequencies.isEmpty && migratedTemplates.isEmpty {
            // 旧键存在但内容损坏或无有效记录：直接清除旧键，避免明文 / 垃圾残留
            removeLegacyKeys(for: scope)
            return migrated
        }

        if writePayload(migrated, to: targetURL) {
            removeLegacyKeys(for: scope)
        }
        return migrated
    }

    private func savePayload(_ payload: QuickEntryPayload, for scope: String) {
        let url = fileURL(forScope: scope)
        if writePayload(payload, to: url) {
            removeLegacyKeys(for: scope)
            // 写穿：内存层与磁盘保持一致，后续读取不再回盘
            payloadCache = (scope, payload)
        } else {
            // 写盘失败：丢掉缓存，下一次读取回盘拿旧数据（与旧行为一致，不假装保存成功）
            if payloadCache?.scope == scope {
                payloadCache = nil
            }
        }
    }

    @discardableResult
    private func writePayload(_ payload: QuickEntryPayload, to url: URL) -> Bool {
        guard let data = try? APIJSON.encoder.encode(payload) else { return false }
        do {
            try StorageProtection.ensureProtectedDirectory(at: url.deletingLastPathComponent())
            try data.write(to: url, options: StorageProtection.protectedWriteOptions)
            StorageProtection.excludeFromBackup(url)
            return true
        } catch {
            // 存储不可用（隐私模式 / 配额）时静默放弃，保持既有降级行为
            return false
        }
    }

    private func removeLegacyKeys(for scope: String) {
        let freqKey = legacyFreqKey(for: scope)
        let recentKey = legacyRecentKey(for: scope)
        if legacyDefaults.object(forKey: freqKey) != nil {
            legacyDefaults.removeObject(forKey: freqKey)
        }
        if legacyDefaults.object(forKey: recentKey) != nil {
            legacyDefaults.removeObject(forKey: recentKey)
        }
    }

    private static func sanitizeFrequencies(_ raw: [String: [String: Int]]) -> [String: [String: Int]] {
        var result: [String: [String: Int]] = [:]
        for (typeKey, counts) in raw {
            guard typeKey == EntryType.expense.rawValue || typeKey == EntryType.income.rawValue else { continue }
            var cleaned: [String: Int] = [:]
            for (id, count) in counts where count > 0 {
                if let parsedID = Int(id), parsedID > 0 {
                    cleaned[id] = count
                }
            }
            if !cleaned.isEmpty {
                result[typeKey] = cleaned
            }
        }
        return result
    }

    private static func parseTemplates(_ stored: [RawTemplate]) -> [RecentTemplate] {
        var valid: [RecentTemplate] = []
        for raw in stored {
            let type: EntryType?
            if raw.type == EntryType.expense.rawValue {
                type = .expense
            } else if raw.type == EntryType.income.rawValue {
                type = .income
            } else {
                type = nil
            }
            guard let type, raw.categoryId > 0 else { continue }
            valid.append(RecentTemplate(type: type, amount: raw.amount, categoryID: raw.categoryId,
                                        note: raw.note, at: Date(timeIntervalSince1970: raw.at / 1000),
                                        pinned: raw.pinned == true))
        }
        return QuickEntryStore.capTemplates(valid)
    }

    private static func encodeTemplates(_ templates: [RecentTemplate]) -> [RawTemplate] {
        templates.map { item in
            RawTemplate(type: item.type.rawValue, amount: item.amount, categoryId: item.categoryID,
                        note: item.note, at: item.at.timeIntervalSince1970 * 1000,
                        pinned: item.pinned ? true : nil)
        }
    }

    private static func templateKey(type: EntryType, amount: String, categoryID: Int, note: String) -> String {
        "\(type.rawValue)|\(amount)|\(String(categoryID))|\(note)"
    }

    /// 置顶优先 → 时间倒序；置顶最多 20 条，未置顶补足余量
    private static func capTemplates(_ list: [RecentTemplate]) -> [RecentTemplate] {
        let sorted = list.sorted { lhs, rhs in
            if lhs.pinned != rhs.pinned { return lhs.pinned }
            return lhs.at > rhs.at
        }
        let pinned = Array(sorted.filter { $0.pinned }.prefix(QuickEntryStore.maxTemplates))
        let unpinned = Array(sorted.filter { !$0.pinned }
            .prefix(max(0, QuickEntryStore.maxTemplates - pinned.count)))
        return pinned + unpinned
    }
}
