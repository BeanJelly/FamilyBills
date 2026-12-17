import SwiftUI
import LocalAuthentication
import UIKit

// 任务 A6 · 唯一依赖容器（docs/01c-CONTRACT-APP.md §4）
// 持有全部基础设施与共享状态；生命周期、离线队列重放、深链与应用锁在此联动
// （对应 Web 端 AppLayout.vue 的全局监听与 stores/ui.ts 的变更通知）。

/// 系统内存告警订阅令牌：非隔离 RAII 包装，释放时自动解绑观察者（兼容 Swift 6 nonisolated deinit 且无循环引用）
final class MemoryWarningObserver {
    private let center: NotificationCenter
    private let token: any NSObjectProtocol

    init(
        center: NotificationCenter? = nil,
        onMemoryWarning: @escaping @MainActor () -> Void
    ) {
        let targetCenter = center ?? .default
        self.center = targetCenter
        self.token = targetCenter.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { _ in
            Task { @MainActor in
                onMemoryWarning()
            }
        }
    }

    deinit {
        center.removeObserver(token)
    }
}

@MainActor @Observable
final class AppModel {
    // —— 基础设施 ——
    let settings: AppSettings
    let api: APIClient
    let services: Services
    let router: Router
    let sheets: SheetCoordinator
    let toast: ToastCenter
    let connectivity: ConnectivityMonitor
    let offlineCache: OfflineCache

    // —— 共享状态 ——
    let session: SessionStore
    let features: FeaturesStore
    let editor: EditorState
    let offlineQueue: OfflineQueue
    let quickEntry: QuickEntryStore
    let usage: UsageTracker
    let chat: ChatStore
    /// 本地通知排期与状态（docs/specs/ios-notifications-spec.md）
    let notifications: NotificationScheduler

    // —— 变更通知 ——
    /// 领域级数据版本号（新页面按需订阅 entries/accounts/budget/...，避免跨 Tab 请求风暴）
    let revisions = DataRevisions()
    /// 全局兼容版本号（等于 revisions.all；旧订阅点平滑兼容）
    var revision: Int { revisions.all }
    /// 最近一次新建成功的账目
    private(set) var recentEntry: Entry?
    /// 切回前台超过 30 秒时 +1
    private(set) var resumeTick: Int = 0
    /// 示例模式（仅内存，不持久化）
    private(set) var demo: Bool = false

    // —— 应用锁（Face ID / 密码，settings.biometricLockEnabled）——
    /// 为 true 时 RootView 覆盖 AppLockView
    private(set) var isLocked: Bool = false

    @ObservationIgnored private var isVerifyingUnlock = false
    @ObservationIgnored private var backgroundedAt: Date?
    @ObservationIgnored private var hasBootstrapped = false
    /// 主动退出登录进行中：期间 auth/logout 返回 401 不能再走 handleUnauthorized
    @ObservationIgnored private var isSigningOut = false
    /// 到期账单排期的上次拉取时间（10 分钟去抖，避免每次记账都全量拉三份列表）
    @ObservationIgnored private var lastBillReminderSyncAt: Date?
    /// 预算预警检查的上次执行时间（1 分钟去抖）
    @ObservationIgnored private var lastBudgetCheckAt: Date?
    /// 已执行过 didSignIn 的会话作用域（防止登录页显式调用与 RootView 监听 scope 变更重复执行）
    @ObservationIgnored private var signedInScope = ""
    @ObservationIgnored private var isSyncingBills = false
    @ObservationIgnored private var isCheckingBudget = false
    @ObservationIgnored private var memoryWarningObserver: MemoryWarningObserver?

