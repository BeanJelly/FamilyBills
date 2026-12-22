import Foundation

/// 会话阶段：booting = 未初始化；signedIn = 有会话；unreachable = 无会话且连不上；其余 signedOut
enum SessionPhase: Hashable, Sendable { case booting, signedOut, signedIn, unreachable }

/// 会话落盘用的 Codable 包装（私有于文件内）。
/// serverOrigin 是写入时的服务器源（归一化）；旧版本文件没有这个字段（解码为 nil，不校验），
/// 换服务器后残留的旧会话文件与新服务器不匹配，启动时直接作废并清掉关联缓存
private struct SessionFile: Codable {
    let session: Session
    var serverOrigin: String?
}

private struct CategoriesFile: Codable {
    let familyId: Int
    let categories: [Category]
}

private struct BudgetFile: Codable {
    let familyId: Int
    let total: Decimal
    let carryIn: Decimal
    let categories: [CategoryBudget]
}

/// 会话与分类仓库（移植 stores/session.ts）：
/// 读缓存会话（立即可渲染）→ GET /auth/me；分类按家庭缓存到磁盘，预算 60 秒去重，失败保留旧值。
@MainActor
@Observable
final class SessionStore {
    private(set) var current: Session?
    private(set) var categories: [Category] = []
    private(set) var budgetTotal: Decimal = 0
    /// 上月结转（逐月预算）；可用 = budgetTotal + budgetCarry
    private(set) var budgetCarry: Decimal = 0
    /// 分类子预算（统计页占比条用）
    private(set) var budgetCategories: [CategoryBudget] = []
    private(set) var initialized = false
    private(set) var checking = false
    private(set) var connectionError = ""

    @ObservationIgnored private let api: APIClient
    @ObservationIgnored private let cache: OfflineCache
    /// 可选自定义目录（单元测试指到临时目录，生产为 nil 使用 Application Support/FamilyBills）
    @ObservationIgnored private let customDirectory: URL?
    /// 会话清空回调（传入清空前的 scope，供关联存储按当前用户/家庭作用域同步清理）
    @ObservationIgnored var onClear: (@MainActor (String) -> Void)?
    /// 换账号后丢弃过期响应
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var categoriesAt: Date?
    @ObservationIgnored private var budgetAt: Date?
    @ObservationIgnored private var categoryInFlight: Task<Void, Never>?
    @ObservationIgnored private var budgetInFlight: Task<Void, Never>?
    @ObservationIgnored private var initInFlight: Task<Void, Never>?
    /// invalidateBudget 后，旧预算响应不得再应用
    @ObservationIgnored private var budgetGeneration = 0
    @ObservationIgnored private var categoryToken = 0
    @ObservationIgnored private var budgetToken = 0
    /// initInFlight 归属令牌：只有最新一次 initialize 才能置空 inFlight，旧任务结束时不得误清新任务
    @ObservationIgnored private var initToken = 0
    /// refresh 归属令牌：并发 refresh 时只有最新一次能把响应写进状态
    @ObservationIgnored private var refreshToken = 0
    /// 同步从磁盘恢复会话后，initialize() 仍需触发一次后台 GET /auth/me 校验会话有效性
    @ObservationIgnored private var needsLaunchRefresh = false
    /// 已从磁盘回填过预算缓存的家庭 ID（避免后台 refresh 重复读盘）
    @ObservationIgnored private var budgetHydratedFamilyID: Int?

    init(api: APIClient, cache: OfflineCache, directory: URL? = nil) {
        self.api = api
        self.cache = cache
        self.customDirectory = directory
        restoreCachedIdentityOnLaunch()
    }

    var phase: SessionPhase {
        if !initialized { return .booting }
        if current != nil { return .signedIn }
        if !connectionError.isEmpty { return .unreachable }
        return .signedOut
    }

    var user: SessionUser? { current?.user }
    var family: Family? { current?.family }
    var members: [Member] { current?.family.members ?? [] }

    /// 当前用户是否家庭创建者
    var isOwner: Bool {
        guard let current else { return false }
        return current.user.id == current.family.ownerId
    }

    /// 本地数据隔离作用域 "familyId:userId"（未登录为空串）
    var scope: String {
        guard let current else { return "" }
        return String(current.family.id) + ":" + String(current.user.id)
    }

    // MARK: - 初始化

