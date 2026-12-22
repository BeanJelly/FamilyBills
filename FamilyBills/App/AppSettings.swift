import SwiftUI

// 任务 A6 · 常量与设备级设置（docs/01c-CONTRACT-APP.md §1）
// UserDefaults 持久化，各设备独立；任一属性变化立即写回。

enum AppConfig {
    /// 兜底默认服务器（当 Info.plist 未注入或值非法时使用）
    static let fallbackServerURLString = "https://money.wangmazi.net"
    /// Info.plist 中注入默认服务器地址的键名（由 Config/*.xcconfig 与 project.yml 提供）
    static let defaultServerURLInfoKey = "FamilyBillsDefaultServerURL"
    /// 默认服务器（优先读取构建期注入配置；用户可在登录页修改并持久化）
    static let defaultServerURLString: String = resolveDefaultServerURL(
        from: Bundle.main.object(forInfoDictionaryKey: defaultServerURLInfoKey) as? String
    )
    /// 登录设备类型：同类型会话互斥（原生登录会挤掉 iPhone PWA 的会话）
    static let loginDevice = "MOBILE"
    /// 网页写入协议版本（请求头 X-Ledger-Client-Protocol）
    static let clientProtocol = "2"
    /// 应用版本（读构建注入的 CFBundleShortVersionString；拿不到时回退兜底值）
    static let appVersion = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0.12"

    /// 规范化构建期注入的默认服务器地址；空串、未展开占位符（`$(...)`）或非法 http(s) URL 回退到兜底值
    static func resolveDefaultServerURL(
        from rawValue: String?,
        fallback: String = fallbackServerURLString
    ) -> String {
        var text = (rawValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") {
            text.removeLast()
        }
        guard !text.isEmpty,
              !text.contains("$("),
              let url = URL(string: text),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty else {
            return fallback
        }
        return text
    }

    /// 服务器地址的统一严格校验（URLComponents，比 URL 更严）：scheme 必须是 http / https、
    /// 主机非空、不带账号 / 密码 / 查询串 / 锚点、端口在 1…65535；路径尾斜杠去掉。
    /// 校验通过返回归一化后的地址，非法返回 nil——登录页输入框、AppModel.updateServerURL、
    /// AppSettings.baseURL 三处共用同一把尺子
    static func validatedServerURLString(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var candidate = trimmed
        while candidate.hasSuffix("/") {
            candidate = String(candidate.dropLast())
        }
        guard let components = URLComponents(string: candidate),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty,
              // 拒绝带账号密码 / 查询串 / 锚点的地址（它们不属于服务器基地址，且可能被用来注入参数）
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              // 端口必须在 1…65535（0 与负数、超大值都拒绝）
              components.port.map({ (1...65535).contains($0) }) ?? true else {
            return nil
        }
        return candidate
    }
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
    static let dailyLedgerReminderEnabledKey = "settings.dailyLedgerReminderEnabled"
    static let dailyLedgerReminderMinutesKey = "settings.dailyLedgerReminderMinutes"
    static let dailyWeightReminderEnabledKey = "settings.dailyWeightReminderEnabled"
    static let dailyWeightReminderMinutesKey = "settings.dailyWeightReminderMinutes"
    static let billDueReminderEnabledKey = "settings.billDueReminderEnabled"
    static let budgetAlertEnabledKey = "settings.budgetAlertEnabled"
    static let chatNotificationEnabledKey = "settings.chatNotificationEnabled"
    static let healthKitSyncEnabledKey = "settings.healthKitSyncEnabled"
    static let healthKitAutoWriteEnabledKey = "settings.healthKitAutoWriteEnabled"
    static let healthKitLastSyncAtKey = "settings.healthKitLastSyncAt"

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
    // ---- 通知与提醒（docs/specs/ios-notifications-spec.md）----

