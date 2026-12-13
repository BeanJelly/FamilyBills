import SwiftUI

// 任务 B2 · 多笔识别结果选择（移植 EntryEditor.vue 的 recognize-popover）：
// 识别出多笔时以本地 Sheet 列出，点条目回填表单。

@MainActor struct RecognizedItemsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let items: [RecognizedItem]
    /// 点条目回填（模型内部会把 recognizedItems 置空，从而关闭本弹层）
    let onPick: (RecognizedItem) -> Void

    var body: some View {
        NavigationStack {
            List(items, id: \.id) { item in
                Button {
                    onPick(item)
                } label: {
                    row(item)
                }
                .buttonStyle(.plain)
            }
            .listStyle(.insetGrouped)
            .navigationTitle("识别出 \(String(items.count)) 笔")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("关闭")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func row(_ item: RecognizedItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let amount = item.amount, !amount.isEmpty {
                    Text("¥" + amount).privacyRedacted()
                        .font(.headline)
                        .monospacedDigit()
                        .foregroundStyle(Theme.textHeading)
                }
                Text(item.note ?? item.categoryName ?? "未识别备注")
                    .font(.subheadline)
                    .foregroundStyle(Theme.text)
                    .lineLimit(2)
            }
            Text(subtitle(item))
                .font(.caption)
                .foregroundStyle(Theme.textMuted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 2)
    }

    private func subtitle(_ item: RecognizedItem) -> String {
        var parts: [String] = []
        if let occurredOn = item.occurredOn, !occurredOn.isEmpty {
            parts.append(occurredOn)
        }
        let time = item.occurredTime.map { String($0.prefix(5)) } ?? ""
        if !time.isEmpty {
            parts.append(time)
        }
        if let accountName = item.accountName, !accountName.isEmpty {
            parts.append(accountName)
        }
        return parts.joined(separator: " ")
    }
}
