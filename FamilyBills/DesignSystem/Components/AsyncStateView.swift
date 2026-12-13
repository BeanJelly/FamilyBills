import SwiftUI

// 任务 A4 · 页面状态三件套（移植 Web 端 components/AsyncState.vue、PageSkeleton.vue）

/// 空态 / 错误态 / 加载态：图标 + 标题 + 说明 + 可选操作按钮
@MainActor struct AsyncStateView: View {
    enum Kind { case empty, error, loading }

    private let kind: Kind
    private let title: String
    private let message: String?
    private let actionTitle: String?
    private let busy: Bool
    private let action: (() -> Void)?

    init(kind: Kind = .empty, title: String, message: String? = nil,
         actionTitle: String? = nil, busy: Bool = false, action: (() -> Void)? = nil) {
        self.kind = kind
        self.title = title
        self.message = message
        self.actionTitle = actionTitle
        self.busy = busy
        self.action = action
    }

    var body: some View {
        VStack(spacing: 12) {
            iconBadge
            Text(title)
                .font(.headline)
                .foregroundColor(Theme.textHeading)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let message {
                Text(message)
                    .font(.subheadline)
                    .foregroundColor(Theme.textMuted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let actionTitle, action != nil {
                actionButton(actionTitle)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, minHeight: 220, alignment: .center)
        // .contain 而不是 .combine：组合成一个元素会让操作按钮失去独立焦点，
        // VoiceOver 用户只能听到整段文字却无法直接触发「重试」
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var iconBadge: some View {
        ZStack {
            Circle()
                .fill(Theme.subtleBackground)
            switch kind {
            case .loading:
                ProgressView()
            case .error:
                Image(systemName: "wifi.slash")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundColor(Theme.danger)
            case .empty:
                Image(systemName: "book.closed")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundColor(Theme.textSecondary)
            }
        }
        .frame(width: 64, height: 64)
    }

    private func actionButton(_ title: String) -> some View {
        Button {
            action?()
        } label: {
            HStack(spacing: 8) {
                if busy {
                    ProgressView()
                        .controlSize(.small)
                }
                Text(busy ? "正在连接…" : title)
            }
        }
        .buttonStyle(.glass)
        .disabled(busy)
    }
}

/// 行内错误 / 离线提示条（暖色底 + 可选「重试」）
@MainActor struct ErrorBanner: View {
    private let message: String
    private let actionTitle: String?
    private let action: (() -> Void)?

    init(message: String, actionTitle: String? = nil, action: (() -> Void)? = nil) {
        self.message = message
        self.actionTitle = actionTitle
        self.action = action
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "wifi.slash")
                .foregroundColor(Theme.danger)
            Text(message)
                .font(.footnote)
                .foregroundColor(Theme.textHeading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let actionTitle, action != nil {
                Button {
                    action?()
                } label: {
                    Text(actionTitle)
                        .font(.footnote)
                        .fontWeight(.semibold)
                        .padding(.horizontal, 8)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundColor(Theme.primary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: Theme.chipRadius)
                .fill(Theme.warmBackground)
        )
        // 同 AsyncStateView：保留「重试」按钮的独立可聚焦性
        .accessibilityElement(children: .contain)
    }
}

/// 列表骨架屏：圆形 + 两条灰条 + 右侧数字条
@MainActor struct SkeletonListView: View {
    private let rows: Int

    init(rows: Int = 5) {
        self.rows = rows
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(0..<max(rows, 0), id: \.self) { _ in
                row
            }
        }
        .redacted(reason: .placeholder)
        .accessibilityHidden(true)
    }

    private var row: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(Theme.subtleBackground)
                .frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 8) {
                RoundedRectangle(cornerRadius: 4)
                    .fill(Theme.subtleBackground)
                    .frame(height: 12)
                    .frame(maxWidth: 132, alignment: .leading)
                RoundedRectangle(cornerRadius: 4)
                    .fill(Theme.subtleBackground)
                    .frame(height: 10)
                    .frame(maxWidth: 196, alignment: .leading)
            }
            Spacer(minLength: 8)
            RoundedRectangle(cornerRadius: 4)
                .fill(Theme.subtleBackground)
                .frame(width: 64, height: 12)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}
