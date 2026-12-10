import Foundation
// 任务 A1 · 对应契约 docs/01a-CONTRACT-MODELS.md §11

struct WeightItem: Codable, Hashable, Sendable, Identifiable {
    let id: Int
    let memberId: Int
    let nickname: String
    let recordedOn: String
    let weightKg: Decimal
    let bodyFatPct: Decimal?
}

struct BodyProfile: Codable, Hashable, Sendable, Identifiable {
    let memberId: Int
    let heightCm: Int
    /// MALE / FEMALE
    let gender: String
    let age: Int

    var id: Int { memberId }
}

struct WeightResponse: Codable, Hashable, Sendable {
    let items: [WeightItem]
    let profiles: [BodyProfile]?
}

struct WeightRecordRequest: Encodable, Hashable, Sendable {
    var weightKg: String
    /// nil = 今天
    var recordedOn: String?
}

struct BodyProfileRequest: Encodable, Hashable, Sendable {
    var heightCm: Int
    var gender: String
    var age: Int
}
