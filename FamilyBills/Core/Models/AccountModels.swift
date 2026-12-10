import Foundation
// 任务 A1 · 对应契约 docs/01a-CONTRACT-MODELS.md §5

// MARK: - 资金账户

struct Account: Codable, Hashable, Sendable, Identifiable {
    let id: Int
    let name: String
    let icon: String
    let sortOrder: Int
    let initialBalance: Decimal
    let archived: Bool
    /// 信用卡余额为负 = 欠款
    let balance: Decimal
    let type: AccountType
    /// 仅信用卡非空
    let statementDay: Int?
    let dueDay: Int?
    let lastReconciledAt: Date?
    let lastReconciledAdjustment: Decimal?
}

struct AccountOption: Codable, Hashable, Sendable, Identifiable {
    let id: Int
    let name: String
    let icon: String
    let type: AccountType
    let archived: Bool
}

/// 新建 / 编辑账户；信用卡属性仅在 type == .credit 时提交（nil 会被编码器省略）
struct AccountInput: Encodable, Hashable, Sendable {
    var name: String
    var icon: String
    var initialBalance: String
    var type: AccountType
    var statementDay: Int?
    var dueDay: Int?
}

/// 信用卡账单视图（服务端按各卡账单日切期）
struct CreditBill: Codable, Hashable, Sendable, Identifiable {
    let accountId: Int
    let name: String
    let icon: String
    let statementDay: Int
    let dueDay: Int
    let statementDate: String
    let periodStart: String
    let dueDate: String
    let daysUntilDue: Int
    let billed: Decimal
    let repaid: Decimal
    let outstanding: Decimal
    let unbilled: Decimal
    /// 卡当前余额（负 = 欠款）
    let balance: Decimal

    var id: Int { accountId }
}

// MARK: - 内部转账（不计入收支统计）

struct Transfer: Codable, Hashable, Sendable, Identifiable {
    let id: Int
    let outAccountId: Int
    let outAccountName: String
    let inAccountId: Int
    let inAccountName: String
    let amount: Decimal
    let feeAmount: Decimal?
    let memberId: Int
    let memberNickname: String
    let occurredOn: String
    let occurredTime: String?
    let note: String?
    let createdBy: Int
    let createdByNickname: String
    let createdAt: Date
    let version: Int
}

struct TransferPage: Codable, Hashable, Sendable {
    let items: [Transfer]
    let total: Int
    let page: Int
    let size: Int
    let totalAmount: Decimal
}

struct TransferInput: Encodable, Hashable, Sendable {
    var outAccountId: Int
    var inAccountId: Int
    var amount: String
    var feeAmount: String?
    var memberId: Int
    var occurredOn: String
    var occurredTime: String?
    var note: String
    var version: Int?
    var requestId: String?
}

// MARK: - 家庭净资产

struct NetWorthAccount: Codable, Hashable, Sendable, Identifiable {
    let id: Int
    let name: String
    let icon: String
    let type: AccountType
    let balance: Decimal
}

struct NetWorthMonth: Codable, Hashable, Sendable, Identifiable {
    /// yyyy-MM
    let month: String
    let assets: Decimal
    let liabilities: Decimal
    let net: Decimal

    var id: String { month }
}

struct NetWorth: Codable, Hashable, Sendable {
    let assets: Decimal
    let liabilities: Decimal
    let net: Decimal
    let accounts: [NetWorthAccount]
    let history: [NetWorthMonth]
}
