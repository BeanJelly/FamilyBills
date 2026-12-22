import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import UIKit

// 任务 B9 · 家庭聊天根级 Sheet（iMessage 风格改版）：
// 头部（对方头像 + 昵称 + 连接状态圆点行）、错误重试条、加载 / 未配对空态、消息列表、
// 圆形液态玻璃回底/未读按钮（右下角，带 99+ 角标）、输入区（+ 菜单 + 胶囊输入框内嵌发送钮 + 横向附件草稿条）。
// 列表交互：onScrollGeometryChange 实时追底（距底 ≤ 60pt 视为贴底）、左滑露出消息时刻（松手回弹）、
// 回执只标两条（对方读到的最后一条自己消息 =「已读」，自己最后一条入库消息 =「已送达」，列表外 O(N) 算一次）。
// 滚动定位：打开时停到首条未读（无未读则到底部）；随后按 followingLatest 近似 Web 端 atBottom 追底。
// 性能账本：拆出 ChatMessageListView / ChatComposerView——打字与上传进度只失效输入区，
// 300 行消息列表（读 messageRows / pending）不再跟着每个字符重算。

@MainActor struct ChatSheet: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !app.chat.error.isEmpty {
                    errorBanner
                }
                if app.chat.isLoading {
                    loadingState
                } else if app.chat.state != nil && app.chat.state?.available == false {
                    unavailableState
                } else {
                    ChatMessageListView(chat: app.chat)
                }
            }
            .background(Theme.pageBackground)
            .safeAreaInset(edge: .bottom) {
                ChatComposerView(chat: app.chat)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    headerTitle
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        close()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .medium))
                    }
                    .accessibilityLabel("关闭聊天")
                }
            }
        }
        .presentationDetents([.large])
        .task {
            await app.chat.show()
        }
        .onDisappear {
            // 手势下拉关闭根级 Sheet 时 close() 不会执行：这里兜底 chat.hide()
            app.chat.hide()
        }
    }

    // MARK: - 头部

    private var headerTitle: some View {
        let nickname = app.chat.state?.peer?.nickname ?? ""
        return HStack(spacing: 10) {
            AvatarView(name: nickname.isEmpty ? "聊" : nickname, tone: .partner, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(nickname.isEmpty ? "家庭聊天" : nickname)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(Theme.text)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Circle()
                        .fill(connectionColor)
                        .frame(width: 6, height: 6)
                    Text(statusLine)
                        .font(.caption2)
                        .foregroundColor(Theme.textMuted)
                        .lineLimit(1)
                }
            }
        }
    }

    private var statusLine: String {
        switch app.chat.connection {
        case .connected:
            return "你们的日常，随时聊聊"
        case .connecting:
            return "正在连接…"
        case .offline:
            return "实时连接中断，正在重连"
        }
    }

    /// 连接状态圆点：连接 = 主色，重连中 = 警示色，离线 = 危险色
    private var connectionColor: Color {
        switch app.chat.connection {
        case .connected:
            return Theme.primary
        case .connecting:
            return Theme.warning
        case .offline:
            return Theme.danger
        }
    }

    private var errorBanner: some View {
        ErrorBanner(message: app.chat.error, actionTitle: "重试", action: {
            if app.chat.initialized {
                Task { await app.chat.synchronize() }
            } else {
                Task { await app.chat.loadInitial() }
            }
        })
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }

    // MARK: - 状态分支

    private var loadingState: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("正在加载聊天…")
                .font(.footnote)
                .foregroundColor(Theme.textMuted)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 家庭里还没有另一位成员
    private var unavailableState: some View {
        VStack(spacing: 12) {
            Image(systemName: "message")
                .font(.system(size: 36, weight: .medium))
                .foregroundColor(Theme.textMuted)
            Text("等另一位家人到来")
                .font(.headline)
                .foregroundColor(Theme.textHeading)
            Text("邀请另一位家庭成员后，就能在这里聊天。")
                .font(.footnote)
                .foregroundColor(Theme.textMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button("邀请家庭成员") {
                inviteMember()
            }
            .buttonStyle(.glass)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 动作

    private func close() {
        app.chat.hide()
        app.sheets.dismiss()
    }

    private func inviteMember() {
        app.chat.hide()
        app.sheets.dismiss()
        app.router.open(.family)
    }
}

/// 上下文菜单「分享」的产物：消息附件已落盘，就绪后弹系统分享（多个附件各给一个 ShareLink，
/// 展示原始文件名而不是 UUID 前缀的临时文件名）
private struct ChatShareItem: Identifiable {
    let id = UUID()
    let url: URL
    let fileName: String
}

private struct ChatShareTarget: Identifiable {
    let id = UUID()
    let items: [ChatShareItem]
}

/// 滚动几何的观测值：贴底与否 + 容器高度。带上高度才能区分「用户滚离底部」和
/// 「键盘弹起把容器顶矮、内容被动顶出视口」——后者不该打断追底
private struct ChatScrollCloseness: Equatable {
    var nearBottom: Bool
    var containerHeight: CGFloat
}

/// 消息列表：只读 store 的消息 / 分页 / 未读状态，绝不读 draft / attachmentDrafts——
/// 打字与上传进度不再让几百条消息行重算（分组 / 时间头已由 store 预计算进 messageRows）。
/// 左滑时刻的偏移量收进 ChatTimeRevealState：列表 body 不读它，拖动帧不再触发
/// 回执锚点 / 首条未读前驱的 O(N) 重算。
@MainActor private struct ChatMessageListView: View {
    @Environment(AppModel.self) private var app
    let chat: ChatStore
    @State private var previewing: ChatAttachment?
    @State private var shareTarget: ChatShareTarget?
    /// 在途分享任务与防重入标记：列表消失时取消，半途落盘的附件即时清理
    @State private var shareTask: Task<Void, Never>?
    @State private var isSharing = false
    /// 当前是否贴底（距底 ≤ 60pt），由 onScrollGeometryChange 实时维护
    @State private var isNearBottom = true
    /// 左滑露出时刻的共享状态（读写只在行内最小子视图）
    @State private var timeReveal = ChatTimeRevealState()
    /// 左滑拖动的实时宽度：@GestureState 持有，拖动被系统打断（来电 / 边缘手势）时自动归零，
    /// 不再把「露出一半的时刻」卡在屏幕上；松手的弹簧回零仍走共享 state
    @GestureState private var revealDrag: CGFloat = 0

    var body: some View {
        // 回执锚点与首条未读前驱：单趟 O(N) 无字典分配，行内只做 seq 相等判断
        let receipts = Self.receiptAnchors(
            rows: chat.messageRows,
            userId: chat.userId,
            peerLastReadSeq: chat.state?.peerLastReadSeq ?? ChatSeq.zero,
            firstUnread: chat.firstUnread)
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    loadOlderButton(proxy)
                    // 首次加载失败（还没拿到状态）时不再显示「从一句问候开始吧」的假空态
                    if chat.messageRows.isEmpty && chat.pending.isEmpty
                        && !(chat.state == nil && !chat.error.isEmpty) {
                        emptyStart
                    }
                    ForEach(chat.messageRows) { item in
                        let mine = item.message.senderId == chat.userId
                        let breaksNext = item.message.seq == receipts.beforeFirstUnread
                        ChatMessageRow(
                            item: item,
                            isMine: mine,
                            isPeerReadReceipt: mine && item.message.seq == receipts.read,
                            isDelivered: mine && item.message.seq == receipts.delivered,
                            isFirstUnread: chat.firstUnread == item.message.seq,
                            timeReveal: timeReveal,
                            liveRevealOffset: $revealDrag,
                            groupedWithNext: item.isGroupedWithNext && !breaksNext,
                            userId: chat.userId ?? 0,
                            loadContent: loadAttachmentContent,
                            onDownload: downloadAttachment,
                            onAcknowledge: {
                                chat.acknowledge(cursor: item.message.seq)
                            },
                            onPreview: { attachment in
                                previewing = attachment
                            },
                            onShare: {
                                guard shareTask == nil else { return }
                                shareTask = Task { await share(item.message) }
                            },
                            onCopy: { content in
                                UIPasteboard.general.string = content
                                app.toast.success("已复制")
                            })
                    }
                    ForEach(chat.pending) { item in
                        ChatPendingMessageRow(
                            item: item,
                            userId: chat.userId ?? 0,
                            loadContent: loadAttachmentContent,
                            onDownload: downloadAttachment,
                            onRetry: {
                                Task { await chat.send(existing: item) }
                            },
                            onEdit: {
                                chat.editFailed(item)
                            },
                            onDiscard: {
                                chat.discardFailed(item)
                            })
                    }
                    loadNewerButton(proxy)
                }
                .padding(.horizontal, 18)
                .padding(.top, 14)
                // 底部留足避让：有未读时右下角的回底按钮不再压住图片消息卡片
                .padding(.bottom, chat.unread > 0 ? 60 : 18)
            }
            .overlay(alignment: .bottomTrailing) {
                jumpToLatestButton(proxy)
                    .padding(.trailing, 14)
                    .padding(.bottom, 10)
            }
            // 下滑收起键盘：聊天输入是单手高频操作，不把手伸到角落找收起键
            .scrollDismissesKeyboard(.interactively)
            // 左滑露出消息时刻：只接管横向为主的拖动，不影响纵向滚动与返回手势
            .simultaneousGesture(timeRevealGesture)
            .onScrollGeometryChange(for: ChatScrollCloseness.self) { geometry in
                ChatScrollCloseness(
                    nearBottom: geometry.contentSize.height + geometry.contentInsets.bottom
                        - geometry.contentOffset.y - geometry.containerSize.height <= 60,
                    containerHeight: geometry.containerSize.height)
            } action: { oldValue, newValue in
                // 键盘弹起把容器顶矮、内容被动顶出视口：这不是用户主动离开底部，
                // 原本贴底就保持追底并贴一次底，否则输入框一弹列表就跳走
                let containerShrunk = newValue.containerHeight < oldValue.containerHeight
                if containerShrunk && oldValue.nearBottom {
                    isNearBottom = true
                    chat.followingLatest = true
                    scrollToBottom(proxy)
                    return
                }
                isNearBottom = newValue.nearBottom
                chat.followingLatest = newValue.nearBottom
            }
            .onChange(of: chat.initialized, initial: true) { _, value in
                if value {
                    position(proxy)
                }
            }
            .onChange(of: chat.viewRevision) { _, _ in
                position(proxy)
            }
            .onChange(of: chat.messages.last?.seq) { _, _ in
                if chat.followingLatest && !chat.hasNewer {
                    scrollToBottom(proxy)
                }
            }
            .onChange(of: chat.pending.count) { _, _ in
                if chat.followingLatest {
                    scrollToBottom(proxy)
                }
            }
        }
        .sheet(item: $previewing) { attachment in
            ChatPreviewSheet(attachment: attachment, user: chat.userId ?? 0)
                .onDisappear {
                    // 预览关闭后用「已看到」的 seq 重算已读游标
                    chat.reacknowledgeLast()
                }
        }
        .sheet(item: $shareTarget) { target in
            shareSheet(target)
        }
        .onDisappear {
            shareTask?.cancel()
        }
    }

    /// 附件内容加载（列表层注入；行内不再持有 AppModel）
    private func loadAttachmentContent(_ id: String, _ user: Int, _ thumb: Bool) async throws -> Data {
        try await app.services.chat.attachmentContent(id: id, user: user, thumb: thumb)
    }

    /// 附件下载到临时文件前的网络段（列表层注入）
    private func downloadAttachment(_ file: ChatAttachment) async throws -> DownloadedFile {
        guard let user = chat.userId else {
            throw APIError(status: 0, code: "CHAT_IDENTITY_UNAVAILABLE",
                           message: "聊天身份尚未就绪，请稍后再试", existing: nil)
        }
        return try await app.services.chat.downloadAttachment(id: file.id, user: user)
    }

    private var emptyStart: some View {
        VStack(spacing: 10) {
            Image(systemName: "message")
                .font(.system(size: 36, weight: .medium))
                .foregroundColor(Theme.textMuted)
            Text("从一句问候开始吧")
                .font(.headline)
                .foregroundColor(Theme.textHeading)
            Text("记下收支，也分享生活。")
                .font(.footnote)
                .foregroundColor(Theme.textMuted)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }

    private func loadOlderButton(_ proxy: ScrollViewProxy) -> some View {
        Group {
            if chat.hasOlder {
                Button {
                    Task { await loadOlder(proxy) }
                } label: {
                    Text(chat.isLoadingOlder ? "正在加载…" : "查看更早的消息")
                        .font(.footnote)
                        .foregroundColor(Theme.primary)
                }
                .buttonStyle(.plain)
                .disabled(chat.isLoadingOlder)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.bottom, 14)
            }
        }
    }

    private func loadNewerButton(_ proxy: ScrollViewProxy) -> some View {
        Group {
            if chat.hasNewer {
                Button {
                    Task { await loadNewer(proxy) }
                } label: {
                    Text(chat.isLoadingNewer ? "正在加载…" : "继续阅读新消息")
                        .font(.footnote)
                        .foregroundColor(Theme.primary)
                }
                .buttonStyle(.plain)
                .disabled(chat.isLoadingNewer)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.top, 14)
            }
        }
    }

    /// 右下角圆形回底按钮：不在底部或还有未读时出现，有未读叠加角标胶囊。
    /// 未读目标（首条未读）在上方：箭头朝上；纯回底朝下
    @ViewBuilder
    private func jumpToLatestButton(_ proxy: ScrollViewProxy) -> some View {
        if !isNearBottom || chat.unread > 0 {
            Button {
                jumpToLatest(proxy)
            } label: {
                Image(systemName: chat.unread > 0 ? "chevron.up" : "chevron.down")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .frame(width: 44, height: 44)
                    .glassEffect(.regular, in: .circle)
                    .overlay(alignment: .topTrailing) {
                        if chat.unread > 0 {
                            Text(chat.unread > 99 ? "99+" : String(chat.unread))
                                .font(.system(size: 10, weight: .bold))
                                .monospacedDigit()
                                .foregroundStyle(Color.white)
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Theme.danger))
                                .offset(x: 6, y: -4)
                                .accessibilityHidden(true)
                        }
                    }
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(chat.unread > 0
                ? "查看 " + String(chat.unread) + " 条未读消息"
                : "回到最新消息")
        }
    }

    // MARK: - 手势

    /// 左滑露出时刻：横向为主的拖动才接管；实时宽度走 @GestureState（拖动被系统打断时
    /// 自动归零，不再卡在半开状态），松手弹簧回零仍由共享 state 完成动画
    private var timeRevealGesture: some Gesture {
        DragGesture(minimumDistance: 12)
            .updating($revealDrag) { value, state, _ in
                guard abs(value.translation.width) > abs(value.translation.height) else { return }
                state = ChatTimeRevealState.clampedOffset(value.translation.width)
            }
            .onEnded { value in
                let final = ChatTimeRevealState.clampedOffset(value.translation.width)
                guard final > 0 else { return }
                timeReveal.offset = final
                withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                    timeReveal.offset = 0
                }
            }
    }

    // MARK: - 回执与分组辅助（列表外 O(N) 一次）

    /// 对方已读到的最后一条自己消息（「已读」）+ 自己最后一条入库消息（未读完时「已送达」）+ 首条未读的前一条消息（隔断气泡分组）
    private static func receiptAnchors(
        rows: [ChatMessageRowItem],
        userId: Int?,
        peerLastReadSeq: String,
        firstUnread: String?
    ) -> (read: String?, delivered: String?, beforeFirstUnread: String?) {
        var latestMine: String?
        var latestReadMine: String?
        var previousSeq: String?
        var beforeUnread: String?
        for row in rows {
            let message = row.message
            if let firstUnread, message.seq == firstUnread {
                beforeUnread = previousSeq
            }
            previousSeq = message.seq
            guard !message.isSystem, message.senderId == userId else { continue }
            latestMine = message.seq
            if ChatSeq.compare(peerLastReadSeq, message.seq) >= 0 {
                latestReadMine = message.seq
            }
        }
        if latestReadMine == latestMine {
            // 自己的消息全部已读：只显示「已读」
            return (latestReadMine, nil, beforeUnread)
        }
        return (latestReadMine, latestMine, beforeUnread)
    }

    // MARK: - 分享

    /// 长按菜单「分享」：把消息附件逐个下载落盘（写临时目录在后台），就绪后弹系统分享。
    /// isSharing 防重入：连续点两条消息的「分享」不会并发下载两份
    private func share(_ message: ChatMessage) async {
        // 收尾放最前面：早退（没附件 / 已有目标 / 取消）也要清掉 shareTask，
        // 不然列表层的 guard shareTask == nil 会把后面的「分享」全部挡住
        defer {
            isSharing = false
            shareTask = nil
        }
        guard let files = message.attachments, !files.isEmpty, let user = chat.userId else { return }
        guard shareTarget == nil, !isSharing else { return }
        isSharing = true
        var items: [ChatShareItem] = []
        for file in files {
            do {
                let downloadedFile = try await app.services.chat.downloadAttachment(id: file.id, user: user)
                // 写临时目录是落盘动作：取消后不再写
                try Task.checkCancellation()
                let url = try await downloadedFile.writeToTempInBackground(
                    prefix: UUID().uuidString + "-" + String(file.id.prefix(8)))
                if Task.isCancelled {
                    StorageProtection.removeTemporaryFile(url)
                    for item in items {
                        StorageProtection.removeTemporaryFile(item.url)
                    }
                    return
                }
                items.append(ChatShareItem(url: url, fileName: file.fileName))
            } catch {
                for item in items {
                    StorageProtection.removeTemporaryFile(item.url)
                }
                if Task.isCancelled { return }
                if (error as? APIError)?.isCancelled != true {
                    chat.setLocalError(APIError.message(error))
                }
                return
            }
        }
        shareTarget = ChatShareTarget(items: items)
    }

    private func shareSheet(_ target: ChatShareTarget) -> some View {
        VStack(spacing: 14) {
            Text("附件已就绪")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(Theme.textHeading)
            VStack(spacing: 8) {
                ForEach(target.items) { item in
                    ShareLink(item: item.url) {
                        HStack(spacing: 8) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 13))
                            Text(item.fileName)
                                .font(.footnote)
                                .lineLimit(1)
                        }
                        .foregroundColor(Theme.primary)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(RoundedRectangle(cornerRadius: 11).fill(Theme.insetBackground))
                    }
                }
            }
            .padding(.horizontal, 18)
        }
        .padding(.vertical, 22)
        .frame(maxWidth: .infinity)
        .background(Theme.pageBackground)
        .presentationDetents([.medium])
        .onDisappear {
            for item in target.items {
                StorageProtection.removeTemporaryFile(item.url)
            }
        }
    }

    // MARK: - 滚动定位

    /// 打开 / 重新加载：有未读停在首条未读，否则贴底（对应 ChatPanel.vue 的 position）
    private func position(_ proxy: ScrollViewProxy) {
        if let firstUnread = chat.firstUnread, chat.unread > 0 {
            proxy.scrollTo(firstUnread, anchor: .top)
            chat.followingLatest = false
        } else {
            scrollToBottom(proxy)
            chat.followingLatest = true
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        if let last = chat.messages.last {
            proxy.scrollTo(last.seq, anchor: .bottom)
        } else if let lastPending = chat.pending.last {
            proxy.scrollTo(lastPending.id, anchor: .bottom)
        }
    }

    /// 查看更早的消息：记住当前首条 seq，加载完成后把视图放回它（近似 Web 端 restoreAnchor）
    private func loadOlder(_ proxy: ScrollViewProxy) async {
        let anchor = chat.messages.first?.seq
        chat.followingLatest = false
        await chat.loadOlder()
        if let anchor {
            proxy.scrollTo(anchor, anchor: .top)
        }
    }

    /// 继续阅读新消息：从阅读位置继续，而不是跳过长未读批次的末尾。
    /// 是否追底交给滚动几何判定（用户真的滚到底才 followingLatest = true），
    /// 不在这里强行置真——停在历史位置拉新时会把自动追底误打开
    private func loadNewer(_ proxy: ScrollViewProxy) async {
        let anchor = chat.messages.last?.seq
        await chat.loadNewer()
        if let anchor {
            proxy.scrollTo(anchor, anchor: .bottom)
        }
    }

    /// 回底按钮：有未读先跳首条未读（不在窗口内则重新定位窗口），否则拉新 / 贴底
    private func jumpToLatest(_ proxy: ScrollViewProxy) {
        if chat.unread > 0, let target = chat.firstUnread {
            if chat.messages.contains(where: { $0.seq == target }) {
                proxy.scrollTo(target, anchor: .top)
                chat.followingLatest = false
            } else {
                Task { await chat.loadInitial() }
            }
            return
        }
        if chat.hasNewer {
            Task { await loadNewer(proxy) }
        } else {
            scrollToBottom(proxy)
        }
    }
}

