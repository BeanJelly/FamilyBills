import Foundation

// ChatStore 附件上传队列与 SSE / 轮询传输层扩展（从 ChatStore.swift 拆分，逻辑保持完全一致）

/// ChatStore 的弱引用盒：SSE 读取循环只在处理事件 / 收尾的瞬间临时取用 store，
/// 不再全程强持有（长连接最长 5 分钟，不能拖住 store 的释放时机）。
/// @MainActor 类天然隐式 Sendable（成员都被主线程隔离保护），非隔离的静态读取循环
/// 经 `await weakStore.base` 临时取用，不用 @unchecked Sendable
@MainActor
final class WeakChatStoreReference {
    fileprivate weak var base: ChatStore?

    init(_ base: ChatStore?) {
        self.base = base
    }
}

extension ChatStore {
    /// 单附件上限（20MB）：附件入口（ChatAttachmentImport）按它限读，防止超大文件撑爆内存
    static let maxAttachmentBytes = 20 * 1024 * 1024
    /// 单条消息附件总大小上限（50MB）：附件预读（loadPhotos）按它提前止损
    static let maxMessageAttachmentBytes = 50 * 1024 * 1024
    private static let maxAttachments = 5

    // MARK: - 附件

    /// 添加待发送附件并串行上传（Web 端 addAttachments）；
    /// 限制：每条 ≤ 5 个、单个 1 字节–20MB、合计 ≤ 50MB（超限提示文案照 chat.ts）。
    /// 校验后只入队：并发调用共用同一个 FIFO 上传泵，两轮循环不再交错并发
    func addAttachments(files: [(data: Data, fileName: String, mimeType: String)]) async {
        guard userId != nil, attachmentsEnabled, state?.available == true else { return }
        var accepted: [String] = []
        var total = attachmentDrafts.reduce(0) { $0 + $1.size }
        for file in files {
            if attachmentDrafts.count >= Self.maxAttachments {
                setLocalError("每条消息最多 5 个附件")
                break
            }
            if file.data.isEmpty || file.data.count > Self.maxAttachmentBytes {
                setLocalError("单个附件须为 1 字节至 20 MB")
                continue
            }
            if total + file.data.count > Self.maxMessageAttachmentBytes {
                setLocalError("每条消息的附件总大小不能超过 50 MB")
                continue
            }
            let item = AttachmentDraft(uploadID: Self.newRequestID(), fileName: file.fileName,
                                       size: file.data.count, mimeType: file.mimeType,
                                       fileData: file.data, progress: 0, status: .uploading,
                                       attachment: nil, error: nil)
            attachmentDrafts.append(item)
            accepted.append(item.uploadID)
            total += file.data.count
        }
        // 串行上传：限制内存 / 带宽占用，避开服务端并发限制
        let rev = generation
        for uploadID in accepted {
            if rev != generation { break }
            if attachmentDrafts.contains(where: { $0.uploadID == uploadID }) {
                enqueueUpload(uploadID)
            }
        }
    }

    /// 重试某个失败 / 在途附件的上传（Web 端面板的 chat.uploadAttachment(file)）；同样走串行泵排队
    func retryUpload(id: String) async {
        guard let index = attachmentDrafts.firstIndex(where: { $0.uploadID == id }) else { return }
        guard attachmentDrafts[index].fileData != nil else {
            setLocalError("本地附件数据已释放，请重新选择附件")
            return
        }
        enqueueUpload(id)
    }

    /// 移除待发送附件：中止在途上传、移出草稿与上传队列，并清掉它的草稿缩略图缓存
    func removeAttachment(id: String) {
        uploadTasks[id]?.cancel()
        uploadTasks[id] = nil
        uploadQueue.removeAll { $0 == id }
        attachmentDrafts.removeAll { $0.uploadID == id }
        ChatImageThumbnail.evictDraftThumbnail(uploadID: id)
    }

    /// 把附件排进单一 FIFO 上传队列并确保泵在跑
    private func enqueueUpload(_ uploadID: String) {
        uploadQueue.append(uploadID)
        guard uploadPumpTask == nil else { return }
        uploadPumpToken += 1
        let token = uploadPumpToken
        uploadPumpTask = Task { [weak self] in
            await self?.drainUploadQueue(token: token)
        }
    }

    /// 串行上传泵：逐个取出队首附件上传，传完再取下一个
    private func drainUploadQueue(token: Int) async {
        defer {
            if uploadPumpToken == token {
                uploadPumpTask = nil
            }
        }
        while uploadPumpToken == token, !Task.isCancelled {
            guard let uploadID = uploadQueue.first else { return }
            uploadQueue.removeFirst()
            if attachmentDrafts.contains(where: { $0.uploadID == uploadID }) {
                startUpload(uploadID)
                if let task = uploadTasks[uploadID] {
                    await task.value
                }
            }
        }
    }

