import SwiftUI

// 任务 B1 · 账单页的三块增强条：月度对账单入口（移植 .statement-strip）、
// 本地待同步 / 失败卡（移植 .pending-strip）、新家庭上手引导卡（移植 .onboard-card）。

/// 月度对账单入口条：只在已结束月份出现；已生成显示确认进度（OPEN 带红点），未生成提供一键生成
@MainActor struct StatementStrip: View {
    /// nil = 该月还没有对账单
    let row: StatementRow?
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: "doc.text")
                    .font(.footnote.weight(.medium))
                    .foregroundColor(Theme.primary)
                Text(title)
                    .font(.footnote)
                    .foregroundColor(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if row?.status == APIConstants.statementOpen {
                    Circle()
                        .fill(Theme.danger)
                        .frame(width: 7, height: 7)
                }
                Spacer(minLength: 12)
                Text(actionLabel)
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(Theme.primary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 9)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .cardSurface(radius: Theme.cardRadius)
    }

    private var title: String {
        guard let row else { return "该月还没有对账单" }
        if row.status == APIConstants.statementClosed { return "该月已对清" }
        return "对账单待确认 \(String(row.confirmedCount))/\(String(row.memberCount))"
    }

    private var actionLabel: String {
        row == nil ? "生成对账单" : "查看对账单"
    }
}

/// 本地待同步条：待同步笔数 / 金额、前 3 条明细与失败卡（「知道了」逐条消掉）
@MainActor struct PendingWritesStrip: View {
    /// 前 3 条待同步项
    let items: [QueuedWrite]
    let failures: [QueuedFailure]
    let pendingCount: Int
    /// 待同步金额合计（entry 类）
    let pendingTotal: Decimal
    /// 离线中（offlineSince != nil）：不提供「立即同步」
    let offline: Bool
    let isSyncing: Bool
    let onSync: () -> Void
    let onDismissFailure: (QueuedFailure) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 10) {
                Text(headline)
                    .font(.footnote)
                    .monospacedDigit()
                    .privacyRedacted()
                    .foregroundColor(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                if !offline && pendingCount > 0 {
                    Button {
                        onSync()
                    } label: {
                        Text(isSyncing ? "同步中…" : "立即同步")
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(Theme.primary)
                    .disabled(isSyncing)
                }
            }
            ForEach(items) { item in
                HStack(alignment: .center, spacing: 10) {
                    Text(rowText(item))
                        .font(.caption)
                        .monospacedDigit()
                        .privacyRedacted()
                        .foregroundColor(Theme.textSecondary.opacity(0.85))
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text("待同步")
                        .font(.caption2)
                        .foregroundColor(Theme.textMuted)
                }
            }
            ForEach(failures) { failure in
                HStack(alignment: .center, spacing: 10) {
                    Text((failure.item.kind == .transfer ? "转账" : "账目") + "同步失败：" + failure.message)
                        .font(.caption)
                        .foregroundColor(Theme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button {
                        onDismissFailure(failure)
                    } label: {
                        Text("知道了")
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(Theme.danger)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.chipRadius)
                .fill(Theme.warmBackground)
        )
    }

    private var headline: String {
        var text = "本地待同步 \(String(pendingCount)) 笔"
        if pendingTotal != 0 {
            text += " · ¥" + Money.format(pendingTotal)
        }
        if offline {
            text += "（离线中）"
        }
        return text
    }

    private func rowText(_ item: QueuedWrite) -> String {
        let kind: String
        if item.kind == .transfer {
            kind = "转账"
        } else {
            kind = item.entryType == "INCOME" ? "收入" : "支出"
        }
        let amount = Money.parse(item.amount) ?? 0
        let note = item.note.isEmpty ? "" : " " + item.note
        return kind + " ¥" + Money.format(amount) + note
    }
}

/// 新家庭上手引导卡：fresh 家庭且未跳过时出现；记下第一笔后服务端 fresh 变 false，卡片自然消失
@MainActor struct OnboardingCard: View {
    let familyName: String
    let onRenameFamily: () -> Void
    let onFirstEntry: () -> Void
    let onInvite: () -> Void
    let onDemo: () -> Void
    let onSkip: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(familyName + "，欢迎")
                    .font(.headline)
                    .foregroundColor(Theme.textHeading)
                    .fixedSize(horizontal: false, vertical: true)
                Text("三步开始：改个家庭名、记下第一笔、请对方进来。")
                    .font(.footnote)
                    .foregroundColor(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 8) {
                // 375pt 屏一行放不下五个胶囊：放不下时自动落到两行排布，不再截断
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        chip("改家庭名", style: .normal, action: onRenameFamily)
                        chip("记第一笔", style: .primary, action: onFirstEntry)
                        chip("邀请对方", style: .normal, action: onInvite)
                        chip("先看看示例", style: .ghost, action: onDemo)
                        skipChip(action: onSkip)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            chip("改家庭名", style: .normal, action: onRenameFamily)
                            chip("记第一笔", style: .primary, action: onFirstEntry)
                            chip("邀请对方", style: .normal, action: onInvite)
                        }
                        HStack(spacing: 8) {
                            chip("先看看示例", style: .ghost, action: onDemo)
                            skipChip(action: onSkip)
                        }
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }

    private enum ChipStyle { case normal, primary, ghost }

    private func chip(_ title: String, style: ChipStyle, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.footnote)
                .foregroundColor(foreground(style))
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .background(Capsule().fill(background(style)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    /// 「跳过引导」胶囊：与 chip 同款 44pt 热区
    private func skipChip(action: @escaping () -> Void) -> some View {
        Button {
            action()
        } label: {
            Text("跳过引导")
                .font(.footnote)
                .foregroundColor(Theme.textMuted)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .frame(minHeight: 44)
                .background(Capsule().fill(Theme.subtleBackground.opacity(0.6)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func foreground(_ style: ChipStyle) -> Color {
        switch style {
        case .primary: return Theme.primary
        case .normal: return Theme.text
        case .ghost: return Theme.textSecondary
        }
    }

    private func background(_ style: ChipStyle) -> Color {
        switch style {
        case .primary: return Theme.primarySoft
        case .normal: return Theme.subtleBackground
        case .ghost: return Theme.subtleBackground.opacity(0.6)
        }
    }
}
