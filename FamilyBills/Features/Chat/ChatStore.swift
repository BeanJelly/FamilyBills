import SwiftUI

// 任务 B9 · 家庭聊天状态机（逐行移植 Web 端 stores/chat.ts + lib/chatState.ts）：
// SSE 实时（chat.ready / chat.changed / chat.heartbeat）+ 轮询兜底 + 指数退避重连、
// 300 条消息窗口（mergeChatWindow）、「亲眼看到」口径的已读回执（visibleReadCursor + 400ms 防抖）、
// 待确认消息（≤ 30 条，可重试 / 重新编辑）与串行附件上传（每条 ≤ 5 个、单个 20MB、合计 50MB）。
// `active` 对应 Web 端 document.visibilityState === 'visible' && document.hasFocus()：前后台由 AppModel 调 resume() / pause()。

/// 聊天连接状态（悬浮按钮角标 / 面板状态行共用）
enum ChatConnection: Hashable, Sendable {
    case connecting
    case connected
    case offline
}

/// 附件草稿的上传状态
enum DraftStatus: Hashable, Sendable {
    case uploading
    case ready
    case failed
}

/// 输入区待发送的附件（fileData 保存在内存；上传任务句柄在 ChatStore.uploadTasks）
struct AttachmentDraft: Identifiable, Hashable, Sendable {
    var id: String { uploadID }
    /// UUID，同时作为上传接口的 uploadId
    let uploadID: String
    let fileName: String
    let size: Int
    let mimeType: String
    /// 上传变为 .ready 后立即置 nil，释放最多 50 MB 的本地附件内存
    var fileData: Data?
    /// 0…1（上传中被钳到 ≤ 0.99，成功后置 1）
    var progress: Double
    var status: DraftStatus
    var attachment: ChatAttachment?
    var error: String?
}

/// 消息窗口工具（移植 lib/chatState.ts）
enum ChatWindowState {
    static let maxChatMessages = 300
    static let maxPendingMessages = 30

    /// 翻页方向：older 向更早翻（窗口裁掉新的一头），newer 向更新拉（裁掉旧的一头）
    enum Direction: Hashable, Sendable { case older, newer }

    struct MergedWindow: Sendable {
        let items: [ChatMessage]
        let trimmedBefore: Bool
        let trimmedAfter: Bool
    }

    /// 按 seq 去重排序，超出上限按方向裁头（Web 端 mergeChatWindow）
    static func mergeChatWindow(_ current: [ChatMessage], _ incoming: [ChatMessage],
                                direction: Direction) -> MergedWindow {
        var all: [String: ChatMessage] = [:]
        for message in current {
            all[message.seq] = message
        }
        for message in incoming {
            all[message.seq] = message
        }
        let sorted = all.values.sorted { ChatSeq.compare($0.seq, $1.seq) < 0 }
        let overflow = max(0, sorted.count - maxChatMessages)
        let items = direction == .older
            ? Array(sorted.prefix(maxChatMessages))
            : Array(sorted.suffix(maxChatMessages))
        return MergedWindow(
            items: items,
            trimmedBefore: direction == .newer && overflow > 0,
            trimmedAfter: direction == .older && overflow > 0
        )
    }

    /// 已读游标：只确认「亲眼看到」的消息；窗口曾淘汰更早的未读时绝不跨缺口确认（Web 端 visibleReadCursor）
    static func visibleReadCursor(_ messages: [ChatMessage], userId: Int?, previous: String,
                                  through: String, firstUnread: String?, seen: Set<String>) -> String {
        if let firstUnread, let first = messages.first, ChatSeq.compare(firstUnread, first.seq) < 0 {
            return previous
        }
        var cursor = previous
        for message in messages {
            if ChatSeq.compare(message.seq, cursor) <= 0 { continue }
            if ChatSeq.compare(message.seq, through) > 0 { break }
            if message.senderId != userId && !seen.contains(message.seq) { break }
            cursor = message.seq
        }
        return cursor
    }
}