    /// 读缓存会话（立即可渲染）→ GET /auth/me。有缓存会话时不等待网络。
    /// force 撞上在途的普通初始化：先等它结束，再补一轮强制刷新（force 请求不能被吞掉）
    func initialize(force: Bool = false) async {
        let shouldRefreshLaunch = needsLaunchRefresh && !force
        if initialized && !force && !shouldRefreshLaunch { return }
        if let pending = initInFlight {
            await pending.value
            if !force { return }
        }
        needsLaunchRefresh = false
        if current == nil && !force {
            // 校验形状：user.id 为数字、family.members 含本人（Codable 保证类型，这里查归属）
            if let stored = loadCachedSession() {
                useIdentity(stored)
            }
        }
        initToken += 1
        let token = initToken
        let task = Task {
            do {
                try await self.refresh()
            } catch {
                // 刷新失败不算致命：无缓存会话时由 phase 呈现 unreachable
            }
            self.initialized = true
            // 只有仍是最新一次 initialize 才能清掉登记，旧任务结束不得误删新任务的 inFlight
            if self.initToken == token {
                self.initInFlight = nil
            }
        }
        initInFlight = task
        // 缓存的登录态可以立即渲染；缺登录态时只等连接结果
        if current != nil && !force {
            initialized = true
            return
        }
        await task.value
    }

    func refresh() async throws {
        // 并发刷新合并：只有令牌最新的那次能把 /auth/me 响应写进状态，
        // 旧请求晚到时（例如刚换完账号）不得覆盖新状态。
        // defer 只看令牌不看 revision：useIdentity 在家庭变化时会递增 revision，
        // 若 defer 也看 revision，这次刷新自己的 checking 标志就没人复位了
        refreshToken += 1
        let token = refreshToken
        let requestRevision = revision
        checking = true
        defer {
            if token == refreshToken {
                checking = false
            }
        }
        do {
            let next: Session = try await api.request(.get, "auth/me")
            guard token == refreshToken, requestRevision == revision else { return }
            useIdentity(next)
            connectionError = ""
            persistSession()
        } catch {
            if requestRevision == revision, token == refreshToken,
               (error as? APIError)?.isUnauthorized != true {
                connectionError = APIError.message(error)
            }
            throw error
        }
    }

    // MARK: - 分类

    /// 60 秒去重 + 并发合并；按家庭缓存分类。
    /// force 撞上非 force 在途：先等它结束，再补一轮全新拉取（不能直接吞掉 force 请求返回旧数据）
    func loadCategories(force: Bool = false) async {
        guard current != nil else { return }
        if !force, let categoriesAt, Date().timeIntervalSince(categoriesAt) < 60 { return }
        if let pending = categoryInFlight {
            if !force {
                await pending.value
                return
            }
            await pending.value
        }
        if !force, let categoriesAt, Date().timeIntervalSince(categoriesAt) < 60 { return }
        let requestRevision = revision
        let familyId = current?.family.id ?? 0
        categoryToken += 1
        let token = categoryToken
        let task = Task {
            do {
                let next: [Category] = try await self.api.request(.get, "categories")
                if requestRevision == self.revision && self.current?.family.id == familyId {
                    self.setCategories(next)
                }
            } catch {
                // 失败静默：保留现有分类，下次加载可重试
            }
            if self.categoryToken == token {
                self.categoryInFlight = nil
            }
        }
        categoryInFlight = task
        await task.value
    }

    func setCategories(_ next: [Category]) {
        categories = next
        categoriesAt = Date()
        if let current {
            write(CategoriesFile(familyId: current.family.id, categories: next),
                  to: categoriesFileURL(familyId: current.family.id))
        }
    }

    // MARK: - 预算

    /// 60 秒去重；失败保留上次预算。force 撞上非 force 在途：等它结束后再补一轮全新拉取
    func loadBudget(force: Bool = false) async {
        guard current != nil else { return }
        if !force, let budgetAt, Date().timeIntervalSince(budgetAt) < 60 { return }
        if let pending = budgetInFlight {
            if !force {
                await pending.value
                return
            }
            await pending.value
        }
        if !force, let budgetAt, Date().timeIntervalSince(budgetAt) < 60 { return }
        let requestRevision = revision
        let generation = budgetGeneration
        let familyId = current?.family.id ?? 0
        budgetToken += 1
        let token = budgetToken
        let task = Task {
            do {
                let data: BudgetOverview = try await self.api.request(.get, "budget")
                if requestRevision != self.revision || generation != self.budgetGeneration
                    || self.current?.family.id != familyId { return }
                self.budgetTotal = data.total ?? 0
                self.budgetCarry = data.carryIn ?? 0
                self.budgetCategories = data.categories ?? []
                self.budgetAt = Date()
                self.budgetHydratedFamilyID = familyId
                self.write(
                    BudgetFile(familyId: familyId, total: self.budgetTotal,
                               carryIn: self.budgetCarry, categories: self.budgetCategories),
                    to: self.budgetFileURL(familyId: familyId)
                )
            } catch {
                // 保留同一家庭上次预算，下次加载可重试
            }
            if self.budgetToken == token {
                self.budgetInFlight = nil
            }
        }
        budgetInFlight = task
        await task.value
    }

