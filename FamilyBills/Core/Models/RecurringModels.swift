import Foundation
// 任务 A1 · 对应契约 docs/01a-CONTRACT-MODELS.md §9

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
