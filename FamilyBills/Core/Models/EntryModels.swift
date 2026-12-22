import Foundation
// 任务 A1 · 对应契约 docs/01a-CONTRACT-MODELS.md §3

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

struct RecognizedItem: Codable, Sendable, Identifiable, Hashable {
    /// 客户端生成的列表标识（不参与编解码）：同一张票据可能出现完全相同的两行（同日同额同备注），
    /// 用字段拼 id 会在 RecognizedItemsSheet 里碰撞导致选择串行
    let id = UUID()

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

    private enum CodingKeys: String, CodingKey {
        case type, amount, categoryId, categoryName, note, paymentMethod
        case accountId, accountName, occurredOn, occurredTime, discountAmount
    }

    /// 相等 / 哈希只看内容字段，不含随机 id：同一份识别结果两次解码（离线缓存比对等）
    /// 必须判等成立。id 仍由 Identifiable 供 SwiftUI 逐行身份（相同内容两行的选择互不串行）
    static func == (lhs: RecognizedItem, rhs: RecognizedItem) -> Bool {
        lhs.type == rhs.type && lhs.amount == rhs.amount && lhs.categoryId == rhs.categoryId
            && lhs.categoryName == rhs.categoryName && lhs.note == rhs.note
            && lhs.paymentMethod == rhs.paymentMethod && lhs.accountId == rhs.accountId
            && lhs.accountName == rhs.accountName && lhs.occurredOn == rhs.occurredOn
            && lhs.occurredTime == rhs.occurredTime && lhs.discountAmount == rhs.discountAmount
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(type)
        hasher.combine(amount)
        hasher.combine(categoryId)
        hasher.combine(categoryName)
        hasher.combine(note)
        hasher.combine(paymentMethod)
        hasher.combine(accountId)
        hasher.combine(accountName)
        hasher.combine(occurredOn)
        hasher.combine(occurredTime)
        hasher.combine(discountAmount)
    }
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
