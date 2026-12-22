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
        // isNumber 对全角数字 / 阿拉伯-印度数字等也返回 true，逐位 +1 会算出非十进制乱码：
        // 只认 ASCII 数字，其它原样返回（loadInitial 会照原 seq 取页，不出乱码游标）
        guard value.allSatisfy({ $0.isASCII && $0.isNumber }) else { return value }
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
    var pending: [PendingMessage] = []
    var draft = ""
    var attachmentDrafts: [AttachmentDraft] = []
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
    func setSyncError(_ message: String) {
        error = message
        errorIsSync = true
    }

    /// 本地校验 / 发送 / 附件操作统一写错误：显式标记非同步错误，避免被轮询成功静默抹掉
    func setLocalError(_ message: String) {
        error = message
        errorIsSync = false
    }

    func clearError() {
        error = ""
        errorIsSync = false
    }

    func setConnection(_ next: ChatConnection) {
        guard connection != next else { return }
        let wasConnected = connection == .connected
        connection = next
        // 只在「从已连接跌出」时重排轮询（打断可能挂着的 300 秒长睡眠）；
        // connecting / offline 之间的每次翻转都重排会把 30 秒等待无限顺延，轮询被饿死
        if wasConnected, userId != nil {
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
        // 与 send 的校验同口径：按归一换行并 trim 后的长度判断，纯空行的草稿不算可发也不算超长
        if normalizedContent(draft).count > maxDraftLength { return false }
        return attachmentDrafts.allSatisfy { $0.status == .ready }
    }

    // —— 内部状态（不驱动 UI；跨扩展文件共享状态保持 internal）——
    @ObservationIgnored private let api: APIClient
    @ObservationIgnored let chat: ChatService
    @ObservationIgnored let session: SessionStore
    @ObservationIgnored private var familyId = 0
    /// 任一 stop() 后 +1：旧异步任务的响应一律作废
    @ObservationIgnored var generation = 0
    @ObservationIgnored var attempts = 0
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var syncAgain = false
    @ObservationIgnored private var syncToken = 0
    @ObservationIgnored var readTask = false
    @ObservationIgnored var readTarget = ChatSeq.zero
    @ObservationIgnored var readTimerToken = 0
    /// SSE 设备标识（KeyValueStore 键 jz_chat_client；同 Web 端 sessionStorage）
    @ObservationIgnored var clientId: String
    @ObservationIgnored var streamTask: Task<Void, Never>?
    /// SSE 流代数：disconnectStream / startStream 即递增；旧流的收尾据此不再排重连（防竞态）
    @ObservationIgnored var streamToken = 0
    @ObservationIgnored var reconnectTask: Task<Void, Never>?
    @ObservationIgnored var pollTask: Task<Void, Never>?
    @ObservationIgnored var readTimerTask: Task<Void, Never>?
    /// 面板里「亲眼看到」过的消息 seq（ChatSheet 的 onAppear 上报）
    @ObservationIgnored var seen: Set<String> = []
    /// 最近一次上报「亲眼看到」的消息 seq（预览关闭后用它重算已读游标）
    @ObservationIgnored var lastAcknowledged: String?
    /// 前台可见（resume / pause 维护；对应 Web 端 visible && hasFocus）
    @ObservationIgnored var active = false
    /// 在途附件上传任务句柄（stop() 时中止）
    @ObservationIgnored var uploadTasks: [String: Task<Void, Never>] = [:]
    /// 串行上传泵：并发 addAttachments / retryUpload 只入队，由单一 FIFO 循环依次上传
    @ObservationIgnored var uploadQueue: [String] = []
    @ObservationIgnored var uploadPumpTask: Task<Void, Never>?
    @ObservationIgnored var uploadPumpToken = 0
    /// 当前 SSE 流收到 chat.ready 的时刻：流保持打开超过 10 秒才在断开时清零重连退避
    @ObservationIgnored var streamOpenedAt: Date?
    @ObservationIgnored private var configTask: Task<Void, Never>?
    @ObservationIgnored private var configToken = 0
    @ObservationIgnored private var configLoadedAt: Date?

    private static let clientIDKey = "jz_chat_client"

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
        uploadPumpTask?.cancel()
        uploadPumpTask = nil
        uploadQueue.removeAll()
        attachmentDrafts = []
        attachmentsEnabled = false
        configTask?.cancel()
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

    /// 进入后台：断流并取消轮询，避免 300s 死睡无法及时响应。
    /// 先把「已亲眼看到」的游标落进 readTarget（seen 随后会被清空、active 随后翻转，
    /// 400ms 防抖计时器可能还挂着没跑），再执行暂停动作；
    /// 有未上报的已读时直接触发一次有界的兜底上报——防抖任务被取消后不再依赖它自己跑完
    func pause() {
        suspendReadReporting()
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

    /// 关闭面板。先把「已亲眼看到」的游标落进 readTarget（随后 seen 被清空、open 翻转，
    /// 防抖计时器可能还没来得及跑），再执行关闭动作；未上报的已读由兜底上报直接发给服务端
    func hide() {
        suspendReadReporting()
        open = false
        seen.removeAll()
        schedulePoll()
    }

    // MARK: - 状态同步

    /// 应用服务端状态（Web 端 applyState）：账号 / 家庭变化 → 刷新会话并抛「登录账号已变更」；
    /// 旧 stateVersion 丢弃；unread 直接驱动角标
    func applyState(_ next: ChatState) throws {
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
        let previousUnread = unread
        state = next
        unread = next.unreadCount
        // 首条未读分隔线游标（滚动定位用）：未读 0 → >0（来了新消息）或旧游标已被读追平
        // （lastReadSeq >= 旧游标）时才刷新；其余情况保持原值，面板开着时分隔线不乱跳
        if previousUnread == 0, next.unreadCount > 0 {
            firstUnread = next.firstUnreadSeq
        } else if let current = firstUnread,
                  ChatSeq.compare(next.lastReadSeq, current) >= 0 {
            firstUnread = next.firstUnreadSeq
        }
    }

    /// 合并消息窗口（Web 端 merge）：更新 hasOlder / hasNewer / through；
    /// 自己发的或 SYSTEM 消息按 clientMessageId 消掉对应待确认项
    func merge(_ items: [ChatMessage], direction: ChatWindowState.Direction = .newer) {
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
    func synchronizeNow() async {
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
            // 不会在加载中途先把锚点打掉造成列表闪跳；
            // 递增要在复位 isLoadingOlder / isLoadingNewer 之前——在途的 loadOlder / loadNewer
            // 的收尾按 viewRevision 判断，锚点先换代、加载标记后清，两件事不再互相踩
            viewRevision += 1
            isLoadingOlder = false
            isLoadingNewer = false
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
                if open && !hasNewer
                    && ChatSeq.compare(state?.lastSeq ?? ChatSeq.zero, through) > 0 {
                    // 翻完更早的历史后发现游标仍落后于 lastSeq：补一次同步拉回增量，
                    // 否则停在历史位置期间的新消息要等下一次轮询才进来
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
                // 只有真拉到消息才补同步：空页（through 已达服务端末尾）再触发会形成紧循环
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
            if page.items.isEmpty && !page.hasMore {
                // 空页且没有更多：游标对不上 lastSeq 多半是服务端窗口裁剪所致，
                // 直接把游标推进到 lastSeq，避免「空页 → 再同步 → 又空页」的紧循环
                through = ChatSeq.max(through, state?.lastSeq ?? through)
            } else {
                through = page.items.last?.seq ?? through
            }
            hasNewer = page.hasMore
            loaded = !page.items.isEmpty
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            if rev == generation {
                setSyncError(APIError.message(error))
            }
        }
    }
}
