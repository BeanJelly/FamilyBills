import Foundation
import SwiftUI
import Testing
@testable import FamilyBills

/// 多环境配置解析与设备级设置持久化测试（FamilyBills/App/AppSettings.swift）
@Suite("多环境配置与设备设置")
@MainActor
struct AppConfigTests {
    @Test("AppConfig.resolveDefaultServerURL 规范化合法地址并拒绝未展开占位符与非法协议")
    func resolveDefaultServerURLValidatesAndNormalizes() {
        #expect(
            AppConfig.resolveDefaultServerURL(
                from: "  https://bills.example.com///  ",
                fallback: "https://fallback.test"
            ) == "https://bills.example.com"
        )
        #expect(
            AppConfig.resolveDefaultServerURL(
                from: "http://192.168.1.10:8080/ledger/",
                fallback: "https://fallback.test"
            ) == "http://192.168.1.10:8080/ledger"
        )
        // 未展开的 Xcode 构建占位符必须回退到兜底地址
        #expect(
            AppConfig.resolveDefaultServerURL(
                from: "$(APP_SERVER_SCHEME)://$(APP_SERVER_HOST)",
                fallback: "https://fallback.test"
            ) == "https://fallback.test"
        )
        #expect(
            AppConfig.resolveDefaultServerURL(
                from: "https://$(APP_SERVER_HOST)",
                fallback: "https://fallback.test"
            ) == "https://fallback.test"
        )
        // 空串、缺 host 或非 http(s) 协议均回退到兜底地址
        #expect(
            AppConfig.resolveDefaultServerURL(from: nil, fallback: "https://fallback.test")
                == "https://fallback.test"
        )
        #expect(
            AppConfig.resolveDefaultServerURL(from: "   ", fallback: "https://fallback.test")
                == "https://fallback.test"
        )
        #expect(
            AppConfig.resolveDefaultServerURL(from: "ftp://example.com", fallback: "https://fallback.test")
                == "https://fallback.test"
        )
        #expect(
            AppConfig.resolveDefaultServerURL(from: "https://", fallback: "https://fallback.test")
                == "https://fallback.test"
        )
    }

    @Test("AppSettings 支持独立 UserDefaults 注入、持久化写回、分钟越界收敛与 baseURL 校验")
    func appSettingsIsolationAndPersistence() {
        let suiteName = "familybills.tests.appsettings." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("无法创建隔离 UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        #expect(settings.serverURLString == AppConfig.defaultServerURLString)
        #expect(settings.appearance == .system)
        #expect(settings.colorScheme == nil)
        #expect(settings.dailyLedgerReminderMinutes == 1_260)
        #expect(settings.dailyWeightReminderMinutes == 510)

        settings.serverURLString = "https://staging.example.com///"
        #expect(settings.baseURL?.absoluteString == "https://staging.example.com")

        settings.serverURLString = "ftp://invalid.example.com"
        #expect(settings.baseURL == nil)

        settings.serverURLString = "   "
        #expect(settings.baseURL?.absoluteString == AppConfig.defaultServerURLString)

        settings.appearance = .dark
        #expect(settings.colorScheme == .dark)

        settings.dailyLedgerReminderMinutes = -50
        #expect(settings.dailyLedgerReminderMinutes == 0)
        settings.dailyLedgerReminderMinutes = 9_999
        #expect(settings.dailyLedgerReminderMinutes == 1_439)

        settings.dailyWeightReminderMinutes = 2_000
        #expect(settings.dailyWeightReminderMinutes == 1_439)

        // 重建实例应从同一隔离 UserDefaults 读回持久化值
        settings.serverURLString = "https://team.example.com"
        let reopened = AppSettings(defaults: defaults)
        #expect(reopened.serverURLString == "https://team.example.com")
        #expect(reopened.appearance == .dark)
        #expect(reopened.dailyLedgerReminderMinutes == 1_439)
        #expect(reopened.dailyWeightReminderMinutes == 1_439)
    }
}
