import SwiftUI

// 任务 B9 · 聊天消息行（iMessage 风格改版）：
// 居中时间头（首条 / 跨日 / 间隔 > 5 分钟）、「以下为新消息」分隔、SYSTEM 居中卡片（机器人 /本月 回复）、
// 气泡（自己在右、对方在左，带平滑尾巴；同人 2 分钟内纵向收成一组，组内 3pt / 跨组 12pt）、
// 已读 / 已送达回执（只标两条：对方读到的最后一条自己消息、自己最后一条入库消息）。
// 长按气泡：复制内容 / 查看 / 分享；待确认气泡长按：重新发送 / 重新编辑 / 删除草稿。
// onAppear 把 seq 上报给 ChatStore（「亲眼看到」口径的已读游标）。
// 性能账本：分组、时间头在 ChatStore.merge 时预计算进 ChatMessageRowItem，列表滚动零日期解析；
// 回执锚点由 ChatMessageListView 在列表外 O(N) 算一次，不再逐行做 ChatSeq.compare。

/// 一条已入库消息的渲染输入：分隔 / 分组 / 时间头标记与文案在 merge 时一次性算好（纯函数，可测）
struct ChatMessageRowItem: Identifiable, Hashable, Sendable {
    let message: ChatMessage
    /// 首行或与上一条不是同一天时为 true
    let showsDayDivider: Bool
    /// 日头文案（仅分隔行非空）
    let dayLabel: String
    /// 气泡旁的时刻（HH:mm），左滑列表时露出
    let timeLabel: String
    /// 首条 / 跨日 / 与上一条间隔 > 5 分钟时为 true，行顶显示居中时间头
    let showsTimeHeader: Bool
    /// 时间头文案：首条或跨日 =「日头 + 时刻」；同日隔段 = 仅「时刻」
    let timeHeaderLabel: String
    /// 与上一条同一组（双方非 SYSTEM、同一发送者、同日、间隔 ≤ 2 分钟）
    let isGroupedWithPrevious: Bool
    /// 与下一条同一组（和 isGroupedWithPrevious 是同一组条件，反过来算）
    let isGroupedWithNext: Bool

    /// 同人同日消息合并为一条气泡链的最大间隔（秒）
    static let groupingInterval: TimeInterval = 120
    /// 超过该间隔重新显示时间头（秒）
    static let timeHeaderInterval: TimeInterval = 300

    var id: String { message.seq }

    /// 仅 buildRows 回填 isGroupedWithNext 用（字段全部是 let，整体重建）
    func withGroupedNext(_ value: Bool) -> ChatMessageRowItem {
        ChatMessageRowItem(
            message: message,
            showsDayDivider: showsDayDivider,
            dayLabel: dayLabel,
            timeLabel: timeLabel,
            showsTimeHeader: showsTimeHeader,
            timeHeaderLabel: timeHeaderLabel,
            isGroupedWithPrevious: isGroupedWithPrevious,
            isGroupedWithNext: value
        )
    }

    /// 纯函数：把消息数组铺成渲染输入（首行必有日期分隔；跨日切换处分隔）
    nonisolated static func buildRows(_ messages: [ChatMessage]) -> [ChatMessageRowItem] {
        var rows: [ChatMessageRowItem] = []
        var previousDay: String?
        var previousDate: Date?
        var previous: ChatMessage?
        for message in messages {
            let day = LedgerDate.string(from: message.createdAt)
            let showsDivider = previousDay != day
            let timeLabel = LedgerDate.clockTime(message.createdAt)
            let gap: TimeInterval
            if let previousDate {
                gap = message.createdAt.timeIntervalSince(previousDate)
            } else {
                gap = .infinity
            }
            // SYSTEM 卡片按普通消息的时间间隔处理，但分组要求双方都是普通消息；
            // gap < 0（时钟偏差 / 乱序到达）不分组
            let grouped = !message.isSystem
                && previous?.isSystem == false
                && previous?.senderId == message.senderId
                && !showsDivider
                && gap >= 0
                && gap <= ChatMessageRowItem.groupingInterval
            rows.append(ChatMessageRowItem(
                message: message,
                showsDayDivider: showsDivider,
                dayLabel: showsDivider ? LedgerDate.dayLabel(day) : "",
                timeLabel: timeLabel,
                showsTimeHeader: previous == nil || showsDivider
                    || gap > ChatMessageRowItem.timeHeaderInterval,
                timeHeaderLabel: showsDivider ? LedgerDate.dayLabel(day) + " " + timeLabel : timeLabel,
                isGroupedWithPrevious: grouped,
                isGroupedWithNext: false
            ))
            previousDay = day
            previousDate = message.createdAt
            previous = message
        }
        guard rows.count > 1 else {
            return rows
        }
        // isGroupedWithNext 与下一行的 isGroupedWithPrevious 是同一组条件，直接回填
        var result: [ChatMessageRowItem] = []
        result.reserveCapacity(rows.count)
        for index in 0..<(rows.count - 1) {
            result.append(rows[index].withGroupedNext(rows[index + 1].isGroupedWithPrevious))
        }
        result.append(rows[rows.count - 1])
        return result
    }
}

