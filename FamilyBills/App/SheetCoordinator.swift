import SwiftUI

// 任务 A6 · 根级 Sheet 与编辑器状态（docs/01c-CONTRACT-APP.md §3）
// 同一时刻只呈现一个根级 Sheet，其余排队；替换 = 关闭当前并把新 Sheet 插到队首。
// 注：契约里本文件写 import Foundation，这里改用 import SwiftUI 以便拿到 @Observable
// （Observation 不在任务允许的独立 import 列表里，SwiftUI 会转发它）。

/// 复制记账预填的白名单字段
struct EntrySeed: Hashable, Sendable {
    var type: EntryType
    var amount: String
    var categoryID: Int
    var note: String
}

/// 新建转账的预填（如信用卡「还款」：预选转入卡并带默认备注）
struct TransferSeed: Hashable, Sendable {
    var inAccountID: Int?
    var note: String?
}

/// 标记待报销 / 代垫时的来源支出摘要
struct ReceivableMarkSource: Hashable, Sendable {
    var id: Int
    var version: Int
    var amount: Decimal
    var categoryName: String
    var occurredOn: String
}

/// 记账编辑器的打开方式
enum EditorMode: Hashable, Sendable {
    case newEntry
    case editEntry(Entry)
    case copyEntry(EntrySeed)
    /// seed 为 nil 表示空白新建转账
    case newTransfer(TransferSeed?)
    case editTransfer(Transfer)
}

struct ReceivableEditorContext: Hashable, Sendable {
    enum Mode: Hashable, Sendable {
        /// kind = REIMBURSEMENT / ADVANCE
        case mark(kind: String)
        case receipt
        case edit
    }
    var mode: Mode
    var source: ReceivableMarkSource?
    var receivable: ReceivableView?
}

/// 全 App 唯一的根级 Sheet 枚举
enum AppSheet: Hashable, Identifiable, Sendable {
    case editor(EditorMode)
    /// 登记退款
    case recovery(Entry)
    case receivableEditor(ReceivableEditorContext)
    case entryDetail(Entry)
    case transfers(month: String, start: String, end: String)
    case statement(id: Int)
    case chat
    /// 已登录时通过邀请链接加入（familybills://join/<token>）
    case join(token: String)

    /// 仅用于 SwiftUI 的身份比较（case 名 + 关联值）
    var id: String {
        switch self {
        case .editor(let mode): return "editor-" + String(describing: mode)
        case .recovery(let entry): return "recovery-" + String(describing: entry)
        case .receivableEditor(let context): return "receivableEditor-" + String(describing: context)
        case .entryDetail(let entry): return "entryDetail-" + String(describing: entry)
        case .transfers(let month, let start, let end):
            return "transfers-" + month + "-" + start + "-" + end
        case .statement(let id): return "statement-" + String(id)
        case .chat: return "chat"
        case .join(let token): return "join-" + token
        }
    }
}

/// 登录过期被登出时，没保存的新建记账表单留下的草稿。
/// 同一账号重新登录后自动恢复出来；换账号或主动退出登录则丢弃。
struct ParkedDraft: Hashable, Sendable {
    var ownerUserID: Int?
    var isTransfer: Bool
    var entryType: EntryType
    var amount: String
    var categoryID: Int
    var memberID: Int
    var beneficiary: String
    var accountID: Int?
    /// 转账的转出 / 转入账户（0 = 未选）
    var outAccountID: Int
    var inAccountID: Int
    var feeAmount: String
    var occurredOn: String
    var occurredTime: String
    var note: String
    var discountAmount: String
    /// MarkAfterSave 的 rawValue（REIMBURSEMENT / ADVANCE）
    var markKind: String?
}

/// 编辑器运行时状态（对应 Web 端 ui.editorDirty / editorBusy / editorUserId / pendingScreenshot）
@MainActor @Observable
final class EditorState {
    var isDirty = false
    var isBusy = false
    /// 打开编辑器时的登录用户 id：登录过期后同一用户重登可恢复草稿；换账号则丢弃
    var ownerUserID: Int?
    /// 全局粘贴 / 分享进来的待识别截图
    var pendingScreenshot: Data?
    /// 登录过期被登出时留下的新建草稿（见 ParkedDraft）
    var parkedDraft: ParkedDraft?
    /// 被登出时编辑器是否把没保存的新建表单存进 parkedDraft：
    /// 登录过期（401）时为 true；用户主动退出登录时为 false
    var parksDraftOnSignOut = true

    init() {}
}

/// 同一时刻只呈现一个根级 Sheet；其余排队
@MainActor @Observable
final class SheetCoordinator {
    private(set) var current: AppSheet?
    @ObservationIgnored private var queue: [AppSheet] = []

    init() {}

    /// 没有展示中的 Sheet → 立即展示；否则入队，当前关闭后自动展示（队列去重）
    func present(_ sheet: AppSheet) {
        if current == nil {
            current = sheet
        } else if !queue.contains(sheet) {
            queue.append(sheet)
        }
    }

    /// 关闭当前并在其后展示新的（例：账目详情 → 编辑）
    func replace(with sheet: AppSheet) {
        queue.insert(sheet, at: 0)
        dismiss()
    }

    /// 关闭当前
    func dismiss() {
        current = nil
    }

    /// 清空队列并关闭全部
    func dismissAll() {
        queue.removeAll()
        current = nil
    }

    /// 由根视图 `.sheet(onDismiss:)` 调用：关闭完成后取队列下一个；视图代码不要调用。
    /// 关闭动画期间如果有代码已经打开了新的 Sheet（current 非空），不要把它顶掉
    func handleDismissed() {
        guard current == nil else { return }
        current = queue.isEmpty ? nil : queue.removeFirst()
    }
}
