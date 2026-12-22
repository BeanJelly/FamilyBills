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

/// iMessage 风格的分组与时间头（FamilyBills/Features/Chat/ChatMessageRow.swift 里的
/// ChatMessageRowItem.buildRows）：首条 / 跨日 / 间隔 > 5 分钟出时间头，
/// 同人同日 2 分钟内收成一组；SYSTEM 卡片不参与合并。
/// 时刻文案用设备时区渲染，所以断言只比结构关系与阈值，不锁具体 HH:mm 字符串。
@Suite("聊天消息分组与时间头")
struct ChatMessageRowItemTests {
    /// 上海时间 2026-01-01 10:00:00（UTC 02:00）
    private static let base: TimeInterval = 1_767_232_800

    private func message(_ seq: String, sender: Int = 1, offset: TimeInterval = 0,
                         kind: String? = nil) -> ChatMessage {
        ChatMessage(seq: seq, kind: kind, senderId: sender, clientMessageId: "c-" + seq,
                    content: "你好", createdAt: Date(timeIntervalSince1970: ChatMessageRowItemTests.base + offset),
                    attachments: nil)
    }

    @Test("空数组返回空行")
    func emptyInput() {
        #expect(ChatMessageRowItem.buildRows([]).isEmpty)
    }

    @Test("首条必有时间头，文案是日头 + 时刻；2 分钟内同人成组")
    func firstRowAndGrouping() {
        let rows = ChatMessageRowItem.buildRows([
            message("1", offset: 0),
            message("2", offset: 60),
        ])
        #expect(rows.count == 2)
        #expect(rows[0].showsTimeHeader)
        #expect(rows[0].showsDayDivider)
        #expect(rows[0].timeHeaderLabel == rows[0].dayLabel + " " + rows[0].timeLabel)
        #expect(!rows[0].isGroupedWithPrevious)
        #expect(rows[0].isGroupedWithNext)
        #expect(!rows[1].showsTimeHeader)
        #expect(rows[1].isGroupedWithPrevious)
        #expect(!rows[1].isGroupedWithNext)
        #expect(rows[1].timeHeaderLabel == rows[1].timeLabel)
    }

    @Test("边界值：间隔恰 120 秒成组，恰 300 秒不加时间头")
    func exactThresholds() {
        let rows = ChatMessageRowItem.buildRows([
            message("1", offset: 0),
            message("2", offset: 120),
            message("3", offset: 420),
        ])
        #expect(rows[1].isGroupedWithPrevious)
        #expect(rows[0].isGroupedWithNext)
        #expect(!rows[2].showsTimeHeader)
        #expect(!rows[2].isGroupedWithPrevious)
        #expect(!rows[1].isGroupedWithNext)
    }

    @Test("超过 2 分钟不成组；同日超过 5 分钟重新显示时间头，文案只有时刻")
    func gapThresholds() {
        let rows = ChatMessageRowItem.buildRows([
            message("1", offset: 0),
            message("2", offset: 121),
            message("3", offset: 422),
        ])
        #expect(!rows[1].isGroupedWithPrevious)
        #expect(!rows[1].showsTimeHeader)
        #expect(!rows[0].isGroupedWithNext)
        #expect(!rows[2].isGroupedWithPrevious)
        #expect(rows[2].showsTimeHeader)
        #expect(!rows[2].showsDayDivider)
        #expect(rows[2].timeHeaderLabel == rows[2].timeLabel)
    }

    @Test("SYSTEM 消息打断分组；按普通间隔处理，不加时间头")
    func systemBreaksGrouping() {
        let rows = ChatMessageRowItem.buildRows([
            message("1", offset: 0),
            message("2", sender: 9, offset: 30, kind: APIConstants.chatKindSystem),
            message("3", offset: 60),
        ])
        #expect(!rows[1].isGroupedWithPrevious)
        #expect(!rows[1].isGroupedWithNext)
        #expect(!rows[2].isGroupedWithPrevious)
        #expect(!rows[1].showsTimeHeader)
        #expect(!rows[2].showsTimeHeader)
    }

    @Test("跨日消息：新时间头带日头，前后不成组")
    func dayBreak() {
        // 上海时间 2026-01-01 23:59 与 2026-01-02 00:01（UTC 15:59 / 16:01）
        let beforeMidnight = ChatMessage(seq: "1", kind: nil, senderId: 1, clientMessageId: "c-1",
                                         content: "晚安", createdAt: Date(timeIntervalSince1970: 1_767_283_140),
                                         attachments: nil)
        let afterMidnight = ChatMessage(seq: "2", kind: nil, senderId: 1, clientMessageId: "c-2",
                                        content: "早安", createdAt: Date(timeIntervalSince1970: 1_767_283_260),
                                        attachments: nil)
        let rows = ChatMessageRowItem.buildRows([beforeMidnight, afterMidnight])
        #expect(rows[1].showsDayDivider)
        #expect(rows[1].showsTimeHeader)
        #expect(!rows[1].isGroupedWithPrevious)
        #expect(!rows[0].isGroupedWithNext)
        #expect(rows[1].timeHeaderLabel == rows[1].dayLabel + " " + rows[1].timeLabel)
        #expect(rows[1].dayLabel != "")
    }

    @Test("不同发送者不成组（时间头仍按间隔判断）")
    func senderBreak() {
        let rows = ChatMessageRowItem.buildRows([
            message("1", sender: 1, offset: 0),
            message("2", sender: 2, offset: 10),
        ])
        #expect(!rows[1].isGroupedWithPrevious)
        #expect(!rows[0].isGroupedWithNext)
        #expect(!rows[1].showsTimeHeader)
    }

    @Test("时钟偏差（gap < 0，乱序到达）不分组，也不误加时间头")
    func negativeGapDoesNotGroup() {
        // 第二条的时间戳比第一条还早 30 秒：设备间时钟偏差 / 消息乱序插入
        let rows = ChatMessageRowItem.buildRows([
            message("1", offset: 0),
            message("2", offset: -30),
        ])
        #expect(!rows[1].isGroupedWithPrevious)
        #expect(!rows[0].isGroupedWithNext)
        // 同一日、间隔为负不是「超过 5 分钟」：不重新显示时间头
        #expect(!rows[1].showsTimeHeader)
    }
}

/// 左滑显示时刻的位移钳制（ChatMessageRow.swift 里的 ChatTimeRevealState.clampedOffset：
/// 右滑不打开展示；左滑按位移量跟随，钳在 0…maxReveal）
@Suite("时刻左滑位移钳制")
struct ChatTimeRevealClampTests {
    @Test("右滑与零位移不显示；左滑取正值跟随手指")
    func directionAndMagnitude() {
        #expect(ChatTimeRevealState.clampedOffset(0) == 0)
        #expect(ChatTimeRevealState.clampedOffset(120) == 0)
        #expect(ChatTimeRevealState.clampedOffset(-40) == 40)
    }

    @Test("大幅左滑钳制在 maxReveal")
    func clampsToMax() {
        #expect(ChatTimeRevealState.maxReveal == 56)
        #expect(ChatTimeRevealState.clampedOffset(-10_000) == ChatTimeRevealState.maxReveal)
    }
}