    init(
        offlineCache: OfflineCache? = nil,
        notificationCenter: NotificationCenter? = nil,
        sessionDirectory: URL? = nil,
        quickEntryDirectory: URL? = nil,
        quickEntryLegacyDefaults: UserDefaults? = nil
    ) {
        let settings = AppSettings()
        self.settings = settings
        let baseURL = settings.baseURL
            ?? URL(string: AppConfig.defaultServerURLString)
            ?? URL(fileURLWithPath: "/")
        let api = APIClient(baseURL: baseURL)
        self.api = api
        let services = Services(api: api)
        self.services = services
        self.router = Router()
        self.sheets = SheetCoordinator()
        // 显式类型 + .init()：两个类型没有显式 init（靠隐式 init()），写法与 check_usage 的
        // 构造检查兼容；语义与 `ToastCenter()` 完全一致
        let toast: ToastCenter = .init()
        self.toast = toast
        let connectivity: ConnectivityMonitor = .init()
        self.connectivity = connectivity
        let resolvedCache: OfflineCache = offlineCache ?? OfflineCache()
        self.offlineCache = resolvedCache
        let session = SessionStore(api: api, cache: resolvedCache, directory: sessionDirectory)
        self.session = session
        self.features = FeaturesStore(api: api)
        self.editor = EditorState()
        self.offlineQueue = OfflineQueue(send: { item in
            try await api.requestEmpty(.post, item.path, body: item.body)
        })
        let quickEntry = QuickEntryStore(
            scopeProvider: { [weak session] in session?.scope ?? "" },
            directory: quickEntryDirectory,
            legacyDefaults: quickEntryLegacyDefaults
        )
        self.quickEntry = quickEntry
        self.usage = UsageTracker(api: api)
        self.chat = ChatStore(api: api, chat: services.chat, session: session)
        self.notifications = NotificationScheduler()
        session.onClear = { [weak quickEntry] clearedScope in
            quickEntry?.clear(scope: clearedScope)
        }
        api.onUnauthorized = { [weak self] in
            self?.handleUnauthorized()
        }
        self.memoryWarningObserver = MemoryWarningObserver(center: notificationCenter) { [weak self] in
            self?.didReceiveMemoryWarning()
        }
        // 磁盘缓存会话已同步恢复登录态时，首帧即按设置上锁，避免验证前露出一帧缓存数据
        if session.phase == .signedIn {
            lockIfNeeded()
        }
    }

    var currentMemberID: Int? { session.user?.id }

    // MARK: - 启动与前后台

    /// 启动：清理残留临时文件 → 连通性监听 → 会话初始化 → 已登录则启动聊天、并发刷新分类/预算/离线重放/通知
    func bootstrap() async {
        Task { await StorageProtection.cleanupTemporaryArtifactsInBackground() }
        connectivity.start()
        await session.initialize()
        guard session.phase == .signedIn else {
            hasBootstrapped = true
            Task {
                await notifications.refreshStatus()
                await notifications.syncDailyReminders(settings: settings)
            }
            return
        }
        await didSignIn()
        #if DEBUG
        UITestSupport.applyLaunchState(self)
        #endif
        lockIfNeeded()
        hasBootstrapped = true
        if isLocked {
            // 锁定后立即触发系统验证；解锁成功后由 RootView 触发 consumePendingQuickActionIfReady()
            Task { await unlock() }
        } else {
            // 冷启动带缓存登录态且未开应用锁时：点通知进来的跳转在这里消费
            consumePendingQuickActionIfReady()
            consumePendingNotificationIfReady()
        }
    }

    /// 切回前台：聊天恢复；离开超过 30 秒 → 刷新会话 + resumeTick + 1。
    /// 上锁只在进入后台时发生（见 didEnterBackground）；回到前台只负责解锁——
    /// 否则拉一下控制中心、看一眼切换器再回来也要重新验证
    func didBecomeActive() {
        chat.resume()
        // 回前台刷新通知排期（内部自带去抖，不会重复拉接口）
        Task { await syncNotifications() }
        if isLocked {
            Task { await unlock() }
        }
        if let leftAt = backgroundedAt {
            backgroundedAt = nil
            // 未登录时刷新只会拿到 401 或把登录页变成 ConnectionGateView：只清时间不刷新
            if session.phase == .signedIn, Date().timeIntervalSince(leftAt) > 30 {
                Task { try? await session.refresh() }
                resumeTick += 1
            }
        }
    }

