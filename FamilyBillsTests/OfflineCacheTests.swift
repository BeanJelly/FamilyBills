import Foundation
import Testing
import UIKit
@testable import FamilyBills

private struct OfflineCacheSamplePayload: Codable, Equatable, Sendable {
    let name: String
    let amount: Decimal
}

/// 离线只读缓存测试（FamilyBills/Core/Stores/OfflineCache.swift）
@Suite("离线只读缓存")
@MainActor
struct OfflineCacheTests {
    private func makeTempDir() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("FamilyBillsOfflineCacheTests-" + UUID().uuidString, isDirectory: true)
    }

    @Test("保存后命中内存层；新建同目录实例可从磁盘恢复")
    func savesAndReloadsAcrossInstances() async {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = OfflineCache(directory: dir)
        let value = OfflineCacheSamplePayload(name: "本月汇总", amount: Decimal(string: "1234.56", locale: nil) ?? 0)
        cache.save(value, key: "stats:1:2026-05", group: "stats:1:", maxGroupEntries: 3)
        await cache.flushForTesting()

        let fromMemory = cache.load(OfflineCacheSamplePayload.self, key: "stats:1:2026-05")
        #expect(fromMemory?.data == value)

        let coldCache = OfflineCache(directory: dir)
        let fromDisk = coldCache.load(OfflineCacheSamplePayload.self, key: "stats:1:2026-05")
        #expect(fromDisk?.data == value)
    }

    @Test("clearGroup 定向清空同前缀缓存而不伤及其它分组")
    func clearGroupRemovesMatchingPrefixOnly() async {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = OfflineCache(directory: dir)
        cache.save(OfflineCacheSamplePayload(name: "A", amount: 1), key: "ledger:1:2026-04")
        cache.save(OfflineCacheSamplePayload(name: "B", amount: 2), key: "ledger:1:2026-05")
        cache.save(OfflineCacheSamplePayload(name: "C", amount: 3), key: "weights:1")
        await cache.flushForTesting()

        cache.clearGroup("ledger:1:")
        await cache.flushForTesting()

        #expect(cache.load(OfflineCacheSamplePayload.self, key: "ledger:1:2026-04") == nil)
        #expect(cache.load(OfflineCacheSamplePayload.self, key: "ledger:1:2026-05") == nil)
        #expect(cache.load(OfflineCacheSamplePayload.self, key: "weights:1")?.data.name == "C")
    }

    @Test("clearAll 后水位隔离阻止读到旧磁盘缓存")
    func clearAllPreventsStaleReads() async {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = OfflineCache(directory: dir)
        cache.save(OfflineCacheSamplePayload(name: "旧数据", amount: 99), key: "accounts:1")
        await cache.flushForTesting()

        cache.clearAll()
        #expect(cache.load(OfflineCacheSamplePayload.self, key: "accounts:1") == nil)
        await cache.flushForTesting()

        let reopened = OfflineCache(directory: dir)
        #expect(reopened.load(OfflineCacheSamplePayload.self, key: "accounts:1") == nil)
    }

    @Test("同一秒内 clearAll → save → trimMemory → load：代数判定优先于时间水位，读到刚存的新值")
    func sameSecondClearSaveTrimLoadReturnsNewValue() async {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = OfflineCache(directory: dir)
        cache.save(OfflineCacheSamplePayload(name: "旧值", amount: 1), key: "ledger:1:2026-06")
        await cache.flushForTesting()

        // 登出 → 立即换号登录的时序：清空与重存落在同一秒，文件时间戳无法区分新旧，
        // 必须靠 clearAll() 写进文件的 generation（代数）判定
        cache.clearAll()
        let fresh = OfflineCacheSamplePayload(name: "新值", amount: 2)
        cache.save(fresh, key: "ledger:1:2026-06")
        await cache.flushForTesting()
        cache.trimMemory()

        // trimMemory 之后只能走磁盘：旧实现按时间水位会把同秒写入的文件误判为清空前的旧文件返回 nil
        let reloaded = cache.load(OfflineCacheSamplePayload.self, key: "ledger:1:2026-06")
        #expect(reloaded?.data == fresh)
    }

    @Test("超过 TTL 的缓存视为失效")
    func expiredCacheReturnsNil() async {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = OfflineCache(directory: dir)
        cache.save(OfflineCacheSamplePayload(name: "过期校验", amount: 10), key: "ttl:1")
        await cache.flushForTesting()
        try? await Task.sleep(for: .milliseconds(30))

        #expect(cache.load(OfflineCacheSamplePayload.self, key: "ttl:1", maxAge: 0.001) == nil)
    }

    @Test("trimMemory 仅清空内存缓存层，保留磁盘快照供后续按需回填")
    func trimMemoryClearsMemoryLayerWhilePreservingDisk() async {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = OfflineCache(directory: dir)
        let original = OfflineCacheSamplePayload(name: "内存快照", amount: 10)
        cache.save(original, key: "ledger:1:2026-06")
        await cache.flushForTesting()
        #expect(cache.memoryEntryCountForTesting == 1)

        // 用另一实例覆盖磁盘文件，证明 trimMemory 前命中内存层、之后回退读盘
        let writer = OfflineCache(directory: dir)
        let updated = OfflineCacheSamplePayload(name: "磁盘新快照", amount: 25)
        writer.save(updated, key: "ledger:1:2026-06")
        await writer.flushForTesting()

        #expect(cache.load(OfflineCacheSamplePayload.self, key: "ledger:1:2026-06")?.data == original)

        cache.trimMemory()
        #expect(cache.memoryEntryCountForTesting == 0)

        let reloaded = cache.load(OfflineCacheSamplePayload.self, key: "ledger:1:2026-06")
        #expect(reloaded?.data == updated)
        #expect(cache.memoryEntryCountForTesting == 1)
    }

    @Test("收到系统内存告警通知时触发 OfflineCache.trimMemory 并随 AppModel 释放自动解绑")
    func memoryWarningNotificationTrimsCacheAndReleasesCleanly() async throws {
        let cacheDir = makeTempDir()
        let sessionDir = makeTempDir()
        let quickEntryDir = makeTempDir()
        let suiteName = "FamilyBillsOfflineCacheMemoryWarningTests-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: cacheDir)
            try? FileManager.default.removeItem(at: sessionDir)
            try? FileManager.default.removeItem(at: quickEntryDir)
        }

        let center = NotificationCenter()
        let cache = OfflineCache(directory: cacheDir)
        let payload = OfflineCacheSamplePayload(name: "告警测试", amount: 88)
        cache.save(payload, key: "stats:1:2026-06")
        await cache.flushForTesting()
        #expect(cache.memoryEntryCountForTesting == 1)

        weak var weakApp: AppModel?
        do {
            let app = AppModel(
                offlineCache: cache,
                notificationCenter: center,
                sessionDirectory: sessionDir,
                quickEntryDirectory: quickEntryDir,
                quickEntryLegacyDefaults: defaults
            )
            weakApp = app
            #expect(weakApp != nil)

            center.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
            for _ in 0..<50 {
                if cache.memoryEntryCountForTesting == 0 { break }
                try? await Task.sleep(for: .milliseconds(10))
            }
            #expect(cache.memoryEntryCountForTesting == 0)

            // 磁盘文件仍完整，重新加载会回填内存层
            let fromDisk = cache.load(OfflineCacheSamplePayload.self, key: "stats:1:2026-06")
            #expect(fromDisk?.data == payload)
            #expect(cache.memoryEntryCountForTesting == 1)
        }

        // AppModel 释放后无循环引用，且观察者已自动解绑，不再响应后续通知
        await Task.yield()
        #expect(weakApp == nil)
        center.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(cache.memoryEntryCountForTesting == 1)
    }
}
