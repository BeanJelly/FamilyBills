import Foundation
import Testing
@testable import FamilyBills

/// 家庭聊天 SSE 帧解析器测试（FamilyBills/Features/Chat/ChatSSEParser.swift）
@Suite("聊天 SSE 帧解析")
struct ChatSSEParserTests {
    @Test("LF 与 CRLF 双换行帧边界均可正确触发事件，注释行与空帧忽略")
    func parsesLFAndCRLFFrames() {
        var parser = ChatSSEParser()
        let payload = ": heartbeat\n\nevent: chat.ready\ndata: {}\n\nevent: chat.changed\r\ndata: {\"seq\":\"12\"}\r\n\r\n"
        let events = parser.feed(Data(payload.utf8))
        #expect(events == ["chat.ready", "chat.changed"])
    }

    @Test("逐字节拆包到达也能无损解析跨分片的事件帧")
    func handlesByteByByteStreaming() {
        var parser = ChatSSEParser()
        let raw = "event: chat.ready\r\n\r\n: keepalive\r\nevent: chat.changed\n\n"
        var emitted: [String] = []
        for byte in raw.utf8 {
            if let event = parser.feed(byte) {
                emitted.append(event)
            }
        }
        #expect(emitted == ["chat.ready", "chat.changed"])
    }

    @Test("仅有 data 字段而无 event 名的帧不会误触发")
    func ignoresUnnamedFrames() {
        var parser = ChatSSEParser()
        let events = parser.feed(Data("data: ping\n\n\n".utf8))
        #expect(events.isEmpty)
    }
}