/// iMessage 风格气泡形状：18pt 连续圆角；showsTail 时底角带平滑小尾巴（自己在右下、对方在左下）。
/// InsettableShape：strokeBorder 要经过 inset(by:)，所以支持 insetAmount（规则 25：宿主声明成 some InsettableShape）。
struct ChatBubbleShape: InsettableShape {
    let isMine: Bool
    let showsTail: Bool
    var insetAmount: CGFloat = 0

    /// 尾巴的基准尺寸（pt）
    static let tailSize: CGFloat = 11

    func inset(by amount: CGFloat) -> ChatBubbleShape {
        var shape = self
        shape.insetAmount += amount
        return shape
    }

    func path(in rect: CGRect) -> Path {
        let frame = rect.insetBy(dx: insetAmount, dy: insetAmount)
        guard frame.width > 0, frame.height > 0 else { return Path() }
        let radius = min(18, frame.width / 2, frame.height / 2)
        let tail = min(ChatBubbleShape.tailSize, frame.height / 2, frame.width * 0.3)
        let minX = frame.minX
        let minY = frame.minY
        let maxX = frame.maxX
        let maxY = frame.maxY
        var path = Path()
        path.move(to: CGPoint(x: minX + radius, y: minY))
        path.addLine(to: CGPoint(x: maxX - radius, y: minY))
        // 右上角
        path.addRelativeArc(center: CGPoint(x: maxX - radius, y: minY + radius), radius: radius,
                            startAngle: .degrees(-90), delta: .degrees(90))
        if showsTail && isMine {
            // 右下尾巴：右缘下行 → 外凸弧线收进尖端 → 内凹弧线回到下缘
            path.addLine(to: CGPoint(x: maxX, y: maxY - tail))
            path.addQuadCurve(to: CGPoint(x: maxX - 1.5, y: maxY - 0.5),
                              control: CGPoint(x: maxX, y: maxY - tail * 0.65))
            path.addQuadCurve(to: CGPoint(x: maxX - tail, y: maxY),
                              control: CGPoint(x: maxX - tail * 0.45, y: maxY - tail * 0.55))
            path.addLine(to: CGPoint(x: minX + radius, y: maxY))
            // 左下角
            path.addRelativeArc(center: CGPoint(x: minX + radius, y: maxY - radius), radius: radius,
                                startAngle: .degrees(90), delta: .degrees(90))
        } else {
            path.addLine(to: CGPoint(x: maxX, y: maxY - radius))
            // 右下角
            path.addRelativeArc(center: CGPoint(x: maxX - radius, y: maxY - radius), radius: radius,
                                startAngle: .degrees(0), delta: .degrees(90))
            if showsTail {
                // 左下尾巴（对方）：下缘向左 → 内凹弧线收进尖端 → 外凸弧线回到左缘
                path.addLine(to: CGPoint(x: minX + tail, y: maxY))
                path.addQuadCurve(to: CGPoint(x: minX + 1.5, y: maxY - 0.5),
                                  control: CGPoint(x: minX + tail * 0.45, y: maxY - tail * 0.55))
                path.addQuadCurve(to: CGPoint(x: minX, y: maxY - tail),
                                  control: CGPoint(x: minX, y: maxY - tail * 0.65))
            } else {
                path.addLine(to: CGPoint(x: minX + radius, y: maxY))
                // 左下角
                path.addRelativeArc(center: CGPoint(x: minX + radius, y: maxY - radius), radius: radius,
                                    startAngle: .degrees(90), delta: .degrees(90))
            }
        }
        path.addLine(to: CGPoint(x: minX, y: minY + radius))
        // 左上角
        path.addRelativeArc(center: CGPoint(x: minX + radius, y: minY + radius), radius: radius,
                            startAngle: .degrees(180), delta: .degrees(90))
        path.closeSubpath()
        return path
    }
}

/// 左滑露出时刻的共享状态：偏移量收进独立小对象，拖动每帧只有「时刻」这个最小子视图
/// 失效重绘；列表 body 不再读它，回执锚点 / 首条未读前驱的 O(N) 预计算不会被逐帧拖着重算
@MainActor @Observable final class ChatTimeRevealState {
    /// 当前露出宽度（0…56pt）
    var offset: CGFloat = 0
    /// 拖动宽度收边：只允许向左露出（右拖平滑收回，不做负值位移）
    nonisolated static let maxReveal: CGFloat = 56

