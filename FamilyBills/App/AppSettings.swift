import SwiftUI

// 任务 A6 · 常量与设备级设置（docs/01c-CONTRACT-APP.md §1）
// UserDefaults 持久化，各设备独立；任一属性变化立即写回。

enum AppConfig {
    /// 默认服务器（用户可在登录页修改并持久化）
    static let defaultServerURLString = "https://money.wangmazi.net"
    /// 登录设备类型：同类型会话互斥（原生登录会挤掉 iPhone PWA 的会话）
    static let loginDevice = "MOBILE"
    /// 网页写入协议版本（请求头 X-Ledger-Client-Protocol）
    static let clientProtocol = "2"
    static let appVersion = "1.0.0"
}

enum AppearanceSetting: String, Codable, Hashable, Sendable, CaseIterable {
    case system
    case light
    case dark

    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }
}

/// 设备级设置（UserDefaults 持久化，各设备独立）
@MainActor @Observable
final class AppSettings {
    static let serverURLKey = "settings.serverURL"
    static let appearanceKey = "settings.appearance"
    static let privacyKey = "settings.privacy"
    static let biometricLockKey = "settings.biometricLock"
    static let onboardingSkippedKey = "settings.onboardingSkipped"

    var serverURLString: String {
        didSet { defaults.set(serverURLString, forKey: Self.serverURLKey) }
    }
    var appearance: AppearanceSetting {
        didSet { defaults.set(appearance.rawValue, forKey: Self.appearanceKey) }
    }
    /// 隐私模式：金额一键打码
    var privacyOn: Bool {
        didSet { defaults.set(privacyOn, forKey: Self.privacyKey) }
    }
    /// Face ID / 密码解锁应用
    var biometricLockEnabled: Bool {
        didSet { defaults.set(biometricLockEnabled, forKey: Self.biometricLockKey) }
    }
    /// 新家庭上手引导已跳过
    var onboardingSkipped: Bool {
        didSet { defaults.set(onboardingSkipped, forKey: Self.onboardingSkippedKey) }
    }

    @ObservationIgnored private let defaults: UserDefaults

    init() {
        self.defaults = UserDefaults.standard
        let storedURL = defaults.string(forKey: Self.serverURLKey) ?? ""
        self.serverURLString = storedURL.isEmpty ? AppConfig.defaultServerURLString : storedURL
        let storedAppearance = defaults.string(forKey: Self.appearanceKey)
        self.appearance = storedAppearance.flatMap(AppearanceSetting.init(rawValue:)) ?? .system
        self.privacyOn = defaults.bool(forKey: Self.privacyKey)
        self.biometricLockEnabled = defaults.bool(forKey: Self.biometricLockKey)
        self.onboardingSkipped = defaults.bool(forKey: Self.onboardingSkippedKey)
    }

    /// 解析失败返回 nil
    var baseURL: URL? {
        var text = serverURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            text = AppConfig.defaultServerURLString
        }
        while text.hasSuffix("/") {
            text.removeLast()
        }
        return URL(string: text)
    }

    /// 供 RootView.preferredColorScheme 使用；.system → nil
    var colorScheme: ColorScheme? {
        switch appearance {
        case .light: return .light
        case .dark: return .dark
        case .system: return nil
        }
    }
}
