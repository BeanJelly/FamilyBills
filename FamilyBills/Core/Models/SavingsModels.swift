import Foundation
// 任务 A1 · 对应契约 docs/01a-CONTRACT-MODELS.md §10

struct SavingsContribution: Codable, Hashable, Sendable, Identifiable {
    let id: Int
    let amount: Decimal
    let contributedOn: String
    let note: String?
    let createdBy: Int
    let createdByNickname: String
}

/// 储蓄目标：记录式进度追踪，不动资金流水
struct SavingsGoal: Codable, Hashable, Sendable, Identifiable {
    let id: Int
    let name: String
    let targetAmount: Decimal
    let targetOn: String?
    let note: String?
    let archived: Bool
    let version: Int
    let contributedTotal: Decimal
    let contributions: [SavingsContribution]?
    let createdByNickname: String?
}

struct GoalInput: Encodable, Hashable, Sendable {
    var name: String
    var targetAmount: String
    var targetOn: String?
    var note: String?
    /// 编辑时必填（乐观锁）
    var version: Int?
}

struct GoalVersionRequest: Encodable, Hashable, Sendable {
    var version: Int
}

struct ContributionInput: Encodable, Hashable, Sendable {
    var amount: String
    var contributedOn: String
    var note: String?
}

/// 财务日历 / 复盘用的目标摘要
struct GoalBrief: Codable, Hashable, Sendable, Identifiable {
    let id: Int
    let name: String
    let targetOn: String?
}
