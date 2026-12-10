# 01a · 契约：数据模型（DTO）

> 任务 **A1** 负责把本文的声明**原样**落成 `FamilyBills/Core/Models/*.swift`（每个代码块一个文件，文件名见标题）。
> 其它任务只读本文、按名引用。字段名 = JSON 键名（驼峰，不用键转换策略）。
>
> 取舍规则：
> * 响应 DTO 一律 **`Codable`**（离线只读缓存回写时需要 `Encodable`）；请求体（`XxxRequest` / `XxxInput`）只需 `Encodable`。
> * 仅对后端**封闭集合**使用枚举：`EntryType`、`AccountType`、`EntrySort`、`BusinessKind`（带宽容解码）。
>   其余状态（`frequency` / `progress` / `status` / `action` / `kind` …）用 `String` + 常量，避免服务端新增取值导致整页解码失败。
> * TS 里 `| null` / `?` 的字段 → `Optional`；金额 `number` → `Decimal`；时间戳 → `Date`；日期 / 时刻保持 `String`。
> * 仅展示用途、服务端可能给 `null` 的字符串 → `String?`，并在 extension 里提供非可选的便捷属性。

---

## 1. `BaseEnums.swift`

```swift
import Foundation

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
        let raw = try? decoder.singleValueContainer().decode(String.self)
        self = raw.flatMap(BusinessKind.init(rawValue:)) ?? .normal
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
```

---

## 2. `AuthModels.swift`

```swift
import Foundation

// MARK: - 会话（GET /auth/me、登录、注册、加入 的响应）

struct SessionUser: Codable, Hashable, Sendable, Identifiable {
    let id: Int
    let username: String
    let nickname: String
    let admin: Bool
}

struct Member: Codable, Hashable, Sendable, Identifiable {
    let id: Int
    let username: String
    let nickname: String
}

struct Family: Codable, Hashable, Sendable, Identifiable {
    let id: Int
    let name: String
    let ownerId: Int
    let members: [Member]
    /// 新家庭（上手引导）：服务端判定 fresh = true
    var fresh: Bool?
}

struct Session: Codable, Hashable, Sendable {
    let user: SessionUser
    let family: Family
}

// MARK: - 请求体

struct LoginRequest: Encodable, Hashable, Sendable {
    var username: String
    var password: String
    /// "MOBILE" / "PC"；同类型设备会话互斥
    var device: String
}

struct RegisterRequest: Encodable, Hashable, Sendable {
    var username: String
    var nickname: String
    var password: String
    var familyName: String?
    var inviteCode: String?
    var device: String
}

struct JoinRequest: Encodable, Hashable, Sendable {
    var username: String
    var nickname: String
    var password: String
    var device: String
}

struct JoinExistingRequest: Encodable, Hashable, Sendable {
    var device: String
}

struct ProfileUpdateRequest: Encodable, Hashable, Sendable {
    var nickname: String
}

struct PasswordChangeRequest: Encodable, Hashable, Sendable {
    var currentPassword: String
    var newPassword: String
}

struct FamilyRenameRequest: Encodable, Hashable, Sendable {
    var name: String
}

// MARK: - 邀请

struct InvitationPreview: Codable, Hashable, Sendable {
    let familyName: String
    let inviterNickname: String
    let expiresAt: Date
}

struct CreatedInvitation: Codable, Hashable, Sendable {
    let url: String
    let expiresAt: Date
}

// MARK: - 通行密钥 / API Token

struct PasskeyCredential: Codable, Hashable, Sendable, Identifiable {
    let id: Int
    let name: String?
    let backedUp: Bool
    let transports: String?
    let createdAt: Date
    let lastUsedAt: Date?
}

struct TokenRow: Codable, Hashable, Sendable, Identifiable {
    let id: Int
    let tokenPrefix: String
    let createdAt: Date
    let lastUsedAt: Date?
}

struct TokenCreation: Codable, Hashable, Sendable {
    let token: String
}
```

---

## 3. `EntryModels.swift`

