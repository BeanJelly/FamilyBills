import Foundation

/// 周期账单规则（契约 01b §3.7）
@MainActor
final class RecurringService {
    private let api: APIClient

    init(api: APIClient) { self.api = api }

    private struct EmptyBody: Encodable {}

    func list() async throws -> [Recurring] {
        try await api.request(.get, "recurring")
    }

    func create(_ input: RecurringInput) async throws {
        try await api.requestEmpty(.post, "recurring", body: try api.encode(input))
    }

    func update(id: Int, input: RecurringInput) async throws {
        try await api.requestEmpty(.put, "recurring/\(id)", body: try api.encode(input))
    }

    func disable(id: Int) async throws {
        try await api.requestEmpty(.delete, "recurring/\(id)")
    }

    /// 本期跳过（不记账，直接滚到下一期）
    func skip(id: Int) async throws {
        try await api.requestEmpty(.post, "recurring/\(id)/skip", body: try api.encode(EmptyBody()))
    }

    /// 立即补记本期账目
    func generateNow(id: Int) async throws {
        try await api.requestEmpty(.post, "recurring/\(id)/generate-now", body: try api.encode(EmptyBody()))
    }
}
