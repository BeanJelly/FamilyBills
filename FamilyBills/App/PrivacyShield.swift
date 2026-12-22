import SwiftUI
import UIKit

// 应用锁 / 隐私遮罩所在的顶层窗口。
//
// 为什么不放在根视图的 overlay 上：SwiftUI 的 `.sheet`、`.fullScreenCover` 和系统分享面板都显示在
// 根视图（包括它的 overlay）之上，盖在根视图上的锁屏挡不住它们——聊天、记账、票据预览照样可见可点。
// 独立的 UIWindow 才在所有内容之上。
//
// 同一个窗口还负责「进入后台前先遮住画面」：系统进入后台时会抓一张多任务切换器用的快照，
// 等 `.background` 再去改 SwiftUI 状态已经来不及渲染；而显示一个新窗口是立即生效的，
// 所以在 `.inactive`（即将失去前台）时就先盖上纯色遮罩。

/// 应用锁 / 隐私遮罩的顶层窗口；状态由 RootView 根据 AppModel 与 scenePhase 推导后交给这里
@MainActor
final class PrivacyShield {
    /// hidden = 不遮；cover = 纯色遮罩（非活跃期间，不含任何数据）；lock = 应用锁
    enum Mode: Equatable { case hidden, cover, lock }

    static let shared = PrivacyShield()

    private var window: UIWindow?
    /// 遮罩窗口接管键盘焦点之前的 key window；遮罩撤掉时还回去
    private weak var previousKeyWindow: UIWindow?
    private var mode: Mode = .hidden

    private init() {}

    func update(_ newMode: Mode, app: AppModel) {
        guard newMode != mode else { return }
        if newMode == .hidden {
            hide()
            mode = newMode
            app.isLockWindowAttached = false
            return
        }
        if window == nil {
            // 启动完成前可能还没有前台场景：拿不到就先不遮，下次状态变化再试
            guard let scene = Self.foregroundScene() else { return }
            let newWindow = UIWindow(windowScene: scene)
            previousKeyWindow = scene.keyWindow
            window = newWindow
        }
        guard let window else { return }
        syncAppearance(window, app: app)
        if newMode == .lock {
            // 应用锁：真锁屏要挡住 Sheet / 弹窗并接管键盘焦点
            window.windowLevel = .alert + 1
            window.isUserInteractionEnabled = true
            window.rootViewController = UIHostingController(
                rootView: AppLockView()
                    .environment(app)
                    .preferredColorScheme(app.settings.colorScheme))
            // 锁窗已挂上：RootView 的兜底 AppLockView 不再重复挂载（同一界面只渲染一份）
            app.isLockWindowAttached = true
            window.makeKeyAndVisible()
        } else {
            // 纯色遮罩：只负责盖画面。不抢 key 状态、不吞触摸（系统验证弹窗 / 键盘焦点
            // 仍归主窗口）；层级抬到 .alert - 1——盖住主窗口内容、SwiftUI Sheet 与系统分享面板
            //（它们都在 .alert 之下），只低于系统弹窗与应用锁窗口（.alert + 1）
            window.windowLevel = .alert - 1
            window.isUserInteractionEnabled = false
            window.rootViewController = UIHostingController(
                rootView: ShieldCoverView()
                    .preferredColorScheme(app.settings.colorScheme))
            app.isLockWindowAttached = false
            window.isHidden = false
        }
        mode = newMode
    }

    /// 遮罩窗口与 App 的深浅色设置保持一致：SwiftUI 根视图用 preferredColorScheme，
    /// 窗口层再按 appearance 设 overrideUserInterfaceStyle（系统材质 / UIKit 控件也跟着变）
    private func syncAppearance(_ targetWindow: UIWindow, app: AppModel) {
        switch app.settings.appearance {
        case .light: targetWindow.overrideUserInterfaceStyle = .light
        case .dark: targetWindow.overrideUserInterfaceStyle = .dark
        case .system: targetWindow.overrideUserInterfaceStyle = .unspecified
        }
    }

    private func hide() {
        let ours = window
        if let ours {
            ours.isHidden = true
            ours.rootViewController = nil
        }
        window = nil
        // 把键盘焦点还给原来的窗口；记不住原来的 key window 时（比如启动最早期），
        // 退而求其次找场景里第一个可见的别的窗口
        let candidate = previousKeyWindow
            ?? Self.foregroundScene()?.windows.first { $0 !== ours && !$0.isHidden }
        if let candidate, !candidate.isHidden {
            candidate.makeKey()
        }
        previousKeyWindow = nil
    }

    /// App 现在是否在前台（active）。进入后台时系统验证弹不出来，应用锁据此决定要不要自动尝试验证
    static func isForegroundActive() -> Bool {
        foregroundScene()?.activationState == .foregroundActive
    }

    /// 当前前台的场景（ active 或 inactive ）
    private static func foregroundScene() -> UIWindowScene? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive }
    }
}

/// 纯色遮罩：非活跃期间的占位，不含任何数据
@MainActor struct ShieldCoverView: View {
    var body: some View {
        Theme.pageBackground.ignoresSafeArea()
    }
}
