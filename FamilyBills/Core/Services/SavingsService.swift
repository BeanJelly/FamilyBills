import Foundation

/// 储蓄目标：记录式进度追踪，不动资金流水（契约 01b §3.7）
@MainActor
final class SavingsService {
    private let api: APIClient

    init(api: APIClient) { self.api = api }

    func list() async throws -> [SavingsGoal] {
        try await api.request(.get, "goals")
    }

    func create(_ input: GoalInput) async throws -> SavingsGoal {
        try await api.request(.post, "goals", body: try api.encode(input))
    }

    func update(id: Int, input: GoalInput) async throws -> SavingsGoal {
        try await api.request(.put, "goals/\(id)", body: try api.encode(input))
    }

    func archive(id: Int, version: Int) async throws -> SavingsGoal {
        try await api.request(.post, "goals/\(id)/archive",
                              body: try api.encode(GoalVersionRequest(version: version)))
    }

    func restore(id: Int, version: Int) async throws -> SavingsGoal {
        try await api.request(.post, "goals/\(id)/restore",
                              body: try api.encode(GoalVersionRequest(version: version)))
    }

    /// 物理删除（仅归档态可删）：目标与其存入记录一起消失，不可恢复
    func delete(id: Int) async throws {
        try await api.requestEmpty(.delete, "goals/\(id)")
    }

    func contribute(goalID: Int, _ input: ContributionInput) async throws -> SavingsGoal {
        try await api.request(.post, "goals/\(goalID)/contributions", body: try api.encode(input))
    }

    func removeContribution(goalID: Int, contributionID: Int) async throws -> SavingsGoal {
        try await api.request(.delete, "contributions/\(contributionID)", query: ["goalId": String(goalID)])
    }
}
