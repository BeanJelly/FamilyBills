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
    /// 一次性标记：从后台回前台（或锁定态冷启动）时自动发起一次系统验证。
    /// 自动解锁尝试开始即清掉（取消 / 失败不恢复），避免反复弹系统验证；手动解锁按钮不受它影响
    @ObservationIgnored private(set) var needsAutoUnlockOnActive: Bool = false
    /// 顶层窗口当前是否已挂上应用锁（由 PrivacyShield.update 维护，观察属性驱动 RootView 重渲染）：
    /// true 时 RootView 不再重复挂兜底 AppLockView
    var isLockWindowAttached: Bool = false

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
    /// 通知同步的合并脏标记：同步进行中又来了强制请求（隐私开关 / 关提醒）时不再丢事件
    @ObservationIgnored private var pendingForceBillSync = false
    @ObservationIgnored private var pendingBudgetCheck = false
    /// 启动 / 应用锁期间收到的深链先暂存，就绪后由 consumePendingDeepLinkIfReady 消费
    @ObservationIgnored private var pendingURL: URL?
    /// 启动时是否清理残留临时文件（单元测试注入 false：不删全局临时目录，也不碰默认 UserDefaults）
    @ObservationIgnored private let cleanupTempOnBootstrap: Bool

    init(
        offlineCache: OfflineCache? = nil,
        notificationCenter: NotificationCenter? = nil,
        sessionDirectory: URL? = nil,
        quickEntryDirectory: URL? = nil,
        quickEntryLegacyDefaults: UserDefaults? = nil,
        settings injectedSettings: AppSettings? = nil,
        api injectedAPI: APIClient? = nil,
        offlineQueueDirectory: URL? = nil,
        cleanupTempOnBootstrap: Bool = true
    ) {
        let settings = injectedSettings ?? AppSettings()
        self.settings = settings
        let baseURL = settings.baseURL
            ?? URL(string: AppConfig.defaultServerURLString)
            ?? URL(fileURLWithPath: "/")
        let api = injectedAPI ?? APIClient(baseURL: baseURL)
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
            // 路径白名单：离线队列只会重放「新增收支 / 转账」两个接口（支持带或不带前导斜杠），
            // 其它路径一律拒绝——队列文件被篡改时也不会把请求发到别的接口
            let normalizedPath = item.path.hasPrefix("/") ? String(item.path.dropFirst()) : item.path
            guard normalizedPath == "entries" || normalizedPath == "transfers" else {
                throw APIError(status: 400, code: "INVALID_OFFLINE_PATH",
                               message: "离线暂存的请求路径不合法。", existing: nil)
            }
            try await api.requestEmpty(.post, normalizedPath, body: item.body)
        }, directory: offlineQueueDirectory)
        let quickEntry = QuickEntryStore(
            scopeProvider: { [weak session] in session?.scope ?? "" },
            directory: quickEntryDirectory,
            legacyDefaults: quickEntryLegacyDefaults
        )
        self.quickEntry = quickEntry
        self.usage = UsageTracker(api: api)
        self.chat = ChatStore(api: api, chat: services.chat, session: session)
        self.notifications = NotificationScheduler()
        self.cleanupTempOnBootstrap = cleanupTempOnBootstrap
        session.onClear = { [weak quickEntry] clearedScope in
            quickEntry?.clear(scope: clearedScope)
        }
        api.onUnauthorized = { [weak self] in
            self?.handleUnauthorized()
        }
        self.memoryWarningObserver = MemoryWarningObserver(center: notificationCenter) { [weak self] in
            self?.didReceiveMemoryWarning()
        }
        // 离线队列按 (服务器, 家庭, 用户) 分作用域：提供者随会话与服务器地址实时求值
        offlineQueue.scopeProvider = { [weak self] in self?.offlineQueueScope }
        // 磁盘缓存会话已同步恢复登录态时，首帧即按设置上锁，避免验证前露出一帧缓存数据
        if session.phase == .signedIn {
            lockIfNeeded()
        }
    }

    var currentMemberID: Int? { session.user?.id }

    /// 离线队列当前作用域（服务器 + 家庭 + 用户）；未登录为 nil（不显示、不重放任何离线项）。
    /// 入队时把同一份快照写进队列项，保证换号 / 换服务器 / 换家庭后互不串账
    var offlineQueueScope: OfflineQueueScope? {
        guard let family = session.family, let user = session.user else { return nil }
        return OfflineQueueScope(serverOrigin: api.baseURL.absoluteString,
                                 familyId: family.id, userId: user.id)
    }

    // MARK: - 启动与前后台

    /// 启动：清理残留临时文件 → 连通性监听 → 会话初始化 → 已登录则上锁（按设置）、启动聊天、并发刷新分类/预算/离线重放/通知
    func bootstrap() async {
        if cleanupTempOnBootstrap {
            Task { await StorageProtection.cleanupTemporaryArtifactsInBackground() }
        }
        connectivity.start()
        await session.initialize()
        guard session.phase == .signedIn else {
            hasBootstrapped = true
            // 未登录冷启动也能收到 join 深链（登录页直达邀请页）
            consumePendingDeepLinkIfReady()
            Task {
                await notifications.refreshStatus()
                await notifications.syncDailyReminders(settings: settings)
            }
            return
        }
        // 磁盘缓存会话已恢复登录态：先按设置上锁（防验证前露出一帧缓存数据），再补登录后的数据刷新
        lockIfNeeded()
        needsAutoUnlockOnActive = isLocked
        // 锁定期间不启动聊天 / 不拉数据 / 不重放离线队列（didSignIn 内部有 isLocked 守卫），
        // 解锁成功后由 unlock() 统一补跑
        await didSignIn()
        #if DEBUG
        UITestSupport.applyLaunchState(self)
        #endif
        hasBootstrapped = true
        if isLocked {
            // 锁定后立即触发系统验证（仅前台；后台启动时系统验证弹不出来，
            // 回前台由 didBecomeActive 的 needsAutoUnlockOnActive 触发）。
            // 解锁成功后由 RootView 触发 consumePendingQuickActionIfReady()
            if PrivacyShield.isForegroundActive() {
                needsAutoUnlockOnActive = false
                Task { await unlock() }
            }
        } else {
            // 冷启动带缓存登录态且未开应用锁时：点通知进来的跳转在这里消费
            consumePendingQuickActionIfReady()
            consumePendingNotificationIfReady()
            consumePendingDeepLinkIfReady()
        }
    }

    /// 切回前台：真正从后台回来（backgroundedAt 非空）才恢复聊天 / 刷新通知 / 30 秒刷新会话——
    /// 拉一下控制中心、看一眼切换器再回来（inactive → active，没进过后台）什么都不做；
    /// 解锁只认 needsAutoUnlockOnActive 一次性标记：上锁发生在进后台（见 didEnterBackground），
    /// 手动解锁按钮随时可用
    func didBecomeActive() {
        // 退出登录流程进行中不恢复聊天 / 不刷新：避免半清理状态触发新的请求或把草稿弹出来
        guard !isSigningOut else { return }
        if let leftAt = backgroundedAt {
            backgroundedAt = nil
            // 锁定期间不恢复聊天 / 不同步通知排期 / 不刷新会话：这些副作用等解锁成功后由
            // unlock() 统一补跑，避免验证还没通过就对外发请求、弹横幅
            if !isLocked {
                chat.resume()
                // 回前台刷新通知排期（内部自带去抖，不会重复拉接口）
                Task { await syncNotifications() }
                // 未登录时刷新只会拿到 401 或把登录页变成 ConnectionGateView：只清时间不刷新
                if session.phase == .signedIn, Date().timeIntervalSince(leftAt) > 30 {
                    Task { try? await session.refresh() }
                    resumeTick += 1
                }
            }
        }
        if isLocked, needsAutoUnlockOnActive {
            // 自动解锁尝试开始即清掉标记：取消 / 失败后不反复弹系统验证，用户可点手动按钮
            needsAutoUnlockOnActive = false
            Task { await unlock() }
        }
    }

    /// 进入后台：聊天暂停、记录时间、按需上锁
    func didEnterBackground() {
        // 退出登录流程进行中：不要上锁（否则回来先弹解锁，体验割裂），也不重复记录后台时间
        guard !isSigningOut else { return }
        chat.pause()
        backgroundedAt = Date()
        lockIfNeeded()
        // 锁上了就预约一次回前台的自动解锁（didBecomeActive 里消费）
        needsAutoUnlockOnActive = isLocked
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
        if domains.contains(.entries) || domains.contains(.receivables) || domains.contains(.tags)
            || domains.contains(.categories) {
            offlineCache.clearGroup("ledger:" + fid + ":")
            offlineCache.clearGroup("stats:" + fid + ":")
            // 年度走势 / 年报附录 / 年度可视化也来自 entries / receivables / tags / categories
            offlineCache.clearGroup("stats-trends:" + fid + ":")
            offlineCache.clearGroup("stats-year-extras:" + fid + ":")
            offlineCache.clearGroup("stats-year-visuals:" + fid + ":")
            offlineCache.clear(key: "settings-counts:" + fid)
        }
        if domains.contains(.budget) {
            // 预算线画在年度可视化里，随预算变化一起失效
            offlineCache.clearGroup("stats-year-extras:" + fid + ":")
        }
        if domains.contains(.accounts) {
            offlineCache.clear(key: "accounts:" + fid)
            offlineCache.clear(key: "networth:" + fid)
            offlineCache.clear(key: "settings-counts:" + fid)
            // 年度可视化的账户余额拆线来自账户数据
            offlineCache.clearGroup("stats-year-visuals:" + fid + ":")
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

    /// 退出登录：POST auth/logout（失败也继续）→ 清本地状态。
    /// 重入守卫防连点；在途请求先取消（logout 不再与旧会话的并发请求互相干扰）；
    /// 通知排期清理在返回前等它做完（排期链先入队先执行，随后快速重新登录的新排期不会被这次清理误删）
    func signOut() async {
        guard !isSigningOut else { return }
        isSigningOut = true
        defer { isSigningOut = false }
        // 取消两个 Session 上的在途请求，并递增认证代数：logout 期间旧请求的迟到 401 不再触发 handleUnauthorized
        api.advanceAuthEpoch()
        // 先清掉需要阻止 401 重入与保留草稿的本地状态，再调 logout（UI 立即回登录页，不等网络）
        resetLocalState(preserveDraft: false, clearSessionAfterLogout: true,
                        scheduleNotificationCleanup: false)
        try? await services.auth.logout()
        clearSessionCookies()
        session.clear()
        // 排期清理串行执行完才算退出完成：进行中的通知同步（拉账单列表）期间发生的登出，
        // 由 NotificationScheduler 的 generation 保证晚到的 applyBillChannelResults 不再写排期
        await notifications.clearAllOnSignOut()
    }

    /// 统一登出与 401 清理路径：消除两处清理状态漂移（补齐 Cookie、demo、路由栈、临时文件与图片缓存清理）。
    /// scheduleNotificationCleanup = false 时由调用方自行 await 清理（signOut），401 路径保持后台清理
    private func resetLocalState(preserveDraft: Bool, clearSessionAfterLogout: Bool = false,
                                 scheduleNotificationCleanup: Bool = true) {
        isLocked = false
        needsAutoUnlockOnActive = false
        signedInScope = ""
        lastBillReminderSyncAt = nil
        lastBudgetCheckAt = nil
        pendingURL = nil
        pendingForceBillSync = false
        pendingBudgetCheck = false
        QuickActionBridge.shared.clear()
        NotificationCoordinator.shared.clear()
        quickEntry.clearCurrentScope()
        usage.reset()
        chat.stop()
        if scheduleNotificationCleanup {
            Task {
                await notifications.clearAllOnSignOut()
                await StorageProtection.cleanupTemporaryArtifactsInBackground()
            }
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

    /// 删掉本服务器地址下的全部 Cookie（会话 Cookie family_session 在其中）。
    /// 匹配逻辑统一走 APIClient.deleteCookies（覆盖 api 与 sseSession 的 Cookie 存储，含父子域与前导点写法）
    private func clearSessionCookies() {
        api.deleteCookies(matchingHost: api.baseURL.host)
    }

    func enterDemo() {
        demo = true
    }

    func exitDemo() {
        demo = false
    }

    /// 登录页修改服务器地址：校验通过才持久化；已登录时拒绝（换服务器会清 Cookie、作废在途请求，
    /// 属于未登录态才能做的操作）
    func updateServerURL(_ string: String) {
        guard session.phase != .signedIn else {
            toast.show("换服务器前请先退出登录", style: .warning)
            return
        }
        guard let validated = AppConfig.validatedServerURLString(string) else { return }
        settings.serverURLString = validated
        if let url = settings.baseURL {
            // APIClient 内部负责：去尾斜杠、清旧服务器 Cookie、取消在途请求、递增认证代数
            api.updateBaseURL(url)
            // 功能开关 / 图片缓存 / 埋点记录都属旧服务器：立即失效 / 清空，避免登录取到旧站的注册开关
            features.invalidate()
            usage.reset()
            AuthenticatedImage.clearCache()
            ChatImageThumbnail.clearCache()
        }
    }

    /// 登录 / 注册 / 邀请加入成功、`session.setSession` 之后调用：启动聊天，并发刷新分类、预算、离线队列与通知。
    /// 应用锁期间是 no-op：验证没通过前不启动聊天、不拉数据、不重放离线队列；unlock() 成功后统一补跑
    func didSignIn() async {
        let scope = session.scope
        guard !scope.isEmpty else { return }
        guard !isLocked else { return }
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

    /// 联网恢复 / 回到前台 / 启动 / 账单页手动同步时尝试重放离线队列（仅当前服务器 + 家庭 + 用户作用域）。
    /// 应用锁期间不重放：验证没通过前不对外发写请求；解锁后由 didSignIn 统一补跑
    func replayPending() async {
        guard !isLocked else { return }
        guard connectivity.isOnline, offlineQueue.pendingCount > 0,
              offlineQueue.belongsToCurrent else { return }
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
            // 跨家庭 / 跨账号的通知与统计状态全部作废：去抖时间戳与脏标记不再沿用旧作用域，
            // 埋点记录、旧家庭的快捷记账模板一并清掉（旧的在途账单同步由通知排期的 generation 拦住）
            lastBillReminderSyncAt = nil
            lastBudgetCheckAt = nil
            pendingForceBillSync = false
            pendingBudgetCheck = false
            usage.reset()
            quickEntry.clear(scope: oldScope)
            if !newScope.isEmpty {
                // 换家庭 / 换账号（登出路径的排期清理由 resetLocalState 负责）：旧作用域的账单提醒、
                // 预算预警排期与角标全部清掉，随后的 didSignIn 会按新家庭重建
                Task { await notifications.clearAllOnSignOut() }
            }
            // 旧账号打开的详情 / 编辑器对新账号已无意义：无条件关闭全部根级 Sheet；
            // 被关闭的编辑器同时清掉它在共享 EditorState 上留下的归属标记，
            // 避免旧账号的 ownerUserID 残留影响下一次打开编辑器时的判断
            editor.ownerUserID = nil
            editor.isDirty = false
            editor.isBusy = false
            editor.pendingScreenshot = nil
            sheets.dismissAll()
        }
        if !newScope.isEmpty {
            // 未登录深链暂存的邀请 token 一旦登录就作废（邀请页直达走的是登录页路径）
            router.pendingJoinToken = nil
            if let parked = editor.parkedDraft {
                // 草稿按「家庭:用户」作用域归属：同账号重登才恢复，换家庭 / 换账号一律丢弃
                if !parked.ownerScope.isEmpty, parked.ownerScope == newScope {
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

    /// familybills:// 深链与通用链接（https/http，且 host 必须与当前服务器一致）。
    /// 启动未完成 / 应用锁期间先暂存 pendingURL，就绪后由 consumePendingDeepLinkIfReady 消费。
    func handleURL(_ url: URL) {
        // scheme 白名单：自定义 scheme 与通用链接；其它（如 itms-apps://）一律忽略
        guard let scheme = url.scheme?.lowercased(),
              scheme == "familybills" || scheme == "https" || scheme == "http" else { return }
        // 通用链接只认当前服务器的域：别的域发来的 https 链接不进深链表（防钓鱼跳转 / 注入指令）
        if scheme == "https" || scheme == "http" {
            guard let linkHost = url.host?.lowercased(), !linkHost.isEmpty,
                  let serverHost = api.baseURL.host?.lowercased(), !serverHost.isEmpty,
                  linkHost == serverHost else { return }
        }
        guard hasBootstrapped, !isLocked else {
            pendingURL = url
            return
        }
        consumeURL(url)
    }

    /// 启动完成 / 解锁后消费暂存深链（RootView 在 isLocked / session.phase 变化时调用）。
    /// 未登录也放行：consumeURL 里 join 会安全写入 router.pendingJoinToken，其余指令被忽略
    func consumePendingDeepLinkIfReady() {
        guard hasBootstrapped, !isLocked else { return }
        guard let url = pendingURL else { return }
        pendingURL = nil
        consumeURL(url)
    }

    /// familybills:// 的全部指令词（host 就是指令词；不认识的 host 直接忽略）
    private nonisolated static let deepLinkCommands: Set<String> = [
        "join", "chat", "statement", "review", "report", "statistics", "settings", "ledger",
    ]

    /// 执行一条已就绪的深链（供内部复用；调用方保证已过启动与锁定检查）
    private func consumeURL(_ url: URL) {
        let scheme = url.scheme?.lowercased() ?? ""
        let segments: [String]
        if scheme == "familybills" {
            // 自定义 scheme：host 就是指令词。不认识的 host 直接忽略，
            // 不做通用链接那种「剥掉首段域名」的兜底（familybills://evil/clear 起不到清屏作用）
            guard let host = url.host?.lowercased(), Self.deepLinkCommands.contains(host) else { return }
            segments = [host] + url.pathComponents.filter { !$0.isEmpty && $0 != "/" }
        } else {
            segments = deepLinkSegments(of: url)
        }
        // 指令词大小写不敏感：JOIN == join（token 部分保持原样，base64url 大小写敏感）
        guard let rawHead = segments.first else { return }
        let head = rawHead.lowercased()
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        if head == "join" {
            // join 在未登录时也放行（登录页据此直达邀请页）；示例模式不碰真实邀请
            guard !demo else { return }
            guard segments.count >= 2 else { return }
            let token = segments[1]
            guard isValidJoinToken(token) else { return }
            if session.phase == .signedIn {
                guard ensureNoUnsavedEditor() else { return }
                sheets.present(.join(token: token))
            } else {
                router.pendingJoinToken = token
            }
            return
        }
        // 其余指令只在已登录、非示例模式时执行
        guard session.phase == .signedIn, !demo else { return }
        switch head {
        case "chat":
            openSheetDestination(.chat)
        case "statement":
            if let month = queryValue("month", items: query), LedgerDate.isValidMonth(month) {
                guard ensureNoUnsavedEditor() else { return }
                if sheets.current != nil {
                    sheets.dismissAll()
                }
                router.showLedgerStatement(month: month)
            }
        case "review":
            let month = queryValue("month", items: query)
            let initialMonth = month.flatMap { LedgerDate.isValidMonth($0) ? $0 : nil }
            openRouteDestination(.review(initialMonth: initialMonth))
        case "report":
            let yearText = segments.count >= 2 ? segments[1] : ""
            let year = Int(yearText) ?? LedgerDate.currentYear()
            // 年份超出合理范围（如 99999 / 负数）时回退当前年份，避免渲染出荒诞的年报页
            let boundedYear = (1900...2100).contains(year) ? year : LedgerDate.currentYear()
            openRouteDestination(.report(year: boundedYear))
        case "statistics", "settings", "ledger":
            // Tab 切换同样不许打断未保存的草稿、不许盖在打开的 Sheet 上
            guard ensureNoUnsavedEditor() else { return }
            if sheets.current != nil {
                sheets.dismissAll()
            }
            if head == "statistics" {
                router.selectedTab = .statistics
            } else if head == "settings" {
                router.selectedTab = .settings
            } else {
                router.selectedTab = .ledger
            }
        default:
            break
        }
    }

    /// 邀请 token 校验：43 位 base64url。
    /// 不用正则 —— ICU 的 `$` 允许尾随换行，"…43位…\n" 会绕过 ^…$ 匹配混进请求路径
    private func isValidJoinToken(_ token: String) -> Bool {
        guard token.count == 43 else { return false }
        return token.utf8.allSatisfy { byte in
            (byte >= 0x41 && byte <= 0x5A)   // A-Z
                || (byte >= 0x61 && byte <= 0x7A) // a-z
                || (byte >= 0x30 && byte <= 0x39) // 0-9
                || byte == 0x5F || byte == 0x2D   // _ -
        }
    }

    /// 归一成「路径段数组」= [host] + pathComponents（去掉空串与 "/"）。
    /// familybills://join/<token> 的指令词落在 host（见 consumeURL 的 familybills 分支）；
    /// https 通用链接的首段是域名，不是指令词时丢弃它，保证同一张深链表对两种 scheme 都成立。
    /// 指令词匹配大小写不敏感。
    private func deepLinkSegments(of url: URL) -> [String] {
        var parts: [String] = []
        if let host = url.host {
            parts.append(host)
        }
        parts.append(contentsOf: url.pathComponents)
        let segments = parts.filter { !$0.isEmpty && $0 != "/" }
        if let first = segments.first, !Self.deepLinkCommands.contains(first.lowercased()), segments.count > 1 {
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

    /// 系统生物识别 / 密码验证；成功解除锁定，失败保持锁定。
    /// 策略不可用时只在「设备没设锁屏密码」这一种情况下放行——其余错误（弹窗被系统取消、
    /// notInteractive / invalidContext 等）保持锁定，否则会绕过应用锁。
    /// 解锁成功即补跑锁定期间被压住的副作用（didSignIn 内部有 isLocked 守卫，锁定时是 no-op）
    func unlock() async {
        guard !isVerifyingUnlock else { return }
        isVerifyingUnlock = true
        defer { isVerifyingUnlock = false }
        let context = LAContext()
        var policyError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &policyError) else {
            if (policyError as? LAError)?.code == .passcodeNotSet {
                isLocked = false
                needsAutoUnlockOnActive = false
                resumeAfterUnlock()
            }
            return
        }
        let unlocked: Bool = await withCheckedContinuation { continuation in
            context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "解锁小家账本") { success, _ in
                continuation.resume(returning: success)
            }
        }
        if unlocked {
            // 手动 / 自动解锁成功都清掉一次性自动解锁标记，避免下一次回前台误触发系统验证
            isLocked = false
            needsAutoUnlockOnActive = false
            resumeAfterUnlock()
        }
    }

    /// 解锁成功后的补跑：登录后的数据刷新（didSignIn：聊天启动、离线重放、通知排期——
    /// 锁定期间这些都被 isLocked 守卫压住）+ 锁定期间暂停的聊天与通知同步
    private func resumeAfterUnlock() {
        Task { await didSignIn() }
        Task { await syncNotifications() }
        chat.resume()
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

    /// 通知排期总入口（自带去抖与在途互斥，仅在对应步骤真正成功后推进去抖时间戳）。
    /// 同步进行中又收到 forceBills（隐私开关 / 关提醒）时记进 pendingForceBillSync，
    /// 本轮结束后立即补跑，强制请求不再被在途互斥丢掉
    func syncNotifications(forceBills: Bool = false) async {
        // 退出登录流程会清掉提醒排期（clearAllOnSignOut）：进行中不再重新排期
        guard !isSigningOut else { return }
        let startScope = session.scope
        await notifications.syncDailyReminders(settings: settings)
        guard !startScope.isEmpty, session.scope == startScope else { return }

        if forceBills {
            pendingForceBillSync = true
        }
        // 第一次按 10 分钟去抖判断；在途同步期间又来了强制请求时，结束后立即补跑一轮（仅补一次）
        var ranBillsThisCall = false
        while !isSyncingBills, pendingForceBillSync || (!ranBillsThisCall && shouldStartBillSync()) {
            pendingForceBillSync = false
            isSyncingBills = true
            let ok = await notifications.syncBillReminders(app: self)
            isSyncingBills = false
            guard session.scope == startScope else { return }
            if ok {
                lastBillReminderSyncAt = Date()
            }
            ranBillsThisCall = true
        }

        if isCheckingBudget, shouldCheckBudgetNow() {
            // 检查进行中又到了该检查的时间：记脏标记，等本轮结束后补跑
            pendingBudgetCheck = true
        }
        var ranBudgetThisCall = false
        while !isCheckingBudget, pendingBudgetCheck || (!ranBudgetThisCall && shouldCheckBudgetNow()) {
            pendingBudgetCheck = false
            isCheckingBudget = true
            let checked = await checkBudgetAlert()
            isCheckingBudget = false
            guard session.scope == startScope else { return }
            if checked {
                lastBudgetCheckAt = Date()
            }
            ranBudgetThisCall = true
        }
    }

    /// 账单排期是否到了该刷新的时间（10 分钟去抖）
    private func shouldStartBillSync() -> Bool {
        guard let last = lastBillReminderSyncAt else { return true }
        return Date().timeIntervalSince(last) > 600
    }

    /// 预算预警是否到了该检查的时间（1 分钟去抖）
    private func shouldCheckBudgetNow() -> Bool {
        guard let last = lastBudgetCheckAt else { return true }
        return Date().timeIntervalSince(last) > 60
    }

    /// 当启动完成、已登录且未锁定时消费待处理的通知跳转（冷启动 / 应用锁期间先暂存）
    func consumePendingNotificationIfReady() {
        guard hasBootstrapped, session.phase == .signedIn, !isLocked else { return }
        guard let destination = NotificationCoordinator.shared.takePending() else { return }
        performNotification(destination)
    }

    /// 执行通知点击 / 操作按钮解析出的跳转（供测试与内部复用）。
    /// 示例模式不打开任何真实路由 / 弹层（聊天面板也是真实数据的入口），只提示退出示例
    func performNotification(_ destination: NotificationDestination) {
        if demo {
            toast.show("示例模式下暂不支持该跳转", style: .warning)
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

    /// 当月预算预警：仅在已登录、非示例、拉到统计数据且成功评估后返回 true。
    /// 统计请求回来时作用域已变（换家庭 / 换账号）：本次拉到的是别的家庭的支出，绝不再评估预警
    private func checkBudgetAlert() async -> Bool {
        guard session.phase == .signedIn, !demo, settings.budgetAlertEnabled else { return false }
        let startScope = session.scope
        let month = LedgerDate.currentMonth()
        let query = StatisticsQuery(year: LedgerDate.year(of: month), month: LedgerDate.monthNumber(of: month))
        guard let totals = try? await services.statistics.statistics(query).totals else { return false }
        guard session.scope == startScope else { return false }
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