// 十进制序号加一：Web 端 BigInt(lastSeq) + 1（loadInitial 取「最新 50 条」的开区间上界）
extension ChatSeq {
    fileprivate static func inc(_ value: String) -> String {
        guard value.allSatisfy({ $0.isNumber }) else { return value }
        var digits = Array(value)
        var index = digits.count - 1
        while index >= 0 {
            if digits[index] == "9" {
                digits[index] = "0"
                index -= 1
                continue
            }
            if let ascii = digits[index].asciiValue, let scalar = Unicode.Scalar(UInt32(ascii) + 1) {
                digits[index] = Character(scalar)
            }
            return String(digits)
        }
        return "1" + String(digits)
    }
}

@MainActor
@Observable
final class ChatStore {
    // —— 观察状态（对应 Web 端 store 的 ref）——
    private(set) var state: ChatState?
    private(set) var messages: [ChatMessage] = []
    private(set) var pending: [PendingMessage] = []
    var draft = ""
    private(set) var attachmentDrafts: [AttachmentDraft] = []
    private(set) var attachmentsEnabled = false
    @ObservationIgnored var open = false
    private(set) var isLoading = false
    private(set) var isLoadingOlder = false
    private(set) var isLoadingNewer = false
    private(set) var hasOlder = false
    private(set) var hasNewer = false
    private(set) var initialized = false
    /// 面板内联错误条；同步路径走 setSyncError，本地操作/校验/附件读取统一走 setLocalError
    private(set) var error = ""
    /// 当前 error 是否来自同步 / 翻页路径：只有这类错误才允许被成功的轮询清掉，
    /// 附件选择失败、本地校验提示等用户刚触发的错误不能被后台轮询悄悄抹掉
    @ObservationIgnored private var errorIsSync = false
    private(set) var connection: ChatConnection = .connecting

    /// 同步 / 翻页路径统一写错误：记录来源，轮询成功时据此判断能否清除
    private func setSyncError(_ message: String) {
        error = message
        errorIsSync = true
    }

    /// 本地校验 / 发送 / 附件操作统一写错误：显式标记非同步错误，避免被轮询成功静默抹掉
    func setLocalError(_ message: String) {
        error = message
        errorIsSync = false
    }

    private func clearError() {
        error = ""
        errorIsSync = false
    }

    private func setConnection(_ next: ChatConnection) {
        guard connection != next else { return }
        connection = next
        if userId != nil {
            schedulePoll()
        }
    }
    /// 拉取游标：只被状态机内部读写，不驱动 UI
    @ObservationIgnored private(set) var through = ChatSeq.zero
    private(set) var firstUnread: String?
    private(set) var viewRevision = 0
    /// 由 ChatSheet 在滚动时写入（追底 / 停在历史位置）：只在闭包里读，不驱动 UI
    @ObservationIgnored var followingLatest = true
    private(set) var userId: Int?
    /// 未读数（悬浮聊天按钮角标）
    private(set) var unread = 0
    /// merge 时预计算的渲染输入：列表滚动 / 逐行渲染不再解析日期与拼接时刻
    private(set) var messageRows: [ChatMessageRowItem] = []

    var maxDraftLength: Int { 2000 }

    /// 文字非空（trim 后）或已有附件、文字不超长、附件全部就绪（Web 端 canSend）
    var canSend: Bool {
        guard state?.available == true else { return false }
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty && attachmentDrafts.isEmpty { return false }
        if draft.count > maxDraftLength { return false }
        return attachmentDrafts.allSatisfy { $0.status == .ready }
    }

