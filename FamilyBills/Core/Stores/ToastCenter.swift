import Foundation

enum ToastStyle: Hashable, Sendable { case success, error, info, warning }

struct Toast: Identifiable, Equatable {
    let id: UUID
    let message: String
    let style: ToastStyle
    /// 秒；默认 2.2
    let duration: TimeInterval
}

/// 轻提示：同一时刻只有一条，后到替换先到；展示时长由 ToastOverlay 按 duration 控制
@MainActor
@Observable
final class ToastCenter {
    private(set) var current: Toast?

    func show(_ message: String, style: ToastStyle = .info, duration: TimeInterval = 2.2) {
        current = Toast(id: UUID(), message: message, style: style, duration: duration)
    }

    func success(_ message: String) {
        show(message, style: .success)
    }

    func error(_ message: String) {
        show(message, style: .error)
    }

    func dismiss() {
        current = nil
    }
}
