import Foundation

/// 备注 #标签（约定式归集）：备注里写 #装修 #旅行 即成标签，零后端；
/// 标签字符：# 或全角 ＃ 后跟 1–20 个非空白、非 # 字符；同备注去重由 tags 负责。
struct NoteSegment: Hashable, Sendable, Identifiable {
    enum Kind: Hashable, Sendable { case text, tag }
    let kind: Kind
    let value: String
    var id: String { "\(kind)-\(value)" }
}

enum Hashtags {
    /// NSRegularExpression 非 Sendable，不在枚举上持有静态实例，调用时创建
    private static func hashtagPattern() -> NSRegularExpression? {
        try? NSRegularExpression(pattern: "[＃#]([^\\s＃#]{1,20})")
    }

    /// 备注切分为文本与标签段（渲染用；无标签时返回单段全文）
    static func segments(_ note: String) -> [NoteSegment] {
        guard let pattern = hashtagPattern() else { return [NoteSegment(kind: .text, value: note)] }
        let wholeRange = NSRange(note.startIndex..., in: note)
        let matches = pattern.matches(in: note, range: wholeRange)
        let length = (note as NSString).length
        var result: [NoteSegment] = []
        var cursor = 0
        for match in matches {
            let index = match.range.location
            if index > cursor, let text = slice(note, location: cursor, length: index - cursor) {
                result.append(NoteSegment(kind: .text, value: text))
            }
            if let tag = slice(note, location: match.range(at: 1).location, length: match.range(at: 1).length) {
                result.append(NoteSegment(kind: .tag, value: tag))
            }
            cursor = index + match.range.length
        }
        if cursor < length, let text = slice(note, location: cursor, length: length - cursor) {
            result.append(NoteSegment(kind: .text, value: text))
        }
        return result.isEmpty ? [NoteSegment(kind: .text, value: note)] : result
    }

    /// 备注中的去重标签列表（保持出现顺序）
    static func tags(_ note: String) -> [String] {
        guard let pattern = hashtagPattern() else { return [] }
        let wholeRange = NSRange(note.startIndex..., in: note)
        let matches = pattern.matches(in: note, range: wholeRange)
        var tags: [String] = []
        for match in matches {
            guard let tag = slice(note, location: match.range(at: 1).location, length: match.range(at: 1).length) else { continue }
            if !tags.contains(tag) { tags.append(tag) }
        }
        return tags
    }

    // MARK: - 内部实现

    /// 按 UTF-16 偏移取子串（NSRegularExpression 的 range 以 UTF-16 计）
    private static func slice(_ source: String, location: Int, length: Int) -> String? {
        guard location >= 0, length >= 0 else { return nil }
        let range = NSRange(location: location, length: length)
        guard let bounds = Range(range, in: source) else { return nil }
        return String(source[bounds])
    }
}
