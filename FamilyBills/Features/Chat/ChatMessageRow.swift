import SwiftUI

// 任务 B9 · 聊天消息行（移植 ChatPanel.vue 的模板分支）：
// 日期分隔、「以下为新消息」分隔、SYSTEM 居中卡片（机器人 /本月 回复，无头像与已读回执）、
// 气泡（自己在右、对方在左）+ 元信息（时间 / 已读回执）、底部待确认气泡。
// onAppear 把 seq 上报给 ChatStore（「亲眼看到」口径的已读游标）。
// 性能账本：日期分隔与时刻文案由 ChatStore.merge 时预计算成 ChatMessageRowItem，
// 300 行列表滚动不再逐行解析日期字符串。

/// 一条已入库消息的渲染输入：分隔标记与文案在 merge 时一次性算好（纯函数，可测）
struct ChatMessageRowItem: Identifiable, Hashable, Sendable {
    let message: ChatMessage
    /// 首行或与上一条不是同一天时为 true
    let showsDayDivider: Bool
    /// 日头文案（仅分隔行非空）
    let dayLabel: String
    /// 气泡下方时刻（HH:mm）
    let timeLabel: String

    var id: String { message.seq }

    /// 纯函数：把消息数组铺成渲染输入（首行必有日期分隔；跨日切换处分隔）
    nonisolated static func buildRows(_ messages: [ChatMessage]) -> [ChatMessageRowItem] {
        var rows: [ChatMessageRowItem] = []
        var previousDay: String?
        for message in messages {
            let day = LedgerDate.string(from: message.createdAt)
            let showsDivider = previousDay != day
            rows.append(ChatMessageRowItem(
                message: message,
                showsDayDivider: showsDivider,
                dayLabel: showsDivider ? LedgerDate.dayLabel(day) : "",
                timeLabel: LedgerDate.clockTime(message.createdAt)
            ))
            previousDay = day
        }
        return rows
    }
}

/// 一条已入库的消息（USER 或 SYSTEM）
@MainActor struct ChatMessageRow: View {
    let item: ChatMessageRowItem
    let isMine: Bool
    /// 对方已读到这条（ChatSeq.compare(peerLastReadSeq, seq) >= 0）
    let isReadByPeer: Bool
    let isFirstUnread: Bool
    /// 附件放在自己（主色）气泡上时用 onPrimary 配色
    let isMineBubble: Bool
    let onAcknowledge: () -> Void
    let onPreview: (ChatAttachment) -> Void

    private var message: ChatMessage { item.message }

    var body: some View {
        VStack(alignment: isMine ? .trailing : .leading, spacing: 0) {
            if item.showsDayDivider {
                dayDivider
            }
            if isFirstUnread {
                newDivider
            }
            if message.isSystem {
                systemCard
            } else {
                bubble
                meta
            }
        }
        .frame(maxWidth: .infinity, alignment: isMine ? .trailing : .leading)
        // 消息与下方时间戳 / 下一条消息之间留出间距
        .padding(.bottom, 14)
        .onAppear {
            // SYSTEM 卡片与 Web 端一致不参与「亲眼看到」口径（无 data-chat-end）
            if !message.isSystem {
                onAcknowledge()
            }
        }
    }

    // MARK: - 分隔

