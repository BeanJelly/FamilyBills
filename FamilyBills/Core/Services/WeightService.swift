import Foundation

/// 体重记录与身体档案（契约 01b §3.7）
@MainActor
final class WeightService {
    private let api: APIClient

    init(api: APIClient) { self.api = api }

    func list() async throws -> WeightResponse {
        try await api.request(.get, "weights")
    }

    func record(_ input: WeightRecordRequest) async throws -> WeightResponse {
        try await api.request(.post, "weights", body: try api.encode(input))
    }

    func delete(id: Int) async throws -> WeightResponse {
        try await api.request(.delete, "weights/\(id)")
    }

    func saveProfile(_ input: BodyProfileRequest) async throws {
        try await api.requestEmpty(.put, "body-profile", body: try api.encode(input))
    }
}
