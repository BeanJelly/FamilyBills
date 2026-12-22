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
/// 只发一次请求，后来者等待共享结果。代数守卫保证 removeAll()（登出 / 换身份）之后：
/// 旧任务的迟到结果不写缓存、也不误删新加载登记的 inflight 条目（否则会重复下载 + 跨身份串图）。
@MainActor
private final class ImageCache {
    static let shared = ImageCache()
    private let cache = NSCache<NSString, UIImage>()
    /// 进行中的加载任务，按缓存键去重；完成后由发起者在代数未变时移除
    private var inflight: [String: Task<AuthenticatedImageResult, Never>] = [:]
    /// 各在途任务登记时的代数（与 inflight 平行维护）
    private var inflightGeneration: [String: Int] = [:]
    /// 每次 removeAll() 递增
    private var generation = 0
    private init() {
        cache.totalCostLimit = 120 * 1024 * 1024
    }

    func object(forKey key: String) -> UIImage? {
        cache.object(forKey: key as NSString)
    }

    func setImage(_ image: UIImage, forKey key: String) {
        // 成本按解码后的真实字节数算：bytesPerRow × height（含行对齐，比 像素数×4 更贴近真实占用）；
        // 先做溢出防护再相乘，异常尺寸宁可不计费也不能崩
        guard let cgImage = image.cgImage else {
            cache.setObject(image, forKey: key as NSString)
            return
        }
        let bytesPerRow = cgImage.bytesPerRow
        let height = cgImage.height
        if bytesPerRow > 0, height > 0, bytesPerRow <= Int.max / height {
            cache.setObject(image, forKey: key as NSString, cost: bytesPerRow * height)
        } else {
            cache.setObject(image, forKey: key as NSString)
        }
    }

    /// 清空缓存与在途任务（登出 / 换服务器 / 切身份时调用，避免跨身份串图）
    func removeAll() {
        generation += 1
        cache.removeAllObjects()
        for task in inflight.values {
            task.cancel()
        }
        inflight.removeAll()
        inflightGeneration.removeAll()
    }

    /// 缓存命中直接返回；否则并入相同 key 的在途任务，都没有才发起新的加载。
    /// 返回 .loaded 的结果由这里统一写缓存：代数已变（期间 removeAll）时作废，绝不入缓存
    func deduplicatedLoad(forKey key: String,
                          loader: @escaping @MainActor () async -> AuthenticatedImageResult) async -> AuthenticatedImageResult {
        if let cached = object(forKey: key) {
            return .loaded(cached)
        }
        if let running = inflight[key] {
            // 并入在途任务前先记下代数：等待期间 removeAll()（登出 / 换身份）的话，
            // 迟到的结果不作数——不然发起者已作废、等待者却把旧账号的图带出去用（跨身份串图）
            let myGeneration = generation
            let result = await running.value
            guard generation == myGeneration else { return .cancelled }
            return result
        }
        let myGeneration = generation
        let task = Task { await loader() }
        inflight[key] = task
        inflightGeneration[key] = myGeneration
        let result = await task.value
        guard generation == myGeneration else {
            // 期间发生过 removeAll：本次结果作废（视图多半也已销毁，返回取消保持占位）
            return .cancelled
        }
        if case .loaded(let loaded) = result {
            setImage(loaded, forKey: key)
        }
        // 只清掉自己登记的条目：别误删 removeAll 之后新加载的登记
        if inflightGeneration[key] == myGeneration {
            inflight.removeValue(forKey: key)
            inflightGeneration.removeValue(forKey: key)
        }
        return result
    }
}

@MainActor struct AuthenticatedImage: View {
    @Environment(AppModel.self) private var app
    /// init 里从缓存同步播种：命中时第一帧就是图（声明处不写初值，见仓库 @State 约定）
    @State private var image: UIImage?
    @State private var failed = false
    /// 加载失败后的重试计数：.task(id:) 挂上它，轻点失败占位图就重新加载
    @State private var retryNonce = 0
    private let path: String
    private let query: APIClient.Query
    private let chatUser: Int?
    private let contentMode: ContentMode
    private let key: String

    /// cacheKey：调用方已经知道稳定的缓存键时直接传入，
    /// 省掉便利 init 场景下每次重建视图都要对 query 字典排序拼键的开销。
    /// user 段统一 `|user=<id>` 格式（未指定为 0），各 init 的键形状保持一致
    init(path: String, query: APIClient.Query = [:], chatUser: Int? = nil,
         contentMode: ContentMode = .fill, cacheKey: String? = nil) {
        let resolvedKey = cacheKey ?? path + "|" + Self.queryString(query) + "|user=" + String(chatUser ?? 0)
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
            cacheKey: path + "|thumb=" + thumbText + "|user=0"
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
                    .accessibilityLabel("图片")
            } else if failed {
                // 加载失败占位图可轻点重试：retryNonce 变化重启 .task，不再只能退出重进
                Button {
                    retryNonce += 1
                } label: {
                    ZStack {
                        Theme.subtleBackground
                        Image(systemName: "arrow.clockwise")
                            .foregroundColor(Theme.textFaint)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("加载失败，轻点重试")
            } else {
                ZStack {
                    Theme.subtleBackground
                    ProgressView()
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("图片加载中")
            }
        }
        .clipped()
        .task(id: key + "#" + String(retryNonce)) { await load() }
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
        // 等待期间视图已消失（被取消）：不再碰视图状态
        guard !Task.isCancelled else { return }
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

    /// 网络取回 + 后台解码；只返回结果，不碰视图状态，也不直接写缓存——
    /// 写缓存统一由 ImageCache.deduplicatedLoad 在代数校验通过后执行，
    /// 避免登出 / 换身份后旧任务的迟到结果把别的账号的图片写进缓存
    private func fetchResult() async -> AuthenticatedImageResult {
        do {
            let data = try await app.api.data(path, query: query, chatUser: chatUser)
            // 位图解码在首次绘制时才发生，大图会卡主线程：先在后台解码好
            guard let decoded = await ImageCompression.decodeInBackground(data) else {
                return .failed
            }
            guard !Task.isCancelled else { return .cancelled }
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
