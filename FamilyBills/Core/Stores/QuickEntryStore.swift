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
    var key: String { "\(type.rawValue)|\(amount)|\(categoryID)|\(note)" }
}

/// 读盘用的宽容行结构；校验在读取侧逐条做（类型 / 金额字符串 / 分类 id / 时间戳 / pinned）
private struct RawTemplate: Decodable {
    let type: String
    let amount: String
    let categoryId: Int
    let note: String
    let at: Double
    let pinned: Bool?
}

private struct RawTemplateOut: Encodable {
    let type: String
    let amount: String
    let categoryId: Int
    let note: String
    let at: Double
    let pinned: Bool?
}

/// 极速记账：按家庭/用户隔离分类频次与最近组合；最近组合有容量上限。
/// 键挂在 KeyValueStore（UserDefaults + JSON），scope = "familyId:userId"。
@MainActor
@Observable
final class QuickEntryStore {
    static let maxTemplates = 20
    static let freqKeyPrefix = "jz_cat_freq_v1"
    static let recentKeyPrefix = "jz_recent_entries_v1"

    /// scopeProvider 返回 SessionStore.scope
    private let scopeProvider: () -> String

    init(scopeProvider: @escaping () -> String) {
        self.scopeProvider = scopeProvider
    }

    // MARK: - 分类频次

    /// 每次保存成功后累计（type → categoryId → 次数），用于打开时预选最常用分类。
    /// 只读一次 UserDefaults：整体载入后内存里整理再落回（未登录时短路，不读写任何键）
    func bumpCategory(_ type: EntryType, categoryID: Int) {
        let scope = scopeProvider()
        guard !scope.isEmpty else { return }
        let key = QuickEntryStore.freqKeyPrefix + ":" + scope
        var freq = KeyValueStore.load([String: [String: Int]].self, key: key) ?? [:]
        // 与 categoryCounts 相同的口径：id 必须是正整数、次数 > 0，其余丢弃后再累计
        var byType: [String: Int] = [:]
        for (id, count) in freq[type.rawValue] ?? [:] where count > 0 {
            if let parsedID = Int(id), parsedID > 0 {
                byType[id] = count
            }
        }
        let idText = String(categoryID)
        byType[idText] = (byType[idText] ?? 0) + 1
        freq[type.rawValue] = byType
        KeyValueStore.save(freq, key: key)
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
        guard !scope.isEmpty else { return }
        let list = recent(scope)
        let key = Self.templateKey(type: type, amount: amount, categoryID: categoryID, note: note)
        let existing = list.first { $0.key == key }
        let updated = RecentTemplate(type: type, amount: amount, categoryID: categoryID, note: note,
                                     at: Date(), pinned: existing?.pinned == true)
        let next = QuickEntryStore.capTemplates([updated] + list.filter { $0.key != key })
        write(next, scope: scope)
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
        let list = recent(scope)
        let next = QuickEntryStore.capTemplates(list.map { item -> RecentTemplate in
            guard item.key == key else { return item }
            if item.pinned {
                return RecentTemplate(type: item.type, amount: item.amount, categoryID: item.categoryID,
                                      note: item.note, at: item.at, pinned: false)
            }
            return RecentTemplate(type: item.type, amount: item.amount, categoryID: item.categoryID,
                                  note: item.note, at: Date(), pinned: true)
        })
        write(next, scope: scope)
    }

    /// 删除指定组合
    func removeTemplate(key: String) {
        let scope = scopeProvider()
        guard !scope.isEmpty else { return }
        let next = recent(scope).filter { $0.key != key }
        write(next, scope: scope)
    }

    // MARK: - 内部实现

    /// 每类型的有效分类频次（id 必须是正整数、次数 > 0，其余丢弃）
    private func categoryCounts(_ type: EntryType, scope: String) -> [Int: Int] {
        let key = QuickEntryStore.freqKeyPrefix + ":" + scope
        guard let stored = KeyValueStore.load([String: [String: Int]].self, key: key),
              let byType = stored[type.rawValue] else { return [:] }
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
        let key = QuickEntryStore.recentKeyPrefix + ":" + scope
        guard let stored = KeyValueStore.load([RawTemplate].self, key: key) else { return [] }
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

    private static func templateKey(type: EntryType, amount: String, categoryID: Int, note: String) -> String {
        "\(type.rawValue)|\(amount)|\(categoryID)|\(note)"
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

    private func write(_ templates: [RecentTemplate], scope: String) {
        let raws = templates.map { item in
            RawTemplateOut(type: item.type.rawValue, amount: item.amount, categoryId: item.categoryID,
                           note: item.note, at: item.at.timeIntervalSince1970 * 1000,
                           pinned: item.pinned ? true : nil)
        }
        KeyValueStore.save(raws, key: QuickEntryStore.recentKeyPrefix + ":" + scope)
    }
}