    // —— 内部状态（不驱动 UI）——
    @ObservationIgnored private let api: APIClient
    @ObservationIgnored private let chat: ChatService
    @ObservationIgnored private let session: SessionStore
    @ObservationIgnored private var familyId = 0
    /// 任一 stop() 后 +1：旧异步任务的响应一律作废
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var attempts = 0
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var syncAgain = false
    @ObservationIgnored private var syncToken = 0
    @ObservationIgnored private var readTask = false
    @ObservationIgnored private var readTarget = ChatSeq.zero
    @ObservationIgnored private var readTimerToken = 0
    /// SSE 设备标识（KeyValueStore 键 jz_chat_client；同 Web 端 sessionStorage）
    @ObservationIgnored private var clientId: String
    @ObservationIgnored private var streamTask: Task<Void, Never>?
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var readTimerTask: Task<Void, Never>?
    /// 面板里「亲眼看到」过的消息 seq（ChatSheet 的 onAppear 上报）
    @ObservationIgnored private var seen: Set<String> = []
    /// 最近一次上报「亲眼看到」的消息 seq（预览关闭后用它重算已读游标）
    @ObservationIgnored private var lastAcknowledged: String?
    /// 前台可见（resume / pause 维护；对应 Web 端 visible && hasFocus）
    @ObservationIgnored private var active = false
    /// 在途附件上传任务句柄（stop() 时中止）
    @ObservationIgnored private var uploadTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var configTask: Task<Void, Never>?
    @ObservationIgnored private var configToken = 0
    @ObservationIgnored private var configLoadedAt: Date?

    private static let clientIDKey = "jz_chat_client"
    private static let maxAttachmentBytes = 20 * 1024 * 1024
    private static let maxMessageAttachmentBytes = 50 * 1024 * 1024
    private static let maxAttachments = 5

    init(api: APIClient, chat: ChatService, session: SessionStore) {
        self.api = api
        self.chat = chat
        self.session = session
        if let saved: String = KeyValueStore.load(String.self, key: Self.clientIDKey),
           UUID(uuidString: saved) != nil {
            clientId = saved
        } else {
            let fresh = UUID().uuidString.lowercased()
            clientId = fresh
            KeyValueStore.save(fresh, key: Self.clientIDKey)
        }
    }

    // MARK: - 生命周期

    /// 登录 / 会话恢复后：同步状态、连 SSE、轮询（身份取自 session.current）
    func start() {
        guard let current = session.current else { return }
        let user = current.user.id
        let family = current.family.id
        if userId == user && familyId == family { return }
        stop()
        userId = user
        familyId = family
        active = true
        schedulePoll()
        Task { [weak self] in
            await self?.synchronizeNow()
        }
        startStream()
    }

    /// 登出：断流、清空
    func stop() {
        generation += 1
        syncToken += 1
        readTimerToken += 1
        configToken += 1
        for task in uploadTasks.values {
            task.cancel()
        }
        uploadTasks.removeAll()
        attachmentDrafts = []
        attachmentsEnabled = false
        configTask = nil
        configLoadedAt = nil
        disconnectStream()
        pollTask?.cancel()
        pollTask = nil
        readTimerTask?.cancel()
        readTimerTask = nil
        syncTask?.cancel()
        syncTask = nil
        syncAgain = false
        readTask = false
        readTarget = ChatSeq.zero
        attempts = 0
        seen.removeAll()
        lastAcknowledged = nil
        state = nil
        messages = []
        messageRows = []
        pending = []
        draft = ""
        open = false
        userId = nil
        familyId = 0
        initialized = false
        isLoading = false
        isLoadingOlder = false
        isLoadingNewer = false
        hasOlder = false
        hasNewer = false
        through = ChatSeq.zero
        firstUnread = nil
        viewRevision += 1
        followingLatest = true
        unread = 0
        connection = .connecting
        clearError()
        ChatImageThumbnail.clearCache()
    }

    /// 回到前台：重连、重新调度轮询并同步
    func resume() {
        active = true
        guard userId != nil else { return }
        schedulePoll()
        Task { [weak self] in
            await self?.synchronizeNow()
        }
        if streamTask == nil {
            startStream()
        }
    }

