import SwiftUI

// 任务 A6 · 根视图（docs/01c-CONTRACT-APP.md §6 生命周期一览）
// 氛围背景 + 按会话阶段切换的四种根状态 + 应用锁 / Toast 覆盖层 + 唯一根级 Sheet。

@MainActor struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            AmbientBackground()
            switch app.session.phase {
            case .booting:
                BootView()
            case .unreachable:
                ConnectionGateView()
            case .signedOut:
                AuthFlowView()
            case .signedIn:
                MainTabView()
            }
        }
        .overlay {
            // 兜底：真正的应用锁在顶层窗口 PrivacyShield 里（盖得住弹层）；
            // 这里只保证万一窗口没起来，根视图上也不留明文
            if app.isLocked {
                Theme.pageBackground.ignoresSafeArea()
            }
        }
        .overlay(alignment: .top) {
            // 根级 Sheet 展示时它自己带 Toast 层（见下方 sheet 内容）：
            // 这里只在没有 Sheet 时挂，避免同一提示出现两层
            if app.sheets.current == nil {
                ToastOverlay()
            }
        }
        .onChange(of: shieldMode, initial: true) { _, mode in
            PrivacyShield.shared.update(mode, app: app)
        }
        .sheet(
            item: Binding<AppSheet?>(
                get: { app.sheets.current },
                set: { if $0 == nil { app.sheets.dismiss() } }
            ),
            onDismiss: { app.sheets.handleDismissed() }
        ) { sheet in
            // 根级 Sheet 盖在根视图之上：Sheet 内也要有自己的 Toast 层，
            // 否则「已登记退款」这类不关弹层的提示会被 Sheet 挡住（Web 端 Vant Toast 浮在弹层之上）
            AppSheetView(sheet: sheet)
                .overlay(alignment: .top) {
                    ToastOverlay()
                }
        }
        .preferredColorScheme(app.settings.colorScheme)
        .task { await app.bootstrap() }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                app.didBecomeActive()
            case .background:
                app.didEnterBackground()
            default:
                break
            }
        }
        // 隐私模式开关即时联动：已排期的本地通知按新口径重建（金额 / 预览显隐）
        .onChange(of: app.settings.privacyOn) { _, _ in
            Task {
                await app.notifications.syncDailyReminders(settings: app.settings)
                await app.syncNotifications(forceBills: true)
            }
        }
        .onChange(of: app.session.scope, initial: false) { oldScope, newScope in
            app.identityChanged(from: oldScope, to: newScope)
        }
        .onChange(of: app.connectivity.isOnline) { _, online in
            if online {
                Task { await app.replayPending() }
            }
        }
        .onOpenURL { url in
            app.handleURL(url)
        }
        .onChange(of: QuickActionBridge.shared.pending, initial: true) { _, action in
            if action != nil {
                app.consumePendingQuickActionIfReady()
            }
        }
        .onChange(of: app.isLocked) { _, locked in
            if !locked {
                app.consumePendingQuickActionIfReady()
                app.consumePendingNotificationIfReady()
            }
        }
        .onChange(of: app.session.phase) { _, phase in
            if phase == .signedIn {
                app.consumePendingQuickActionIfReady()
                app.consumePendingNotificationIfReady()
            }
        }
        // 根级 Sheet 开关：聊天面板开着时，前台聊天通知不再弹横幅
        .onChange(of: app.sheets.current, initial: true) { _, sheet in
            NotificationCoordinator.shared.isChatSheetOpen = sheet == .chat
        }
        // 通知点击（冷启动 / 应用锁 / 未登录期间先暂存，就绪后消费）
        .onChange(of: NotificationCoordinator.shared.pendingDestination, initial: true) { _, destination in
            if destination != nil {
                app.consumePendingNotificationIfReady()
            }
        }
        // 家庭聊天未读数：同步主屏角标；新消息到达且不在示例模式时发本地横幅
        .onChange(of: app.chat.unread) { oldValue, newValue in
            Task { await app.notifications.updateBadge(count: newValue) }
            if newValue > oldValue, app.session.phase == .signedIn, !app.demo {
                Task {
                    await app.notifications.notifyIncomingChat(
                        unreadCount: newValue,
                        settings: app.settings)
                }
            }
        }
    }

    /// 顶层遮罩窗口该显示什么：
    /// 上锁 → 应用锁；没上锁但即将离开前台（inactive）且开了应用锁或隐私模式 → 纯色遮罩
    /// （进后台前系统会抓快照，多任务切换器里不露金额）；其余不遮
    private var shieldMode: PrivacyShield.Mode {
        if app.isLocked {
            return .lock
        }
        if scenePhase != .active && (app.settings.biometricLockEnabled || app.settings.privacyOn) {
            return .cover
        }
        return .hidden
    }
}

/// 启动中（会话未初始化）：品牌方块 + 「正在翻开你们的账本…」+ 进度圈
@MainActor struct BootView: View {
    var body: some View {
        VStack(spacing: 16) {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Theme.primary)
                .frame(width: 72, height: 72)
                .overlay {
                    Image(systemName: "house.fill")
                        .font(.system(size: 30, weight: .medium))
                        .foregroundStyle(Theme.onPrimary)
                }
            Text("小家账本")
                .font(.title3.weight(.semibold))
                .foregroundStyle(Theme.textHeading)
            Text("正在翻开你们的账本…")
                .font(.subheadline)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            ProgressView()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 无缓存会话且连不上服务器：全屏「重新连接」
@MainActor struct ConnectionGateView: View {
    @Environment(AppModel.self) private var app
    @State private var isRetrying = false

    var body: some View {
        AsyncStateView(
            kind: .error,
            title: "暂时连接不上账本",
            message: app.session.connectionError.isEmpty
                ? "请重新连接后继续，账目数据仍然保存在服务器中。"
                : app.session.connectionError,
            actionTitle: "重新连接",
            busy: isRetrying,
            action: { Task { await reconnect() } }
        )
    }

    private func reconnect() async {
        isRetrying = true
        defer { isRetrying = false }
        await app.session.initialize(force: true)
        if app.session.phase != .signedIn {
            let message = app.session.connectionError.isEmpty
                ? "仍然连接不上，请稍后再试。"
                : app.session.connectionError
            app.toast.show(message)
        }
    }
}
