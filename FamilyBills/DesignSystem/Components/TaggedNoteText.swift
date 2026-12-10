import SwiftUI

// 任务 A4 · 备注文本（移植 Web 端 lib/hashtags.ts 的展示规则）
// #标签 用主色高亮加粗；onTapTag 非空时标签另起一行，以可横向滚动的胶囊按钮呈现。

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
        VStack(alignment: .leading, spacing: 6) {
            segmentedText
            if onTapTag != nil {
                tagButtons
            }
        }
    }

    // MARK: - 正文：Text 逐段拼接

    private var segmentedText: some View {
        segments
            .font(font)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var segments: Text {
        var combined = Text("")
        for segment in Hashtags.segments(note) {
            let piece = Text(segment.value)
            if segment.kind == .tag {
                combined = combined + piece.bold().foregroundColor(Theme.primary)
            } else {
                combined = combined + piece.foregroundColor(Theme.text)
            }
        }
        return combined
    }

    // MARK: - 可点击的标签胶囊（横向滚动）

    private var tagButtons: some View {
        let tags = Hashtags.tags(note)
        return ScrollView(.horizontal, showsIndicators: false) {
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
                            .frame(minHeight: 32)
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
