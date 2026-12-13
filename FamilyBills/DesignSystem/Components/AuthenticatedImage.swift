import SwiftUI
import UIKit

// 任务 A4 · 需要 Cookie 的图片（docs/02-DESIGN-SYSTEM.md §6.10）
// 票据缩略图 / 聊天图片：走 APIClient.data（带会话 Cookie），内存缓存 NSCache。
// 缓存命中的图片在 init 里同步播种进 @State：第一帧直接出图，不再闪一下 ProgressView。

/// 一次图片加载的结果；cancelled 单独表示请求被取消（不算失败，视图保持现状）
enum AuthenticatedImageResult: Sendable {
    case loaded(UIImage)
    case failed
    case cancelled
}

/// 文件内私有的内存图片缓存（MainActor 上访问）。
/// 缩略图和原图都缓存在这里：一张 1200 万像素的原图解码后约 48MB，不设上限的话连看几张就把内存顶满，
/// 所以按「解码后的字节数」计费，总量限制在 120MB，超了由 NSCache 淘汰。
/// inflight 负责相同 key 的在途加载去重：列表里同时出现的多张同图（或同一附件的多个缩略格子）
/// 只发一次请求，后来者等待共享结果。
@MainActor
private final class ImageCache {
    static let shared = ImageCache()
    private let cache = NSCache<NSString, UIImage>()
    /// 进行中的加载任务，按缓存键去重；完成后由发起者移除
    private var inflight: [String: Task<AuthenticatedImageResult, Never>] = [:]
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

    /// 清空缓存与在途任务（登出 / 换服务器 / 切身份时调用，避免跨身份串图）
    func removeAll() {
        cache.removeAllObjects()
        for task in inflight.values {
            task.cancel()
        }
        inflight.removeAll()
    }

    /// 缓存命中直接返回；否则并入相同 key 的在途任务，都没有才发起新的加载
    func deduplicatedLoad(forKey key: String,
                          loader: @escaping @MainActor () async -> AuthenticatedImageResult) async -> AuthenticatedImageResult {
        if let cached = object(forKey: key) {
            return .loaded(cached)
        }
        if let running = inflight[key] {
            return await running.value
        }
        let task = Task { await loader() }
        inflight[key] = task
        let result = await task.value
        inflight.removeValue(forKey: key)
        return result
    }
}

@MainActor struct AuthenticatedImage: View {
    @Environment(AppModel.self) private var app
    /// init 里从缓存同步播种：命中时第一帧就是图（声明处不写初值，见仓库 @State 约定）
    @State private var image: UIImage?
    @State private var failed = false
    private let path: String
    private let query: APIClient.Query
    private let chatUser: Int?
    private let contentMode: ContentMode
    private let key: String

    /// cacheKey：调用方已经知道稳定的缓存键时直接传入，
    /// 省掉便利 init 场景下每次重建视图都要对 query 字典排序拼键的开销
    init(path: String, query: APIClient.Query = [:], chatUser: Int? = nil,
         contentMode: ContentMode = .fill, cacheKey: String? = nil) {
        let resolvedKey = cacheKey ?? path + "|" + Self.queryString(query) + "|" + String(chatUser ?? 0)
        self.path = path
        self.query = query
        self.chatUser = chatUser
        self.contentMode = contentMode
        self.key = resolvedKey
        _image = State(initialValue: ImageCache.shared.object(forKey: resolvedKey))
    }

    /// 票据附件缩略图：GET attachments/{id}/content[?thumb=true]
    /// 键格式与 queryString（键排序拼接）保持一致；查询是固定形状，直接拼好传入
    init(attachmentID: Int, thumb: Bool = true, contentMode: ContentMode = .fill) {
        let thumbText = thumb ? "true" : ""
        let path = "attachments/\(attachmentID)/content"
        self.init(
            path: path,
            query: ["thumb": thumbText],
            chatUser: nil,
            contentMode: contentMode,
            cacheKey: path + "|thumb=" + thumbText + "|0"
        )
    }

    /// 聊天图片：GET chat/attachments/{id}/content?user=[&thumb=true]
    /// user 不放进 query 字典：APIClient 会按 chatUser 自动补 user 查询参数，
    /// 再传一次会出现重复的 user=；缓存键里仍显式带上 user，跨身份不串图
    init(chatAttachmentID: String, user: Int, thumb: Bool = true,
         contentMode: ContentMode = .fill) {
        let thumbText = thumb ? "true" : ""
        let path = "chat/attachments/\(chatAttachmentID)/content"
        self.init(
            path: path,
            query: ["thumb": thumbText],
            chatUser: user,
            contentMode: contentMode,
            cacheKey: path + "|thumb=" + thumbText + "|user=" + String(user)
        )
    }

    /// 清空共享内存缓存：登出、更换服务器地址或切换登录身份后，
    /// 同一路径可能指向不同账号的资源，缓存必须整体作废
    static func clearCache() {
        ImageCache.shared.removeAll()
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
        // 缓存命中：init 已同步播种过一次，这里兜底（同一视图重复 task、播种后恰好写入缓存等）
        if let cached = ImageCache.shared.object(forKey: key) {
            image = cached
            failed = false
            return
        }
        image = nil
        failed = false
        let result = await ImageCache.shared.deduplicatedLoad(forKey: key, loader: {
            await fetchResult()
        })
        switch result {
        case .loaded(let loaded):
            image = loaded
            failed = false
        case .failed:
            failed = true
        case .cancelled:
            // 任务被取消（视图消失等原因）：保持占位，不算失败
            break
        }
    }

    /// 网络取回 + 后台解码 + 写缓存；只返回结果，不碰视图状态（同一请求可被多个视图共享）
    private func fetchResult() async -> AuthenticatedImageResult {
        do {
            let data = try await app.api.data(path, query: query, chatUser: chatUser)
            // 位图解码在首次绘制时才发生，大图会卡主线程：先在后台解码好
            guard let decoded = await ImageCompression.decodeInBackground(data) else {
                return .failed
            }
            guard !Task.isCancelled else { return .cancelled }
            ImageCache.shared.setImage(decoded, forKey: key)
            return .loaded(decoded)
        } catch {
            if (error as? APIError)?.isCancelled == true { return .cancelled }
            return .failed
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