    /// 每日固定时间记账提醒（默认关闭，21:00）
    var dailyLedgerReminderEnabled: Bool {
        didSet { defaults.set(dailyLedgerReminderEnabled, forKey: Self.dailyLedgerReminderEnabledKey) }
    }
    /// 距 0 点的分钟数（0...1_439；越界值在内存与落盘前都收敛）
    var dailyLedgerReminderMinutes: Int {
        didSet {
            let clamped = min(max(dailyLedgerReminderMinutes, 0), 1_439)
            if clamped != dailyLedgerReminderMinutes {
                // didSet 里再赋值会同步再触发一次 didSet（值已夹紧，直接落盘后返回）
                dailyLedgerReminderMinutes = clamped
                return
            }
            defaults.set(dailyLedgerReminderMinutes, forKey: Self.dailyLedgerReminderMinutesKey)
        }
    }
    /// 每日固定时间体重提醒（默认关闭，08:30）
    var dailyWeightReminderEnabled: Bool {
        didSet { defaults.set(dailyWeightReminderEnabled, forKey: Self.dailyWeightReminderEnabledKey) }
    }
    var dailyWeightReminderMinutes: Int {
        didSet {
            let clamped = min(max(dailyWeightReminderMinutes, 0), 1_439)
            if clamped != dailyWeightReminderMinutes {
                dailyWeightReminderMinutes = clamped
                return
            }
            defaults.set(dailyWeightReminderMinutes, forKey: Self.dailyWeightReminderMinutesKey)
        }
    }
    /// 周期账单 / 信用卡还款 / 待收回 的到期前提醒（默认开启）
    var billDueReminderEnabled: Bool {
        didSet { defaults.set(billDueReminderEnabled, forKey: Self.billDueReminderEnabledKey) }
    }
    /// 当月预算用到 80% / 超支时提醒（默认开启，每月每档至多一次）
    var budgetAlertEnabled: Bool {
        didSet { defaults.set(budgetAlertEnabled, forKey: Self.budgetAlertEnabledKey) }
    }
    /// 家庭聊天新消息横幅（默认开启）
    var chatNotificationEnabled: Bool {
        didSet { defaults.set(chatNotificationEnabled, forKey: Self.chatNotificationEnabledKey) }
    }

    // ---- Apple 健康（HealthKit 体重同步）----

    /// 与「健康」App 联动总开关（默认关闭；开启时请求体重读写授权）
    var healthKitSyncEnabled: Bool {
        didSet { defaults.set(healthKitSyncEnabled, forKey: Self.healthKitSyncEnabledKey) }
    }
    /// 记体重成功后自动写入「健康」（默认开启；需先开总开关才生效）
    var healthKitAutoWriteEnabled: Bool {
        didSet { defaults.set(healthKitAutoWriteEnabled, forKey: Self.healthKitAutoWriteEnabledKey) }
    }
    /// 最近一次从「健康」导入的时间（Unix 时间戳存取；置 nil 时清空 key）
    var healthKitLastSyncAt: Date? {
        didSet {
            if let last = healthKitLastSyncAt {
                defaults.set(last.timeIntervalSince1970, forKey: Self.healthKitLastSyncAtKey)
            } else {
                defaults.removeObject(forKey: Self.healthKitLastSyncAtKey)
            }
        }
    }

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let storedURL = defaults.string(forKey: Self.serverURLKey) ?? ""
        self.serverURLString = storedURL.isEmpty ? AppConfig.defaultServerURLString : storedURL
        let storedAppearance = defaults.string(forKey: Self.appearanceKey)
        self.appearance = storedAppearance.flatMap(AppearanceSetting.init(rawValue:)) ?? .system
        self.privacyOn = defaults.bool(forKey: Self.privacyKey)
        self.biometricLockEnabled = defaults.bool(forKey: Self.biometricLockKey)
        self.onboardingSkipped = defaults.bool(forKey: Self.onboardingSkippedKey)
        self.dailyLedgerReminderEnabled = defaults.bool(forKey: Self.dailyLedgerReminderEnabledKey)
        let storedLedgerMinutes = defaults.object(forKey: Self.dailyLedgerReminderMinutesKey) as? Int ?? 1_260
        self.dailyLedgerReminderMinutes = min(max(storedLedgerMinutes, 0), 1_439)
        self.dailyWeightReminderEnabled = defaults.bool(forKey: Self.dailyWeightReminderEnabledKey)
        let storedWeightMinutes = defaults.object(forKey: Self.dailyWeightReminderMinutesKey) as? Int ?? 510
        self.dailyWeightReminderMinutes = min(max(storedWeightMinutes, 0), 1_439)
        self.billDueReminderEnabled = defaults.object(forKey: Self.billDueReminderEnabledKey) as? Bool ?? true
        self.budgetAlertEnabled = defaults.object(forKey: Self.budgetAlertEnabledKey) as? Bool ?? true
        self.chatNotificationEnabled = defaults.object(forKey: Self.chatNotificationEnabledKey) as? Bool ?? true
        self.healthKitSyncEnabled = defaults.bool(forKey: Self.healthKitSyncEnabledKey)
        self.healthKitAutoWriteEnabled = defaults.object(forKey: Self.healthKitAutoWriteEnabledKey) as? Bool ?? true
        self.healthKitLastSyncAt = (defaults.object(forKey: Self.healthKitLastSyncAtKey) as? Double)
            .map { Date(timeIntervalSince1970: $0) }
    }

    /// 非法地址（scheme 不对、无主机名、带账号密码 / 查询 / 锚点、端口越界）都返回 nil
    var baseURL: URL? {
        var text = serverURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            text = AppConfig.defaultServerURLString
        }
        guard let validated = AppConfig.validatedServerURLString(text) else { return nil }
        return URL(string: validated)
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
