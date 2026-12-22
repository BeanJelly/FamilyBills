import Foundation
// 任务 A1 · 对应契约 docs/01a-CONTRACT-MODELS.md §1

/// 收支类型（后端封闭集合）
enum EntryType: String, Codable, Hashable, Sendable {
    case expense = "EXPENSE"
    case income = "INCOME"

    var label: String { self == .expense ? "支出" : "收入" }
}

/// 账户类型：ASSET 资产 / CREDIT 信用卡（余额为负 = 欠款）
enum AccountType: String, Codable, Hashable, Sendable {
    case asset = "ASSET"
    case credit = "CREDIT"
}

/// 账目排序（查询参数 sort 的取值）
enum EntrySort: String, Codable, Hashable, Sendable {
    case dateDesc = "date_desc"
    case dateAsc = "date_asc"
    case amountDesc = "amount_desc"
    case amountAsc = "amount_asc"
}

/// 账目业务性质。未知取值按 NORMAL 处理（宽容解码，避免整页解码失败）。
enum BusinessKind: String, Hashable, Sendable {
    case normal = "NORMAL"
    case refund = "REFUND"
    case reimbursement = "REIMBURSEMENT"
    case advanceReturn = "ADVANCE_RETURN"

    /// 展示名；NORMAL 返回空串
    var label: String {
        switch self {
        case .normal: return ""
        case .refund: return "退款"
        case .reimbursement: return "报销到账"
        case .advanceReturn: return "朋友还款"
        }
    }

    /// 是否特殊回款（退款 / 报销 / 代垫收回）
    var isSpecial: Bool { self != .normal }
}

extension BusinessKind: Codable {
    init(from decoder: Decoder) throws {
        // 值必须是字符串：类型不对（数字 / 别的结构）要如实抛错，不能吞掉后整条记录装作 NORMAL；
        // 未知字符串才宽容映射（服务端未来新增取值时不至于整页解码失败）
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = BusinessKind(rawValue: raw) ?? .normal
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// 常用字符串状态常量（不做成枚举，见文件头取舍规则）
enum APIConstants {
    /// 归属：家庭公共 / 孩子 / 成员（`M:<id>`）
    static let beneficiaryHome = "HOME"
    static let beneficiaryChild = "CHILD"
    static let beneficiaryMemberPrefix = "M:"

    /// 周期频率
    static let frequencyMonthly = "MONTHLY"
    static let frequencyWeekly = "WEEKLY"
    static let frequencyYearly = "YEARLY"
    static let frequencyInterval = "INTERVAL"

    /// 待收回进度
    static let progressPending = "PENDING"
    static let progressPartial = "PARTIAL"
    static let progressSettled = "SETTLED"
    static let progressCancelled = "CANCELLED"

    /// 待收回类型
    static let receivableReimbursement = "REIMBURSEMENT"
    static let receivableAdvance = "ADVANCE"

    /// 对账单状态 / 事件
    static let statementOpen = "OPEN"
    static let statementClosed = "CLOSED"

    /// 账目历史动作
    static let actionCreate = "CREATE"
    static let actionUpdate = "UPDATE"
    static let actionDelete = "DELETE"
    static let actionRestore = "RESTORE"

    /// 退款来源
    static let recoveryOriginNew = "NEW"
    static let recoveryOriginLinked = "LINKED_INCOME"

    /// 聊天消息类型
    static let chatKindUser = "USER"
    static let chatKindSystem = "SYSTEM"
}
