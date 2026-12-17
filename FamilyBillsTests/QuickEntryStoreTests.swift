import Foundation
import Testing
@testable import FamilyBills

/// 模拟旧版 UserDefaults 写入的极速记账模板行
private struct LegacyRawTemplateFixture: Encodable {
    let type: String
    let amount: String
    let categoryId: Int
    let note: String
    let at: Double
    let pinned: Bool?
}

@MainActor
private final class MutableScopeBox {
    var value: String
    init(_ value: String) {
        self.value = value
    }
}

/// 极速记账受保护存储、旧 UserDefaults 平滑迁移、多作用域隔离与登出清理测试
/// （FamilyBills/Core/Stores/QuickEntryStore.swift）
@Suite("极速记账受保护存储")
@MainActor
struct QuickEntryStoreTests {
    private func makeTempDir() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("FamilyBillsQuickEntryTests-" + UUID().uuidString, isDirectory: true)
    }

    private func makeIsolatedDefaults() throws -> (defaults: UserDefaults, suiteName: String) {
        let suiteName = "FamilyBillsQuickEntryTests-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }

    private func makeSession(familyID: Int, userID: Int) -> Session {
        let user = SessionUser(id: userID, username: "u\(String(userID))", nickname: "成员\(String(userID))", admin: false)
        let member = Member(id: userID, username: "u\(String(userID))", nickname: "成员\(String(userID))")
        let family = Family(id: familyID, name: "家庭\(String(familyID))", ownerId: userID, members: [member], fresh: false)
        return Session(user: user, family: family)
    }

    @Test("受保护文件读写：排除 iCloud 备份、不写入 UserDefaults，重建实例可恢复状态")
    func persistsToProtectedFileWithoutWritingUserDefaults() throws {
        let dir = makeTempDir()
        let (defaults, suiteName) = try makeIsolatedDefaults()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: dir)
        }

        let scope = "1:10"
        let store = QuickEntryStore(scopeProvider: { scope }, directory: dir, legacyDefaults: defaults)

        store.bumpCategory(.expense, categoryID: 5)
        store.bumpCategory(.expense, categoryID: 5)
        store.bumpCategory(.expense, categoryID: 3)
        store.bumpCategory(.income, categoryID: 9)

        store.pushRecent(type: .expense, amount: "38.50", categoryID: 5, note: "午餐")
        store.pushRecent(type: .expense, amount: "120.00", categoryID: 3, note: "超市")
        let lunchKey = "EXPENSE|38.50|5|午餐"
        store.togglePinTemplate(key: lunchKey)
        store.pushRecent(type: .expense, amount: "15.00", categoryID: 5, note: "咖啡")

        let fileURL = store.fileURL(forScope: scope)
        #expect(FileManager.default.fileExists(atPath: fileURL.path))

        let dirValues = try dir.resourceValues(forKeys: [.isExcludedFromBackupKey])
        let fileValues = try fileURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(dirValues.isExcludedFromBackup == true)
        #expect(fileValues.isExcludedFromBackup == true)

        // 不再向 UserDefaults 写入明文键
        #expect(defaults.object(forKey: QuickEntryStore.freqKeyPrefix + ":" + scope) == nil)
        #expect(defaults.object(forKey: QuickEntryStore.recentKeyPrefix + ":" + scope) == nil)

        // 新建同目录实例可完整恢复频次、置顶顺序与模板内容
        let reopened = QuickEntryStore(scopeProvider: { scope }, directory: dir, legacyDefaults: defaults)
        #expect(reopened.topCategory(.expense) == 5)
        #expect(reopened.topCategory(.income) == 9)

        let templates = reopened.allTemplates()
        #expect(templates.count == 3)
        #expect(templates.first?.key == lunchKey)
        #expect(templates.first?.pinned == true)

        reopened.removeTemplate(key: lunchKey)
        let afterRemove = QuickEntryStore(scopeProvider: { scope }, directory: dir, legacyDefaults: defaults)
        #expect(afterRemove.allTemplates().count == 2)
        #expect(!afterRemove.allTemplates().contains(where: { $0.key == lunchKey }))
    }

    @Test("平滑兼容迁移：旧 UserDefaults 数据自动迁入受保护文件并删除旧键")
    func migratesLegacyUserDefaultsAndRemovesOldKeys() throws {
        let dir = makeTempDir()
        let (defaults, suiteName) = try makeIsolatedDefaults()
        let (emptyDefaults, emptySuiteName) = try makeIsolatedDefaults()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            emptyDefaults.removePersistentDomain(forName: emptySuiteName)
            try? FileManager.default.removeItem(at: dir)
        }

        let scope = "2:20"
        let freqKey = QuickEntryStore.freqKeyPrefix + ":" + scope
        let recentKey = QuickEntryStore.recentKeyPrefix + ":" + scope

        let legacyFreq: [String: [String: Int]] = [
            "EXPENSE": ["7": 4, "4": 1, "0": 99, "-2": 3, "invalid": 5],
            "INCOME": ["11": 2],
            "UNKNOWN": ["1": 10],
        ]
        let legacyTemplates: [LegacyRawTemplateFixture] = [
            LegacyRawTemplateFixture(type: "EXPENSE", amount: "45.00", categoryId: 7, note: "午饭",
                                     at: 1_700_000_000_000, pinned: nil),
            LegacyRawTemplateFixture(type: "EXPENSE", amount: "18.00", categoryId: 4, note: "地铁",
                                     at: 1_699_000_000_000, pinned: true),
            LegacyRawTemplateFixture(type: "EXPENSE", amount: "9.00", categoryId: 0, note: "非法分类",
                                     at: 1_700_000_001_000, pinned: nil),
            LegacyRawTemplateFixture(type: "INVALID", amount: "9.00", categoryId: 7, note: "非法类型",
                                     at: 1_700_000_002_000, pinned: nil),
        ]
        defaults.set(try APIJSON.encoder.encode(legacyFreq), forKey: freqKey)
        defaults.set(try APIJSON.encoder.encode(legacyTemplates), forKey: recentKey)

        let store = QuickEntryStore(scopeProvider: { scope }, directory: dir, legacyDefaults: defaults)
        let targetURL = store.fileURL(forScope: scope)
        #expect(!FileManager.default.fileExists(atPath: targetURL.path))

        // 首次读取触发迁移，过滤非法行并保持置顶优先
        let loaded = store.recentTemplates()
        #expect(loaded.map(\.note) == ["地铁", "午饭"])
        #expect(loaded.map(\.pinned) == [true, false])
        #expect(store.topCategory(.expense) == 7)
        #expect(store.topCategory(.income) == 11)

        // 受保护文件已落盘并排除备份，旧 UserDefaults 明文键已彻底清除
        #expect(FileManager.default.fileExists(atPath: targetURL.path))
        let fileValues = try targetURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(fileValues.isExcludedFromBackup == true)
        #expect(defaults.object(forKey: freqKey) == nil)
        #expect(defaults.object(forKey: recentKey) == nil)

        // 换成完全空白的 UserDefaults 实例，仍能从受保护文件恢复全部迁移数据
        let isolated = QuickEntryStore(scopeProvider: { scope }, directory: dir, legacyDefaults: emptyDefaults)
        #expect(isolated.topCategory(.expense) == 7)
        #expect(isolated.topCategory(.income) == 11)
        #expect(isolated.allTemplates().map(\.note) == ["地铁", "午饭"])
    }

    @Test("损坏的旧 UserDefaults 键降级为空并清除残留，已有受保护文件优先于旧键")
    func handlesCorruptedLegacyDataAndProtectedFilePrecedence() throws {
        let dir = makeTempDir()
        let (defaults, suiteName) = try makeIsolatedDefaults()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: dir)
        }

        // 场景 1：旧键内容损坏
        let corruptScope = "3:30"
        let corruptFreqKey = QuickEntryStore.freqKeyPrefix + ":" + corruptScope
        let corruptRecentKey = QuickEntryStore.recentKeyPrefix + ":" + corruptScope
        defaults.set(Data("corrupted-json".utf8), forKey: corruptFreqKey)
        defaults.set(Data("{invalid".utf8), forKey: corruptRecentKey)

        let corruptStore = QuickEntryStore(scopeProvider: { corruptScope }, directory: dir, legacyDefaults: defaults)
        #expect(corruptStore.allTemplates().isEmpty)
        #expect(corruptStore.topCategory(.expense) == nil)
        #expect(!FileManager.default.fileExists(atPath: corruptStore.fileURL(forScope: corruptScope).path))
        #expect(defaults.object(forKey: corruptFreqKey) == nil)
        #expect(defaults.object(forKey: corruptRecentKey) == nil)

        // 场景 2：受保护文件已存在时，不回退读取旧 UserDefaults
        let activeScope = "4:40"
        let activeStore = QuickEntryStore(scopeProvider: { activeScope }, directory: dir, legacyDefaults: defaults)
        activeStore.pushRecent(type: .expense, amount: "88.00", categoryID: 6, note: "受保护记录")

        let staleRecentKey = QuickEntryStore.recentKeyPrefix + ":" + activeScope
        let staleLegacy = [
            LegacyRawTemplateFixture(type: "EXPENSE", amount: "1.00", categoryId: 9, note: "旧明文记录",
                                     at: 1_700_000_000_000, pinned: nil),
        ]
        defaults.set(try APIJSON.encoder.encode(staleLegacy), forKey: staleRecentKey)

        let reopened = QuickEntryStore(scopeProvider: { activeScope }, directory: dir, legacyDefaults: defaults)
        #expect(reopened.allTemplates().map(\.note) == ["受保护记录"])
    }

    @Test("多作用域完全隔离，未登录空作用域短路不落盘")
    func isolatesScopesAndShortCircuitsEmptyScope() throws {
        let dir = makeTempDir()
        let (defaults, suiteName) = try makeIsolatedDefaults()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: dir)
        }

        let scopeBox = MutableScopeBox("")
        let store = QuickEntryStore(scopeProvider: { scopeBox.value }, directory: dir, legacyDefaults: defaults)

        // 空作用域不读写任何文件
        store.bumpCategory(.expense, categoryID: 1)
        store.pushRecent(type: .expense, amount: "10.00", categoryID: 1, note: "未登录")
        #expect(store.topCategory(.expense) == nil)
        #expect(store.allTemplates().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: dir.path))

        scopeBox.value = "10:101"
        store.bumpCategory(.expense, categoryID: 1)
        store.pushRecent(type: .expense, amount: "22.00", categoryID: 1, note: "家庭A咖啡")

        scopeBox.value = "20:202"
        store.bumpCategory(.expense, categoryID: 2)
        store.pushRecent(type: .expense, amount: "55.00", categoryID: 2, note: "家庭B打车")

        #expect(store.fileURL(forScope: "10:101") != store.fileURL(forScope: "20:202"))
        #expect(store.topCategory(.expense) == 2)
        #expect(store.allTemplates().map(\.note) == ["家庭B打车"])

        scopeBox.value = "10:101"
        #expect(store.topCategory(.expense) == 1)
        #expect(store.allTemplates().map(\.note) == ["家庭A咖啡"])
    }

    @Test("按当前作用域清理：clearCurrentScope 同步清除受保护文件与旧键，不伤及其它作用域")
    func clearCurrentScopeRemovesOnlyActiveScopeData() throws {
        let dir = makeTempDir()
        let (defaults, suiteName) = try makeIsolatedDefaults()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: dir)
        }

        let scopeBox = MutableScopeBox("10:101")
        let store = QuickEntryStore(scopeProvider: { scopeBox.value }, directory: dir, legacyDefaults: defaults)
        store.bumpCategory(.expense, categoryID: 1)
        store.pushRecent(type: .expense, amount: "30.00", categoryID: 1, note: "账号A")

        scopeBox.value = "20:202"
        store.bumpCategory(.expense, categoryID: 2)
        store.pushRecent(type: .expense, amount: "60.00", categoryID: 2, note: "账号B")

        // 同时给尚未迁移的 30:303 写入旧 UserDefaults 键
        let unmigratedScope = "30:303"
        let unmigratedFreqKey = QuickEntryStore.freqKeyPrefix + ":" + unmigratedScope
        let unmigratedRecentKey = QuickEntryStore.recentKeyPrefix + ":" + unmigratedScope
        defaults.set(try APIJSON.encoder.encode(["EXPENSE": ["3": 2]]), forKey: unmigratedFreqKey)
        defaults.set(
            try APIJSON.encoder.encode([
                LegacyRawTemplateFixture(type: "EXPENSE", amount: "12.00", categoryId: 3, note: "未迁移C",
                                         at: 1_700_000_000_000, pinned: nil),
            ]),
            forKey: unmigratedRecentKey
        )

        // 清理 10:101：仅移除 10:101，20:202 保持完好
        scopeBox.value = "10:101"
        store.clearCurrentScope()
        #expect(!FileManager.default.fileExists(atPath: store.fileURL(forScope: "10:101").path))
        #expect(store.allTemplates().isEmpty)
        #expect(store.topCategory(.expense) == nil)

        scopeBox.value = "20:202"
        #expect(FileManager.default.fileExists(atPath: store.fileURL(forScope: "20:202").path))
        #expect(store.allTemplates().map(\.note) == ["账号B"])
        #expect(store.topCategory(.expense) == 2)

        // 清理尚未迁移的 30:303：旧 UserDefaults 明文键也必须同步清除
        scopeBox.value = unmigratedScope
        store.clearCurrentScope()
        #expect(defaults.object(forKey: unmigratedFreqKey) == nil)
        #expect(defaults.object(forKey: unmigratedRecentKey) == nil)
        #expect(store.allTemplates().isEmpty)
    }

    @Test("AppModel 与 SessionStore.clear 联动：登出 / 401 清空当前账号的受保护文件与旧键")
    func appModelSessionClearRemovesActiveScopeQuickEntry() async throws {
        let cacheDir = makeTempDir()
        let sessionDir = makeTempDir()
        let quickDir = makeTempDir()
        let (defaults, suiteName) = try makeIsolatedDefaults()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: cacheDir)
            try? FileManager.default.removeItem(at: sessionDir)
            try? FileManager.default.removeItem(at: quickDir)
        }

        let center = NotificationCenter()
        let cache = OfflineCache(directory: cacheDir)
        let app = AppModel(
            offlineCache: cache,
            notificationCenter: center,
            sessionDirectory: sessionDir,
            quickEntryDirectory: quickDir,
            quickEntryLegacyDefaults: defaults
        )

        // 另一账号（2:20）提前写入的数据不应被 1:10 登出误删
        let otherScope = "2:20"
        let otherStore = QuickEntryStore(scopeProvider: { otherScope }, directory: quickDir, legacyDefaults: defaults)
        otherStore.pushRecent(type: .expense, amount: "99.00", categoryID: 4, note: "另一账号模板")

        // 当前账号（1:10）登录并写入受保护模板 + 分类频次
        let activeSession = makeSession(familyID: 1, userID: 10)
        app.session.setSession(activeSession)
        #expect(app.session.scope == "1:10")

        app.quickEntry.bumpCategory(.expense, categoryID: 8)
        app.quickEntry.pushRecent(type: .expense, amount: "66.00", categoryID: 8, note: "晚饭")
        let activeFile = app.quickEntry.fileURL(forScope: "1:10")
        #expect(FileManager.default.fileExists(atPath: activeFile.path))
        #expect(app.quickEntry.allTemplates().count == 1)

        // 模拟登出 / 401 的会话清理路径
        app.session.clear()
        await cache.flushForTesting()

        #expect(app.session.scope.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: activeFile.path))
        #expect(defaults.object(forKey: QuickEntryStore.freqKeyPrefix + ":1:10") == nil)
        #expect(defaults.object(forKey: QuickEntryStore.recentKeyPrefix + ":1:10") == nil)

        // 同一账号重新登录后无残留数据
        app.session.setSession(activeSession)
        #expect(app.quickEntry.allTemplates().isEmpty)
        #expect(app.quickEntry.topCategory(.expense) == nil)

        // 另一账号数据保持隔离完好
        #expect(FileManager.default.fileExists(atPath: otherStore.fileURL(forScope: otherScope).path))
        #expect(otherStore.allTemplates().map(\.note) == ["另一账号模板"])
    }
}