```swift
import Foundation

// MARK: - 分类

struct Category: Codable, Hashable, Sendable, Identifiable {
    let id: Int
    let type: EntryType
    let name: String
    /// 图标键（Web 端为 lucide 图标名，原生端由 CategoryIconView 映射为 SF Symbols）
    let icon: String
    /// 颜色，形如 "#dc8d65"
    let color: String
    let sortOrder: Int
    /// nil = 全局预置分类；非空 = 本家庭自定义
    let familyId: Int?
}

// MARK: - 账目

struct Entry: Codable, Hashable, Sendable, Identifiable {
    let id: Int
    let type: EntryType
    let amount: Decimal
    let categoryId: Int
    let categoryName: String
    let categoryIcon: String
    let categoryColor: String
    let memberId: Int
    let memberNickname: String
    let beneficiary: String?
    let accountId: Int?
    let accountName: String?
    /// yyyy-MM-dd
    let occurredOn: String
    /// HH:mm:ss
    let occurredTime: String?
    let note: String?
    let createdBy: Int
    let createdByNickname: String
    let updatedBy: Int
    let updatedByNickname: String
    let createdAt: Date
    let updatedAt: Date
    /// 乐观锁版本号
    let version: Int
    let businessKind: BusinessKind
    let sourceEntryId: Int?
    let discountAmount: Decimal?
    /// 仅创建响应附带：预算阈值提示
    let budgetNotice: String?
    /// 仅创建响应附带：消费异常提醒
    let anomalyNotice: String?
}

extension Entry {
    /// 备注文本（nil → 空串）
    var noteText: String { note ?? "" }
    /// 展示用时刻 HH:mm
    var timeText: String { LedgerDate.timeLabel(occurredTime) }
    /// 归属键；空 / nil 视为家庭公共
    var beneficiaryKey: String {
        if let value = beneficiary, !value.isEmpty { return value }
        return APIConstants.beneficiaryHome
    }
}

/// 回收站里的账目（Entry 全部字段 + 删除信息）
struct TrashEntry: Codable, Hashable, Sendable, Identifiable {
    let id: Int
    let type: EntryType
    let amount: Decimal
    let categoryId: Int
    let categoryName: String
    let categoryIcon: String
    let categoryColor: String
    let memberId: Int
    let memberNickname: String
    let beneficiary: String?
    let accountId: Int?
    let accountName: String?
    let occurredOn: String
    let occurredTime: String?
    let note: String?
    let createdBy: Int
    let createdByNickname: String
    let updatedBy: Int
    let updatedByNickname: String
    let createdAt: Date
    let updatedAt: Date
    let version: Int
    let businessKind: BusinessKind
    let sourceEntryId: Int?
    let discountAmount: Decimal?
    let deletedBy: Int?
    let deletedByNickname: String?
    let deletedAt: Date?
}

extension TrashEntry {
    var noteText: String { note ?? "" }
    var timeText: String { LedgerDate.timeLabel(occurredTime) }
    var beneficiaryKey: String {
        if let value = beneficiary, !value.isEmpty { return value }
        return APIConstants.beneficiaryHome
    }
}

struct TrashPage: Codable, Hashable, Sendable {
    let items: [TrashEntry]
    let total: Int
    let nextCursor: String?
    let hasMore: Bool
}

/// 资金流口径的汇总
struct Totals: Codable, Hashable, Sendable {
    let income: Decimal
    let expense: Decimal
    let balance: Decimal
    let count: Int
    let ordinaryIncome: Decimal?
    /// 关联回款流入（= 期间抵扣额）
    let refundIncome: Decimal?
    /// 优惠券节省合计（信息性）
    let discountTotal: Decimal?
}

struct DayTotal: Codable, Hashable, Sendable {
    /// yyyy-MM-dd
    let date: String
    let income: Decimal
    let expense: Decimal
}

struct EntriesPage: Codable, Hashable, Sendable {
    let items: [Entry]
    let total: Int
    let page: Int
    let size: Int
    let totals: Totals
    let days: [DayTotal]
}

/// 新建 / 编辑账目的请求体（金额一律字符串）
struct EntryInput: Encodable, Hashable, Sendable {
    var type: EntryType
    var amount: String
    var categoryId: Int
    var memberId: Int
    var beneficiary: String?
    var accountId: Int?
    var occurredOn: String
    /// HH:mm:ss
    var occurredTime: String?
    var note: String
    var discountAmount: String?
    /// 编辑时必填（乐观锁）
    var version: Int?
    /// 幂等键；编辑时省略
    var requestId: String?
    /// 用户在「这笔好像记过了」上选择「仍要记录」后置 true
    var force: Bool?
}

// MARK: - 变更历史

struct HistoryChange: Codable, Hashable, Sendable {
    let field: String
    let label: String
    let before: String?
    let after: String?
}

struct HistoryActor: Codable, Hashable, Sendable {
    let id: Int
    let nickname: String
}

struct HistoryItem: Codable, Hashable, Sendable, Identifiable {
    let id: String
    /// CREATE / UPDATE / DELETE / RESTORE
    let action: String
    let actor: HistoryActor
    let createdAt: Date
    /// "CURRENT_FALLBACK" = 早期记录未保存当时名称
    let labelsSource: String?
    let changes: [HistoryChange]
}

struct HistoryPage: Codable, Hashable, Sendable {
    let items: [HistoryItem]
    let nextBeforeId: String?
    let hasMore: Bool
}

// MARK: - 批量操作 / 恢复 / 识别

struct VersionedID: Encodable, Hashable, Sendable {
    let id: Int
    let version: Int
}

struct BatchFailure: Codable, Hashable, Sendable {
    let id: Int
    let reason: String
}

/// batch-delete 与 batch-category 共用：deleted = 成功笔数
struct BatchResult: Codable, Hashable, Sendable {
    let deleted: Int
    let failed: [BatchFailure]
}

struct EmptyTrashResult: Codable, Hashable, Sendable {
    let purged: Int
    let skipped: Int
}

struct RestoreResult: Codable, Hashable, Sendable {
    let entryId: Int
    let operationId: String
    let replayed: Bool
    let appliedVersion: Int
    /// ACTIVE / DELETED / UNKNOWN
    let currentState: String
    let currentVersion: Int
}

struct RecognizedItem: Codable, Hashable, Sendable, Identifiable {
    /// type + amount + occurredOn 组合作为前端列表标识
    var id: String { "\(type.rawValue)-\(occurredOn ?? "")-\(amount ?? "")-\(note ?? "")" }

    let type: EntryType
    let amount: String?
    let categoryId: Int?
    let categoryName: String?
    let note: String?
    let paymentMethod: String?
    let accountId: Int?
    let accountName: String?
    let occurredOn: String?
    let occurredTime: String?
    let discountAmount: String?
}

struct RecognitionResponse: Codable, Hashable, Sendable {
    let items: [RecognizedItem]
}

// MARK: - 票据附件 / 标签

struct EntryAttachment: Codable, Hashable, Sendable, Identifiable {
    let id: Int
    let entryId: Int
    let fileName: String
    let contentType: String
    let sizeBytes: Int
    let uploadedBy: Int
    let uploadedByNickname: String
    let createdAt: Date
    let image: Bool
}

struct TagOption: Codable, Hashable, Sendable, Identifiable {
    let id: Int
    let name: String
    /// 使用该标签的账目笔数
    let usage: Int
}
```