/// 输入区：+ 菜单（照片图库 / 选择文件 / 查询本月账单）+ 胶囊输入框（内嵌发送钮）+ 横向附件草稿条。
/// 只读 draft / attachmentDrafts / canSend——打字与上传进度只失效这一小块。
@MainActor private struct ChatComposerView: View {
    @Environment(AppModel.self) private var app
    let chat: ChatStore
    /// 发送轻触觉（本地计数；ChatStore 无发送信号）
    @State private var sendTick = 0
    @State private var showPhotos = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showFileImporter = false
    /// 在途的附件读取任务（相册 / 文件二选一在跑）：面板消失时取消，半途读出的附件不再入队
    @State private var importTask: Task<Void, Never>?

    var body: some View {
        @Bindable var chat = chat
        VStack(spacing: 9) {
            if !chat.attachmentDrafts.isEmpty {
                draftStrip
            }
            HStack(alignment: .bottom, spacing: 8) {
                plusMenu
                HStack(alignment: .bottom, spacing: 6) {
                    TextField("信息", text: $chat.draft, axis: .vertical)
                        .lineLimit(1...5)
                        .disabled(chat.state?.available != true)
                        .font(.subheadline)
                        .padding(.leading, 14)
                        .padding(.vertical, 10)
                    sendButton
                        .padding(.trailing, 5)
                        .padding(.bottom, 4)
                }
                .background(
                    RoundedRectangle(cornerRadius: 21, style: .continuous)
                        .fill(Theme.insetBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 21, style: .continuous)
                        .strokeBorder(Theme.border, lineWidth: 1)
                )
            }
            if chat.draft.count > 1600 {
                counter
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(Theme.panel.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Theme.borderLight)
                .frame(height: 1)
        }
        .sensoryFeedback(.impact(weight: .light), trigger: sendTick)
        .photosPicker(isPresented: $showPhotos, selection: $photoItems,
                      maxSelectionCount: max(1, 5 - chat.attachmentDrafts.count), matching: .images)
        .onChange(of: photoItems) { _, items in
            handlePhotosChange(items)
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item]) { result in
            handleFileImport(result)
        }
        .onDisappear {
            importTask?.cancel()
        }
    }