    /// 进入后台：聊天暂停、记录时间、按需上锁
    func didEnterBackground() {
        chat.pause()
        backgroundedAt = Date()
        lockIfNeeded()
    }

    /// 收到系统内存告警：主动释放离线缓存内存层（保留磁盘文件，下次读取按需回填）
    func didReceiveMemoryWarning() {
        offlineCache.trimMemory()
    }

    // MARK: - 变更通知与登录态

    /// 写操作成功后调用：按领域递增版本号、定向失效受影响缓存分组，并仅在相关领域变更时检查通知
    func dataChanged(_ entry: Entry? = nil, domains: DataDomain = .all) {
        revisions.bump(domains)
        if let entry {
            recentEntry = entry
        }
        invalidateOfflineCaches(for: domains)
        if domains.intersects(.notificationRelevant) {
            Task { await syncNotifications() }
        }
    }

    /// 写操作后定向失效离线缓存分组，防止离线降级继续展示修改前的旧快照
    private func invalidateOfflineCaches(for domains: DataDomain) {
        guard let familyId = session.family?.id else { return }
        let fid = String(familyId)
        if domains.contains(.entries) || domains.contains(.receivables) || domains.contains(.tags) {
            offlineCache.clearGroup("ledger:" + fid + ":")
            offlineCache.clearGroup("stats:" + fid + ":")
            offlineCache.clear(key: "settings-counts:" + fid)
        }
        if domains.contains(.accounts) {
            offlineCache.clear(key: "accounts:" + fid)
            offlineCache.clear(key: "networth:" + fid)
            offlineCache.clear(key: "settings-counts:" + fid)
        }
        if domains.contains(.recurring) || domains.contains(.goals) {
            offlineCache.clear(key: "settings-counts:" + fid)
        }
        if domains.contains(.weights) {
            offlineCache.clear(key: "weights:" + fid)
        }
    }

    /// 任意请求 401：清会话。编辑器里没保存的新建账目会被存成草稿（EditorState.parkedDraft），
    /// 同一账号重新登录后自动恢复；这里只负责提示一次
    func handleUnauthorized() {
        guard !isSigningOut else { return }
        let wasSignedIn = session.current != nil
        resetLocalState(preserveDraft: true)
        if wasSignedIn {
            toast.show("登录已过期，请重新登录", style: .warning, duration: 3.5)
        }
    }

    /// 退出登录：POST auth/logout（失败也继续）→ 清本地状态
    func signOut() async {
        isSigningOut = true
        defer { isSigningOut = false }
        // 先清掉需要阻止 401 重入与保留草稿的本地状态，再调 logout
        resetLocalState(preserveDraft: false, clearSessionAfterLogout: true)
        try? await services.auth.logout()
        clearSessionCookies()
        session.clear()
    }

    /// 统一登出与 401 清理路径：消除两处清理状态漂移（补齐 Cookie、demo、路由栈、临时文件与图片缓存清理）
    private func resetLocalState(preserveDraft: Bool, clearSessionAfterLogout: Bool = false) {
        isLocked = false
        signedInScope = ""
        lastBillReminderSyncAt = nil
        lastBudgetCheckAt = nil
        QuickActionBridge.shared.clear()
        NotificationCoordinator.shared.clear()
        quickEntry.clearCurrentScope()
        chat.stop()
        Task {
            await notifications.clearAllOnSignOut()
            await StorageProtection.cleanupTemporaryArtifactsInBackground()
        }
        editor.parksDraftOnSignOut = preserveDraft
        if !preserveDraft {
            editor.parkedDraft = nil
            editor.isDirty = false
            editor.isBusy = false
            editor.ownerUserID = nil
        }
        editor.pendingScreenshot = nil
        demo = false
        sheets.dismissAll()
        router.reset()
        AuthenticatedImage.clearCache()
        if !clearSessionAfterLogout {
            clearSessionCookies()
            session.clear()
        }
    }

