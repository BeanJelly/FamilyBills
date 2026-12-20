import SwiftUI

// 任务 A4 · 备注文本（移植 Web 端 lib/hashtags.ts 的展示规则）
// #标签 用主色高亮加粗；onTapTag 非空时标签另起一行，以可横向滚动的胶囊按钮呈现。
// 纯文本备注（没有 # / ＃）直接单段 Text，不进切分逻辑。

@MainActor struct TaggedNoteText: View {
    private let note: String
    private let font: Font
    private let onTapTag: ((String) -> Void)?

    init(_ note: String, font: Font = .subheadline, onTapTag: ((String) -> Void)? = nil) {
        self.note = note
        self.font = font
        self.onTapTag = onTapTag
    }

    var body: some View {
        if Hashtags.mayContainTags(note) {
            // 切分只做一次；标签胶囊列表也从切分结果推导，不再第二次扫描
            let segments = Hashtags.segments(note)
            let tags = onTapTag != nil ? deduplicatedTags(from: segments) : []
            VStack(alignment: .leading, spacing: 6) {
                segmentedText(segments)
                if !tags.isEmpty {
                    tagButtons(tags)
                }
            }
        } else {
            Text(note)
                .font(font)
                .foregroundColor(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - 正文：AttributedString 逐段着色（Text + Text 拼接已废弃）

    private func segmentedText(_ segments: [NoteSegment]) -> some View {
        Text(attributedText(segments))
            .font(font)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// 标签段加粗 + 主色并补回 "#" 前缀，正文段用正文色；每段显式带上字体，
    /// 保证 Text 渲染时不依赖外部默认样式
    private func attributedText(_ segments: [NoteSegment]) -> AttributedString {
        var result = AttributedString()
        for segment in segments {
            let text = segment.kind == .tag ? "#" + segment.value : segment.value
            var piece = AttributedString(text)
            if segment.kind == .tag {
                piece.font = font.bold()
                piece.foregroundColor = Theme.primary
            } else {
                piece.font = font
                piece.foregroundColor = Theme.text
            }
            result += piece
        }
        return result
    }

    /// 切分结果里的去重标签（保持出现顺序）
    private func deduplicatedTags(from segments: [NoteSegment]) -> [String] {
        var seen: Set<String> = []
        var tags: [String] = []
        for segment in segments where segment.kind == .tag {
            if seen.insert(segment.value).inserted {
                tags.append(segment.value)
            }
        }
        return tags
    }

    // MARK: - 可点击的标签胶囊（横向滚动）

    private func tagButtons(_ tags: [String]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(tags, id: \.self) { tag in
                    Button {
                        onTapTag?(tag)
                    } label: {
                        Text("#" + tag)
                            .font(.caption)
                            .foregroundColor(Theme.primary)
                            .lineLimit(1)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            // HIG 最小触控目标 44×44
                            .frame(minHeight: 44)
                            .background(
                                Capsule().fill(Theme.primarySoft)
                            )
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 4)
        }
    }
}
