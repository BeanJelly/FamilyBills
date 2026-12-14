import Foundation

/// 家庭聊天 SSE 帧解析器（逐原始 UTF-8 字节切分 `\n` / `\r\n` / `\r` 并保留空行）：
/// `URLSession.AsyncBytes.lines` 会吞掉连续空行，导致依赖空行作为帧边界的 SSE 事件永不触发；
/// 本解析器直接消费字节流，遇到空行且存在累积的 `event:` 名称时返回事件名并清空缓冲。
struct ChatSSEParser: Sendable {
    private var lineBytes: [UInt8] = []
    private var eventName = ""
    private var sawCR = false

    init() {}

    /// 喂入单个原始 UTF-8 字节；遇到帧结束空行且累积了事件名时返回事件名，否则返回 nil
    mutating func feed(_ byte: UInt8) -> String? {
        if sawCR {
            sawCR = false
            if byte == 0x0A {
                // 跳过紧跟在 \r 后的 \n，避免把 \r\n 拆成两行
                return nil
            }
        }
        if byte == 0x0D {
            sawCR = true
            return finishLine()
        }
        if byte == 0x0A {
            return finishLine()
        }
        lineBytes.append(byte)
        return nil
    }

    /// 批量喂入一段字节，按顺序返回期间触发的全部事件名
    mutating func feed(_ data: Data) -> [String] {
        var events: [String] = []
        for byte in data {
            if let event = feed(byte) {
                events.append(event)
            }
        }
        return events
    }

    private mutating func finishLine() -> String? {
        let rawLine = String(decoding: lineBytes, as: UTF8.self)
        lineBytes.removeAll(keepingCapacity: true)
        let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            guard !eventName.isEmpty else { return nil }
            let emitted = eventName
            eventName = ""
            return emitted
        }
        if trimmed.hasPrefix(":") {
            return nil
        }
        if trimmed.hasPrefix("event:") {
            eventName = String(trimmed.dropFirst("event:".count))
                .trimmingCharacters(in: .whitespaces)
        }
        // data / id / retry 字段用不到：状态一律由客户端拉取 synchronize
        return nil
    }
}
