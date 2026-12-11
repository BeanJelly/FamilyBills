import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

// 任务 B9 · 聊天附件（移植 ChatAttachmentList.vue + ChatPanel.vue 的上传列表）：
// 消息内附件（图片缩略图失败回退原图再降级文件行 / 视频 = 文件行 + 下载 / 其它文件下载后系统分享）、
// 输入区待发送附件（文件名 / 大小 / 状态 / 进度 / 重试 / 移除）、附件选择（相册图片 + 任意文件）。

/// 附件字节数展示（移植 lib/chatApi.ts 的 fileSize）
private func chatFileSize(_ bytes: Int) -> String {
    if bytes < 1024 {
        return String(bytes) + " B"
    }
    if bytes < 1024 * 1024 {
        return String(format: "%.1f KB", Double(bytes) / 1024)
    }
    return String(format: "%.1f MB", Double(bytes) / 1024 / 1024)
}

/// 消息气泡内的附件列表：图片（缩略图，点开全屏预览）/ 视频 / 其它文件（下载 → 分享）
@MainActor struct ChatAttachmentsView: View {
    @Environment(AppModel.self) private var app
    let files: [ChatAttachment]
    /// 放在主色气泡上时文字 / 图标用 onPrimary
    let onPrimarySurface: Bool
    let onPreview: (ChatAttachment) -> Void

    @State private var downloaded: [String: URL] = [:]
    @State private var downloadingID: String?
    @State private var downloadError = ""
    /// 缩略图与原图都加载失败的附件 id（对应 Web 端 failedImages；此时文件行出现「查看」）
    @State private var failedImageIDs: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(files) { file in
                row(file)
            }
            if !downloadError.isEmpty {
                Text(downloadError)
                    .font(.caption2)
                    .foregroundColor(isPrimarySurface ? Theme.onPrimary : Theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: 240, alignment: .leading)
    }

    private var isPrimarySurface: Bool { onPrimarySurface }

    private var tint: Color {
        onPrimarySurface ? Theme.onPrimary : Theme.text
    }

    private var softTint: Color {
        onPrimarySurface ? Theme.onPrimary.opacity(0.75) : Theme.textSecondary
    }

    @ViewBuilder
    private func row(_ file: ChatAttachment) -> some View {
        if file.image {
            imageArea(file)
        }
        fileRow(file, isVideo: isVideo(file), isImageFallback: file.image)
    }

    private func isVideo(_ file: ChatAttachment) -> Bool {
        file.contentType.hasPrefix("video/")
    }

