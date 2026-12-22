import Foundation
// 任务 A1 · 对应契约 docs/01a-CONTRACT-MODELS.md §7

// MARK: - 月度对账单（快照只读 + 全员确认流转）

struct StatementTotals: Codable, Hashable, Sendable {
    let grossExpense: Decimal
    let refundReduction: Decimal
    let reimbursementReduction: Decimal
    let netExpense: Decimal
    let income: Decimal
    let surplus: Decimal
    let expenseCount: Int
}

struct StatementCategory: Codable, Hashable, Sendable, Identifiable {
    let name: String
    let amount: Decimal

    /// id = 分类名：对账单快照里 TOP5 分类名唯一（服务端按分类聚合），StatementSheet / W5 的
    /// 列表身份与动画都锚在这个稳定 id 上，不要改成别的键
    var id: String { name }
}

struct StatementMember: Codable, Hashable, Sendable, Identifiable {
    let memberId: Int
    let nickname: String
    let income: Decimal
    let expense: Decimal

    var id: Int { memberId }
}

struct StatementReceivables: Codable, Hashable, Sendable {
    let openCount: Int
    let outstanding: Decimal
    let overdueOutstanding: Decimal
}

struct StatementChanges: Codable, Hashable, Sendable {
    let deleted: Int
    let restored: Int
}

struct ReopenDiff: Codable, Hashable, Sendable {
    let netExpenseDelta: Decimal
    let expenseCountDelta: Int
}

struct StatementSnapshot: Codable, Hashable, Sendable {
    /// yyyy-MM
    let month: String
    let familySize: Int
    let totals: StatementTotals
    let categories: [StatementCategory]
    let members: [StatementMember]
    let receivables: StatementReceivables
    let budgetTotal: Decimal?
    let changes: StatementChanges
    /// 重新对账后的差异
    let reopenedDiff: ReopenDiff?
}

struct StatementRow: Codable, Hashable, Sendable, Identifiable {
    let id: Int
    /// yyyy-MM
    let yearMonth: String
    let version: Int
    /// OPEN / CLOSED
    let status: String
    let netExpense: Decimal
    let expenseCount: Int
    let generatedAt: Date
    let closedAt: Date?
    let confirmedCount: Int
    let memberCount: Int
}

struct StatementDetailMember: Codable, Hashable, Sendable, Identifiable {
    let memberId: Int
    let nickname: String
    let confirmedAt: Date?

    var id: Int { memberId }
}

struct StatementEvent: Codable, Hashable, Sendable, Identifiable {
    let id: Int
    /// CONFIRM / REOPEN / DISPUTE
    let action: String
    let actorId: Int
    let actorNickname: String
    let entryId: Int?
    let note: String?
    let createdAt: Date
}

struct StatementDetail: Codable, Hashable, Sendable {
    let row: StatementRow
    let snapshot: StatementSnapshot
    let members: [StatementDetailMember]
    let events: [StatementEvent]
}

struct StatementGenerateRequest: Encodable, Hashable, Sendable {
    var month: String
}

struct StatementEventRequest: Encodable, Hashable, Sendable {
    var action: String
    var entryId: Int?
    var note: String?
}