---

## 4. `StatisticsModels.swift`

```swift
import Foundation

// MARK: - 消费口径（净支出 = 原始消费 − 退款/报销抵扣；跨月抵扣按到账日落期）

struct ConsumptionSummary: Codable, Hashable, Sendable {
    let grossExpense: Decimal
    let refundReduction: Decimal
    let reimbursementReduction: Decimal
    let netExpense: Decimal
    let ordinaryIncome: Decimal
    let surplus: Decimal
}

struct ConsumptionCategory: Codable, Hashable, Sendable, Identifiable {
    let categoryId: Int
    let name: String
    let icon: String
    let color: String
    let gross: Decimal
    let net: Decimal

    var id: Int { categoryId }
}

struct ConsumptionMember: Codable, Hashable, Sendable, Identifiable {
    let memberId: Int
    let nickname: String
    let gross: Decimal
    let net: Decimal

    var id: Int { memberId }
}

struct ConsumptionBeneficiary: Codable, Hashable, Sendable, Identifiable {
    let key: String
    let gross: Decimal
    let net: Decimal

    var id: String { key }
}

struct ConsumptionMonth: Codable, Hashable, Sendable {
    let month: Int
    let gross: Decimal
    let reduction: Decimal
    let net: Decimal
}

struct ConsumptionView: Codable, Hashable, Sendable {
    let summary: ConsumptionSummary
    let categories: [ConsumptionCategory]
    let members: [ConsumptionMember]
    let beneficiaries: [ConsumptionBeneficiary]
    let months: [ConsumptionMonth]
}

// MARK: - 收支统计（GET /statistics）

struct CategoryTotal: Codable, Hashable, Sendable, Identifiable {
    let categoryId: Int
    let name: String
    let icon: String
    let color: String
    let amount: Decimal

    var id: Int { categoryId }
}

struct MemberTotal: Codable, Hashable, Sendable, Identifiable {
    let memberId: Int
    let nickname: String
    let income: Decimal
    let expense: Decimal

    var id: Int { memberId }
}

struct MonthTotal: Codable, Hashable, Sendable {
    let month: Int
    let income: Decimal
    let expense: Decimal
}

struct BeneficiaryTotal: Codable, Hashable, Sendable, Identifiable {
    let key: String
    let expense: Decimal

    var id: String { key }
}

struct Statistics: Codable, Hashable, Sendable {
    let year: Int
    /// 按年 / 自定义区间时为 nil
    let month: Int?
    let totals: Totals
    let categories: [CategoryTotal]
    let members: [MemberTotal]
    let months: [MonthTotal]
    let beneficiaries: [BeneficiaryTotal]
    let consumption: ConsumptionView?
    /// 自定义区间：startDate / endDate 非 nil 即区间视图（months 恒空）
    let startDate: String?
    let endDate: String?
}

// MARK: - 数据洞察

struct CategoryTrend: Codable, Hashable, Sendable, Identifiable {
    let categoryId: Int
    let name: String
    let icon: String
    let color: String
    let total: Decimal
    /// 恒 12 位，不足补零
    let monthly: [Decimal]

    var id: Int { categoryId }
}

struct CategoryTrends: Codable, Hashable, Sendable {
    let year: Int
    let categories: [CategoryTrend]?
}

struct HeatmapDay: Codable, Hashable, Sendable, Identifiable {
    let date: String
    let expense: Decimal

    var id: String { date }
}

struct HeatmapResponse: Codable, Hashable, Sendable {
    let days: [HeatmapDay]
    let totalExpense: Decimal
}

struct FundFlowLink: Codable, Hashable, Sendable {
    let source: String
    let target: String
    let value: Decimal
}

struct FundFlowResponse: Codable, Hashable, Sendable {
    let incomeNodes: [String]
    let accountNodes: [String]
    let expenseNodes: [String]
    let links: [FundFlowLink]
    let totalIncome: Decimal
    let totalExpense: Decimal
}
```