    /// 图片：缩略图（缩略图失败回退原图，原图也失败只留文件行；对应 ChatAttachmentList.vue 的 imageFailed）
    private func imageArea(_ file: ChatAttachment) -> some View {
        Button {
            onPreview(file)
        } label: {
            ChatImageThumbnail(
                attachment: file,
                user: app.chat.userId ?? 0,
                onFailed: {
                    failedImageIDs.insert(file.id)
                })
                .frame(maxWidth: .infinity)
                .frame(height: 170)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Theme.borderLight, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("查看图片" + file.fileName)
    }

    private func fileRow(_ file: ChatAttachment, isVideo: Bool, isImageFallback: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: isVideo ? "video" : (file.image ? "photo" : "doc"))
                .font(.system(size: 15))
                .foregroundColor(tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(file.fileName)
                    .font(.caption)
                    .foregroundColor(tint)
                    .lineLimit(1)
                Text(chatFileSize(file.size))
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundColor(softTint)
            }
            Spacer(minLength: 8)
            if isImageFallback && failedImageIDs.contains(file.id) {
                fallbackButton(file)
            }
            shareButton(file)
        }
        .padding(.vertical, 6)
    }

    /// 缩略图彻底失败时的「查看」（直接开原图预览；对应 Web 端 failedImages 分支）
    private func fallbackButton(_ file: ChatAttachment) -> some View {
        Button {
            onPreview(file)
        } label: {
            Text("查看")
                .font(.caption2)
                .frame(minHeight: 36)
                .contentShape(Rectangle())
                .foregroundColor(isPrimarySurface ? Theme.onPrimary : Theme.primary)
        }
        .buttonStyle(.plain)
    }

    /// 下载（临时文件）→ 系统分享；下载中显示状态，就绪后出现「分享」
    @ViewBuilder
    private func shareButton(_ file: ChatAttachment) -> some View {
        if let url = downloaded[file.id] {
            ShareLink(item: url) {
                Text("分享")
                    .font(.caption2)
                    .frame(minHeight: 36)
                    .contentShape(Rectangle())
                    .foregroundColor(isPrimarySurface ? Theme.onPrimary : Theme.primary)
            }
        } else {
            Button {
                Task { await download(file) }
            } label: {
                Text(downloadingID == file.id ? "下载中" : "下载")
                    .font(.caption2)
                    .frame(minHeight: 36)
                    .contentShape(Rectangle())
                    .foregroundColor(isPrimarySurface ? Theme.onPrimary : Theme.primary)
            }
            .buttonStyle(.plain)
            .disabled(downloadingID != nil)
            .accessibilityLabel("下载附件" + file.fileName)
        }
    }

    private func download(_ file: ChatAttachment) async {
        guard downloadingID == nil, let user = app.chat.userId else { return }
        downloadingID = file.id
        downloadError = ""
        do {
            let downloadedFile = try await app.services.chat.downloadAttachment(id: file.id, user: user)
            downloaded[file.id] = try await Self.writeDownloadInBackground(downloadedFile)
        } catch {
            if (error as? APIError)?.isCancelled != true {
                downloadError = APIError.message(error)
            }
        }
        downloadingID = nil
    }

    /// 落盘写临时目录移出主线程（可能几 MB，Rule 12）
    nonisolated private static func writeDownloadInBackground(_ file: DownloadedFile) async throws -> URL {
        try file.writeToTemporaryDirectory()
    }
}

/// 缩略图内存缓存：NSCache 自动响应内存告警；解码已走后台，取用限定主线程
@MainActor private enum ChatThumbnailCache {
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 60 * 1024 * 1024
        return cache
    }()

    static func image(_ key: String) -> UIImage? {
        cache.object(forKey: key as NSString)
    }

    static func store(_ image: UIImage, key: String) {
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 1
        cache.setObject(image, forKey: key as NSString, cost: cost)
    }
}

/// 图片缩略图：缩略图 → 原图 → 失败占位（同样走带 Cookie 的 chat.attachmentContent）
@MainActor struct ChatImageThumbnail: View {
    @Environment(AppModel.self) private var app
    let attachment: ChatAttachment
    let user: Int
    /// 两级都失败时回给宿主（文件行出现「查看」）
    let onFailed: () -> Void

    private enum Stage {
        case thumb
        case full
        case failed
    }

    @State private var image: UIImage?
    @State private var stage = Stage.thumb

    var body: some View {
        ZStack {
            Theme.insetBackground
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else if stage == .failed {
                Image(systemName: "photo")
                    .font(.system(size: 20))
                    .foregroundColor(Theme.textFaint)
            } else {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .task(id: taskKey) {
            await load()
        }
    }

    private var taskKey: String {
        attachment.id + "-" + String(user) + (stage == .thumb ? "-thumb" : "-full")
    }

    private func load() async {
        // 命中缓存直接显示：滚动列表时同一张缩略图不再重复下载 + 解码
        if let cached = ChatThumbnailCache.image(taskKey) {
            image = cached
            return
        }
        image = nil
        do {
            let data = try await app.services.chat.attachmentContent(
                id: attachment.id, user: user, thumb: stage == .thumb)
            // 解码（含位图准备）在后台做，大图不再卡主线程
            if let decoded = await ImageCompression.decodeInBackground(data) {
                ChatThumbnailCache.store(decoded, key: taskKey)
                image = decoded
            } else {
                advanceStage()
            }
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            advanceStage()
        }
        if stage == .failed {
            onFailed()
        }
    }

    private func advanceStage() {
        if stage == .thumb {
            stage = .full
        } else {
            stage = .failed
        }
    }
}

/// 输入区的一条待发送附件：文件名 / 大小 / 状态（上传中 n% · 正在保存… / 上传完成 / 上传失败）/ 进度条 / 重试 / 移除
@MainActor struct ChatUploadDraftRow: View {
    let draft: AttachmentDraft
    let onRetry: () -> Void
    let onRemove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 6) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(draft.fileName)
                        .font(.caption)
                        .foregroundColor(Theme.text)
                        .lineLimit(1)
                    Text(statusLine)
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundColor(Theme.textMuted)
                    if draft.error?.isEmpty == false {
                        Text(draft.error ?? "")
                            .font(.caption2)
                            .foregroundColor(Theme.danger)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                if draft.status == .failed {
                    Button(action: onRetry) {
                        Text("重试")
                            .font(.caption2)
                            .frame(minHeight: 36)
                            .contentShape(Rectangle())
                            .foregroundColor(Theme.primary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("重试上传" + draft.fileName)
                }
                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(Theme.textSecondary)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                // 视觉保持 28pt，命中区扩到 44pt
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .accessibilityLabel("移除附件" + draft.fileName)
            }
            if draft.status == .uploading {
                ProgressBar(progress: draft.progress, tint: Theme.primary, height: 3)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 9).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.borderLight, lineWidth: 1))
    }

