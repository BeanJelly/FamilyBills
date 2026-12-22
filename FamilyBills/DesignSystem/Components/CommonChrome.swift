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

/// 表单 Sheet 底部「取消 / 保存」操作栏（统一各编辑 Sheet 的 safeAreaInset 底部栏）：
/// 实底 pageBackground + 顶部细线；取消 = 玻璃次按钮，保存 = 玻璃主按钮（与全 App 按钮一致）
@MainActor struct SheetActionBar: View {
    var cancelTitle: String = "取消"
    var saveTitle: String = "保存"
    var isSaving: Bool = false
    var isSaveDisabled: Bool = false
    let onCancel: () -> Void
    let onSave: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button {
                onCancel()
            } label: {
                Text(cancelTitle)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.glass)
            .disabled(isSaving)

            Button {
                onSave()
            } label: {
                HStack(spacing: 8) {
                    if isSaving {
                        ProgressView()
                            .controlSize(.small)
                            .tint(Theme.onPrimary)
                    }
                    // 不显式指定 foregroundStyle：glassProminent 自带的前景色在禁用态
                    // 会被系统正确压暗，硬钉 onPrimary 会让深色模式下的禁用保存钮亮成可点的样子
                    Text(saveTitle)
                }
                .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.glassProminent)
            .tint(Theme.primary)
            .disabled(isSaving || isSaveDisabled)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .background(Theme.pageBackground.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Theme.borderLight)
                .frame(height: 1)
        }
    }
}

/// 带忙碌态指示器的异步主 / 次 / 危险操作按钮（统一替代各页手写的玻璃按钮）。
/// 主按钮 = glassProminent（品牌色），次 / 危险 = glass；busy 期间显示转圈并禁用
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

    /// 大字号下允许折行；常规字号单行并轻微缩字，并排三按钮（详情页操作区）在窄屏上也不折成两行
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if style == .primary {
            button
                .buttonStyle(.glassProminent)
                .tint(Theme.primary)
        } else {
            button
                .buttonStyle(.glass)
        }
    }

    private var button: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if busy {
                    ProgressView()
                        .controlSize(.small)
                        .tint(foreground)
                } else if let systemImage {
                    Image(systemName: systemImage)
                        .font(.footnote)
                }
                Text(title)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .minimumScaleFactor(0.85)
            }
            .font(.body.weight(.semibold))
            .foregroundStyle(foreground)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .disabled(busy || disabled)
    }

    private var foreground: Color {
        switch style {
        case .primary: return Theme.onPrimary
        case .secondary: return Theme.text
        case .destructive: return Theme.danger
        }
    }
}

/// 常规字号横排、无障碍大字号自动改纵排：同一份子视图只写一遍，
/// 不必在调用点用 if/else 把 VStack / HStack 两套布局各抄一遍
@MainActor struct AdaptiveHStack<Content: View>: View {
    private let alignment: VerticalAlignment
    private let spacing: CGFloat
    private let axSpacing: CGFloat
    private let axAlignment: HorizontalAlignment
    private let content: Content

    init(alignment: VerticalAlignment = .center, spacing: CGFloat = 10,
         axSpacing: CGFloat? = nil, axAlignment: HorizontalAlignment = .leading,
         @ViewBuilder content: () -> Content) {
        self.alignment = alignment
        self.spacing = spacing
        self.axSpacing = axSpacing ?? spacing
        self.axAlignment = axAlignment
        self.content = content()
    }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: axAlignment, spacing: axSpacing) { content }
        } else {
            HStack(alignment: alignment, spacing: spacing) { content }
        }
    }
}
