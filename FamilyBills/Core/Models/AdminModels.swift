import Foundation
// 任务 A1 · 对应契约 docs/01a-CONTRACT-MODELS.md §14

// MARK: - 系统设置（仅管理员）

struct AdminSettings: Codable, Hashable, Sendable {
    let registrationOpen: Bool
    let familyMaxMembers: Int
    let inviteCode: String?
    let weeklyReportEnabled: Bool
    let dueReminderEnabled: Bool
    let automationEnabled: Bool
    let backupLastDailyAt: String?
    /// JSON 字符串，解析为 RestoreDrill
    let restoreDrillLast: String?
}

struct AdminSettingsUpdate: Encodable, Hashable, Sendable {
    var registrationOpen: Bool
    var familyMaxMembers: Int
    var weeklyReportEnabled: Bool
    var dueReminderEnabled: Bool
    var automationEnabled: Bool
}

struct AdminInviteCodeClear: Encodable, Hashable, Sendable {
    var inviteCode: String
}

struct InviteCodeResult: Codable, Hashable, Sendable {
    let inviteCode: String
}

struct RestoreDrill: Codable, Hashable, Sendable {
    /// yyyyMMdd
    let date: String?
    let status: String
    let entries: Int?
    let error: String?
}

// MARK: - 用量总览 / 自动化 / 功能使用度

struct UsageOverview: Codable, Hashable, Sendable {
    struct GLM: Codable, Hashable, Sendable {
        let maxPerFamilyPerWindow: Int
        let activeWindows: Int
        let usedTotal: Int
    }

    let families: Int
    let users: Int
    let entries: Int
    let entriesLast30d: Int
    let chatMessages: Int
    let chatAttachments: Int
    let attachmentBytes: Int
    let pushSubscriptions: Int
    let statements: Int
    let receivables: Int
    let glm: GLM
    let generatedAt: String
}

/// GET /admin/automation 返回 `{ "tasks": { "<task>": "<label>" } }`
struct AutomationTasksResponse: Codable, Hashable, Sendable {
    let tasks: [String: String]
}

struct AutomationTask: Identifiable, Hashable, Sendable {
    let task: String
    let label: String

    var id: String { task }
}

struct FeatureUsageRow: Codable, Hashable, Sendable, Identifiable {
    /// 与 UsageTracker 的功能键一致（entry.create 等）
    let feature: String
    /// yyyy-MM
    let month: String
    let days: Int

    var id: String { "\(feature)-\(month)" }
}
