import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import ImageIO
import UIKit

// 任务 B9 · 聊天附件（iMessage 风格改版）：
// 消息内附件分两种形态——纯图片消息（无文字）直接铺 18pt 圆角缩略图（单张最大 230×180、
// 多张纵向 4pt 间距、0.5pt 描边），不再垫文字气泡的底色与内边距；常规消息文字 + 附件留在气泡里
// （图片缩略图失败回退原图再降级文件行 / 视频 = 文件行 + 下载 / 其它文件下载后系统分享）。
// 输入区待发送附件改为横向紧凑卡：图片 = 64pt 本地缩略图 + 进度蒙层 / 失败重试蒙层，
// 其它文件 = 图标 + 状态胶囊卡，右上角统一移除钮。附件读取辅助（相册批量 + 任意文件）独立成
// ChatAttachmentImport，供输入区 + 菜单共用。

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

/// 附件网络加载闭包（带 Cookie 的 chat.attachmentContent / downloadAttachment）：
/// 由列表层注入，行内不再持有 AppModel，长列表逐行渲染不再逐一解析环境
typealias ChatAttachmentContentLoader = (_ id: String, _ user: Int, _ thumb: Bool) async throws -> Data
typealias ChatAttachmentDownloader = (_ file: ChatAttachment) async throws -> DownloadedFile

/// 消息气泡内的附件列表：纯图片模式（瘦身缩略图）/ 常规模式（图片缩略图 / 视频 / 其它文件）
@MainActor struct ChatAttachmentsView: View {
    let files: [ChatAttachment]
    /// 纯图片消息：直接 18pt 圆角缩略图，全部加载失败才回退文件行
    let pureImage: Bool
    /// 放在主色气泡上时文字 / 图标用 onPrimary
    let onPrimarySurface: Bool
    /// 当前用户 id（附件缓存 key 的一部分；列表层从 ChatStore 传入标量）
    let userId: Int
    let loadContent: ChatAttachmentContentLoader
    /// 附件下载到临时文件（系统分享用）
    let onDownload: ChatAttachmentDownloader
    let onPreview: (ChatAttachment) -> Void

    @State private var downloaded: [String: URL] = [:]
    @State private var downloadingID: String?
    @State private var downloadError = ""
    /// 在途下载任务：弹层消失时取消，半途附件不再落盘残留
    @State private var downloadTask: Task<Void, Never>?
    /// 缩略图与原图都加载失败的附件 id（对应 Web 端 failedImages；此时文件行出现「查看」）
    @State private var failedImageIDs: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: pureImage ? 4 : 8) {
            if pureImage {
                ForEach(files) { file in
                    pureImageThumb(file)
                }
            } else {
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
        }
        .frame(maxWidth: pureImage ? 230 : 240, alignment: .leading)
        .onDisappear {
            downloadTask?.cancel()
            for url in downloaded.values {
                StorageProtection.removeTemporaryFile(url)
            }
            downloaded.removeAll()
        }
    }

    private var isPrimarySurface: Bool { onPrimarySurface }

    private var tint: Color {
        onPrimarySurface ? Theme.onPrimary : Theme.text
    }

    private var softTint: Color {
        onPrimarySurface ? Theme.onPrimary.opacity(0.75) : Theme.textSecondary
    }

    // MARK: - 纯图片模式

    /// 纯图片消息的一张缩略图：18pt 圆角 + 0.5pt 描边，点击开全屏预览；
    /// 只有缩略图与原图都加载失败时才回退文件行（出现「查看」）
    private func pureImageThumb(_ file: ChatAttachment) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                onPreview(file)
            } label: {
                ChatImageThumbnail(
                    attachment: file,
                    user: userId,
                    loadContent: loadContent,
                    onFailed: {
                        failedImageIDs.insert(file.id)
                    })
                    .frame(width: 230, height: 180)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    // 原图按 fill 填进定宽高后可能溢出：显式裁掉，并把点按区收回圆角矩形
                    .clipped()
                    .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(Theme.borderLight, lineWidth: 0.5)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("查看图片" + file.fileName)
            if failedImageIDs.contains(file.id) {
                fileRow(file, isVideo: file.contentType.hasPrefix("video/"), isImageFallback: true)
            }
        }
    }

    // MARK: - 常规模式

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
                user: userId,
                loadContent: loadContent,
                onFailed: {
                    failedImageIDs.insert(file.id)
                })
                .frame(maxWidth: .infinity)
                .frame(height: 170)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                // 原图按高填进 170pt 定高后横向会溢出，clipShape 之外再显式裁掉；
                // contentShape 把点按区收回圆角矩形，圆角外误触不再开预览
                .clipped()
                .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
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
                .frame(minHeight: 44)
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
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                    .foregroundColor(isPrimarySurface ? Theme.onPrimary : Theme.primary)
            }
            .accessibilityLabel("分享" + file.fileName)
        } else {
            Button {
                downloadTask = Task { await download(file) }
            } label: {
                Text(downloadingID == file.id ? "下载中" : "下载")
                    .font(.caption2)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                    .foregroundColor(isPrimarySurface ? Theme.onPrimary : Theme.primary)
            }
            .buttonStyle(.plain)
            .disabled(downloadingID != nil)
            .accessibilityLabel("下载附件" + file.fileName)
        }
    }

    private func download(_ file: ChatAttachment) async {
        guard downloadingID == nil else { return }
        downloadingID = file.id
        downloadError = ""
        defer {
            downloadingID = nil
            // 任务结束就清句柄：onDisappear 的取消不再指向一个早已结束的任务
            downloadTask = nil
        }
        do {
            let downloadedFile = try await onDownload(file)
            // 写临时目录是落盘动作：取消后不再写，半途文件也不残留
            try Task.checkCancellation()
            // 同秒下载两个 id 前 8 位相同的附件不会被按名覆盖：每次写盘都带唯一前缀
            let url = try await downloadedFile.writeToTempInBackground(
                prefix: UUID().uuidString + "-" + String(file.id.prefix(8)))
            if Task.isCancelled {
                // 弹层已关：刚落盘的文件立即清掉，不在临时目录残留
                StorageProtection.removeTemporaryFile(url)
                return
            }
            downloaded[file.id] = url
        } catch {
            if Task.isCancelled { return }
            if (error as? APIError)?.isCancelled != true {
                downloadError = APIError.message(error)
            }
        }
    }
}