---

## 5. `AccountModels.swift`

```swift
import Foundation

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
```

---

## 6. `SettlementModels.swift`

```swift
import Foundation

// MARK: - 结算（原支出的退款 / 可再退额度 / 报销摘要）

/// 退款来源：NEW 新登记；LINKED_INCOME 由历史收入关联而来
enum RecoveryOrigin: String, Codable, Hashable, Sendable {
    case new = "NEW"
    case linkedIncome = "LINKED_INCOME"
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
    let counterparty: String
    let expectedAmount: Decimal
    let receivedAmount: Decimal
    let outstandingAmount: Decimal
    let expectedOn: String?
    let note: String?
    let active: Bool
    let overdue: Bool
    let receipts: [ReceiptSummary]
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
```

---

## 7. `StatementModels.swift`

```swift
import Foundation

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
```

---

## 8. `BudgetModels.swift`

```swift
import Foundation

// MARK: - 月度 / 逐月预算（GET | PUT /budget）

struct CategoryBudget: Codable, Hashable, Sendable, Identifiable {
    let categoryId: Int
    let amount: Decimal

    var id: Int { categoryId }
}

struct BudgetOverview: Codable, Hashable, Sendable {
    let total: Decimal?
    /// 上月结转（逐月预算：上月预算 − 上月净支出的剩余，单步不复利）
    let carryIn: Decimal?
    let available: Decimal?
    let categories: [CategoryBudget]?
}

struct CategoryBudgetInput: Encodable, Hashable, Sendable {
    var categoryId: Int
    var amount: String
}

struct BudgetSaveRequest: Encodable, Hashable, Sendable {
    /// nil = 不设总预算
    var total: String?
    var categories: [CategoryBudgetInput]
}

// MARK: - 年度预算（GET | PUT /budget/yearly）

struct BudgetYearlyMonth: Codable, Hashable, Sendable, Identifiable {
    /// yyyy-MM
    let month: String
    let netExpense: Decimal

    var id: String { month }
}

struct BudgetYearly: Codable, Hashable, Sendable {
    let year: Int
    let total: Decimal?
    /// 年初至今净支出（消费口径）
    let spentYtd: Decimal
    let months: [BudgetYearlyMonth]
}

struct BudgetYearlySaveRequest: Encodable, Hashable, Sendable {
    /// nil / 空串 = 清除年度预算
    var total: String?
}

// MARK: - 两年对比（GET /statistics/compare，资金流口径）

struct YearCompareCategory: Codable, Hashable, Sendable, Identifiable {
    let categoryId: Int
    let name: String
    let icon: String
    let color: String
    let thisYear: Decimal
    let lastYear: Decimal

    var id: Int { categoryId }
}

struct YearCompareMonth: Codable, Hashable, Sendable, Identifiable {
    let month: Int
    let thisYear: Decimal
    let lastYear: Decimal

    var id: Int { month }
}

struct YearCompare: Codable, Hashable, Sendable {
    let year: Int
    let thisTotal: Decimal
    let lastTotal: Decimal
    let categories: [YearCompareCategory]
    let months: [YearCompareMonth]
}

// MARK: - 订阅与固定支出（GET /subscriptions/overview）

struct SubscriptionItem: Codable, Hashable, Sendable, Identifiable {
    let id: Int
    /// EXPENSE / INCOME
    let type: String
    let amount: Decimal
    let frequency: String
    let categoryName: String
    let categoryIcon: String
    let categoryColor: String
    let note: String?
    let nextDue: String?
    let daysUntil: Int
    let monthlyEquivalent: Decimal
    let intervalDays: Int?
}

struct SubscriptionsOverview: Codable, Hashable, Sendable {
    let monthlyExpense: Decimal
    let monthlyIncome: Decimal
    let yearlyExpense: Decimal
    let activeCount: Int
    let items: [SubscriptionItem]
}

// MARK: - 备份恢复（POST /backup/import）

struct BackupImportResult: Codable, Hashable, Sendable {
    let categories: Int
    let accounts: Int
    let budgets: Int
    let recurring: Int
    let transfers: Int
    let entries: Int
    let weights: Int
    let skippedExisting: Int
    let skippedFuzzy: Int
}
```