    /// 删掉本服务器地址下的全部 Cookie（会话 Cookie family_session 在其中）
    private func clearSessionCookies() {
        guard let storage = api.session.configuration.httpCookieStorage else { return }
        for cookie in storage.cookies(for: api.baseURL) ?? [] {
            storage.deleteCookie(cookie)
        }
    }

    func enterDemo() {
        demo = true
    }

    func exitDemo() {
        demo = false
    }

    /// 登录页修改服务器地址
    func updateServerURL(_ string: String) {
        settings.serverURLString = string
        if let url = settings.baseURL {
            api.baseURL = url
            // 功能开关与图片缓存都属旧服务器：立即失效 / 清空，避免登录取到旧站的注册开关
            features.invalidate()
            AuthenticatedImage.clearCache()
            ChatImageThumbnail.clearCache()
        }
    }

    /// 登录 / 注册 / 邀请加入成功、`session.setSession` 之后调用：启动聊天，并发刷新分类、预算、离线队列与通知
    func didSignIn() async {
        let scope = session.scope
        guard !scope.isEmpty else { return }
        guard signedInScope != scope else { return }
        signedInScope = scope
        chat.start()
        let categoriesTask = Task { await session.loadCategories() }
        let budgetTask = Task { await session.loadBudget() }
        Task { await replayPending() }
        Task {
            await notifications.refreshStatus()
            await budgetTask.value
            await syncNotifications(forceBills: true)
        }
        // 首次登录或 UI 测试尚无磁盘分类缓存时，等分类与预算就绪再继续；
        // 已有缓存时后台无感更新，不阻塞解锁与首屏交互
        if session.categories.isEmpty {
            await categoriesTask.value
            await budgetTask.value
        }
    }

    /// 联网恢复 / 回到前台 / 启动 / 账单页手动同步时尝试重放离线队列
    func replayPending() async {
        guard connectivity.isOnline, offlineQueue.pendingCount(for: currentMemberID) > 0,
              offlineQueue.belongsToCurrent(userId: currentMemberID) else { return }
        let outcome = await offlineQueue.replay()
        if outcome.synced > 0 {
            usage.track(.offlineReplay)
            toast.success("已同步 \(String(outcome.synced)) 笔离线记账")
            dataChanged(domains: .entriesAndAccounts)
        }
        if !outcome.failures.isEmpty {
            toast.show("有 \(String(outcome.failures.count)) 笔离线记账未能同步，请在账单页处理", style: .warning)
        }
    }

    /// RootView 在 `session.scope` 变化时调用：换账号 / 被登出时关闭全部根级 Sheet 与旧路由栈
    func identityChanged(from oldScope: String, to newScope: String) {
        guard hasBootstrapped else { return }
        if !oldScope.isEmpty, oldScope != newScope {
            AuthenticatedImage.clearCache()
            router.reset()
            if editor.ownerUserID != currentMemberID {
                editor.isDirty = false
                editor.isBusy = false
                editor.pendingScreenshot = nil
                sheets.dismissAll()
            }
        }
        if !newScope.isEmpty {
            if let parked = editor.parkedDraft {
                if parked.ownerUserID == currentMemberID {
                    // 同一账号重新登录：把登录过期前没保存的那笔恢复出来
                    sheets.present(.editor(.newEntry))
                } else {
                    editor.parkedDraft = nil
                }
            }
            Task { await didSignIn() }
        } else {
            signedInScope = ""
            chat.stop()
        }
    }

    // MARK: - 深链

