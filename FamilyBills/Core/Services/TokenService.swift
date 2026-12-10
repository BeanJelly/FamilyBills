import Foundation

/// API Token 管理（契约 01b §3.8）
@MainActor
final class TokenService {
    private let api: APIClient

    init(api: APIClient) { self.api = api }

    func list() async throws -> [TokenRow] {
        try await api.request(.get, "tokens")
    }

    /// 新建 Token：完整值只在创建响应里出现一次
    func create() async throws -> TokenCreation {
        try await api.request(.post, "tokens")
    }

    func revoke(id: Int) async throws {
        try await api.requestEmpty(.delete, "tokens/\(id)")
    }
}
