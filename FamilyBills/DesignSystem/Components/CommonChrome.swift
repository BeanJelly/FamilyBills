import SwiftUI

/// 分区标题（统一替代多处复制的 `sectionHeader(_:caption:)`）
@MainActor struct SectionHeader: View {
    let title: String
    var caption: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.textHeading)
            if let caption, !caption.isEmpty {
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
            }
        }
    }
}

/// 表单 Sheet 底部「取消 / 保存」操作栏（统一 8 个编辑 Sheet 的 safeAreaInset 底部栏）
@MainActor struct SheetActionBar: View {
    var cancelTitle: String = "取消"
    var saveTitle: String = "保存"
    var isSaving: Bool = false
    var isSaveDisabled: Bool = false
    let onCancel: () -> Void
    let onSave: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(cancelTitle, action: onCancel)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Theme.text)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(
                    RoundedRectangle(cornerRadius: Theme.chipRadius, style: .continuous)
                        .fill(Theme.panel)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.chipRadius, style: .continuous)
                        .strokeBorder(Theme.border, lineWidth: 1)
                )
                .disabled(isSaving)

            Button(action: onSave) {
                HStack(spacing: 6) {
                    if isSaving {
                        ProgressView()
                            .controlSize(.small)
                            .tint(Theme.onPrimary)
                    }
                    Text(saveTitle)
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(Theme.onPrimary)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(
                    RoundedRectangle(cornerRadius: Theme.chipRadius, style: .continuous)
                        .fill(Theme.primary)
                )
                .opacity(isSaving || isSaveDisabled ? 0.6 : 1)
            }
            .buttonStyle(.plain)
            .disabled(isSaving || isSaveDisabled)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Theme.panel.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) {
            Divider().overlay(Theme.border)
        }
    }
}

/// 带忙碌态指示器的异步主/次操作按钮（替代 StatementSheet 与 ReceivableDetailSheet 的全局/重复按钮函数）
enum AsyncActionButtonStyle: Hashable, Sendable {
    case primary
    case secondary
    case destructive
}

@MainActor struct AsyncActionButton: View {
    let title: String
    var systemImage: String? = nil
    var style: AsyncActionButtonStyle = .primary
    var busy: Bool = false
    var disabled: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if busy {
                    ProgressView()
                        .controlSize(.small)
                        .tint(foreground)
                } else if let systemImage {
                    Image(systemName: systemImage)
                        .font(.subheadline.weight(.semibold))
                }
                Text(title)
                    .font(.subheadline.weight(.semibold))
            }
            .foregroundStyle(foreground)
            .frame(maxWidth: .infinity, minHeight: 44)
            .padding(.horizontal, 14)
            .background(
                RoundedRectangle(cornerRadius: Theme.chipRadius, style: .continuous)
                    .fill(background)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.chipRadius, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: style == .secondary ? 1 : 0)
            )
            .opacity(busy || disabled ? 0.6 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(busy || disabled)
    }

    private var foreground: Color {
        switch style {
        case .primary: return Theme.onPrimary
        case .secondary: return Theme.text
        case .destructive: return Theme.danger
        }
    }

    private var background: Color {
        switch style {
        case .primary: return Theme.primary
        case .secondary: return Theme.panel
        case .destructive: return Theme.dangerBackground
        }
    }

    private var borderColor: Color {
        style == .secondary ? Theme.border : .clear
    }
}