    /// 进入后台：断流并取消轮询，避免 300s 死睡无法及时响应
    func pause() {
        active = false
        disconnectStream()
        schedulePoll()
    }

    /// 打开面板：open = true + 重新调度轮询 + loadInitial（重复打开只做一次同步）
    func show() async {
        if open {
            schedulePoll()
            await synchronize()
            return
        }
        open = true
        seen.removeAll()
        schedulePoll()
        refreshAttachmentConfig()
        await loadInitial()
    }

    /// 关闭面板
    func hide() {
        open = false
        seen.removeAll()
        schedulePoll()
    }

    // MARK: - 状态同步

    /// 应用服务端状态（Web 端 applyState）：账号 / 家庭变化 → 刷新会话并抛「登录账号已变更」；
    /// 旧 stateVersion 丢弃；unread 直接驱动角标
    private func applyState(_ next: ChatState) throws {
        if next.userId != userId || next.familyId != familyId {
            Task { [weak self] in
                try? await self?.session.refresh()
            }
            throw APIError(status: 500, code: "CHAT_STATE_MISMATCH",
                           message: "登录账号已变更，正在重新同步", existing: nil)
        }
        if let current = state, ChatSeq.compare(next.stateVersion, current.stateVersion) < 0 {
            return
        }
        state = next
        unread = next.unreadCount
    }

    /// 合并消息窗口（Web 端 merge）：更新 hasOlder / hasNewer / through；
    /// 自己发的或 SYSTEM 消息按 clientMessageId 消掉对应待确认项
    private func merge(_ items: [ChatMessage], direction: ChatWindowState.Direction = .newer) {
        let next = ChatWindowState.mergeChatWindow(messages, items, direction: direction)
        messages = next.items
        // 日期分隔 / 时刻文案在合并时一次性算好（300 行列表逐行渲染零解析）
        messageRows = ChatMessageRowItem.buildRows(next.items)
        if next.trimmedBefore {
            hasOlder = true
        }
        if next.trimmedAfter {
            hasNewer = true
            if let last = messages.last, ChatSeq.compare(through, last.seq) > 0 {
                through = last.seq  // C1：through 是 String（seq），原 `through = last` 把 ChatMessage 赋给了 String，编译不过
            }
        }
        let ids = Set(items.filter { $0.senderId == userId || $0.isSystem }.map(\.clientMessageId))
        pending.removeAll { ids.contains($0.clientMessageId) }
    }

    /// 附件能力开关（60 秒缓存；失败静默，下次状态同步时重试）
    private func refreshAttachmentConfig() {
        if configTask != nil { return }
        if let loadedAt = configLoadedAt, Date().timeIntervalSince(loadedAt) < 60 { return }
        let rev = generation
        configToken += 1
        let token = configToken
        configTask = Task { [weak self] in
            guard let self else { return }
            do {
                let config = try await self.chat.attachmentConfig()
                if rev == self.generation {
                    self.attachmentsEnabled = config.enabled
                    self.configLoadedAt = Date()
                }
            } catch {
                // 能力读取失败：下次状态同步重试
            }
            if self.configToken == token {
                self.configTask = nil
            }
        }
    }

    /// 面板 / 视图入口的在途合并（Web 端 synchronize）
    func synchronize() async {
        await synchronizeNow()
    }

    /// 同步引擎：并发去重（syncAgain 合并），读状态 → 应用 → 面板打开时补拉增量（Web 端 synchronize）
    private func synchronizeNow() async {
        guard userId != nil else { return }
        if let running = syncTask {
            syncAgain = true
            await running.value
            return
        }
        syncToken += 1
        let token = syncToken
        let rev = generation
        let task = Task { [weak self] in
            // 显式丢弃 optional-chain 的 Void? 返回值，闭包类型才是 Task<Void, Never>
            _ = await self?.runSyncLoop(rev: rev, token: token)
        }
        syncTask = task
        await task.value
    }

