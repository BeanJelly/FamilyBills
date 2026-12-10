import SwiftUI
import UIKit

// 任务 A4 · 需要 Cookie 的图片（docs/02-DESIGN-SYSTEM.md §6.10）
// 票据缩略图 / 聊天图片：走 APIClient.data（带会话 Cookie），内存缓存 NSCache。

/// 文件内私有的内存图片缓存（MainActor 上访问）。
/// 缩略图和原图都缓存在这里：一张 1200 万像素的原图解码后约 48MB，不设上限的话连看几张就把内存顶满，
/// 所以按「解码后的字节数」计费，总量限制在 120MB，超了由 NSCache 淘汰
@MainActor
private final class ImageCache {
    static let shared = ImageCache()
    private let cache = NSCache<NSString, UIImage>()
    private init() {
        cache.totalCostLimit = 120 * 1024 * 1024
    }

    func object(forKey key: String) -> UIImage? {
        cache.object(forKey: key as NSString)
    }

    func setImage(_ image: UIImage, forKey key: String) {
        let pixels = image.size.width * image.size.height * image.scale * image.scale
        cache.setObject(image, forKey: key as NSString, cost: Int(pixels) * 4)
    }
}

@MainActor struct AuthenticatedImage: View {
    @Environment(AppModel.self) private var app
    @State private var image: UIImage?
    @State private var failed = false
    private let path: String
    private let query: APIClient.Query
    private let chatUser: Int?
    private let contentMode: ContentMode
    private let key: String

    init(path: String, query: APIClient.Query = [:], chatUser: Int? = nil,
         contentMode: ContentMode = .fill) {
        self.path = path
        self.query = query
        self.chatUser = chatUser
        self.contentMode = contentMode
        // queryString 是 static：init 里所有存储属性赋值完成前不能调实例方法
        self.key = path + "|" + Self.queryString(query) + "|" + String(chatUser ?? 0)
    }

    /// 票据附件缩略图：GET attachments/{id}/content[?thumb=true]
    init(attachmentID: Int, thumb: Bool = true, contentMode: ContentMode = .fill) {
        self.init(
            path: "attachments/\(attachmentID)/content",
            query: ["thumb": thumb ? "true" : ""],
            chatUser: nil,
            contentMode: contentMode
        )
    }

    /// 聊天图片：GET chat/attachments/{id}/content?user=[&thumb=true]
    init(chatAttachmentID: String, user: Int, thumb: Bool = true,
         contentMode: ContentMode = .fill) {
        self.init(
            path: "chat/attachments/\(chatAttachmentID)/content",
            query: ["user": String(user), "thumb": thumb ? "true" : ""],
            chatUser: user,
            contentMode: contentMode
        )
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else if failed {
                ZStack {
                    Theme.subtleBackground
                    Image(systemName: "photo")
                        .foregroundColor(Theme.textFaint)
                }
            } else {
                ZStack {
                    Theme.subtleBackground
                    ProgressView()
                }
            }
        }
        .clipped()
        .task(id: key) { await load() }
    }

    private func load() async {
        if let cached = ImageCache.shared.object(forKey: key) {
            image = cached
            failed = false
            return
        }
        image = nil
        failed = false
        do {
            let data = try await app.api.data(path, query: query, chatUser: chatUser)
            // 位图解码在首次绘制时才发生，大图会卡主线程：先在后台解码好
            guard let decoded = await ImageCompression.decodeInBackground(data) else {
                failed = true
                return
            }
            ImageCache.shared.setImage(decoded, forKey: key)
            image = decoded
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            failed = true
        }
    }

    /// 缓存键用的稳定查询串（键排序，nil / 空值归一为空串）
    private static func queryString(_ query: APIClient.Query) -> String {
        query.keys.sorted().map { key in
            let value = query[key] ?? nil
            return key + "=" + (value ?? "")
        }
        .joined(separator: "&")
    }
}
