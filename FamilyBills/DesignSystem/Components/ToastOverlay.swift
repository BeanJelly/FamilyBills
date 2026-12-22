import SwiftUI

// 任务 A4 · 顶部悬浮 Toast（docs/02-DESIGN-SYSTEM.md §6.10）
// 读 app.toast.current：液态玻璃胶囊（图标 + 文案），自动按 duration 关闭；不拦截点击。

@MainActor struct ToastOverlay: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            if let toast = app.toast.current {
                capsule(for: toast)
                    .padding(.horizontal, 16)
                    // 减弱动态效果时只做淡入淡出：不再从顶部滑入
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                    .task(id: toast.id) {
                        try? await Task.sleep(for: .seconds(toast.duration))
                        if !Task.isCancelled, app.toast.current?.id == toast.id {
                            app.toast.dismiss()
                        }
                    }
            }
        }
        .padding(.top, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(.snappy, value: app.toast.current)
        // VoiceOver 用户看不到视觉胶囊：每条新 Toast 出现时播报一次 announcement
        .onChange(of: app.toast.current) { _, toast in
            if let toast {
                AccessibilityNotification.Announcement(toast.message).post()
            }
        }
        .allowsHitTesting(false)
    }

    private func capsule(for toast: Toast) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol(for: toast.style))
                .foregroundColor(iconColor(for: toast.style))
            Text(toast.message)
                .font(.subheadline)
                .foregroundColor(Theme.text)
                .lineLimit(3)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .glassCapsule(tint: iconColor(for: toast.style))
    }

    private func symbol(for style: ToastStyle) -> String {
        switch style {
        case .success: return "checkmark.circle.fill"
        case .error: return "xmark.octagon.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .info: return "info.circle.fill"
        }
    }

    private func iconColor(for style: ToastStyle) -> Color {
        switch style {
        case .success: return Theme.primary
        case .error: return Theme.danger
        case .warning: return Theme.warning
        case .info: return Theme.textSecondary
        }
    }
}