    /// 预算保存成功后调用：代数 +1 并清零，旧响应作废
    func invalidateBudget() {
        let familyId = current?.family.id
        resetBudgetMemory()
        if let familyId {
            try? FileManager.default.removeItem(at: budgetFileURL(familyId: familyId))
        }
    }

    // MARK: - 会话写入 / 清除

    /// 登录 / 注册 / 改昵称 / 加入新家庭后写入并持久化。
    /// 旧身份的在途网络请求随认证代数递增一并取消：陈旧的 401 / 迟到响应不再影响新会话
    func setSession(_ next: Session) {
        revision += 1
        api.advanceAuthEpoch()
        resetBudgetMemory()
        // 旧身份的在途请求全部取消置空：响应回来也会因 revision 变化作废
        initToken += 1
        refreshToken += 1
        initInFlight?.cancel()
        initInFlight = nil
        categoryInFlight?.cancel()
        categoryInFlight = nil
        budgetInFlight?.cancel()
        budgetInFlight = nil
        categoriesAt = nil
        useIdentity(next)
        initialized = true
        needsLaunchRefresh = false
        checking = false
        connectionError = ""
        persistSession()
    }

    /// 登出 / 401：清会话、分类、预算、离线缓存与搜索历史
    func clear() {
        revision += 1
        api.advanceAuthEpoch()
        let clearedScope = scope
        let familyId = current?.family.id
        resetBudgetMemory()
        // 在途请求一并取消置空：响应回来也会因 revision 变化作废，不能让它挂在旧会话上
        initToken += 1
        refreshToken += 1
        initInFlight?.cancel()
        initInFlight = nil
        categoryInFlight?.cancel()
        categoryInFlight = nil
        budgetInFlight?.cancel()
        budgetInFlight = nil
        categoriesAt = nil
        current = nil
        categories = []
        initialized = true
        needsLaunchRefresh = false
        checking = false
        connectionError = ""
        // 离线快照、全部分类/预算文件与搜索历史含金额/备注——共享设备登出后必须一并清除
        try? FileManager.default.removeItem(at: sessionFileURL)
        if let familyId {
            try? FileManager.default.removeItem(at: categoriesFileURL(familyId: familyId))
            try? FileManager.default.removeItem(at: budgetFileURL(familyId: familyId))
        }
        removeAllScopedSupportFiles()
        cache.clearAll()
        KeyValueStore.removeAll(withPrefix: "jz-search-history:")
        if !clearedScope.isEmpty {
            onClear?(clearedScope)
        }
    }

    // MARK: - 查询

    func categories(of type: EntryType) -> [Category] {
        categories.filter { $0.type == type }
    }

    func category(id: Int) -> Category? {
        categories.first { $0.id == id }
    }

    func member(id: Int) -> Member? {
        current?.family.members.first { $0.id == id }
    }

    /// 成员在 family.members 中的下标（账单行金 / 玫配色依据）
    func memberIndex(id: Int) -> Int? {
        current?.family.members.firstIndex { $0.id == id }
    }

    // MARK: - 内部实现

    /// 冷启动同步恢复磁盘缓存会话（分类与预算一并就绪），首帧直接进入主界面，消除启动屏闪烁
    private func restoreCachedIdentityOnLaunch() {
        #if DEBUG
        if UITestSupport.isActive { return }
        #endif
        guard let stored = loadCachedSession() else { return }
        useIdentity(stored)
        initialized = true
        needsLaunchRefresh = true
    }

    /// 仅清理内存中的预算状态并递增代数（家庭切换或登出用，不误删另一家庭磁盘缓存）
    private func resetBudgetMemory() {
        budgetGeneration += 1
        budgetTotal = 0
        budgetCarry = 0
        budgetCategories = []
        budgetAt = nil
        budgetInFlight?.cancel()
        budgetInFlight = nil
        budgetHydratedFamilyID = nil
    }

    /// 家庭变化 → 清分类与预算、取消在途请求，并清理旧家庭的磁盘缓存（与 setSession 同口径）；
    /// 分类 / 预算为空时读该家庭的磁盘缓存。
    /// refresh() 拉回不同家庭（服务器端被切换 / 移出）也走这里：旧家庭的在途响应靠 revision
    /// 递增作废，旧家庭的分类 / 预算文件与离线快照立即清除，防止跨家庭串账
    private func useIdentity(_ next: Session) {
        let oldFamilyID = current?.family.id
        if let oldFamilyID, oldFamilyID != next.family.id {
            revision += 1
            purgeFamilyCaches(oldFamilyID: oldFamilyID)
            categories = []
            categoriesAt = nil
            // 旧家庭的分类请求在途时取消：响应回来也会因 revision / familyId 校验作废
            categoryInFlight?.cancel()
            categoryInFlight = nil
            resetBudgetMemory()
        }
        current = next
        if categories.isEmpty {
            categories = loadCachedCategories(familyId: next.family.id)
        }
        if budgetAt == nil, budgetHydratedFamilyID != next.family.id {
            budgetHydratedFamilyID = next.family.id
            if let cached = loadCachedBudget(familyId: next.family.id) {
                budgetTotal = cached.total
                budgetCarry = cached.carryIn
                budgetCategories = cached.categories
            }
        }
    }