    // MARK: - + 菜单

    private var plusMenu: some View {
        Menu {
            Button {
                showPhotos = true
            } label: {
                Label("照片图库", systemImage: "photo")
            }
            .disabled(!canPickAttachments)
            Button {
                showFileImporter = true
            } label: {
                Label("选择文件", systemImage: "folder")
            }
            .disabled(!canPickAttachments)
            Button {
                if chat.draft.isEmpty {
                    chat.draft = "/本月"
                } else {
                    chat.setLocalError("输入框还有未发送的内容，请先发送或清空后再用快捷指令")
                }
            } label: {
                Label("查询本月账单（/本月）", systemImage: "ellipsis.bubble")
            }
            .disabled(chat.state?.available != true)
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Theme.primary)
                .frame(width: 34, height: 34)
                .glassEffect(.regular, in: .circle)
                // 视觉 34pt 圆钮，命中区扩到 44pt
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("添加附件或快捷指令")
    }

    // MARK: - 附件草稿条

    private var draftStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .center, spacing: 10) {
                ForEach(chat.attachmentDrafts) { draft in
                    ChatAttachmentDraftCard(
                        draft: draft,
                        onRetry: {
                            Task { await chat.retryUpload(id: draft.uploadID) }
                        },
                        onRemove: {
                            chat.removeAttachment(id: draft.uploadID)
                        })
                }
            }
            // 44×44 的移除钮外溢出卡片右上角：留足内边距，不再被滚动条裁掉热区
            .padding(.leading, 2)
            .padding(.trailing, 14)
            .padding(.top, 14)
            .padding(.bottom, 2)
        }
    }

    private var canPickAttachments: Bool {
        chat.state?.available == true && chat.attachmentsEnabled && chat.attachmentDrafts.count < 5
    }

    /// 右下角计数：n/2000，只在草稿超过 1600 字时出现（超长变红）
    private var counter: some View {
        let length = chat.draft.count
        return Text("\(String(length))/\(String(chat.maxDraftLength))")
            .font(.caption2)
            .monospacedDigit()
            .foregroundColor(length > chat.maxDraftLength ? Theme.danger : Theme.textMuted)
    }

    /// 内嵌圆形发送钮：32pt 视觉（命中区外扩 6pt），canSend 点亮、否则柔和收起
    private var sendButton: some View {
        Button {
            sendDraft()
        } label: {
            Image(systemName: "arrow.up")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.onPrimary)
                .frame(width: 32, height: 32)
                .background(Circle().fill(chat.canSend ? Theme.primary : Theme.borderStrong))
                .scaleEffect(chat.canSend ? 1 : 0.92)
                .contentShape(Circle().inset(by: -6))
        }
        .buttonStyle(.plain)
        .disabled(!chat.canSend)
        .animation(.snappy, value: chat.canSend)
        .accessibilityLabel("发送消息")
    }

    // MARK: - 附件读取

    private func handlePhotosChange(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        photoItems = []
        importTask?.cancel()
        importTask = Task {
            let files = await ChatAttachmentImport.loadPhotos(items) { message in
                chat.setLocalError(message)
            }
            guard !Task.isCancelled, !files.isEmpty else { return }
            await chat.addAttachments(files: files)
        }
    }

    private func handleFileImport(_ result: Result<URL, any Error>) {
        switch result {
        case .success(let url):
            importTask?.cancel()
            importTask = Task {
                let files = await ChatAttachmentImport.importFile(url) { message in
                    chat.setLocalError(message)
                }
                guard !Task.isCancelled, !files.isEmpty else { return }
                await chat.addAttachments(files: files)
            }
        case .failure:
            chat.setLocalError(ChatAttachmentImport.readFailure)
        }
    }

    private func sendDraft() {
        sendTick += 1
        Task { await chat.send() }
    }
}