    private var statusLine: String {
        chatFileSize(draft.size) + " · " + statusText
    }

    private var statusText: String {
        switch draft.status {
        case .ready:
            return "上传完成"
        case .failed:
            return "上传失败"
        case .uploading:
            return draft.progress >= 0.99 ? "正在保存…" : "上传中 \(String(Int(draft.progress * 100)))%"
        }
    }
}

/// 添加附件：相册图片（PhotosPicker）+ 任意文件（fileImporter），结果统一成 (data, fileName, mimeType)
@MainActor struct ChatAttachmentPicker: View {
    let disabled: Bool
    /// 附件读取失败时回给宿主展示（Web 端 chat.error = '未能读取所选文件，请重新选择'）
    let onError: (String) -> Void
    let onFiles: ([(data: Data, fileName: String, mimeType: String)]) -> Void

    @State private var photoItem: PhotosPickerItem?
    @State private var showFileImporter = false

    var body: some View {
        HStack(spacing: 2) {
            PhotosPicker(selection: $photoItem, matching: .images) {
                Image(systemName: "photo.badge.plus")
                    .font(.system(size: 17))
                    .foregroundColor(Theme.primary)
                    .frame(minWidth: 40, minHeight: 40)
                    .contentShape(Rectangle())
            }
            .disabled(disabled)
            .accessibilityLabel("选择图片附件")
            .onChange(of: photoItem) { _, item in
                guard let item else { return }
                photoItem = nil
                Task {
                    await loadPhoto(item)
                }
            }
            Button {
                showFileImporter = true
            } label: {
                Image(systemName: "paperclip")
                    .font(.system(size: 17))
                    .foregroundColor(Theme.primary)
                    .frame(minWidth: 40, minHeight: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(disabled)
            .accessibilityLabel("选择文件附件")
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item]) { result in
            switch result {
            case .success(let url):
                Task { await importFile(url) }
            case .failure:
                onError("未能读取所选文件，请重新选择")
            }
        }
    }

    private func loadPhoto(_ item: PhotosPickerItem) async {
        let type = item.supportedContentTypes.first
        let mime = type?.preferredMIMEType ?? "image/jpeg"
        let ext = type?.preferredFilenameExtension ?? "jpg"
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else {
                onError("未能读取所选文件，请重新选择")
                return
            }
            let name = "photo-" + String(ChatStore.newRequestID().prefix(8)) + "." + ext
            onFiles([(data: data, fileName: name, mimeType: mime)])
        } catch {
            onError("未能读取所选文件，请重新选择")
        }
    }

    /// 附件最大 20MB，读取放到后台；安全作用域在读完之前一直持有
    private func importFile(_ url: URL) async {
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped {
                url.stopAccessingSecurityScopedResource()
            }
        }
        do {
            let data = try await FileReading.readInBackground(url)
            let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType
                ?? "application/octet-stream"
            onFiles([(data: data, fileName: url.lastPathComponent, mimeType: mime)])
        } catch {
            onError("未能读取所选文件，请重新选择")
        }
    }
}