/// 缩略图内存缓存：NSCache 自动响应内存告警；解码已走后台，取用限定主线程。
/// 同时服务网络缩略图（按附件 id 键）与本地草稿缩略图（按 draft-上传ID 键）。
@MainActor private enum ChatThumbnailCache {
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 60 * 1024 * 1024
        return cache
    }()
    /// 缓存代数：clear() 时 +1。加载途中发起的旧写入（登出 / 换服务器后才返回）不再污染新一轮缓存
    private static var generation = 0

    static func image(_ key: String) -> UIImage? {
        cache.object(forKey: key as NSString)
    }

    /// 当前代数：调用方在发起加载前记下，写回时经 store(_:key:expectedGeneration:) 校验
    static var currentGeneration: Int { generation }

    /// 带代数校验的写入：代数不一致即丢弃
    static func store(_ image: UIImage, key: String, expectedGeneration: Int) {
        guard expectedGeneration == generation else { return }
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 1
        cache.setObject(image, forKey: key as NSString, cost: cost)
    }

    /// 按 key 移除（草稿缩略图随移除 / 发送出缓存，不再驻留到内存告警）
    static func evict(key: String) {
        cache.removeObject(forKey: key as NSString)
    }

    static func clear() {
        generation += 1
        cache.removeAllObjects()
    }
}

/// 图片缩略图：缩略图 → 原图 → 失败占位（同样走带 Cookie 的 chat.attachmentContent）。
/// 原图统一压到 ≤600px 再进缓存与显示：几百 KB 的 JPEG 全量解码要占几十 MB 位图内存，
/// 列表里几十张原图一滚就是上边界压力
@MainActor struct ChatImageThumbnail: View {
    let attachment: ChatAttachment
    let user: Int
    let loadContent: ChatAttachmentContentLoader
    /// 两级都失败时回给宿主（文件行出现「查看」）
    let onFailed: () -> Void

    /// 原图缓存 / 显示的收边尺寸（pt ≈ px @2x 显示可以接受）
    static let fullImageMaxPixel: CGFloat = 600

    /// 登出 / 401 / 切换服务器时清空聊天缩略图内存缓存，防止私密照片驻留
    static func clearCache() {
        ChatThumbnailCache.clear()
    }

    /// 草稿缩略图出缓存（移除附件 / 发送时调用）：draft-<上传ID> 键不再驻留
    static func evictDraftThumbnail(uploadID: String) {
        ChatThumbnailCache.evict(key: "draft-" + uploadID)
    }

    private enum Stage {
        case thumb
        case full
        case failed
    }

    @State private var image: UIImage?
    @State private var stage = Stage.thumb