    private func runSyncLoop(rev: Int, token: Int) async {
        defer {
            if syncToken == token {
                syncTask = nil
            }
        }
        repeat {
            syncAgain = false
            do {
                guard let userId else { return }
                let next = try await chat.state(user: userId)
                guard rev == generation else { return }
                try applyState(next)
                if open {
                    refreshAttachmentConfig()
                }
                // 只清同步类错误：用户刚触发的本地错误（附件、校验）保持可见
                if errorIsSync {
                    error = ""
                    errorIsSync = false
                }
                if open && initialized && !isLoading && !hasNewer
                    && ChatSeq.compare(next.lastSeq, through) > 0 {
                    if messages.count >= ChatWindowState.maxChatMessages && !followingLatest {
                        hasNewer = true
                    } else {
                        await loadNewerNow()
                    }
                }
            } catch {
                guard rev == generation else { return }
                if (error as? APIError)?.isCancelled == true { return }
                setSyncError(APIError.message(error))
                if (error as? APIError)?.code == "CHAT_IDENTITY_CHANGED" {
                    Task { [weak self] in
                        try? await self?.session.refresh()
                    }
                }
            }
        } while syncAgain && rev == generation
    }

    // MARK: - 首次加载与翻页

    /// 首次加载（Web 端 loadInitial）：有未读 → 从 lastReadSeq 之后向前翻；否则取最新 50 条
    func loadInitial() async {
        guard let userId, !isLoading else { return }
        let rev = generation
        let range = viewRevision
        isLoading = true
        clearError()
        isLoadingOlder = false
        isLoadingNewer = false
        seen.removeAll()
        defer {
            if rev == generation {
                isLoading = false
            }
        }
        do {
            await synchronizeNow()
            guard rev == generation, range == viewRevision, let snapshot = state else { return }
            firstUnread = snapshot.firstUnreadSeq
            let forward = snapshot.unreadCount > 0
            let page: ChatPage
            if forward {
                page = try await chat.page(user: userId, afterSeq: snapshot.lastReadSeq)
            } else {
                page = try await chat.page(user: userId, beforeSeq: ChatSeq.inc(snapshot.lastSeq))
            }
            guard rev == generation, range == viewRevision else { return }
            messages = []
            merge(page.items)
            through = page.items.last?.seq ?? snapshot.lastSeq
            hasNewer = forward && page.hasMore
            hasOlder = forward
                ? ChatSeq.compare(snapshot.lastReadSeq, ChatSeq.zero) > 0
                : page.hasMore
            initialized = true
            // 新窗口整体就绪后再递增 viewRevision：滚动锚点只随完整数据重建一次，
            // 不会在加载中途先把锚点打掉造成列表闪跳
            viewRevision += 1
            // 快照与翻页之间落库的消息：在途同步挂一个「再跑一轮」，否则立刻补一次
            if syncTask != nil {
                syncAgain = true
            } else {
                Task { [weak self] in
                    await self?.synchronizeNow()
                }
            }
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            if rev == generation {
                setSyncError(APIError.message(error))
            }
        }
    }

    /// 查看更早的消息（带 generation / viewRevision 校验）
    func loadOlder() async {
        if isLoading || isLoadingOlder || isLoadingNewer || !hasOlder || messages.isEmpty { return }
        guard let userId else { return }
        let rev = generation
        let range = viewRevision
        isLoadingOlder = true
        defer {
            if rev == generation && range == viewRevision {
                isLoadingOlder = false
            }
        }
        do {
            let page = try await chat.page(user: userId, beforeSeq: messages.first?.seq)
            guard rev == generation, range == viewRevision else { return }
            merge(page.items, direction: .older)
            hasOlder = page.hasMore
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            if rev == generation {
                setSyncError(APIError.message(error))
            }
        }
    }