    private var dayDivider: some View {
        Text(item.dayLabel)
            .font(.caption2)
            .monospacedDigit()
            .foregroundColor(Theme.textMuted)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.top, 12)
            .padding(.bottom, 18)
    }

    private var newDivider: some View {
        HStack(spacing: 10) {
            Rectangle()
                .fill(Theme.borderStrong)
                .frame(height: 1)
            Text("以下为新消息")
                .font(.caption2)
                .foregroundColor(Theme.primary)
                .lineLimit(1)
            Rectangle()
                .fill(Theme.borderStrong)
                .frame(height: 1)
        }
        .padding(.vertical, 14)
    }

    // MARK: - 气泡

    private var bubble: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !message.content.isEmpty {
                Text(message.content)
                    .font(.subheadline)
                    .foregroundColor(isMine ? Theme.onPrimary : Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let files = message.attachments, !files.isEmpty {
                ChatAttachmentsView(files: files, onPrimarySurface: isMineBubble, onPreview: onPreview)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(bubbleShape.fill(isMine ? Theme.primary : Theme.panel))
        .overlay(
            bubbleShape.strokeBorder(isMine ? Color.clear : Theme.borderLight, lineWidth: 1)
        )
        // 限制气泡最大宽度，符合原生 IM 的阅读宽度
        .padding(isMine ? .leading : .trailing, 48)
    }

    /// 自己的气泡在右、尖角在右下；对方的在左、尖角在左下（对应 Web 端 17/5px 圆角）；
    /// strokeBorder 是 InsettableShape 的方法，所以要声明成 some InsettableShape
    private var bubbleShape: some InsettableShape {
        UnevenRoundedRectangle(
            topLeadingRadius: 17,
            bottomLeadingRadius: isMine ? 17 : 5,
            bottomTrailingRadius: isMine ? 5 : 17,
            topTrailingRadius: 17,
            style: .continuous
        )
    }

    private var meta: some View {
        HStack(spacing: 7) {
            Text(item.timeLabel)
                .font(.caption2)
                .monospacedDigit()
                .foregroundColor(Theme.textMuted)
            if isMine {
                HStack(spacing: 3) {
                    if isReadByPeer {
                        Image(systemName: "checkmark.circle")
                            .font(.system(size: 10, weight: .medium))
                    }
                    Text(isReadByPeer ? "已读" : "未读")
                }
                .font(.caption2)
                .foregroundColor(isReadByPeer ? Theme.primary : Theme.textMuted)
            }
        }
        .padding(.top, 5)
        .padding(.horizontal, 3)
    }

    // MARK: - SYSTEM 卡片

    private var systemCard: some View {
        Text(message.content)
            .font(.caption)
            .monospacedDigit()
            .privacyRedacted()
            .foregroundColor(Theme.textSecondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 11).fill(Theme.subtleBackground))
            .overlay(
                RoundedRectangle(cornerRadius: 11)
                    .strokeBorder(Theme.borderStrong, style: StrokeStyle(lineWidth: 1, dash: [4]))
            )
            .padding(.vertical, 6)
    }
}

/// 待确认消息气泡：「发送中…」/「发送未完成 · 重新编辑」/「发送待确认 · 点击重试」
@MainActor struct ChatPendingMessageRow: View {
    let item: PendingMessage
    let onRetry: () -> Void
    let onEdit: () -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 0) {
            bubble
            meta
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.bottom, 14)
        .opacity(0.8)
    }

    private var bubble: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !item.content.isEmpty {
                Text(item.content)
                    .font(.subheadline)
                    .foregroundColor(Theme.onPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !item.attachments.isEmpty {
                ChatAttachmentsView(files: item.attachments, onPrimarySurface: true,
                                    onPreview: { _ in })
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(
            UnevenRoundedRectangle(
                topLeadingRadius: 17,
                bottomLeadingRadius: 17,
                bottomTrailingRadius: 5,
                topTrailingRadius: 17,
                style: .continuous
            )
            .fill(Theme.primary)
        )
        .padding(.leading, 48)
    }

    @ViewBuilder
    private var meta: some View {
        if item.status == .sending {
            Text("发送中…")
                .font(.caption2)
                .foregroundColor(Theme.textMuted)
                .padding(.top, 5)
                .padding(.horizontal, 3)
        } else if item.retryable == false {
            Button(action: onEdit) {
                Text("发送未完成 · 重新编辑")
                    .font(.caption2)
                    .frame(minHeight: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundColor(Theme.danger)
            .padding(.top, 5)
            .padding(.horizontal, 3)
            .accessibilityHint(item.error ?? "")
        } else {
            Button(action: onRetry) {
                Text("发送待确认 · 点击重试")
                    .font(.caption2)
                    .frame(minHeight: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundColor(Theme.danger)
            .padding(.top, 5)
            .padding(.horizontal, 3)
            .accessibilityHint(item.error ?? "")
        }
    }
}
