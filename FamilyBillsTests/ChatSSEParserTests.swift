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

    @Test("裸 \\r 也能作为行终止符（老服务端只发 CR）")
    func parsesBareCRLineTerminators() {
        var parser = ChatSSEParser()
        // 帧边界是空行：\r 结束 event 行，紧跟的 \r 是空行，事件才触发
        let events = parser.feed(Data("event: chat.ready\r\revent: chat.changed\r\r".utf8))
        #expect(events == ["chat.ready", "chat.changed"])

        // CR / LF / CRLF 混用也按行切：CRLF 结束首行、裸 \r 是空行；LF 结束第二行、裸 \r 是空行
        var mixed = ChatSSEParser()
        let mixedEvents = mixed.feed(Data("event: chat.ready\r\n\revent: chat.changed\n\revent: chat.third\r\r".utf8))
        #expect(mixedEvents == ["chat.ready", "chat.changed", "chat.third"])
    }

    @Test("流开头的 UTF-8 BOM 被剥掉，首行 event 不会被吞")
    func stripsUtf8BomOnFirstLine() {
        var parser = ChatSSEParser()
        let payload = "\u{FEFF}event: chat.ready\n\n: heartbeat\n\nevent: chat.changed\n\n"
        let events = parser.feed(Data(payload.utf8))
        #expect(events == ["chat.ready", "chat.changed"])
    }

    @Test("超过 64 KB 的超长行整体丢弃：不崩溃、不误触发，后续帧正常解析")
    func oversizedLineDroppedCleanly() {
        var parser = ChatSSEParser()
        // 超长行里即使带着 event: 前缀也不能触发事件（异常服务端 / 恶意流）
        let oversized = "event: chat.evil" + String(repeating: "x", count: ChatSSEParser.maxLineBytes)
        let payload = "event: chat.ready\n\n" + oversized + "\nevent: chat.changed\n\n"
        let events = parser.feed(Data(payload.utf8))
        #expect(events == ["chat.ready", "chat.changed"])
    }
}