---

## 9. `RecurringModels.swift`

```swift
import Foundation

/// 周期账单规则（房贷 / 车贷等，到点自动记账）
struct Recurring: Codable, Hashable, Sendable, Identifiable {
    let id: Int
    let type: EntryType
    let amount: Decimal
    let categoryId: Int
    let categoryName: String
    let categoryIcon: String
    let categoryColor: String
    let memberId: Int
    let memberNickname: String
    /// MONTHLY / WEEKLY / YEARLY / INTERVAL
    let frequency: String
    let dayOfMonth: Int?
    let dayOfWeek: Int?
    let monthOfYear: Int?
    let intervalDays: Int?
    let note: String?
    let active: Bool
    /// 起始日（可空）：扣款日早于起始日的周期不自动生成
    let startDate: String?
    /// 截止日（可空）：到期后规则视为已完结
    let endDate: String?
    let lastGeneratedOn: String?
}

extension Recurring {
    var noteText: String { note ?? "" }
}

struct RecurringInput: Encodable, Hashable, Sendable {
    var type: EntryType
    var amount: String
    var categoryId: Int
    var memberId: Int
    var frequency: String
    var dayOfMonth: Int
    /// 仅 WEEKLY 提交
    var dayOfWeek: Int?
    /// 仅 YEARLY 提交
    var monthOfYear: Int?
    /// 仅 INTERVAL 提交
    var intervalDays: Int?
    var startDate: String?
    var endDate: String?
    var note: String
}
```

---

## 10. `SavingsModels.swift`

```swift
import Foundation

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
```

---

## 11. `WeightModels.swift`

```swift
import Foundation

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
```

---

## 12. `ChatModels.swift`