    /// 旧家庭的磁盘清理（setSession 与 useIdentity 的家庭变化分支共用）：
    /// 分类 / 预算文件、离线快照分组与账户 / 净资产 / 体重 / 设置计数快照
    private func purgeFamilyCaches(oldFamilyID: Int) {
        try? FileManager.default.removeItem(at: categoriesFileURL(familyId: oldFamilyID))
        try? FileManager.default.removeItem(at: budgetFileURL(familyId: oldFamilyID))
        let oldFid = String(oldFamilyID)
        cache.clearGroup("ledger:" + oldFid + ":")
        cache.clearGroup("stats:" + oldFid + ":")
        cache.clearGroup("stats-trends:" + oldFid + ":")
        cache.clearGroup("stats-year-extras:" + oldFid + ":")
        cache.clearGroup("stats-year-visuals:" + oldFid + ":")
        cache.clear(key: "accounts:" + oldFid)
        cache.clear(key: "networth:" + oldFid)
        cache.clear(key: "weights:" + oldFid)
        cache.clear(key: "settings-counts:" + oldFid)
    }

    private func persistSession() {
        guard let current else { return }
        let origin = OfflineQueueScope.normalizeServerOrigin(api.baseURL.absoluteString)
        write(SessionFile(session: current, serverOrigin: origin), to: sessionFileURL)
    }

    /// 磁盘缓存会话校验形状：members 必须含本人（id 类型由 Codable 保证）；
    /// 文件带 serverOrigin 时还要求与当前服务器一致——换服务器后残留的旧会话直接作废
    private func loadCachedSession() -> Session? {
        guard let file = read(SessionFile.self, from: sessionFileURL) else { return nil }
        if let storedOrigin = file.serverOrigin {
            let currentOrigin = OfflineQueueScope.normalizeServerOrigin(api.baseURL.absoluteString)
            guard storedOrigin == currentOrigin else {
                // 旧会话属于另一台服务器：会话文件与它名下的分类 / 预算缓存一并清掉，
                // 防止旧服务器的家庭 id 撞上新服务器的同号家庭时读到串台数据
                try? FileManager.default.removeItem(at: sessionFileURL)
                removeAllScopedSupportFiles()
                return nil
            }
        }
        let stored = file.session
        guard stored.family.members.contains(where: { $0.id == stored.user.id }) else { return nil }
        return stored
    }

    private func loadCachedCategories(familyId: Int) -> [Category] {
        guard let file = read(CategoriesFile.self, from: categoriesFileURL(familyId: familyId)) else { return [] }
        return file.categories.filter { $0.familyId == nil || $0.familyId == familyId }
    }

    private func loadCachedBudget(familyId: Int) -> BudgetFile? {
        guard let file = read(BudgetFile.self, from: budgetFileURL(familyId: familyId)),
              file.familyId == familyId else { return nil }
        return file
    }

    // MARK: - 磁盘

    private var sessionFileURL: URL {
        supportDirectory.appendingPathComponent("session.json")
    }

    private func categoriesFileURL(familyId: Int) -> URL {
        supportDirectory.appendingPathComponent("categories-\(String(familyId)).json")
    }

    private func budgetFileURL(familyId: Int) -> URL {
        supportDirectory.appendingPathComponent("budget-\(String(familyId)).json")
    }

    private var supportDirectory: URL {
        if let customDirectory { return customDirectory }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("FamilyBills", isDirectory: true)
    }

    /// 清除历史切换家庭可能残留的所有 categories-*.json 与 budget-*.json
    private func removeAllScopedSupportFiles() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: supportDirectory, includingPropertiesForKeys: nil) else { return }
        for file in files {
            let name = file.lastPathComponent
            if name.hasPrefix("categories-") || name.hasPrefix("budget-") {
                try? fm.removeItem(at: file)
            }
        }
    }

    private func write<T: Encodable>(_ value: T, to url: URL) {
        guard let data = try? APIJSON.encoder.encode(value) else { return }
        do {
            try StorageProtection.ensureProtectedDirectory(at: url.deletingLastPathComponent())
            try data.write(to: url, options: StorageProtection.protectedWriteOptions)
        } catch {
            // 存储不可用（隐私模式/配额）时静默放弃
        }
    }

    private func read<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? APIJSON.decoder.decode(T.self, from: data)
    }
}