    /// familybills:// 深链与（未来的）通用链接
    func handleURL(_ url: URL) {
        let segments = deepLinkSegments(of: url)
        guard let head = segments.first else { return }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        if head == "join" {
            guard segments.count >= 2 else { return }
            // token 是 43 位 base64url；它会原样拼进请求路径，不合法的一律忽略（防止借它访问别的接口）
            let token = segments[1]
            guard token.range(of: "^[A-Za-z0-9_-]{43}$", options: .regularExpression) != nil else { return }
            if session.phase == .signedIn {
                sheets.present(.join(token: token))
            } else {
                router.pendingJoinToken = token
            }
            return
        }
        // 未登录时除 join 外一律忽略
        guard session.phase == .signedIn else { return }
        switch head {
        case "chat":
            sheets.present(.chat)
        case "statement":
            if let month = queryValue("month", items: query), LedgerDate.isValidMonth(month) {
                router.showLedgerStatement(month: month)
            }
        case "review":
            let month = queryValue("month", items: query)
            let initialMonth = month.flatMap { LedgerDate.isValidMonth($0) ? $0 : nil }
            router.open(.review(initialMonth: initialMonth))
        case "report":
            let yearText = segments.count >= 2 ? segments[1] : ""
            router.open(.report(year: Int(yearText) ?? LedgerDate.currentYear()))
        case "statistics":
            router.selectedTab = .statistics
        case "settings":
            router.selectedTab = .settings
        case "ledger":
            router.selectedTab = .ledger
        default:
            break
        }
    }

    /// 归一成「路径段数组」= [host] + pathComponents（去掉空串与 "/"）。
    /// familybills://join/<token> 的指令词落在 host；https 通用链接的首段是域名，
    /// 不是指令词时丢弃它，保证同一张深链表对两种 scheme 都成立。
    private func deepLinkSegments(of url: URL) -> [String] {
        var parts: [String] = []
        if let host = url.host {
            parts.append(host)
        }
        parts.append(contentsOf: url.pathComponents)
        let segments = parts.filter { !$0.isEmpty && $0 != "/" }
        let commands: Set<String> = ["join", "chat", "statement", "review", "report", "statistics", "settings", "ledger"]
        if let first = segments.first, !commands.contains(first), segments.count > 1 {
            return Array(segments.dropFirst())
        }
        return segments
    }

    private func queryValue(_ name: String, items: [URLQueryItem]?) -> String? {
        items?.first(where: { $0.name == name })?.value
    }

    // MARK: - 应用锁

    /// 已登录且开启了应用锁则置为锁定（未登录态不锁，避免挡住登录页）
    func lockIfNeeded() {
        guard session.phase == .signedIn, settings.biometricLockEnabled else { return }
        isLocked = true
    }

