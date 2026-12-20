import Foundation
// 任务 A1 · 对应契约 docs/01a-CONTRACT-MODELS.md §12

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
        let sa = stripLeadingZeros(a)
        let sb = stripLeadingZeros(b)
        if sa.count != sb.count { return sa.count < sb.count ? -1 : 1 }
        if sa == sb { return 0 }
        return sa < sb ? -1 : 1
    }

    /// 去掉前导零（保留 "0" 本身），避免 "007" 按位数误判为大于 "10"
    private static func stripLeadingZeros(_ s: String) -> String {
        guard s.count > 1, s.hasPrefix("0") else { return s }
        let stripped = String(s.drop(while: { $0 == "0" }))
        return stripped.isEmpty ? "0" : stripped
    }

    static func max(_ a: String, _ b: String) -> String {
        compare(a, b) >= 0 ? a : b
    }

    static let zero = "0"
}