    private func startUpload(_ uploadID: String) {
        guard uploadTasks[uploadID] == nil else { return }
        let task = Task { [weak self] in
            await self?.performUpload(uploadID)
            self?.uploadTasks[uploadID] = nil
        }
        uploadTasks[uploadID] = task
    }

    private func performUpload(_ uploadID: String) async {
        guard let userId else { return }
        guard let index = attachmentDrafts.firstIndex(where: { $0.uploadID == uploadID }) else { return }
        guard attachmentDrafts[index].status != .ready else { return }
        guard let fileData = attachmentDrafts[index].fileData else {
            updateDraft(uploadID) { draft in
                draft.status = .failed
                draft.error = "本地附件数据已释放，请重新选择"
            }
            return
        }
        let rev = generation
        let fileName = attachmentDrafts[index].fileName
        let mimeType = attachmentDrafts[index].mimeType
        updateDraft(uploadID) { draft in
            draft.status = .uploading
            draft.error = ""
            draft.progress = 0
        }
        do {
            // 进度节流：步进 <3% 的回调不写 store（大文件上传一次回调风暴可打满主线程）
            var lastPublished = 0.0
            let file = try await chat.uploadAttachment(
                user: userId, uploadID: uploadID, fileData: fileData, fileName: fileName,
                mimeType: mimeType) { [weak self] progress in
                guard let self, rev == self.generation else { return }
                // 草稿已被移除 / 已不在上传中：迟到的进度回调不再写 store
                guard let index = self.attachmentDrafts.firstIndex(where: { $0.uploadID == uploadID }),
                      self.attachmentDrafts[index].status == .uploading else { return }
                // 上传中钳在 0.99：100% 只在服务端确认后出现（Web 端 min(99, …)）
                let clamped = min(progress, 0.99)
                guard clamped - lastPublished >= 0.03 else { return }
                lastPublished = clamped
                self.updateDraft(uploadID) { draft in
                    draft.progress = clamped
                }
            }
            guard rev == generation else { return }
            updateDraft(uploadID) { draft in
                draft.attachment = file
                draft.fileData = nil
                draft.progress = 1
                draft.status = .ready
            }
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            guard rev == generation else { return }
            updateDraft(uploadID) { draft in
                draft.status = .failed
                draft.error = APIError.message(error)
            }
            if (error as? APIError)?.code == "CHAT_IDENTITY_CHANGED" {
                Task { [weak self] in
                    try? await self?.session.refresh()
                }
            }
        }
    }

    private func updateDraft(_ uploadID: String, _ mutate: (inout AttachmentDraft) -> Void) {
        guard let index = attachmentDrafts.firstIndex(where: { $0.uploadID == uploadID }) else { return }
        mutate(&attachmentDrafts[index])
    }

    // MARK: - SSE 事件流与轮询

    /// 断开 SSE 并取消重连计时（Web 端 disconnect）。代数 +1：在途流收尾据此失效
    func disconnectStream() {
        streamToken += 1
        streamTask?.cancel()
        streamTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        streamOpenedAt = nil
    }

    /// 连接 SSE（Web 端 connect）
    func startStream() {
        disconnectStream()
        guard userId != nil, active else { return }
        let rev = generation
        streamToken += 1
        let token = streamToken
        let clientID = clientId
        setConnection(.connecting)
        streamTask = Task { [weak self] in
            // 不用 guard let self：那会把强引用一直留到流循环结束。建连只用一次，读完即放，
            // 之后整个读取循环都走弱引用盒
            guard let prepared = self?.chat.prepareEventStream(clientID: clientID) else { return }
            await Self.runEventStream(session: prepared.0, request: prepared.1,
                                      rev: rev, token: token, weakStore: WeakChatStoreReference(self))
        }
    }

