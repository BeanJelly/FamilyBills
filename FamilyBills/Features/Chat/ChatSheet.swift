import SwiftUI

// 任务 B9 · 家庭聊天根级 Sheet（移植 ChatPanel.vue）：
// 头部（对方头像 + 昵称 + 连接状态行）、错误重试条、加载 / 未配对空态、消息列表（倒着读：
// 顶部「查看更早的消息」、日期分隔、「以下为新消息」、气泡、待确认气泡、底部「继续阅读新消息」）、
// 「查看未读消息」浮动按钮、输入区（待发送附件 + 输入框 + 附件选择 + 发送）。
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
            await app.chat.show(app)
        }
        .onDisappear {
            // 手势下拉关闭根级 Sheet 时 close() 不会执行：这里兜底 chat.hide()
            app.chat.hide()
        }
    }

    // MARK: - 头部

    private var headerTitle: some View {
        HStack(spacing: 10) {
            AvatarView(name: avatarName, tone: .partner, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(peerName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(Theme.text)
                    .lineLimit(1)
                Text(statusLine)
                    .font(.caption2)
                    .foregroundColor(Theme.textMuted)
                    .lineLimit(1)
            }
        }
    }

    private var peerName: String {
        let nickname = app.chat.state?.peer?.nickname ?? ""
        return nickname.isEmpty ? "家庭聊天" : nickname
    }

    private var avatarName: String {
        let nickname = app.chat.state?.peer?.nickname ?? ""
        return nickname.isEmpty ? "聊" : String(nickname.prefix(1))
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

    private var errorBanner: some View {
        ErrorBanner(message: app.chat.error, actionTitle: "重试", action: {
            if app.chat.initialized {
                Task { await app.chat.synchronize(app) }
            } else {
                Task { await app.chat.loadInitial(app) }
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

/// 消息列表：只读 store 的消息 / 分页 / 未读状态，绝不读 draft / attachmentDrafts——
/// 打字与上传进度不再让几百条消息行重算（日期分隔与时刻已由 store 预计算进 messageRows）。
@MainActor private struct ChatMessageListView: View {
    @Environment(AppModel.self) private var app
    let chat: ChatStore
    @State private var previewing: ChatAttachment?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    loadOlderButton(proxy)
                    if chat.messageRows.isEmpty && chat.pending.isEmpty {
                        emptyStart
                    }
                    ForEach(chat.messageRows) { item in
                        ChatMessageRow(
                            item: item,
                            isMine: item.message.senderId == chat.userId,
                            isReadByPeer: ChatSeq.compare(chat.state?.peerLastReadSeq ?? ChatSeq.zero,
                                                          item.message.seq) >= 0,
                            isFirstUnread: chat.firstUnread == item.message.seq,
                            isMineBubble: item.message.senderId == chat.userId,
                            onAcknowledge: {
                                chat.acknowledge(cursor: item.message.seq)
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
                    loadNewerButton(proxy)
                }
                .padding(.horizontal, 18)
                .padding(.top, 14)
                // 底部留足避让：有未读时「↓ 查看未读消息」悬浮胶囊不再压住图片消息卡片
                .padding(.bottom, chat.unread > 0 ? 60 : 18)
            }
            .overlay(alignment: .bottom) {
                jumpToUnreadButton(proxy)
            }
            // 下滑收起键盘：聊天输入是单手高频操作，不把手伸到角落找收起键
            .scrollDismissesKeyboard(.interactively)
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

    /// 「查看未读消息」浮动按钮：有未读且（没有更新的待拉取或首条未读已不在窗口内）
    @ViewBuilder
    private func jumpToUnreadButton(_ proxy: ScrollViewProxy) -> some View {
        if chat.unread > 0 && (!chat.hasNewer || unreadOutsideWindow) && !chat.isLoading {
            Button {
                jumpToUnread(proxy)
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
    private var unreadOutsideWindow: Bool {
        guard let firstUnread = chat.state?.firstUnreadSeq, let first = chat.messages.first else {
            return false
        }
        return ChatSeq.compare(firstUnread, first.seq) < 0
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
        await chat.loadOlder(app)
        if let anchor {
            proxy.scrollTo(anchor, anchor: .top)
        }
    }

    /// 继续阅读新消息：从阅读位置继续，而不是跳过长未读批次的末尾
    private func loadNewer(_ proxy: ScrollViewProxy) async {
        let anchor = chat.messages.last?.seq
        await chat.loadNewer(app)
        if let anchor {
            proxy.scrollTo(anchor, anchor: .bottom)
        }
        chat.followingLatest = true
    }

    private func jumpToUnread(_ proxy: ScrollViewProxy) {
        guard let target = chat.firstUnread else { return }
        if chat.messages.contains(where: { $0.seq == target }) {
            proxy.scrollTo(target, anchor: .top)
            chat.followingLatest = false
        } else {
            Task { await chat.loadInitial(app) }
        }
    }
}

/// 输入区：只读 draft / attachmentDrafts / canSend——打字与上传进度只失效这一小块。
/// 输入框 + 待发送附件 + 附件选择 + 发送整合为单行主栏，字数计数只在有草稿时出现，减少底栏占高。
@MainActor private struct ChatComposerView: View {
    @Environment(AppModel.self) private var app
    let chat: ChatStore
    /// 发送轻触觉（本地计数；ChatStore 无发送信号）
    @State private var sendTick = 0

    var body: some View {
        @Bindable var chat = chat
        VStack(spacing: 9) {
            if !chat.attachmentDrafts.isEmpty {
                uploadList
            }
            HStack(alignment: .bottom, spacing: 8) {
                ChatAttachmentPicker(
                    disabled: !canPickAttachments,
                    onError: { message in
                        chat.error = message
                    },
                    onFiles: { files in
                        Task { await chat.addAttachments(app, files: files) }
                    })
                TextField("和对方说点什么…", text: $chat.draft, axis: .vertical)
                    .lineLimit(1...4)
                    .submitLabel(.send)
                    .onSubmit {
                        sendDraft()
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
                sendButton
            }
            if chat.draft.count > 0 {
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
    }

    private var uploadList: some View {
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

    private var canPickAttachments: Bool {
        chat.state?.available == true && chat.attachmentsEnabled && chat.attachmentDrafts.count < 5
    }

    /// 右下角计数：n/2000，超长变红（只在有草稿时显示）
    private var counter: some View {
        let length = chat.draft.count
        return Text("\(String(length))/\(String(chat.maxDraftLength))")
            .font(.caption2)
            .monospacedDigit()
            .foregroundColor(length > chat.maxDraftLength ? Theme.danger : Theme.textMuted)
    }

    /// 圆形发送钮：38pt 视觉装进 44pt 命中区，多行输入时不再占一整条横排
    private var sendButton: some View {
        Button {
            sendDraft()
        } label: {
            Image(systemName: "arrow.up")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.onPrimary)
                .frame(width: 38, height: 38)
        }
        .buttonStyle(.glassProminent)
        .tint(Theme.primary)
        .clipShape(Circle())
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
        .disabled(!chat.canSend)
        .accessibilityLabel("发送消息")
    }

    private func sendDraft() {
        sendTick += 1
        Task { await chat.send(app) }
    }
}
