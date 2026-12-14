import SwiftUI
import UserNotifications

// 通知点击桥接与系统代理（与 QuickActionBridge 同一套「先暂存、就绪后消费」模型）。

@MainActor @Observable
final class NotificationCoordinator {
    static let shared = NotificationCoordinator()

    /// 点击通知 / 操作按钮后暂存的目标：冷启动、应用锁、未登录期间先攒着
    private(set) var pendingDestination: NotificationDestination?
    /// 聊天面板打开时，前台收到聊天类通知不再弹横幅（消息已经在眼前了）
    var isChatSheetOpen = false

    private init() {}

    func enqueue(_ destination: NotificationDestination) {
        pendingDestination = destination
    }

    func takePending() -> NotificationDestination? {
        let destination = pendingDestination
        pendingDestination = nil
        return destination
    }

    func clear() {
        pendingDestination = nil
    }

    /// 前台收到通知时是否不展示横幅：正开着聊天 Sheet 时抑制聊天类横幅
    func shouldSuppressForegroundBanner(categoryIdentifier: String) -> Bool {
        isChatSheetOpen && categoryIdentifier == NotificationCategoryID.chat
    }
}

/// 系统委托（Swift 6 严格并发：无可变状态，只实现现代 async 方法）
final class NotificationCenterDelegate: NSObject, UNUserNotificationCenterDelegate, Sendable {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        let category = notification.request.content.categoryIdentifier
        if await NotificationCoordinator.shared.shouldSuppressForegroundBanner(categoryIdentifier: category) {
            return []
        }
        return [.banner, .list, .sound]
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let content = response.notification.request.content
        guard let destination = NotificationDestination.resolve(
            actionIdentifier: response.actionIdentifier,
            routeRaw: content.userInfo[NotificationKeys.routeUserInfoKey] as? String,
            categoryIdentifier: content.categoryIdentifier
        ) else { return }
        await NotificationCoordinator.shared.enqueue(destination)
    }
}
