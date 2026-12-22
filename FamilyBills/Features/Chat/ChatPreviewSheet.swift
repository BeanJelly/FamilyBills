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
    /// 在途下载任务：弹层消失时取消，半途下载不再落盘残留
    @State private var downloadTask: Task<Void, Never>?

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
        .onDisappear {
            downloadTask?.cancel()
            StorageProtection.removeTemporaryFile(downloadedURL)
            downloadedURL = nil
        }
    }

    // MARK: - 图片与手势

    private var imageArea: some View {
        AuthenticatedImage(chatAttachmentID: attachment.id, user: user, thumb: false,
                           contentMode: .fit)
            .scaleEffect(scale * pinch)
            .offset(panOffset)
            // 先铺满视口再裁剪：缩放 / 平移的溢出全部裁在视口内，不压到底部文件名条上；
            // 下拉关闭的跟手位移与纵深缩放放在裁剪之后——整个视口一起动，不被自己的裁剪边界吃掉
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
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
                        } else {
                            // 缩放后平移上限变了：把已累计的平移收到新上限内，图不再悬在可视区外
                            panBase = CGSize(
                                width: max(-panLimit.width, min(panLimit.width, panBase.width)),
                                height: max(-panLimit.height, min(panLimit.height, panBase.height)))
                            panOffset = panBase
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
    }

    /// 放大（scale > 1）时拖动平移（双指捏合中不接管）；原大时竖向拖动跟手下拉关闭
    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                // 双指捏合进行中让位给缩放手势，否则松指瞬间会跳一下平移
                guard pinch == 1 else { return }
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
                // 双指捏合进行中让位：松开的这一把拖动不参与平移 / 关闭结算
                guard pinch == 1 else { return }
                if scale > 1 {
                    // 平移收边：放大倍数有限，拖出屏幕太远再松手会找不到图
                    panBase = CGSize(
                        width: max(-panLimit.width, min(panLimit.width, panOffset.width)),
                        height: max(-panLimit.height, min(panLimit.height, panOffset.height)))
                    panOffset = panBase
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

    /// 平移收边范围随放大倍数走：2.5x 时最多拖出一个视口宽
    private var panLimit: CGSize {
        let factor = max(0, scale - 1)
        return CGSize(width: 200 * factor, height: 400 * factor)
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
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular, in: .circle)
                .accessibilityLabel("分享图片")
            } else {
                Button {
                    downloadTask = Task { await downloadForShare() }
                } label: {
                    Image(systemName: downloading ? "hourglass" : "square.and.arrow.down")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Color.white)
                        .frame(width: 44, height: 44)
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
                .frame(width: 44, height: 44)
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
        // 先清掉上一次的失败文案，重试下载时底栏不再残留旧错误
        chatDownloadError = ""
        defer { downloading = false }
        do {
            let file = try await app.services.chat.downloadAttachment(id: attachment.id, user: user)
            // 写临时目录是落盘动作：取消后不再写，半途文件也不残留
            try Task.checkCancellation()
            let url = try await file.writeToTempInBackground(
                prefix: UUID().uuidString + "-" + String(attachment.id.prefix(8)))
            if Task.isCancelled {
                // 弹层已关：刚落盘的文件立即清掉，不在临时目录残留
                StorageProtection.removeTemporaryFile(url)
                return
            }
            downloadedURL = url
        } catch {
            if Task.isCancelled { return }
            if (error as? APIError)?.isCancelled != true {
                chatDownloadError = APIError.message(error)
            }
        }
    }
}
