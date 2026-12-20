import Foundation

/// 备注 #标签（约定式归集）：备注里写 #装修 #旅行 即成标签，零后端；
/// 标签字符：# 或全角 ＃ 后跟 1–20 个非空白、非 # 字符；同备注去重由 tags 负责。
struct NoteSegment: Hashable, Sendable, Identifiable {
    enum Kind: Hashable, Sendable { case text, tag }
    let kind: Kind
    let value: String
    /// 段序号：重复标签（"#a #b #a"）或重复文本段的 id 不能相同，否则 ForEach 身份碰撞
    /// （默认 0：测试等处直接构造仍可用 kind+value 的成员初始化器）
    var index: Int = 0
    var id: String { "\(index)-\(kind)-\(value)" }
}

enum Hashtags {
    /// 快速预判：备注里连 # / ＃ 都没有时，切分与取标签都可以整段跳过
    static func mayContainTags(_ note: String) -> Bool {
        note.contains("#") || note.contains("＃")
    }

    /// 备注切分为文本与标签段（渲染用；无标签时返回单段全文）。
    /// 纯 Swift 单趟扫描（原来用 NSRegularExpression，每次调用都要编译正则 + UTF-16 偏移换算）。
    static func segments(_ note: String) -> [NoteSegment] {
        guard mayContainTags(note) else {
            return [NoteSegment(kind: .text, value: note)]
        }
        var result: [NoteSegment] = []
        var textStart = note.startIndex
        var cursor = note.startIndex
        while cursor < note.endIndex {
            let character = note[cursor]
            if character == "#" || character == "＃" {
                // 收集 1–20 个非空白、非 #/＃ 的字符；一个都收不到就当普通文本继续走
                var tagEnd = note.index(after: cursor)
                var collected = 0
                while collected < 20, tagEnd < note.endIndex {
                    let next = note[tagEnd]
                    if next.isWhitespace || next == "#" || next == "＃" { break }
                    tagEnd = note.index(after: tagEnd)
                    collected += 1
                }
                if collected > 0 {
                    if textStart < cursor {
                        result.append(NoteSegment(kind: .text, value: String(note[textStart..<cursor]),
                                    index: result.count))
                    }
                    result.append(NoteSegment(kind: .tag, value: String(note[note.index(after: cursor)..<tagEnd]),
                                    index: result.count))
                    cursor = tagEnd
                    textStart = tagEnd
                    continue
                }
            }
            cursor = note.index(after: cursor)
        }
        if textStart < note.endIndex {
            result.append(NoteSegment(kind: .text, value: String(note[textStart..<note.endIndex]),
                                    index: result.count))
        }
        return result.isEmpty ? [NoteSegment(kind: .text, value: note, index: 0)] : result
    }

    /// 备注中的去重标签列表（保持出现顺序）
    static func tags(_ note: String) -> [String] {
        var tags: [String] = []
        for segment in segments(note) where segment.kind == .tag {
            if !tags.contains(segment.value) { tags.append(segment.value) }
        }
        return tags
    }
}
