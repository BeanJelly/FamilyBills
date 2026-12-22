import Foundation

// ChatStore 消息收发与已读回执扩展（从 ChatStore.swift 拆分，逻辑保持完全一致）

extension ChatStore {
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

    /// 重算已读游标（Web 端 acknowledgeCursor 的扫描部分）。
    /// 非私有：hide()/pause() 清 seen / 翻转 open、active 之前必须先跑一次，防丢已读
    func flushVisibleRead() {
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

    /// 关面板 / 退后台的兜底：取消防抖计时器、把「已亲眼看到」的游标落进 readTarget，
    /// 有未上报的已读就触发一次有界的尽力上报——不依赖 open / active（随后即翻转），
    /// 代数守卫防换号后拿旧身份上报
    func suspendReadReporting() {
        readTimerTask?.cancel()
        readTimerTask = nil
        flushVisibleRead()
        guard !readTask else { return }
        guard ChatSeq.compare(readTarget, state?.lastReadSeq ?? ChatSeq.zero) > 0 else { return }
        let rev = generation
        Task { [weak self] in
            await self?.flushReadOnSuspend(rev: rev)
        }
    }

    /// suspendReadReporting 的上报段：只发一次，失败不再重试（readTarget 保留，下次面板打开 / 轮询再追）
    private func flushReadOnSuspend(rev: Int) async {
        guard rev == generation, let userId else { return }
        guard ChatSeq.compare(readTarget, state?.lastReadSeq ?? ChatSeq.zero) > 0 else { return }
        do {
            let next = try await chat.markRead(user: userId, lastReadSeq: readTarget)
            if rev == generation {
                try? applyState(next)
            }
        } catch {
            // 尽力而为：失败保留 readTarget，下次 flushRead / 轮询会再试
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
            // 草稿缩略图随发送一起出缓存：draft-<上传ID> 键不再驻留内存
            for draftItem in attachmentDrafts {
                ChatImageThumbnail.evictDraftThumbnail(uploadID: draftItem.uploadID)
            }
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
                // 410 / 413 / 415 / 422 是内容或附件本身的问题（过期 / 超限 / 类型不符 / 校验失败）：
                // 重发只会再失败一次，直接标记不可重试引导用户重新编辑
                pending[index].retryable = ![400, 403, 404, 409, 410, 413, 415, 422].contains(status)
                if apiError?.code == "CHAT_ATTACHMENT_UNAVAILABLE" {
                    pending[index].retryable = false
                }
                pending[index].error = APIError.message(error)
                setLocalError(apiError?.code == "CHAT_ATTACHMENT_UNAVAILABLE"
                    ? "附件已过期或不可用，请重新选择附件发送"
                    : (pending[index].retryable
                        ? "发送结果待确认，请点击消息重试；不会重复发送"
                        : "发送未完成，请长按这条消息重新编辑"))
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
    /// internal：canSend（ChatStore.swift）按同一口径判长度
    func normalizedContent(_ raw: String) -> String {
        let unified = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        return unified.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func newRequestID() -> String {
        UUID().uuidString.lowercased()
    }
}
