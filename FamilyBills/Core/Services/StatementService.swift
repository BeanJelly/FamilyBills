import Foundation

/// 月度对账单（快照只读 + 全员确认流转）（契约 01b §3.5）
@MainActor
final class StatementService {
    private let api: APIClient

    init(api: APIClient) { self.api = api }

    func list() async throws -> [StatementRow] {
        try await api.request(.get, "statements")
    }

    func detail(id: Int) async throws -> StatementDetail {
        try await api.request(.get, "statements/\(id)")
    }

    /// 手动补生成（仅已结束月份，幂等）：已存在时服务端直接返回既有单
    func generate(month: String) async throws -> StatementDetail {
        try await api.request(.post, "statements/generate",
                              body: try api.encode(StatementGenerateRequest(month: month)))
    }

    /// CONFIRM / REOPEN / DISPUTE；本端不涉及单笔账目争议（entryId 恒空，编码时省略）
    func event(id: Int, action: String, note: String? = nil) async throws -> StatementDetail {
        try await api.request(.post, "statements/\(id)/events",
                              body: try api.encode(StatementEventRequest(action: action, entryId: nil, note: note)))
    }
}