    /// 系统生物识别 / 密码验证；成功解除锁定，失败保持锁定
    func unlock() async {
        guard !isVerifyingUnlock else { return }
        isVerifyingUnlock = true
        defer { isVerifyingUnlock = false }
        let context = LAContext()
        var policyError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &policyError) else {
            // 设备没有可用的锁屏凭据（或策略不可用）时直接放行
            isLocked = false
            return
        }
        let unlocked: Bool = await withCheckedContinuation { continuation in
            context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "解锁小家账本") { success, _ in
                continuation.resume(returning: success)
            }
        }
        if unlocked {
            isLocked = false
        }
    }

    // MARK: - 主屏快捷功能

    /// 当启动完成、已登录且未锁定时消费待执行的快捷动作
    func consumePendingQuickActionIfReady() {
        guard hasBootstrapped, session.phase == .signedIn, !isLocked else { return }
        guard let action = QuickActionBridge.shared.takePending() else { return }
        performQuickAction(action)
    }

    /// 执行主屏长按快捷功能（供测试与内部复用）
    func performQuickAction(_ action: QuickAction) {
        if demo {
            if action == .openStatistics {
                router.popToRoot(.statistics)
                router.selectedTab = .statistics
            } else {
                toast.show("示例模式下暂不支持该快捷操作", style: .warning)
            }
            return
        }

        switch action {
        case .addEntry:
            openSheetDestination(.editor(.newEntry))
        case .recordWeight:
            openRouteDestination(.weight)
        case .openChat:
            openSheetDestination(.chat)
        case .openStatistics:
            guard ensureNoUnsavedEditor() else { return }
            if sheets.current != nil {
                sheets.dismissAll()
            }
            router.popToRoot(.statistics)
            router.selectedTab = .statistics
        }
    }

    private func openSheetDestination(_ sheet: AppSheet) {
        if sheets.current == sheet { return }
        guard ensureNoUnsavedEditor() else { return }
        sheets.replace(with: sheet)
    }

    private func openRouteDestination(_ route: Route) {
        guard ensureNoUnsavedEditor() else { return }
        if sheets.current != nil {
            sheets.dismissAll()
        }
        router.open(route)
    }

    private func ensureNoUnsavedEditor() -> Bool {
        if editor.isDirty || editor.isBusy {
            toast.show("当前有未保存的记账草稿，请先处理", style: .warning)
            return false
        }
        return true
    }

    // MARK: - 通知与提醒

    /// 通知排期总入口（自带去抖与在途互斥，仅在对应步骤真正成功后推进去抖时间戳）
    func syncNotifications(forceBills: Bool = false) async {
        let startScope = session.scope
        await notifications.syncDailyReminders(settings: settings)
        guard !startScope.isEmpty, session.scope == startScope else { return }

        var shouldSyncBills = !isSyncingBills
        if shouldSyncBills, let last = lastBillReminderSyncAt, !forceBills {
            shouldSyncBills = Date().timeIntervalSince(last) > 600
        }
        if shouldSyncBills {
            isSyncingBills = true
            let ok = await notifications.syncBillReminders(app: self)
            isSyncingBills = false
            guard session.scope == startScope else { return }
            if ok {
                lastBillReminderSyncAt = Date()
            }
        }

        var shouldCheckBudget = !isCheckingBudget
        if shouldCheckBudget, let last = lastBudgetCheckAt {
            shouldCheckBudget = Date().timeIntervalSince(last) > 60
        }
        if shouldCheckBudget {
            isCheckingBudget = true
            let checked = await checkBudgetAlert()
            isCheckingBudget = false
            guard session.scope == startScope else { return }
            if checked {
                lastBudgetCheckAt = Date()
            }
        }
    }

    /// 当启动完成、已登录且未锁定时消费待处理的通知跳转（冷启动 / 应用锁期间先暂存）
    func consumePendingNotificationIfReady() {
        guard hasBootstrapped, session.phase == .signedIn, !isLocked else { return }
        guard let destination = NotificationCoordinator.shared.takePending() else { return }
        performNotification(destination)
    }

    /// 执行通知点击 / 操作按钮解析出的跳转（供测试与内部复用）
    func performNotification(_ destination: NotificationDestination) {
        if demo {
            if destination == .openChat {
                if sheets.current == .chat { return }
                sheets.replace(with: .chat)
            } else {
                toast.show("示例模式下暂不支持该跳转", style: .warning)
            }
            return
        }

        switch destination {
        case .addEntry:
            openSheetDestination(.editor(.newEntry))
        case .recordWeight:
            openRouteDestination(.weight)
        case .openChat:
            openSheetDestination(.chat)
        case .openRecurring:
            openRouteDestination(.recurring)
        case .openAccounts:
            openRouteDestination(.accounts)
        case .openReceivables:
            openRouteDestination(.receivables)
        case .openBudget:
            openRouteDestination(.budget)
        case .openSubscriptions:
            openRouteDestination(.subscriptions)
        }
    }

    /// 当月预算预警：仅在已登录、非示例、拉到统计数据且成功评估后返回 true
    private func checkBudgetAlert() async -> Bool {
        guard session.phase == .signedIn, !demo, settings.budgetAlertEnabled else { return false }
        let month = LedgerDate.currentMonth()
        let query = StatisticsQuery(year: LedgerDate.year(of: month), month: LedgerDate.monthNumber(of: month))
        guard let totals = try? await services.statistics.statistics(query).totals else { return false }
        let spent = max(totals.expense - (totals.refundIncome ?? 0), 0)
        return await notifications.checkBudgetAlert(
            familyId: session.current?.family.id ?? 0,
            month: month,
            budget: session.budgetTotal,
            carry: session.budgetCarry,
            spent: spent,
            settings: settings)
    }
}