    /// 读取一整段 SSE 流；按原始 UTF-8 字节保留空行作为帧边界（服务端每 5 分钟主动断流属正常）。
    /// Session 与 URLRequest 均 Sendable，在非隔离静态方法内直接建连并逐字节喂解析器，
    /// 既不跨隔离域传递 URLSession.AsyncBytes，也不再逐字节占用主线程。
    /// store 走弱引用盒：长连接（服务端 5 分钟一断）期间不再全程强持有 ChatStore
    private nonisolated static func runEventStream(session: URLSession, request: URLRequest,
                                                   rev: Int, token: Int,
                                                   weakStore: WeakChatStoreReference) async {
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else {
                await endStream(rev: rev, token: token, weakStore: weakStore)
                return
            }
            guard (200..<300).contains(http.statusCode) else {
                let collected = await APIClient.drainErrorBytes(bytes, limit: 65_536)
                if Task.isCancelled { return }
                await reportFailure(statusCode: http.statusCode, data: collected,
                                    rev: rev, token: token, weakStore: weakStore)
                await endStream(rev: rev, token: token, weakStore: weakStore)
                return
            }
            let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            guard contentType.contains("text/event-stream") else {
                await endStream(rev: rev, token: token, weakStore: weakStore)
                return
            }
            var parser = ChatSSEParser()
            var iterator = bytes.makeAsyncIterator()
            while true {
                if Task.isCancelled { return }
                guard let byte = try await iterator.next() else { break }
                guard let eventName = parser.feed(byte) else { continue }
                guard let store = await weakStore.base else { return }
                let alive = await Self.handleStreamEvent(eventName, rev: rev, token: token, store: store)
                if !alive { return }
            }
            await endStream(rev: rev, token: token, weakStore: weakStore)
        } catch is CancellationError {
            return
        } catch {
            if Task.isCancelled { return }
            await endStream(rev: rev, token: token, weakStore: weakStore)
        }
    }

    /// 流收尾辅助：store 还活着才调它的 handleStreamEnd（弱引用已释放即无事可做）
    private nonisolated static func endStream(rev: Int, token: Int,
                                              weakStore: WeakChatStoreReference) async {
        guard let store = await weakStore.base else { return }
        await store.handleStreamEnd(rev: rev, token: token)
    }

    /// 非 2xx SSE 错误交给 APIClient 处理（保留 401 登出联动）；
    /// 代数 / token / 取消三重守卫：旧账号残留的 SSE 401 不得把新账号登出
    private nonisolated static func reportFailure(statusCode: Int, data: Data,
                                                  rev: Int, token: Int,
                                                  weakStore: WeakChatStoreReference) async {
        guard let store = await weakStore.base else { return }
        await store.reportEventStreamFailure(statusCode: statusCode, data: data, rev: rev, token: token)
    }

    /// 把非 2xx SSE 错误交给 APIClient 处理（保留 401 登出联动）。
    /// 401 可能来自换号前残留的旧流：代数 / token 不匹配或任务已被取消时直接丢弃
    fileprivate func reportEventStreamFailure(statusCode: Int, data: Data, rev: Int, token: Int) {
        guard rev == generation, streamToken == token, !Task.isCancelled else { return }
        _ = chat.eventStreamFailure(statusCode: statusCode, data: data)
    }

    /// 主线程处理单个 SSE 事件；返回 false 表示流已失效（代数 / token 变化），调用方立即收尾
    @MainActor
    private static func handleStreamEvent(_ event: String, rev: Int, token: Int,
                                          store: ChatStore) async -> Bool {
        guard rev == store.generation, store.streamToken == token else { return false }
        switch event {
        case "chat.ready":
            // 记下流的起点：重连退避只在流稳定保持 ≥ 10 秒后才清零，
            // ready 即清零会让「连上就断」的服务端抖动打出 1 秒间隔的重连风暴
            if store.streamOpenedAt == nil {
                store.streamOpenedAt = Date()
            }
            store.setConnection(.connected)
            await store.synchronizeNow()
        case "chat.changed":
            await store.synchronizeNow()
        default:
            break
        }
        return true
    }

    /// 流结束 / 出错：置离线、同步一次，再按指数退避重连（1s · 2ⁿ 上限 30s + 0…0.5s 抖动）。
    /// token 防竞态：synchronizeNow 挂起期间若断开 / 重开（pause、resume、stop），旧收尾不得再清
    /// streamTask 或排新的重连——那会把刚建立的活流顶掉
    fileprivate func handleStreamEnd(rev: Int, token: Int) async {
        guard rev == generation, streamToken == token, active, !Task.isCancelled else { return }
        // 守卫通过即本收尾仍持有这条流：此刻无 await，streamTask 不会被并发替换
        streamTask = nil
        // 流稳定保持超过 10 秒才算一次健康连接：清零重连退避；秒连秒断的流让 attempts 继续累加
        if let openedAt = streamOpenedAt {
            if Date().timeIntervalSince(openedAt) >= 10 {
                attempts = 0
            }
            streamOpenedAt = nil
        }
        setConnection(.offline)
        await synchronizeNow()
        guard rev == generation, streamToken == token, active, !Task.isCancelled else { return }
        let exponent = min(attempts, 5)
        attempts += 1
        let delay = min(30.0, pow(2.0, Double(exponent))) + Double.random(in: 0..<0.5)
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.startStream()
        }
    }

    /// 轮询兜底：已连接且面板未开 300 秒，否则 30 秒；每次状态切换取消旧睡眠重排，避免 300s 死睡
    func schedulePoll() {
        pollTask?.cancel()
        pollTask = nil
        guard userId != nil, active else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                let delay: Int
                if let self, self.connection == .connected, !self.open {
                    delay = 300
                } else {
                    delay = 30
                }
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                guard let self, self.active else { continue }
                await self.synchronizeNow()
            }
        }
    }
}