    init(attachment: ChatAttachment, user: Int, loadContent: @escaping ChatAttachmentContentLoader,
         onFailed: @escaping () -> Void) {
        self.attachment = attachment
        self.user = user
        self.loadContent = loadContent
        self.onFailed = onFailed
        // 规则 18：滚动复用时命中缓存立即出图，不再闪一帧进度圈
        _image = State(initialValue: ChatThumbnailCache.image(
            attachment.id + "-" + String(user) + "-thumb"))
    }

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
        let key = taskKey
        let cacheGeneration = ChatThumbnailCache.currentGeneration
        // 命中缓存直接显示：滚动列表时同一张缩略图不再重复下载 + 解码
        if let cached = ChatThumbnailCache.image(key) {
            image = cached
            return
        }
        image = nil
        do {
            let data = try await loadContent(attachment.id, user, stage == .thumb)
            // 解码（含位图准备）在后台做，大图不再卡主线程；原图先压到 ≤600px 再进缓存
            if let decoded = await Self.downsampledImageInBackground(
                data, maxPixelSize: Self.fullImageMaxPixel) {
                guard !Task.isCancelled else { return }
                ChatThumbnailCache.store(decoded, key: key, expectedGeneration: cacheGeneration)
                image = decoded
            } else if let decoded = await ImageCompression.decodeInBackground(data) {
                guard !Task.isCancelled else { return }
                ChatThumbnailCache.store(decoded, key: key, expectedGeneration: cacheGeneration)
                image = decoded
            } else {
                guard !Task.isCancelled else { return }
                advanceStage()
            }
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            // 视图已随弹层 / 滚动离开：失败占位与 onFailed 不再走
            if Task.isCancelled { return }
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

    /// ImageIO 直接出限定尺寸的位图（几 MB 的原图不全量解码，Rule 12）；失败返回 nil 走整图解码回退
    nonisolated static func downsampledImageInBackground(_ data: Data,
                                                         maxPixelSize: CGFloat) async -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}

/// 本地草稿缩略图：fileData 直接出 128px 小图（ImageIO 后台解码 + 内存缓存），失败显示占位图标
@MainActor struct ChatDraftThumbnail: View {
    let uploadID: String
    let fileData: Data?

    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Theme.insetBackground
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "photo")
                    .font(.system(size: 16))
                    .foregroundColor(Theme.textFaint)
            }
        }
        .task(id: uploadID) {
            await load()
        }
    }

    private func load() async {
        let key = "draft-" + uploadID
        let cacheGeneration = ChatThumbnailCache.currentGeneration
        if let cached = ChatThumbnailCache.image(key) {
            image = cached
            return
        }
        image = nil
        guard let fileData else { return }
        guard let decoded = await ChatImageThumbnail.downsampledImageInBackground(
            fileData, maxPixelSize: 128), !Task.isCancelled else { return }
        ChatThumbnailCache.store(decoded, key: key, expectedGeneration: cacheGeneration)
        image = decoded
    }
}

/// 输入区的一条待发送附件（紧凑卡）：图片 = 64pt 本地缩略图 + 上传进度蒙层 / 失败重试蒙层，
/// 其它文件 = 图标 + 文件名胶囊卡（失败点整卡重试）；右上角统一移除钮
@MainActor struct ChatAttachmentDraftCard: View {
    let draft: AttachmentDraft
    let onRetry: () -> Void
    let onRemove: () -> Void

    private var isImage: Bool {
        draft.mimeType.hasPrefix("image/")
    }

    var body: some View {
        Group {
            if isImage {
                imageCard
            } else {
                fileCard
            }
        }
        .overlay(alignment: .topTrailing) {
            removeButton
        }
    }

    private var imageCard: some View {
        ZStack {
            ChatDraftThumbnail(uploadID: draft.uploadID, fileData: draft.fileData)
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            statusOverlay
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .accessibilityLabel(draft.fileName)
        .accessibilityHint(statusText)
    }

    @ViewBuilder
    private var statusOverlay: some View {
        if draft.status == .failed {
            ZStack {
                Color.black.opacity(0.45)
                Button {
                    onRetry()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("重试上传" + draft.fileName)
            }
        } else if draft.status == .uploading {
            ZStack {
                Color.black.opacity(0.35)
                VStack(spacing: 2) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Color.white)
                    Text(draft.progress >= 0.99 ? "正在保存…" : "\(String(Int(draft.progress * 100)))%")
                        .font(.system(size: 9))
                        .monospacedDigit()
                        .foregroundColor(Color.white)
                }
            }
        }
    }

