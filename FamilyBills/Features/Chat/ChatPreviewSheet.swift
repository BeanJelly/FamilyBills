import SwiftUI

// 任务 B9 · 聊天图片全屏预览（对应 Web 端 ChatAttachmentList.vue 的 showImagePreview）：
// 深色沉浸背景 + 底部半透明文件名条；原图 + 双指缩放 + 双击 1x/2.5x；
// 放大后可拖动平移，原大时下拉关闭（超过 100pt 松手即回弹关闭）；
// 右上角工具栏：下载/分享（下载落盘后变 ShareLink）+ 关闭，圆形液态玻璃。
// 非图片附件不走这里（文件行走 ChatAttachmentsView 的下载 / 分享）。

@MainActor struct ChatPreviewSheet: View {
    let attachment: ChatAttachment
    let user: Int
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app
    @State private var scale: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1
    /// 放大后的平移（base 累计 + 拖动增量，回 1x 时清零）
    @State private var panOffset: CGSize = .zero
    @State private var panBase: CGSize = .zero
    /// 原大时下拉关闭的跟手位移
    @State private var dismissDrag: CGSize = .zero
    /// 已落盘的附件（就绪后工具栏与底栏出现「分享」）
    @State private var downloadedURL: URL?
    @State private var downloading = false
    @State private var chatDownloadError = ""

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black
                .ignoresSafeArea()
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                imageArea
                Spacer(minLength: 0)
                bottomBar
            }
            toolbar
        }
        .presentationDetents([.large])
    }

    // MARK: - 图片与手势

    private var imageArea: some View {
        AuthenticatedImage(chatAttachmentID: attachment.id, user: user, thumb: false,
                           contentMode: .fit)
            .scaleEffect(scale * pinch)
            .offset(panOffset)
            .offset(dismissDrag)
            .scaleEffect(dismissScale)
            .gesture(
                MagnifyGesture()
                    .updating($pinch) { value, state, _ in
                        state = value.magnification
                    }
                    .onEnded { value in
                        let next = scale * value.magnification
                        scale = min(max(next, 1), 6)
                        if scale <= 1.01 {
                            resetPan()
                        }
                    }
            )
            .simultaneousGesture(dragGesture)
            .onTapGesture(count: 2) {
                withAnimation(.snappy) {
                    if scale > 1 {
                        scale = 1
                        resetPan()
                    } else {
                        scale = 2.5
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 放大（scale > 1）时拖动平移；原大时竖向拖动跟手下拉关闭
    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                if scale > 1 {
                    panOffset = CGSize(width: panBase.width + value.translation.width,
                                       height: panBase.height + value.translation.height)
                } else {
                    guard value.translation.height > 0,
                          value.translation.height > abs(value.translation.width) * 1.2 else { return }
                    dismissDrag = CGSize(width: 0, height: value.translation.height)
                }
            }
            .onEnded { value in
                if scale > 1 {
                    panBase = panOffset
                } else if value.translation.height > 100
                    && value.translation.height > abs(value.translation.width) {
                    dismiss()
                } else {
                    withAnimation(.smooth) {
                        dismissDrag = .zero
                    }
                }
            }
    }

    /// 下拉越远整体缩得越小，配合位移形成「甩走」的纵深感
    private var dismissScale: CGFloat {
        dismissDrag.height > 0 ? max(0.85, 1 - dismissDrag.height / 1200) : 1
    }

    private func resetPan() {
        panOffset = .zero
        panBase = .zero
    }

    // MARK: - 右上角工具栏

    private var toolbar: some View {
        HStack(spacing: 12) {
            shareOrDownloadButton
            closeButton
        }
        .padding(.trailing, 14)
        .padding(.top, 8)
    }

    /// 未下载时是「下载」，落盘后就地变「分享」（ShareLink）
    private var shareOrDownloadButton: some View {
        Group {
            if let url = downloadedURL {
                ShareLink(item: url) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Color.white)
                        .frame(width: 40, height: 40)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular, in: .circle)
                .accessibilityLabel("分享图片")
            } else {
                Button {
                    Task { await downloadForShare() }
                } label: {
                    Image(systemName: downloading ? "hourglass" : "square.and.arrow.down")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Color.white)
                        .frame(width: 40, height: 40)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular, in: .circle)
                .disabled(downloading)
                .accessibilityLabel("下载图片")
            }
        }
    }

    private var closeButton: some View {
        Button {
            dismiss()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Color.white)
                .frame(width: 40, height: 40)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular, in: .circle)
        .accessibilityLabel("关闭图片预览")
    }

    // MARK: - 底部文件名条

    private var bottomBar: some View {
        HStack(spacing: 10) {
            if downloading {
                ProgressView()
                    .controlSize(.small)
                    .tint(Color.white)
                Text("正在下载…")
                    .font(.caption)
                    .foregroundColor(Theme.textSecondary)
            }
            Text(attachment.fileName)
                .font(.caption)
                .foregroundColor(Theme.textSecondary)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
            if !chatDownloadError.isEmpty {
                Text(chatDownloadError)
                    .font(.caption2)
                    .foregroundColor(Theme.danger)
                    .lineLimit(2)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 150)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(Color.black.opacity(0.55))
    }

    // MARK: - 动作

    /// 下载附件落盘（写临时目录在后台），就绪后工具栏与分享入口出现
    private func downloadForShare() async {
        guard !downloading, downloadedURL == nil else { return }
        downloading = true
        do {
            let file = try await app.services.chat.downloadAttachment(id: attachment.id, user: user)
            downloadedURL = try await Self.writeInBackground(file)
        } catch {
            if (error as? APIError)?.isCancelled != true {
                chatDownloadError = APIError.message(error)
            }
        }
        downloading = false
    }

    /// 落盘写临时目录移出主线程（可能几 MB，Rule 12）
    nonisolated private static func writeInBackground(_ file: DownloadedFile) async throws -> URL {
        try file.writeToTemporaryDirectory()
    }
}
