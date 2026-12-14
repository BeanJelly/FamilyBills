import Foundation
import Testing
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
}