```swift
import Foundation

struct ChatPeer: Codable, Hashable, Sendable, Identifiable {
    let id: Int
    let nickname: String
}

struct ChatState: Codable, Hashable, Sendable {
    let available: Bool
    let peer: ChatPeer?
    let lastSeq: String
    let lastReadSeq: String
    let peerLastReadSeq: String
    let unreadCount: Int
    /// 有未读且首条未读已不在窗口内时非空
    let firstUnreadSeq: String?
    let stateVersion: String
    let userId: Int
    let familyId: Int
}

struct ChatAttachment: Codable, Hashable, Sendable, Identifiable {
    /// UUID 字符串
    let id: String
    let fileName: String
    let size: Int
    let contentType: String
    let image: Bool
}

struct ChatMessage: Codable, Hashable, Sendable, Identifiable {
    /// 服务端序号（十进制字符串，按「位数再字典序」比较大小）
    let seq: String
    /// USER = 成员消息；SYSTEM = 机器人摘要（/本月 等命令回复）
    let kind: String?
    let senderId: Int
    let clientMessageId: String
    let content: String
    let createdAt: Date
    let attachments: [ChatAttachment]?

    var id: String { seq }
    var isSystem: Bool { kind == APIConstants.chatKindSystem }
}

struct ChatPage: Codable, Hashable, Sendable {
    let items: [ChatMessage]
    let hasMore: Bool
}

struct ChatSendRequest: Encodable, Hashable, Sendable {
    var clientMessageId: String
    var content: String
    var attachmentIds: [String]
}

struct ChatReadRequest: Encodable, Hashable, Sendable {
    var lastReadSeq: String
}

struct ChatAttachmentConfig: Codable, Hashable, Sendable {
    let enabled: Bool
    let maxFiles: Int?
    let maxBytes: Int?
}

// MARK: - 本地待确认消息（尚未被服务端确认）

enum PendingStatus: String, Hashable, Sendable {
    case sending
    case failed
}

struct PendingMessage: Identifiable, Hashable, Sendable {
    var id: String { clientMessageId }

    var clientMessageId: String
    var content: String
    var createdAt: Date
    var status: PendingStatus
    var attachments: [ChatAttachment]
    /// false = 不可重试（4xx 类错误），只能「重新编辑」
    var retryable: Bool
    var error: String?
}

// MARK: - 序号比较（seq 是十进制字符串，先比位数再比字典序）

enum ChatSeq {
    /// -1 / 0 / 1
    static func compare(_ a: String, _ b: String) -> Int {
        if a.count != b.count { return a.count < b.count ? -1 : 1 }
        if a == b { return 0 }
        return a < b ? -1 : 1
    }

    static func max(_ a: String, _ b: String) -> String {
        compare(a, b) >= 0 ? a : b
    }

    static let zero = "0"
}
```

---

## 13. `InsightModels.swift`

