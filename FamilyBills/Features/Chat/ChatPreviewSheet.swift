import SwiftUI

// 任务 B9 · 聊天图片全屏预览（对应 Web 端 ChatAttachmentList.vue 的 showImagePreview）：
// 原图 + 双指缩放 + 双击复位；非图片附件不走这里（文件行走 ChatAttachmentsView 的下载 / 分享）。

@MainActor struct ChatPreviewSheet: View {
    let attachment: ChatAttachment
    let user: Int
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Theme.pageBackground
                .ignoresSafeArea()
            VStack(spacing: 12) {
                AuthenticatedImage(chatAttachmentID: attachment.id, user: user, thumb: false,
                                   contentMode: .fit)
                    .scaleEffect(scale * pinch)
                    .gesture(
                        MagnifyGesture()
                            .updating($pinch) { value, state, _ in
                                state = value.magnification
                            }
                            .onEnded { value in
                                let next = scale * value.magnification
                                scale = min(max(next, 1), 6)
                            }
                    )
                    .onTapGesture(count: 2) {
                        withAnimation(.snappy) {
                            scale = scale > 1 ? 1 : 2.5
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Text(attachment.fileName)
                    .font(.caption)
                    .foregroundColor(Theme.textSecondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            closeButton
        }
        .presentationDetents([.large])
    }

    private var closeButton: some View {
        Button {
            dismiss()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(Theme.text)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular, in: .circle)
        .padding(.trailing, 8)
        .accessibilityLabel("关闭图片预览")
    }
}
