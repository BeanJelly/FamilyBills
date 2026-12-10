import Foundation
import Testing
@testable import FamilyBills

/// 聊天消息窗口的合并与已读游标（FamilyBills/Features/Chat/ChatStore.swift 里的 ChatWindowState）
@Suite("聊天消息窗口")
struct ChatWindowStateTests {
    private func message(_ seq: String, sender: Int = 1) -> ChatMessage {
        ChatMessage(seq: seq, kind: nil, senderId: sender, clientMessageId: "c-" + seq,
                    content: "你好", createdAt: Date(timeIntervalSince1970: 0), attachments: nil)
    }

    @Test("按 seq 去重并按数值大小排序；同一条以后来的为准")
    func mergesAndSorts() {
        let older = message("1", sender: 1)
        let newer = message("1", sender: 2)
        let merged = ChatWindowState.mergeChatWindow([older], [newer], direction: .newer)
        #expect(merged.items.count == 1)
        #expect(merged.items.first?.senderId == 2)

        // seq 是十进制字符串：按数值排，"2" 在 "10" 前面
        let sorted = ChatWindowState.mergeChatWindow([message("10"), message("2")], [message("1")],
                                                      direction: .newer)
        #expect(sorted.items.map(\.seq) == ["1", "2", "10"])
        #expect(!sorted.trimmedBefore && !sorted.trimmedAfter)
    }

    @Test("超过 300 条时按翻页方向裁剪")
    func trimsToLimit() {
        let many = (1...305).map { message(String($0)) }
        let newer = ChatWindowState.mergeChatWindow([], many, direction: .newer)
        #expect(newer.items.count == ChatWindowState.maxChatMessages)
        #expect(newer.items.first?.seq == "6")
        #expect(newer.items.last?.seq == "305")
        #expect(newer.trimmedBefore && !newer.trimmedAfter)

        let older = ChatWindowState.mergeChatWindow([], many, direction: .older)
        #expect(older.items.first?.seq == "1")
        #expect(older.items.last?.seq == "300")
        #expect(older.trimmedAfter && !older.trimmedBefore)
    }

    @Test("已读游标：只确认亲眼看到的；遇到没看到的对方消息就停")
    func readCursorStopsAtFirstUnseen() {
        let messages = [message("1", sender: 2), message("2", sender: 2), message("3", sender: 2)]
        let partial = ChatWindowState.visibleReadCursor(messages, userId: 1, previous: "0", through: "3",
                                                        firstUnread: "1", seen: ["1"])
        #expect(partial == "1")

        let all = ChatWindowState.visibleReadCursor(messages, userId: 1, previous: "0", through: "3",
                                                    firstUnread: "1", seen: ["1", "2", "3"])
        #expect(all == "3")

        // 自己发的消息不需要「看到」
        let own = ChatWindowState.visibleReadCursor([message("1", sender: 1), message("2", sender: 1)],
                                                   userId: 1, previous: "0", through: "2",
                                                   firstUnread: "1", seen: [])
        #expect(own == "2")
    }

    @Test("已读游标不超过 through；窗口里已经没有第一条未读时不跨缺口确认")
    func readCursorRespectsBounds() {
        let messages = [message("1"), message("2"), message("3")]
        let capped = ChatWindowState.visibleReadCursor(messages, userId: 1, previous: "0", through: "2",
                                                      firstUnread: nil, seen: [])
        #expect(capped == "2")

        // 首条未读是 "1"，但窗口已被裁到从 "3" 开始：1 < 3，说明中间有没看到的，保持原游标
        let gapped = ChatWindowState.visibleReadCursor([message("3")], userId: 1, previous: "2", through: "3",
                                                      firstUnread: "1", seen: ["3"])
        #expect(gapped == "2")
    }
}
