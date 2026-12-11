import SwiftUI

// 任务 B9 · 家庭聊天根级 Sheet（移植 ChatPanel.vue）：
// 头部（对方头像 + 昵称 + 连接状态行）、错误重试条、加载 / 未配对空态、消息列表（倒着读：
// 顶部「查看更早的消息」、日期分隔、「以下为新消息」、气泡、待确认气泡、底部「继续阅读新消息」）、
// 「查看未读消息」浮动按钮、输入区（待发送附件 + 输入框 + 附件选择 + 发送）。
// 滚动定位：打开时停到首条未读（无未读则到底部）；随后按 followingLatest 近似 Web 端 atBottom 追底。

@MainActor struct ChatSheet: View {
    @Environment(AppModel.self) private var app
    @State private var previewing: ChatAttachment?
    /// 最近一次上报「亲眼看到」的消息 seq（预览关闭后用它重算已读游标）
    @State private var lastAcknowledged: String?

    var body: some View {
        @Bindable var chat = app.chat
        NavigationStack {
            VStack(spacing: 0) {
                if !chat.error.isEmpty {
                    errorBanner(chat)
                }
                if chat.isLoading {
                    loadingState
                } else if chat.state != nil && chat.state?.available == false {
                    unavailableState
                } else {
                    messageList(chat)
                }
            }
            .background(Theme.pageBackground)
            .safeAreaInset(edge: .bottom) {
                composer(chat, draft: $chat.draft)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    headerTitle(chat)
                }
                ToolbarItem(placement: .topBarTrailing) {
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
            await app.chat.show(app)
        }
        .onDisappear {
            // 手势下拉关闭根级 Sheet 时 close() 不会执行：这里兜底 chat.hide()
            app.chat.hide()
        }
        .sheet(item: $previewing) { attachment in
            ChatPreviewSheet(attachment: attachment, user: app.chat.userId ?? 0)
                .onDisappear {
                    reacknowledge()
                }
        }
    }

    // MARK: - 头部

    private func headerTitle(_ chat: ChatStore) -> some View {
        HStack(spacing: 10) {
            AvatarView(name: avatarName(chat), tone: .partner, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(peerName(chat))
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(Theme.text)
                    .lineLimit(1)
                Text(statusLine(chat))
                    .font(.caption2)
                    .foregroundColor(Theme.textMuted)
                    .lineLimit(1)
            }
        }
    }

    private func peerName(_ chat: ChatStore) -> String {
        let nickname = chat.state?.peer?.nickname ?? ""
        return nickname.isEmpty ? "家庭聊天" : nickname
    }

    private func avatarName(_ chat: ChatStore) -> String {
        let nickname = chat.state?.peer?.nickname ?? ""
        return nickname.isEmpty ? "聊" : String(nickname.prefix(1))
    }

    private func statusLine(_ chat: ChatStore) -> String {
        switch chat.connection {
        case .connected:
            return "你们的日常，随时聊聊"
        case .connecting:
            return "正在连接…"
        case .offline:
            return "实时连接中断，正在重连"
        }
    }

    private func errorBanner(_ chat: ChatStore) -> some View {
        ErrorBanner(message: chat.error, actionTitle: "重试", action: {
            if chat.initialized {
                Task { await chat.synchronize(app) }
            } else {
                Task { await chat.loadInitial(app) }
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

    // MARK: - 消息列表

    private func messageList(_ chat: ChatStore) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    loadOlderButton(chat, proxy: proxy)
                    if chat.messages.isEmpty && chat.pending.isEmpty {
                        emptyStart
                    }
                    ForEach(Array(chat.messages.enumerated()), id: \.element.id) { index, message in
                        ChatMessageRow(
                            message: message,
                            showsDayDivider: isNewDay(at: index, in: chat.messages),
                            isMine: message.senderId == chat.userId,
                            isReadByPeer: ChatSeq.compare(chat.state?.peerLastReadSeq ?? ChatSeq.zero,
                                                          message.seq) >= 0,
                            isFirstUnread: chat.firstUnread == message.seq,
                            isMineBubble: message.senderId == chat.userId,
                            onAcknowledge: {
                                acknowledge(message.seq)
                            },
                            onPreview: { attachment in
                                previewing = attachment
                            })
                    }
                    ForEach(chat.pending) { item in
                        ChatPendingMessageRow(
                            item: item,
                            onRetry: {
                                Task { await chat.send(app, existing: item) }
                            },
                            onEdit: {
                                chat.editFailed(item)
                            })
                    }
                    loadNewerButton(chat, proxy: proxy)
                }
                .padding(.horizontal, 18)
                .padding(.top, 14)
                // 底部留足避让：有未读时「↓ 查看未读消息」悬浮胶囊不再压住图片消息卡片
                .padding(.bottom, chat.unread > 0 ? 60 : 18)
            }
            .overlay(alignment: .bottom) {
                jumpToUnreadButton(chat, proxy: proxy)
            }
            .onChange(of: chat.initialized, initial: true) { _, value in
                if value {
                    position(chat, proxy: proxy)
                }
            }
            .onChange(of: chat.viewRevision) { _, _ in
                position(chat, proxy: proxy)
            }
            .onChange(of: chat.messages.last?.seq) { _, _ in
                if chat.followingLatest && !chat.hasNewer {
                    scrollToBottom(chat, proxy: proxy)
                }
            }
            .onChange(of: chat.pending.count) { _, _ in
                if chat.followingLatest {
                    scrollToBottom(chat, proxy: proxy)
                }
            }
        }
    }

    private func loadOlderButton(_ chat: ChatStore, proxy: ScrollViewProxy) -> some View {
        Group {
            if chat.hasOlder {
                Button {
                    Task { await loadOlder(chat, proxy: proxy) }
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

    private func loadNewerButton(_ chat: ChatStore, proxy: ScrollViewProxy) -> some View {
        Group {
            if chat.hasNewer {
                Button {
                    Task { await loadNewer(chat, proxy: proxy) }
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

    /// 「查看未读消息」浮动按钮：有未读且（没有更新的待拉取或首条未读已不在窗口内）
    @ViewBuilder
    private func jumpToUnreadButton(_ chat: ChatStore, proxy: ScrollViewProxy) -> some View {
        if chat.unread > 0 && (!chat.hasNewer || unreadOutsideWindow(chat)) && !chat.isLoading {
            Button {
                jumpToUnread(chat, proxy: proxy)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 12, weight: .medium))
                    Text("查看未读消息")
                        .font(.footnote)
                }
                .foregroundColor(Theme.primary)
                .glassCapsule()
            }
            .buttonStyle(.plain)
            .padding(.bottom, 12)
        }
    }

    /// 首条未读比窗口首条还早（窗口没拉到未读起点）
    private func unreadOutsideWindow(_ chat: ChatStore) -> Bool {
        guard let firstUnread = chat.state?.firstUnreadSeq, let first = chat.messages.first else {
            return false
        }
        return ChatSeq.compare(firstUnread, first.seq) < 0
    }

    private func isNewDay(at index: Int, in messages: [ChatMessage]) -> Bool {
        guard index > 0 else { return true }
        let previous = messages[index - 1].createdAt
        let current = messages[index].createdAt
        return LedgerDate.string(from: previous) != LedgerDate.string(from: current)
    }

    // MARK: - 滚动定位

    /// 打开 / 重新加载：有未读停在首条未读，否则贴底（对应 ChatPanel.vue 的 position）
    private func position(_ chat: ChatStore, proxy: ScrollViewProxy) {
        if let firstUnread = chat.firstUnread, chat.unread > 0 {
            proxy.scrollTo(firstUnread, anchor: .top)
            chat.followingLatest = false
        } else {
            scrollToBottom(chat, proxy: proxy)
            chat.followingLatest = true
        }
    }

    private func scrollToBottom(_ chat: ChatStore, proxy: ScrollViewProxy) {
        if let last = chat.messages.last {
            proxy.scrollTo(last.seq, anchor: .bottom)
        } else if let lastPending = chat.pending.last {
            proxy.scrollTo(lastPending.id, anchor: .bottom)
        }
    }

    /// 查看更早的消息：记住当前首条 seq，加载完成后把视图放回它（近似 Web 端 restoreAnchor）
    private func loadOlder(_ chat: ChatStore, proxy: ScrollViewProxy) async {
        let anchor = chat.messages.first?.seq
        chat.followingLatest = false
        await chat.loadOlder(app)
        if let anchor {
            proxy.scrollTo(anchor, anchor: .top)
        }
    }

    /// 继续阅读新消息：从阅读位置继续，而不是跳过长未读批次的末尾
    private func loadNewer(_ chat: ChatStore, proxy: ScrollViewProxy) async {
        let anchor = chat.messages.last?.seq
        await chat.loadNewer(app)
        if let anchor {
            proxy.scrollTo(anchor, anchor: .bottom)
        }
        chat.followingLatest = true
    }

    private func jumpToUnread(_ chat: ChatStore, proxy: ScrollViewProxy) {
        guard let target = chat.firstUnread else { return }
        if chat.messages.contains(where: { $0.seq == target }) {
            proxy.scrollTo(target, anchor: .top)
            chat.followingLatest = false
        } else {
            Task { await chat.loadInitial(app) }
        }
    }

    // MARK: - 已读上报

    private func acknowledge(_ seq: String) {
        lastAcknowledged = seq
        app.chat.acknowledge(cursor: seq)
    }

    /// 预览关闭后用「已看到」的 seq 重算游标（对应 Web 端 watch previewOpen → acknowledgeCursor）
    private func reacknowledge() {
        guard let seq = lastAcknowledged else { return }
        app.chat.acknowledge(cursor: seq)
    }

    // MARK: - 输入区

    /// 输入区：附件 + 输入框 + 发送整合为单行主栏，字数计数只在有草稿时出现，减少底栏占高
    private func composer(_ chat: ChatStore, draft: Binding<String>) -> some View {
        VStack(spacing: 9) {
            if !chat.attachmentDrafts.isEmpty {
                uploadList(chat)
            }
            HStack(alignment: .center, spacing: 8) {
                ChatAttachmentPicker(
                    disabled: !canPickAttachments(chat),
                    onError: { message in
                        chat.error = message
                    },
                    onFiles: { files in
                        Task { await chat.addAttachments(app, files: files) }
                    })
                TextField("和对方说点什么…", text: draft)
                    .submitLabel(.send)
                    .onSubmit {
                        sendDraft(chat)
                    }
                    .disabled(chat.state?.available != true)
                    .font(.subheadline)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Theme.insetBackground))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(Theme.border, lineWidth: 1)
                    )
                sendButton(chat)
            }
            if chat.draft.count > 0 {
                counter(chat)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(Theme.panel)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Theme.borderLight)
                .frame(height: 1)
        }
    }

    private func uploadList(_ chat: ChatStore) -> some View {
        VStack(spacing: 5) {
            ForEach(chat.attachmentDrafts) { draft in
                ChatUploadDraftRow(
                    draft: draft,
                    onRetry: {
                        Task { await chat.retryUpload(app, id: draft.uploadID) }
                    },
                    onRemove: {
                        chat.removeAttachment(id: draft.uploadID)
                    })
            }
        }
    }

    private func canPickAttachments(_ chat: ChatStore) -> Bool {
        chat.state?.available == true && chat.attachmentsEnabled && chat.attachmentDrafts.count < 5
    }

    /// 右下角计数：n/2000，超长变红（只在有草稿时显示）
    private func counter(_ chat: ChatStore) -> some View {
        let length = chat.draft.count
        return Text("\(String(length))/\(String(chat.maxDraftLength))")
            .font(.caption2)
            .monospacedDigit()
            .foregroundColor(length > chat.maxDraftLength ? Theme.danger : Theme.textMuted)
    }

    private func sendButton(_ chat: ChatStore) -> some View {
        Button {
            sendDraft(chat)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "paperplane.fill")
                    .font(.system(size: 13, weight: .medium))
                Text("发送")
                    .font(.footnote.weight(.semibold))
            }
            .foregroundStyle(Theme.onPrimary)
        }
        .buttonStyle(.glassProminent)
        .tint(Theme.primary)
        .disabled(!chat.canSend)
        .accessibilityLabel("发送消息")
    }

    private func sendDraft(_ chat: ChatStore) {
        Task { await chat.send(app) }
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