    /// 继续阅读新消息（面板入口；带 generation / viewRevision 校验）
    func loadNewer() async {
        await loadNewerNow()
    }

    private func loadNewerNow() async {
        if isLoading || isLoadingOlder || isLoadingNewer || !initialized { return }
        guard let userId else { return }
        let rev = generation
        let range = viewRevision
        var loaded = false
        isLoadingNewer = true
        defer {
            if rev == generation && range == viewRevision {
                isLoadingNewer = false
                if loaded && !hasNewer && ChatSeq.compare(state?.lastSeq ?? ChatSeq.zero, through) > 0 {
                    // 追平 lastSeq 却仍有缺口：说明服务端状态又前进了，补一次同步
                    if syncTask != nil {
                        syncAgain = true
                    } else {
                        Task { [weak self] in
                            await self?.synchronizeNow()
                        }
                    }
                }
            }
        }
        do {
            let page = try await chat.page(user: userId, afterSeq: through)
            guard rev == generation, range == viewRevision else { return }
            merge(page.items)
            through = page.items.last?.seq ?? through
            hasNewer = page.hasMore
            loaded = true
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            if rev == generation {
                setSyncError(APIError.message(error))
            }
        }
    }

    // MARK: - 已读回执

    /// 面板把「亲眼看到」的游标上报（消息行 onAppear 调用）：只记 seen，
    /// visibleReadCursor 全表扫描挪进 400ms 防抖计时器——滚动风暴不再逐行扫描窗口
    func acknowledge(cursor: String) {
        seen.insert(cursor)
        lastAcknowledged = cursor
        scheduleReadFlush()
    }

    /// 预览关闭后用「已看到」的 seq 重算游标（对应 Web 端 watch previewOpen → acknowledgeCursor）
    func reacknowledgeLast() {
        guard let seq = lastAcknowledged else { return }
        seen.insert(seq)
        scheduleReadFlush()
    }

