import Foundation

/// 家庭聊天 SSE 帧解析器（逐原始 UTF-8 字节切分 `\n` / `\r\n` / `\r` 并保留空行）：
/// `URLSession.AsyncBytes.lines` 会吞掉连续空行，导致依赖空行作为帧边界的 SSE 事件永不触发；
/// 本解析器直接消费字节流，遇到空行且存在累积的 `event:` 名称时返回事件名并清空缓冲。
struct ChatSSEParser: Sendable {
    /// 单行字节上限：超长行（异常服务端 / 恶意流）整行丢弃，行缓冲不再无限增长
    static let maxLineBytes = 65_536

    /// "event:" 的 ASCII 字节（超长行按缓冲头部判断是否 event 字段用）
    private static let eventFieldPrefix: [UInt8] = Array("event:".utf8)

    private var lineBytes: [UInt8] = []
    private var eventName = ""
    private var sawCR = false
    /// 行缓冲超过上限后的其余字节全部丢弃，直到行尾
    private var overflowed = false
    /// 首行是否已消费（UTF-8 BOM 只可能出现在流的最开头）
    private var consumedFirstLine = false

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
        if lineBytes.count >= Self.maxLineBytes {
            // 超长行按缓冲头部判断：是 event: 行就清掉已累积的事件名，行尾不会把残缺事件名带出去
            if !overflowed, lineBytes.count >= Self.eventFieldPrefix.count,
               Array(lineBytes.prefix(Self.eventFieldPrefix.count)) == Self.eventFieldPrefix {
                eventName = ""
            }
            overflowed = true
            return nil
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
        let wasOverflowed = overflowed
        overflowed = false
        var lineContent = lineBytes
        lineBytes.removeAll(keepingCapacity: true)
        // 首行身份先消费：超长首行也不例外（BOM 剥离只对未超长的首行有意义）
        if !consumedFirstLine {
            consumedFirstLine = true
            // 剥掉流开头的 UTF-8 BOM（EF BB BF）：留着它首行 "event:" 前缀匹配会失败，事件被整行吞掉
            if !wasOverflowed, lineContent.count >= 3,
               lineContent[0] == 0xEF, lineContent[1] == 0xBB, lineContent[2] == 0xBF {
                lineContent.removeFirst(3)
            }
        }
        // 超长行整体丢弃：不解析不触发，等下一行
        if wasOverflowed {
            return nil
        }
        let rawLine = String(decoding: lineContent, as: UTF8.self)
        // SSE 的帧边界是「真正的空行」：只有空白字符的行是普通字段行，不再当边界
        if rawLine.isEmpty {
            guard !eventName.isEmpty else { return nil }
            let emitted = eventName
            eventName = ""
            return emitted
        }
        // 字段名匹配用原始行：SSE 不剥行首空格，" event: x" 不是 event 字段
        if rawLine.hasPrefix(":") {
            return nil
        }
        if rawLine.hasPrefix("event:") {
            // 冒号后至多剥一个前导空格（SSE 规范）；值里的其余空白原样保留
            var value = String(rawLine.dropFirst(Self.eventFieldPrefix.count))
            if value.hasPrefix(" ") {
                value.removeFirst()
            }
            eventName = value
        }
        // data / id / retry 字段用不到：状态一律由客户端拉取 synchronize
        return nil
    }
}