    nonisolated static func clampedOffset(_ translationWidth: CGFloat) -> CGFloat {
        max(0, min(ChatTimeRevealState.maxReveal, -translationWidth))
    }
}

/// 时刻标签（左滑露出）：独立子视图持有唯一的 offset 读取点，拖动帧不牵动整行。
/// 有效宽度 = 拖动实时值（@GestureState，取消自动归零）与松手回零动画值（共享 state）取大
@MainActor private struct ChatTimeRevealLabel: View {
    let item: ChatMessageRowItem
    let state: ChatTimeRevealState
    let liveOffset: Binding<CGFloat>

    private var offset: CGFloat {
        max(0, max(liveOffset.wrappedValue, state.offset))
    }

    var body: some View {
        Text(item.timeLabel)
            .font(.caption2)
            .monospacedDigit()
            .foregroundColor(Theme.textMuted)
            .padding(.leading, 8)
            .frame(width: offset, alignment: .trailing)
            .clipped()
            .padding(.bottom, 6)
            // 收起时（宽度 0）不占读屏焦点：时刻只在左滑露出时播报
            .accessibilityHidden(offset == 0)
    }
}

/// 一条已入库的消息（USER 或 SYSTEM）
@MainActor struct ChatMessageRow: View {
    let item: ChatMessageRowItem
    let isMine: Bool
    /// 对方已读到的最后一条自己消息是这条（气泡下显示「已读」）
    let isPeerReadReceipt: Bool
    /// 自己最后一条入库消息且还有未被读完的更晚消息（气泡下显示「已送达」）
    let isDelivered: Bool
    let isFirstUnread: Bool
    /// 左滑露出时刻的共享状态（读写都只在最小子视图内）
    let timeReveal: ChatTimeRevealState
    /// 左滑拖动中的实时宽度（列表层 @GestureState 经 Binding 传入；拖动取消自动归零）
    let liveRevealOffset: Binding<CGFloat>
    let groupedWithNext: Bool
    /// 当前用户 id（附件缓存 key；列表层传入标量，行内不读全局）
    let userId: Int
    let loadContent: ChatAttachmentContentLoader
    let onDownload: ChatAttachmentDownloader
    let onAcknowledge: () -> Void
    let onPreview: (ChatAttachment) -> Void
    /// 长按菜单「分享」：由列表把附件落盘后弹系统分享
    let onShare: () -> Void
    /// 长按菜单「复制」：粘贴板 + toast 在列表层统一处理（行内不再持有 AppModel）
    let onCopy: (String) -> Void

    private var message: ChatMessage { item.message }
    private var files: [ChatAttachment] { message.attachments ?? [] }

    /// 纯图片消息：无文字且附件全是图片（气泡瘦身为圆角缩略图，不再垫底色）
    private var pureImage: Bool {
        message.content.isEmpty && !files.isEmpty && files.allSatisfy { $0.image }
    }

    var body: some View {
        VStack(alignment: isMine ? .trailing : .leading, spacing: 0) {
            if item.showsTimeHeader {
                timeHeader
            }
            if isFirstUnread {
                newDivider
            }
            if message.isSystem {
                systemCard
                    .padding(.bottom, 12)
            } else {
                userContent
                    .contextMenu { contextMenuItems }
            }
        }
        .frame(maxWidth: .infinity, alignment: isMine ? .trailing : .leading)
        .onAppear {
            // SYSTEM 卡片与 Web 端一致不参与「亲眼看到」口径（无 data-chat-end）
            if !message.isSystem {
                onAcknowledge()
            }
        }
    }

    // MARK: - 时间头与新消息分隔

    /// 居中时间头：首条 / 跨日是「日头 + 时刻」，同日隔段只有「时刻」
    private var timeHeader: some View {
        Text(item.timeHeaderLabel)
            .font(.caption2)
            .monospacedDigit()
            .foregroundColor(Theme.textMuted)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.top, 8)
            .padding(.bottom, 8)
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

    // MARK: - 用户消息（气泡 + 回执 + 左滑时刻）

    @ViewBuilder
    private var userContent: some View {
        // 时刻统一在气泡右侧：自己的气泡随露出宽度整体左移，对方的在右侧留白里滑出
        HStack(alignment: .bottom, spacing: 0) {
            bubbleStack
            revealTime
        }
        .padding(isMine ? .leading : .trailing, 48)
        .padding(.bottom, groupedWithNext ? 3 : 12)
    }