```swift
import Foundation

// MARK: - 月度复盘（GET /review）

struct ReviewData: Codable, Hashable, Sendable {
    struct ReviewTotals: Codable, Hashable, Sendable {
        let income: Decimal
        let expense: Decimal
        let balance: Decimal
        let count: Int
        let refundIncome: Decimal?
    }

    struct StatisticsSummary: Codable, Hashable, Sendable {
        let totals: ReviewTotals
        let months: [MonthTotal]
    }

    struct ReviewBudget: Codable, Hashable, Sendable {
        let total: Decimal?
        let carryIn: Decimal
        let available: Decimal?
    }

    struct Mover: Codable, Hashable, Sendable, Identifiable {
        let categoryId: Int
        let name: String
        let icon: String
        let color: String
        let current: Decimal
        let previous: Decimal
        let pct: Int
        let anomaly: Bool

        var id: Int { categoryId }
    }

    struct GoalProgress: Codable, Hashable, Sendable, Identifiable {
        let id: Int
        let name: String
        let targetAmount: Decimal
        let contributedTotal: Decimal
        let targetOn: String?
        let pct: Int
    }

    /// yyyy-MM
    let month: String
    let statistics: StatisticsSummary
    let budget: ReviewBudget?
    let movers: [Mover]
    let goals: [GoalProgress]
    /// NONE / OPEN / CLOSED
    let statementStatus: String
    let summary: String?
    let summaryCached: Bool
    let summaryGeneratedAt: Date?
    let summaryError: String?
    /// 缓存后账目有增删
    let summaryStale: Bool
}

// MARK: - 财务体检（GET /health-check，静态规则）

struct HealthReport: Codable, Hashable, Sendable {
    struct Level: Codable, Hashable, Sendable {
        /// good / warn / bad / unknown
        let level: String
        let value: Decimal
        let hint: String
    }

    struct Savings: Codable, Hashable, Sendable, Identifiable {
        /// yyyy-MM
        let month: String
        let income: Decimal
        let expense: Decimal
        let ratePct: Int

        var id: String { month }
    }

    let emergency: Level
    let credit: Level
    let savings: [Savings]
    let avgMonthlyExpense: Decimal
}

// MARK: - 年度报告（GET /report?year=）

struct ReportData: Codable, Hashable, Sendable {
    struct ReportTotals: Codable, Hashable, Sendable {
        let income: Decimal
        let expense: Decimal
        let balance: Decimal
        let count: Int
    }

    struct MonthExpense: Codable, Hashable, Sendable, Identifiable {
        let month: Int
        let expense: Decimal
        let income: Decimal

        var id: Int { month }
    }

    struct TopCategory: Codable, Hashable, Sendable, Identifiable {
        let categoryId: Int?
        let name: String
        let icon: String?
        let color: String?
        let amount: Decimal
        let count: Int

        var id: Int? { categoryId }
    }

    struct MemberSummary: Codable, Hashable, Sendable, Identifiable {
        let nickname: String
        let expense: Decimal
        let income: Decimal
        let entryCount: Int

        var id: String { nickname }
    }

    struct Biggest: Codable, Hashable, Sendable {
        let note: String?
        let amount: Decimal
        let occurredOn: String
    }

    let year: Int
    let totals: ReportTotals
    let months: [MonthExpense]
    let topCategories: [TopCategory]
    let members: [MemberSummary]
    let biggest: Biggest?
    let activeDays: Int
    let entryCount: Int
    let avgDailyExpense: Decimal
}
```

---

## 14. `AdminModels.swift`

```swift
import Foundation

// MARK: - 系统设置（仅管理员）

struct AdminSettings: Codable, Hashable, Sendable {
    let registrationOpen: Bool
    let familyMaxMembers: Int
    let inviteCode: String?
    let weeklyReportEnabled: Bool
    let dueReminderEnabled: Bool
    let automationEnabled: Bool
    let backupLastDailyAt: String?
    /// JSON 字符串，解析为 RestoreDrill
    let restoreDrillLast: String?
}

struct AdminSettingsUpdate: Encodable, Hashable, Sendable {
    var registrationOpen: Bool
    var familyMaxMembers: Int
    var weeklyReportEnabled: Bool
    var dueReminderEnabled: Bool
    var automationEnabled: Bool
}

struct AdminInviteCodeClear: Encodable, Hashable, Sendable {
    var inviteCode: String
}

struct InviteCodeResult: Codable, Hashable, Sendable {
    let inviteCode: String
}

struct RestoreDrill: Codable, Hashable, Sendable {
    /// yyyyMMdd
    let date: String?
    let status: String
    let entries: Int?
    let error: String?
}

// MARK: - 用量总览 / 自动化 / 功能使用度

struct UsageOverview: Codable, Hashable, Sendable {
    struct GLM: Codable, Hashable, Sendable {
        let maxPerFamilyPerWindow: Int
        let activeWindows: Int
        let usedTotal: Int
    }

    let families: Int
    let users: Int
    let entries: Int
    let entriesLast30d: Int
    let chatMessages: Int
    let chatAttachments: Int
    let attachmentBytes: Int
    let pushSubscriptions: Int
    let statements: Int
    let receivables: Int
    let glm: GLM
    let generatedAt: String
}

/// GET /admin/automation 返回 `{ "tasks": { "<task>": "<label>" } }`
struct AutomationTasksResponse: Codable, Hashable, Sendable {
    let tasks: [String: String]
}

struct AutomationTask: Identifiable, Hashable, Sendable {
    let task: String
    let label: String

    var id: String { task }
}

struct FeatureUsageRow: Codable, Hashable, Sendable, Identifiable {
    /// 与 UsageTracker 的功能键一致（entry.create 等）
    let feature: String
    /// yyyy-MM
    let month: String
    let days: Int

    var id: String { "\(feature)-\(month)" }
}
```

