import Foundation
// 任务 A1 · 对应契约 docs/01a-CONTRACT-MODELS.md §6

// MARK: - 结算（原支出的退款 / 可再退额度 / 报销摘要）

/// 退款来源：NEW 新登记；LINKED_INCOME 由历史收入关联而来
enum RecoveryOrigin: String, Codable, Hashable, Sendable {
    case new = "NEW"
    case linkedIncome = "LINKED_INCOME"

    /// 服务端未来可能新增来源：未知字符串容错映射为 unknown 而不是整条记录解码失败
    case unknown

    init(from decoder: Decoder) throws {
        // 值必须是字符串：类型不对（数字 / 结构）要如实抛错让调用方看到坏数据；
        // 未知字符串才映射为 unknown（服务端未来新增来源时不至于整条记录解码失败）
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = RecoveryOrigin(rawValue: raw) ?? .unknown
    }
}

struct RefundSummary: Codable, Hashable, Sendable, Identifiable {
    let id: Int
    let amount: Decimal
    let occurredOn: String
    let occurredTime: String?
    let memberId: Int
    let memberNickname: String
    let accountId: Int?
    let accountName: String?
    let note: String?
    let recoveryOrigin: RecoveryOrigin?
    let version: Int
}

struct ReceiptSummary: Codable, Hashable, Sendable, Identifiable {
    let id: Int
    let amount: Decimal
    let occurredOn: String
    let occurredTime: String?
    let memberId: Int
    let memberNickname: String
    let accountId: Int?
    let accountName: String?
    let note: String?
    let version: Int
}

struct ReceivableBrief: Codable, Hashable, Sendable, Identifiable {
    let id: Int
    let version: Int
    /// REIMBURSEMENT / ADVANCE（后端缺省时回退为报销）
    let kind: String?
    let counterparty: String
    let expectedAmount: Decimal
    let receivedAmount: Decimal
    let outstandingAmount: Decimal
    let expectedOn: String?
    let note: String?
    let active: Bool
    let overdue: Bool
    let receipts: [ReceiptSummary]

    var resolvedKind: String {
        kind ?? APIConstants.receivableReimbursement
    }

    var isAdvance: Bool {
        resolvedKind == APIConstants.receivableAdvance
    }
}

struct SettlementView: Codable, Hashable, Sendable {
    let sourceId: Int
    let sourceVersion: Int
    let originalAmount: Decimal
    let categoryName: String
    let categoryIcon: String
    let occurredOn: String
    let note: String?
    let refundTotal: Decimal
    let netExpense: Decimal
    let availableRefund: Decimal
    let refundCount: Int
    let refunds: [RefundSummary]
    let receivable: ReceivableBrief?
}

/// 退款 / 撤销 / 恢复 / 解除关联 / 关联收入 的统一响应
struct CommandResult: Codable, Hashable, Sendable {
    let operationId: String
    let replayed: Bool
    let recoveryId: Int?
    let appliedVersion: Int
    let sourceVersion: Int
    /// ACTIVE / DELETED / UNKNOWN
    let status: String
    let settlement: SettlementView
}

// MARK: - 待收回（报销 / 代垫）

struct ReceivableSource: Codable, Hashable, Sendable {
    let id: Int
    let amount: Decimal
    let categoryName: String
    let categoryIcon: String
    let occurredOn: String
    let note: String?
    let memberId: Int
    let memberNickname: String
}

struct ReceivableView: Codable, Hashable, Sendable, Identifiable {
    let id: Int
    let version: Int
    let sourceEntryId: Int
    let sourceVersion: Int
    /// REIMBURSEMENT / ADVANCE
    let kind: String
    let counterparty: String
    let expectedAmount: Decimal
    let receivedAmount: Decimal
    let outstandingAmount: Decimal
    let expectedOn: String?
    let note: String?
    let active: Bool
    let overdue: Bool
    /// PENDING / PARTIAL / SETTLED / CANCELLED
    let progress: String
    let createdAt: Date
    let source: ReceivableSource
    let receipts: [ReceiptSummary]
}

/// 列表行：来源摘要是扁平字段
struct ReceivableListItem: Codable, Hashable, Sendable, Identifiable {
    let id: Int
    let version: Int
    let sourceEntryId: Int
    let kind: String
    let counterparty: String
    let expectedAmount: Decimal
    let receivedAmount: Decimal
    let outstandingAmount: Decimal
    let expectedOn: String?
    let note: String?
    let active: Bool
    let overdue: Bool
    let progress: String
    let createdAt: Date
    let sourceAmount: Decimal
    let sourceCategoryName: String
    let sourceOccurredOn: String
    let sourceMemberId: Int
    let sourceMemberNickname: String
}

struct ReceivableTotals: Codable, Hashable, Sendable {
    let count: Int
    let outstanding: Decimal
    let overdueOutstanding: Decimal
}

struct ReceivableList: Codable, Hashable, Sendable {
    let items: [ReceivableListItem]
    let total: Int
    let progressFilter: String
    let totals: ReceivableTotals
    let nextCursor: String?
}

struct ReceivableCommandResult: Codable, Hashable, Sendable {
    let operationId: String
    let replayed: Bool
    let recoveryId: Int?
    let receivableId: Int
    let appliedVersion: Int
    let sourceVersion: Int
    let status: String
    let receivable: ReceivableView
}

struct ReceivableHistoryItem: Codable, Hashable, Sendable, Identifiable {
    let id: Int
    /// CREATE / UPDATE / CANCEL / RESTORE
    let action: String
    let actorNickname: String
    let createdAt: Date
    let change: String?
}

struct ReceivableHistoryPage: Codable, Hashable, Sendable {
    let items: [ReceivableHistoryItem]
    let nextCursor: String?
}

struct LinkCandidatePage: Codable, Hashable, Sendable {
    let items: [Entry]
    let total: Int
}

// MARK: - 请求体

struct RefundRequest: Encodable, Hashable, Sendable {
    var sourceVersion: Int
    var amount: String
    var occurredOn: String
    var occurredTime: String?
    var memberId: Int?
    var accountId: Int?
    var note: String?
    var force: Bool?
    var requestId: String
}

struct RecoveryActionRequest: Encodable, Hashable, Sendable {
    var recoveryVersion: Int
    var sourceVersion: Int
    var requestId: String
}

struct LinkIncomeRequest: Encodable, Hashable, Sendable {
    var sourceId: Int
    var sourceVersion: Int
    var incomeVersion: Int
    var requestId: String
}

struct MarkReceivableRequest: Encodable, Hashable, Sendable {
    var sourceEntryId: Int
    var sourceVersion: Int
    /// REIMBURSEMENT / ADVANCE
    var kind: String
    var counterparty: String
    var expectedAmount: String
    var expectedOn: String?
    var note: String?
    var requestId: String
}

struct EditReceivableRequest: Encodable, Hashable, Sendable {
    var receivableVersion: Int
    var sourceVersion: Int
    var counterparty: String
    var expectedAmount: String
    var expectedOn: String?
    var note: String?
    var requestId: String
}

struct ReceiptRequest: Encodable, Hashable, Sendable {
    var receivableVersion: Int
    var sourceVersion: Int
    var amount: String
    var occurredOn: String
    var occurredTime: String?
    var memberId: Int?
    var accountId: Int?
    var note: String?
    var requestId: String
    var force: Bool?
}

struct ReceivableActionRequest: Encodable, Hashable, Sendable {
    var receivableVersion: Int
    var sourceVersion: Int
    var requestId: String
}