    private var bubbleStack: some View {
        VStack(alignment: isMine ? .trailing : .leading, spacing: 2) {
            bubble
            if isMine, let receipt = receiptText {
                Text(receipt)
                    .font(.caption2)
                    .foregroundColor(isPeerReadReceipt ? Theme.primary : Theme.textMuted)
                    .padding(.horizontal, 4)
            }
        }
    }

    private var receiptText: String? {
        if isPeerReadReceipt {
            return "已读"
        }
        if isDelivered {
            return "已送达"
        }
        return nil
    }

    private var bubble: some View {
        Group {
            if pureImage {
                pureImageArea
            } else {
                filledBubble
            }
        }
    }

    /// 常规气泡：文字与附件一起装进 18pt 圆角气泡（组尾才带尾巴）
    private var filledBubble: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !message.content.isEmpty {
                Text(message.content)
                    .font(.subheadline)
                    .foregroundColor(isMine ? Theme.onPrimary : Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !files.isEmpty {
                ChatAttachmentsView(files: files, pureImage: false, onPrimarySurface: isMine,
                                    userId: userId, loadContent: loadContent, onDownload: onDownload,
                                    onPreview: onPreview)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(ChatBubbleShape(isMine: isMine, showsTail: !groupedWithNext)
            .fill(isMine ? Theme.primary : Theme.panel))
        .overlay(
            ChatBubbleShape(isMine: isMine, showsTail: !groupedWithNext)
                .strokeBorder(isMine ? Color.clear : Theme.borderLight, lineWidth: 1)
        )
    }

    /// 纯图片消息：直接 18pt 圆角缩略图（多张纵向 4pt 间距），没有文字气泡的底色和内边距
    private var pureImageArea: some View {
        ChatAttachmentsView(files: files, pureImage: true, onPrimarySurface: false,
                            userId: userId, loadContent: loadContent, onDownload: onDownload,
                            onPreview: onPreview)
    }

    /// 左滑露出的时刻：宽度随拖动增长（0 时整体收起，不占空间）
    private var revealTime: some View {
        ChatTimeRevealLabel(item: item, state: timeReveal, liveOffset: liveRevealOffset)
    }

    // MARK: - 长按菜单

    @ViewBuilder
    private var contextMenuItems: some View {
        if !message.content.isEmpty {
            Button {
                onCopy(message.content)
            } label: {
                Label("复制内容", systemImage: "doc.on.doc")
            }
        }
        if let imageFile = files.first(where: { $0.image }) {
            Button {
                onPreview(imageFile)
            } label: {
                Label("查看", systemImage: "photo")
            }
        }
        if !files.isEmpty {
            Button {
                onShare()
            } label: {
                Label("分享", systemImage: "square.and.arrow.up")
            }
        }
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

/// 待确认消息气泡：「发送中…」/「发送未完成 · 重新编辑」/「发送待确认 · 点击重试」；
/// 长按菜单：可重试 → 重新发送 / 删除草稿，不可重试 → 重新编辑 / 删除草稿
@MainActor struct ChatPendingMessageRow: View {
    let item: PendingMessage
    /// 当前用户 id 与附件加载闭包（缩略图渲染用；行内不持有 AppModel）
    let userId: Int
    let loadContent: ChatAttachmentContentLoader
    let onDownload: ChatAttachmentDownloader
    let onRetry: () -> Void
    let onEdit: () -> Void
    /// 清除这条失败草稿（ChatStore.discardFailed）
    let onDiscard: () -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 0) {
            bubble
            meta
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.bottom, 14)
        .opacity(0.8)
        .contextMenu { menuItems }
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
                ChatAttachmentsView(files: item.attachments, pureImage: false, onPrimarySurface: true,
                                    userId: userId, loadContent: loadContent, onDownload: onDownload,
                                    onPreview: { _ in })
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(ChatBubbleShape(isMine: true, showsTail: true).fill(Theme.primary))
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
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundColor(Theme.danger)
            .padding(.top, 0)
            .padding(.horizontal, 3)
            .accessibilityHint(item.error ?? "")
        } else {
            Button(action: onRetry) {
                Text("发送待确认 · 点击重试")
                    .font(.caption2)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundColor(Theme.danger)
            .padding(.top, 0)
            .padding(.horizontal, 3)
            .accessibilityHint(item.error ?? "")
        }
    }

    @ViewBuilder
    private var menuItems: some View {
        if item.status == .failed {
            if item.retryable {
                Button {
                    onRetry()
                } label: {
                    Label("重新发送", systemImage: "arrow.clockwise")
                }
            } else {
                Button {
                    onEdit()
                } label: {
                    Label("重新编辑", systemImage: "pencil")
                }
            }
            Button {
                onDiscard()
            } label: {
                Label("删除草稿", systemImage: "trash")
            }
        }
    }
}
