import SwiftUI
import UIKit
import UserNotifications

// 主屏长按图标快捷功能（Home Screen Quick Actions）
// 静态项声明在 Support/Info.plist 的 UIApplicationShortcutItems 中。
// 冷启动由 Scene 连接参数带入，热启动由 UIWindowSceneDelegate 回调带入，
// 统一写入 QuickActionBridge，等 AppModel 启动完成且通过应用锁后再消费执行。

/// 主屏快捷功能枚举（rawValue 与 Info.plist 的 UIApplicationShortcutItemType 逐字一致）
enum QuickAction: String, Hashable, Sendable, CaseIterable {
    case addEntry = "net.wangmazi.familybills.quick.addEntry"
    case recordWeight = "net.wangmazi.familybills.quick.recordWeight"
    case openChat = "net.wangmazi.familybills.quick.openChat"
    case openStatistics = "net.wangmazi.familybills.quick.openStatistics"

    init?(shortcutType: String) {
        self.init(rawValue: shortcutType)
    }
}

/// UIKit Scene 回调到 SwiftUI AppModel 的主线程桥接器
@MainActor
@Observable
final class QuickActionBridge {
    static let shared = QuickActionBridge()

    /// 待执行的快捷动作（冷启动或应用锁锁定期间先暂存，就绪后一次性消费）
    private(set) var pending: QuickAction?

    private init() {}

    func enqueue(_ action: QuickAction) {
        pending = action
    }

    func takePending() -> QuickAction? {
        let action = pending
        pending = nil
        return action
    }

    func clear() {
        pending = nil
    }
}

/// 接入 UIWindowSceneDelegate，仅负责挂载快捷动作回调，不干预 SwiftUI WindowGroup 窗口管理
@MainActor
final class FamilyBillsAppDelegate: NSObject, UIApplicationDelegate {
    private let notificationDelegate = NotificationCenterDelegate()

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // 注册通知点击回调与全部 Category / 长按操作按钮（见 Notifications.swift）
        UNUserNotificationCenter.current().delegate = notificationDelegate
        NotificationScheduler.registerCategories()
        return true
    }

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        if let shortcutItem = options.shortcutItem,
           let action = QuickAction(shortcutType: shortcutItem.type) {
            QuickActionBridge.shared.enqueue(action)
        }
        let configuration = UISceneConfiguration(
            name: nil,
            sessionRole: connectingSceneSession.role
        )
        configuration.delegateClass = FamilyBillsSceneDelegate.self
        return configuration
    }
}

@MainActor
final class FamilyBillsSceneDelegate: NSObject, UIWindowSceneDelegate {
    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        if let shortcutItem = connectionOptions.shortcutItem,
           let action = QuickAction(shortcutType: shortcutItem.type) {
            QuickActionBridge.shared.enqueue(action)
        }
    }

    func windowScene(
        _ windowScene: UIWindowScene,
        performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        guard let action = QuickAction(shortcutType: shortcutItem.type) else {
            completionHandler(false)
            return
        }
        QuickActionBridge.shared.enqueue(action)
        completionHandler(true)
    }
}
