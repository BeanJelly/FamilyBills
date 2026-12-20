import Foundation

/// 系统设置 / 用量总览 / 自动化任务 / 功能使用度（仅管理员，契约 01b §3.8）
@MainActor
final class AdminService {
    private let api: APIClient

    init(api: APIClient) { self.api = api }

    private struct EmptyBody: Encodable {}

    func settings() async throws -> AdminSettings {
        try await api.request(.get, "admin/settings")
    }

    func updateSettings(_ input: AdminSettingsUpdate) async throws -> AdminSettings {
        try await api.request(.put, "admin/settings", body: try api.encode(input))
    }

    /// 清空邀请码（inviteCode 置空串）
    func clearInviteCode() async throws -> AdminSettings {
        try await api.request(.put, "admin/settings",
                              body: try api.encode(AdminInviteCodeClear(inviteCode: "")))
    }

    func generateInviteCode() async throws -> InviteCodeResult {
        try await api.request(.post, "admin/settings/invite-code")
    }

    func overview() async throws -> UsageOverview {
        try await api.request(.get, "admin/overview")
    }

    /// 自动化任务清单：字典转数组，按 task 排序
    func automationTasks() async throws -> [AutomationTask] {
        let response: AutomationTasksResponse = try await api.request(.get, "admin/automation")
        return response.tasks
            .map { AutomationTask(task: $0.key, label: $0.value) }
            .sorted { $0.task < $1.task }
    }

    func runAutomationTask(_ task: String) async throws {
        let encoded = try APIClient.encodePathSegment(task)
        try await api.requestEmpty(.post, "admin/automation/\(encoded)", body: try api.encode(EmptyBody()))
    }

    func featureUsage() async throws -> [FeatureUsageRow] {
        try await api.request(.get, "admin/usage")
    }
}