    private var fileCard: some View {
        HStack(spacing: 6) {
            Image(systemName: "doc")
                .font(.system(size: 14))
                .foregroundColor(Theme.textSecondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(draft.fileName)
                    .font(.caption2)
                    .foregroundColor(Theme.text)
                    .lineLimit(1)
                Text(statusText)
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundColor(draft.status == .failed ? Theme.danger : Theme.textMuted)
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 64, alignment: .center)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.panel))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(draft.status == .failed ? Theme.danger.opacity(0.4) : Theme.borderLight,
                              lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            if draft.status == .failed {
                onRetry()
            }
        }
        // 整卡点按只对失败卡有动作：读屏也能听到文件名与当前状态
        .accessibilityLabel(draft.fileName)
        .accessibilityHint(draft.status == .failed ? "上传失败，点按重试" : statusText)
        .accessibilityAddTraits(.isButton)
    }

    private var removeButton: some View {
        Button(action: onRemove) {
            ZStack {
                Circle()
                    .fill(Theme.panel)
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(Theme.textSecondary)
            }
            .frame(width: 20, height: 20)
            .overlay(
                Circle().strokeBorder(Theme.borderLight, lineWidth: 0.5)
            )
            // 视觉 20pt、点按区 44×44：横向滚动条里删错附件代价高
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .offset(x: 10, y: -10)
        .accessibilityLabel("移除附件" + draft.fileName)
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

/// 附件读取辅助（输入区 + 菜单的相册 / 文件入口共用）：
/// 相册图片（PhotosPickerItem 批量）与任意文件（安全作用域 URL）统一成 (data, fileName, mimeType)
@MainActor enum ChatAttachmentImport {
    /// 读取失败文案（Web 端 chat.error = '未能读取所选文件，请重新选择'）
    static let readFailure = "未能读取所选文件，请重新选择"

    /// 相册图片批量读取；单张失败跳过，全部失败时回调 onError。
    /// 读出的每张先过两道上限：单张 ≤ 20MB、累计 ≤ 50MB——超过累计上限立即停读，
    /// 不把整轮选择全部读进内存后才被 addAttachments 拒收
    static func loadPhotos(_ items: [PhotosPickerItem],
                           onError: (String) -> Void)
        async -> [(data: Data, fileName: String, mimeType: String)] {
        var files: [(data: Data, fileName: String, mimeType: String)] = []
        var failures = 0
        var totalBytes = 0
        var sawOversize = false
        var sawBudgetExceeded = false
        var sawReadFailure = false
        for item in items {
            let type = item.supportedContentTypes.first
            let mime = type?.preferredMIMEType ?? "image/jpeg"
            let ext = type?.preferredFilenameExtension ?? "jpg"
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else {
                    failures += 1
                    sawReadFailure = true
                    continue
                }
                if data.isEmpty || data.count > ChatStore.maxAttachmentBytes {
                    failures += 1
                    sawOversize = true
                    continue
                }
                if totalBytes + data.count > ChatStore.maxMessageAttachmentBytes {
                    // 已经到 50MB 累计上限：这一张收下会超限，剩余的直接停读
                    failures += 1
                    sawBudgetExceeded = true
                    break
                }
                totalBytes += data.count
                let name = "photo-" + String(ChatStore.newRequestID().prefix(8)) + "." + ext
                files.append((data: data, fileName: name, mimeType: mime))
            } catch {
                failures += 1
                sawReadFailure = true
            }
        }
        // 原因提示按「最具体的一条」给：尺寸 > 总量 > 读取失败
        if sawOversize {
            onError("单个附件须为 1 字节至 20 MB")
        } else if sawBudgetExceeded {
            onError("每条消息的附件总大小不能超过 50 MB")
        } else if files.isEmpty && failures > 0 {
            onError(readFailure)
        } else if failures > 0 {
            // 部分读取失败但还有能用的：给一条不拦流程的提示
            onError("部分照片未能读取，已跳过")
        }
        return files
    }

    /// 任意文件读取：附件最大 20MB。FileProvider 云端占位文件可能上报 size 0 绕过预检，
    /// 所以先查一次上报大小，再按同上限分块限读（超过立即中断），双重兜底不把超大文件读进内存
    static func importFile(_ url: URL,
                           onError: (String) -> Void)
        async -> [(data: Data, fileName: String, mimeType: String)] {
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped {
                url.stopAccessingSecurityScopedResource()
            }
        }
        let reportedSize = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        if reportedSize > ChatStore.maxAttachmentBytes {
            onError("单个附件须为 1 字节至 20 MB")
            return []
        }
        do {
            let data = try await FileReading.readInBackground(url, maxBytes: ChatStore.maxAttachmentBytes)
            let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType
                ?? "application/octet-stream"
            return [(data: data, fileName: url.lastPathComponent, mimeType: mime)]
        } catch is FileReadingError {
            onError("单个附件须为 1 字节至 20 MB")
            return []
        } catch {
            onError(readFailure)
            return []
        }
    }
}