    /// 已读游标扫描 + 上报合并进同一个 400ms 防抖（Web 端 acknowledgeCursor → markRead）
    private func scheduleReadFlush() {
        guard open, active else { return }
        readTimerToken += 1
        let token = readTimerToken
        readTimerTask?.cancel()
        readTimerTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            guard let self, self.readTimerToken == token else { return }
            self.flushVisibleRead()
            await self.flushRead()
        }
    }

    /// 重算已读游标（Web 端 acknowledgeCursor 的扫描部分）
    private func flushVisibleRead() {
        let cursor = ChatWindowState.visibleReadCursor(
            messages, userId: userId, previous: state?.lastReadSeq ?? ChatSeq.zero,
            through: through, firstUnread: state?.firstUnreadSeq, seen: seen)
        readTarget = ChatSeq.max(readTarget, cursor)
    }

    /// 上报已读；失败 2 秒后重试，直到追平（Web 端 flushRead）
    private func flushRead() async {
        if readTask { return }
        guard let userId, open, active else { return }
        guard ChatSeq.compare(readTarget, state?.lastReadSeq ?? ChatSeq.zero) > 0 else { return }
        readTask = true
        let rev = generation
        defer {
            if rev == generation {
                readTask = false
                if ChatSeq.compare(readTarget, state?.lastReadSeq ?? ChatSeq.zero) > 0 {
                    scheduleReadRetry()
                }
            }
        }
        do {
            let next = try await chat.markRead(user: userId, lastReadSeq: readTarget)
            if rev == generation {
                try? applyState(next)
            }
        } catch {
            // 保持 readTarget，读取期间持续重试
        }
    }

    private func scheduleReadRetry() {
        readTimerToken += 1
        let token = readTimerToken
        readTimerTask?.cancel()
        readTimerTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            guard let self, self.readTimerToken == token else { return }
            await self.flushRead()
        }
    }

    // MARK: - 发送

    /// 发送（Web 端 send）：内容归一换行后 trim；校验空内容 / NUL / 超长 / 附件未就绪 / 待确认超量；
    /// 成功 merge + 同步；失败标记 failed 与可重试性
    func send(existing: PendingMessage? = nil) async {
        guard let userId, state?.available == true else { return }
        if let existing, existing.status == .sending { return }
        if existing == nil && pending.count >= ChatWindowState.maxPendingMessages {
            setLocalError("待确认消息较多，请先重试已有消息")
            return
        }
        let content = existing?.content ?? normalizedContent(draft)
        if existing == nil && attachmentDrafts.contains(where: { $0.status != .ready }) {
            setLocalError("请等待附件上传完成，或移除上传失败的附件")
            return
        }
        let attachments = existing?.attachments ?? attachmentDrafts.compactMap { $0.attachment }
        if (content.isEmpty && attachments.isEmpty) || content.contains("\0")
            || content.count > maxDraftLength {
            setLocalError("请填写消息或添加附件，文字最多 2000 字")
            return
        }
        var item: PendingMessage
        if let existing {
            item = existing
            // 重试路径：把数组里的那条同步置回「发送中」（Web 端直接改响应式对象）
            if let index = pendingIndex(of: item.clientMessageId) {
                pending[index].status = .sending
            }
        } else {
            item = PendingMessage(clientMessageId: Self.newRequestID(), content: content,
                                  createdAt: Date(), status: .sending, attachments: attachments,
                                  retryable: true, error: nil)
            pending.append(item)
            draft = ""
            attachmentDrafts = []
        }
        let rev = generation
        do {
            let saved = try await chat.send(user: userId, ChatSendRequest(
                clientMessageId: item.clientMessageId,
                content: content,
                attachmentIds: attachments.map(\.id)))
            guard rev == generation else { return }
            clearError()
            if hasNewer {
                // 用户正停在历史窗口：不把最新消息直接拼到旧窗口尾部制造 seq 断层，
                // 消掉待确认项并重载最新窗口
                pending.removeAll { $0.clientMessageId == item.clientMessageId }
                Task { [weak self] in
                    await self?.loadInitial()
                }
            } else {
                merge([saved])
                Task { [weak self] in
                    await self?.synchronizeNow()
                }
            }
        } catch {
            guard rev == generation else { return }
            let apiError = error as? APIError
            if apiError?.code == "CHAT_IDENTITY_CHANGED" {
                if let index = pendingIndex(of: item.clientMessageId) {
                    pending[index].status = .failed
                }
                setSyncError("登录账号已变更，正在重新同步")
                Task { [weak self] in
                    try? await self?.session.refresh()
                }
                return
            }
            if let index = pendingIndex(of: item.clientMessageId) {
                pending[index].status = .failed
                let status = apiError?.status ?? 0
                pending[index].retryable = ![400, 403, 404, 409].contains(status)
                pending[index].error = APIError.message(error)
                setLocalError(apiError?.code == "CHAT_ATTACHMENT_UNAVAILABLE"
                    ? "附件已过期或不可用，请重新选择附件发送"
                    : "发送结果待确认，请点击消息重试；不会重复发送")
            }
        }
    }

    /// 不可重试的失败消息放回输入框（Web 端 editFailed）
    func editFailed(_ item: PendingMessage) {
        guard item.status == .failed, item.retryable == false else { return }
        if !draft.isEmpty || !attachmentDrafts.isEmpty {
            setLocalError("请先发送或清空当前草稿，再重新编辑这条消息")
            return
        }
        draft = item.content
        pending.removeAll { $0.clientMessageId == item.clientMessageId }
        setLocalError(item.attachments.isEmpty
            ? "消息已放回输入框，请修改后发送"
            : "文字已放回输入框，请重新选择附件后发送")
    }

    /// 清除一条发送失败的待确认消息（气泡长按菜单「删除草稿」）：仅失败状态可清
    func discardFailed(_ item: PendingMessage) {
        guard item.status == .failed else { return }
        pending.removeAll { $0.clientMessageId == item.clientMessageId }
    }

    private func pendingIndex(of clientMessageId: String) -> Int? {
        pending.firstIndex { $0.clientMessageId == clientMessageId }
    }

    /// \r\n / \r → \n 后 trim 首尾（Web 端 draft.replace(/\r\n?/g, '\n').trim()）
    private func normalizedContent(_ raw: String) -> String {
        let unified = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        return unified.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func newRequestID() -> String {
        UUID().uuidString.lowercased()
    }

    // MARK: - 附件

    /// 添加待发送附件并串行上传（Web 端 addAttachments）；
    /// 限制：每条 ≤ 5 个、单个 1 字节–20MB、合计 ≤ 50MB（超限提示文案照 chat.ts）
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
                startUpload(uploadID)
                if let task = uploadTasks[uploadID] {
                    await task.value
                }
            }
        }
    }

    /// 重试某个失败 / 在途附件的上传（Web 端面板的 chat.uploadAttachment(file)）
    func retryUpload(id: String) async {
        guard let index = attachmentDrafts.firstIndex(where: { $0.uploadID == id }) else { return }
        guard attachmentDrafts[index].fileData != nil else {
            setLocalError("本地附件数据已释放，请重新选择附件")
            return
        }
        startUpload(id)
        if let task = uploadTasks[id] {
            await task.value
        }
    }

    /// 移除待发送附件：中止在途上传并移出草稿
    func removeAttachment(id: String) {
        uploadTasks[id]?.cancel()
        uploadTasks[id] = nil
        attachmentDrafts.removeAll { $0.uploadID == id }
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

    /// 断开 SSE 并取消重连计时（Web 端 disconnect）
    private func disconnectStream() {
        streamTask?.cancel()
        streamTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
    }

    /// 连接 SSE（Web 端 connect）
    private func startStream() {
        disconnectStream()
        guard userId != nil, active else { return }
        let rev = generation
        let clientID = clientId
        setConnection(.connecting)
        streamTask = Task { [weak self] in
            _ = await self?.runEventStream(rev: rev, clientID: clientID)
        }
    }

    /// 读取一整段 SSE 流；按原始 UTF-8 字节保留空行作为帧边界（服务端每 5 分钟主动断流属正常）
    private func runEventStream(rev: Int, clientID: String) async {
        do {
            let bytes = try await chat.eventStream(clientID: clientID)
            var parser = ChatSSEParser()
            for try await byte in bytes {
                if Task.isCancelled { return }
                if rev != generation { return }
                guard let eventName = parser.feed(byte) else { continue }
                switch eventName {
                case "chat.ready":
                    attempts = 0
                    setConnection(.connected)
                    await synchronizeNow()
                case "chat.changed":
                    await synchronizeNow()
                default:
                    break
                }
            }
            await handleStreamEnd(rev: rev)
        } catch is CancellationError {
            return
        } catch {
            if Task.isCancelled { return }
            await handleStreamEnd(rev: rev)
        }
    }

    /// 流结束 / 出错：置离线、同步一次，再按指数退避重连（1s · 2ⁿ 上限 30s + 0…0.5s 抖动）
    private func handleStreamEnd(rev: Int) async {
        guard rev == generation, active, !Task.isCancelled else { return }
        streamTask = nil
        setConnection(.offline)
        await synchronizeNow()
        guard rev == generation, active else { return }
        let exponent = min(attempts, 5)
        attempts += 1
        let delay = min(30.0, pow(2.0, Double(exponent))) + Double.random(in: 0..<0.5)
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.startStream()
        }
    }

    /// 轮询兜底：已连接且面板未开 300 秒，否则 30 秒；每次状态切换取消旧睡眠重排，避免 300s 死睡
    private func schedulePoll() {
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
