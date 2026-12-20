# 01c · 契约：应用壳（AppModel / 路由 / Sheet / 设置）

> 任务 **A6** 实现本文；其它任务只读、按名调用。视图层是并行开发的，**类型名、枚举 case、参数标签必须逐字一致**。

---

## 1. 常量与本地设置

```swift
// App/AppSettings.swift
import SwiftUI

enum AppConfig {
    /// 默认服务器（用户可在登录页修改并持久化）
    static let defaultServerURLString = "https://money.wangmazi.net"
    /// 登录设备类型：同类型会话互斥（原生登录会挤掉 iPhone PWA 的会话）
    static let loginDevice = "MOBILE"
    /// 网页写入协议版本（请求头 X-Ledger-Client-Protocol）
    static let clientProtocol = "2"
    /// 应用版本：读构建注入的 CFBundleShortVersionString（project.yml 的 MARKETING_VERSION），拿不到时回退兜底值
    static let appVersion = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0.1"
}

enum AppearanceSetting: String, Codable, Hashable, Sendable, CaseIterable {
    case system, light, dark

    var title: String {           // 跟随系统 / 浅色 / 深色
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }
}

/// 设备级设置（UserDefaults 持久化，各设备独立）
@MainActor @Observable
final class AppSettings {
    var serverURLString: String                 // 默认 AppConfig.defaultServerURLString
    var appearance: AppearanceSetting           // 默认 .system
    /// 隐私模式：金额一键打码
    var privacyOn: Bool                         // 默认 false
    /// Face ID / 密码解锁应用
    var biometricLockEnabled: Bool              // 默认 false
    /// 新家庭上手引导已跳过
    var onboardingSkipped: Bool                 // 默认 false

    init()
    /// 解析失败返回 nil
    var baseURL: URL? { get }
    /// 供 RootView.preferredColorScheme 使用；.system → nil
    var colorScheme: ColorScheme? { get }
}
```

---

## 2. 路由

```swift
// App/Router.swift
import SwiftUI

enum AppTab: Hashable, Sendable { case ledger, statistics, settings }

/// 三个 Tab 共用的路径类型
enum Route: Hashable, Sendable {
    // —— 统计组（Tab: 统计）——
    /// nil = 当月
    case review(initialMonth: String?)
    case report(year: Int)
    case netWorth

    // —— 我的组（Tab: 我的）——
    case family, categories, tags, budget, subscriptions, recurring, accounts, goals
    case receivables, trash, importCSV, weight, security, system, help
    case accountFlow(accountID: Int)
}

extension Route {
    /// 该路由所属的 Tab
    var tab: AppTab { get }
    /// 页面标题（navigationTitle 用）
    var title: String { get }
}

@MainActor @Observable
final class Router {
    var selectedTab: AppTab = .ledger
    private(set) var paths: [AppTab: [Route]] = [:]

    /// 供 NavigationStack(path:) 使用
    func binding(for tab: AppTab) -> Binding<[Route]>
    /// 切到对应 Tab 并 push；栈里已有同一路由则只切 Tab / 弹到它
    func open(_ route: Route)
    func popToRoot(_ tab: AppTab)
    func goLedger()
    // —— 跨页指令 ——
    /// 让账单页切到该月并打开对账单（深链 / 复盘页跳转）
    func showLedgerStatement(month: String)
    /// 让账单页聚焦搜索框
    func requestLedgerSearchFocus()
    /// 让账单页按给定条件筛选（详情里点 #标签、统计页「在账单页查看与筛选」）
    func requestLedgerFilter(_ request: LedgerFilterRequest)
    /// 账单页消费完指令后调用
    func consumeStatementRequest()
    func consumeFilterRequest()

    private(set) var ledgerStatementMonth: String?
    private(set) var ledgerSearchFocusTick: Int = 0
    private(set) var ledgerFilterRequest: LedgerFilterRequest?

    /// 邀请链接带入的 token（familybills://join/<token>）；JoinView 消费
    var pendingJoinToken: String?
}

/// 跨页带到账单页的筛选条件（全部可选）
struct LedgerFilterRequest: Hashable, Sendable {
    var type: EntryType?
    var beneficiary: String?
    var memberID: Int?
    /// yyyy-MM-dd
    var start: String?
    var end: String?
    var sort: EntrySort?
    /// 备注关键词（含 #标签）
    var keyword: String?
    /// 是否搜索全部日期
    var allDates: Bool = false
}
```

**导航规则**

* 每个内容页自己设置 `.navigationTitle(route.title)`（或更具体的标题）。
* 页面间跳转统一用 `app.router.open(.budget)`；列表内的下钻也可用 `NavigationLink(value: Route.xxx)`。
* Tab 栏在所有层级保持可见（与 Web 端底部导航一致）。

---

## 3. 根级 Sheet 与编辑器状态

```swift
// App/SheetCoordinator.swift
import Foundation

/// 复制记账预填的白名单字段
struct EntrySeed: Hashable, Sendable {
    var type: EntryType
    var amount: String
    var categoryID: Int
    var note: String
}

/// 新建转账的预填（如信用卡「还款」：预选转入卡并带默认备注）
struct TransferSeed: Hashable, Sendable {
    var inAccountID: Int?
    var note: String?
}

/// 标记待报销 / 代垫时的来源支出摘要
struct ReceivableMarkSource: Hashable, Sendable {
    var id: Int
    var version: Int
    var amount: Decimal
    var categoryName: String
    var occurredOn: String
}

/// 记账编辑器的打开方式
enum EditorMode: Hashable, Sendable {
    case newEntry
    case editEntry(Entry)
    case copyEntry(EntrySeed)
    /// seed 为 nil 表示空白新建转账
    case newTransfer(TransferSeed?)
    case editTransfer(Transfer)
}

struct ReceivableEditorContext: Hashable, Sendable {
    enum Mode: Hashable, Sendable {
        /// kind = REIMBURSEMENT / ADVANCE
        case mark(kind: String)
        case receipt
        case edit
    }
    var mode: Mode
    var source: ReceivableMarkSource?
    var receivable: ReceivableView?
}

/// 全 App 唯一的根级 Sheet 枚举
enum AppSheet: Hashable, Identifiable, Sendable {
    case editor(EditorMode)
    /// 登记退款
    case recovery(Entry)
    case receivableEditor(ReceivableEditorContext)
    case entryDetail(Entry)
    case transfers(month: String, start: String, end: String)
    case statement(id: Int)
    case chat
    /// 已登录时通过邀请链接加入（familybills://join/<token>）
    case join(token: String)

    /// 仅用于 SwiftUI 的身份比较（case 名 + 关联值）
    var id: String { get }
}

/// 编辑器运行时状态（对应 Web 端 ui.editorDirty / editorBusy / editorUserId / pendingScreenshot）
@MainActor @Observable
final class EditorState {
    var isDirty = false
    var isBusy = false
    /// 打开编辑器时的登录用户 id：登录过期后同一用户重登可恢复草稿；换账号则丢弃
    var ownerUserID: Int?
    /// 全局粘贴 / 分享进来的待识别截图
    var pendingScreenshot: Data?
}

/// 同一时刻只呈现一个根级 Sheet；其余排队
@MainActor @Observable
final class SheetCoordinator {
    private(set) var current: AppSheet?

    /// 没有展示中的 Sheet → 立即展示；否则入队，当前关闭后自动展示
    func present(_ sheet: AppSheet)
    /// 关闭当前并在其后展示新的（例：账目详情 → 编辑）
    func replace(with sheet: AppSheet)
    /// 关闭当前
    func dismiss()
    /// 清空队列并关闭全部
    func dismissAll()
    /// 由根视图 `.sheet(onDismiss:)` 调用：关闭完成后取队列下一个；视图代码不要调用
    func handleDismissed()
}
```

**根级 Sheet 的使用约定（所有功能任务遵守）**

| 场景 | 写法 |
| --- | --- |
| 打开记账 | `app.sheets.present(.editor(.newEntry))` |
| 查看账目详情 | `app.sheets.present(.entryDetail(entry))` |
| 详情里点「编辑」 | `app.sheets.replace(with: .editor(.editEntry(entry)))` |
| 详情里点「登记退款」 | `app.sheets.replace(with: .recovery(entry))` |
| 关闭当前 Sheet | `app.sheets.dismiss()`（Sheet 内的关闭按钮 / 完成按钮 / 手势下拉都走这里） |
| 在编辑器 Sheet 里再开一个 Sheet | 由编辑器自己 `.sheet(item:)` 呈现（不经过 `SheetCoordinator`） |

**根视图的呈现方式（A6 实现，供理解）**

```swift
.sheet(
    item: Binding<AppSheet?>(
        get: { app.sheets.current },
        set: { if $0 == nil { app.sheets.dismiss() } }
    ),
    onDismiss: { app.sheets.handleDismissed() }
) { sheet in
    AppSheetView(sheet: sheet)
}
```

---

## 4. `AppModel`（唯一依赖容器）

```swift
// App/AppModel.swift
import SwiftUI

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

    // —— 变更通知 ——
    /// 任一写操作成功后 +1；列表 / 统计页据此重载
    private(set) var revision: Int = 0
    /// 最近一次新建成功的账目
    private(set) var recentEntry: Entry?
    /// 切回前台超过 30 秒时 +1
    private(set) var resumeTick: Int = 0
    /// 示例模式（仅内存，不持久化）
    private(set) var demo: Bool = false

    init()

    /// 启动：连通性监听 → 会话初始化 → 已登录则启动聊天、预载分类、重放离线队列
    func bootstrap() async
    /// 切回前台：离开超过 30 秒 → 刷新会话 + resumeTick + 1
    func didBecomeActive()
    /// 进入后台
    func didEnterBackground()

    /// 写操作成功后调用：revision + 1；entry 非空时记为 recentEntry
    func dataChanged(_ entry: Entry? = nil)
    /// 任意请求 401：清会话并提示「登录已过期」；编辑器里没保存的新建账目存成 parkedDraft，
    /// 同一账号重新登录后自动恢复（见 EditorState）
    func handleUnauthorized()
    /// 退出登录：POST auth/logout（失败也继续）→ 清本地状态
    func signOut() async
    func enterDemo()
    func exitDemo()

    /// familybills:// 深链与（未来的）通用链接
    func handleURL(_ url: URL)
    /// 登录页修改服务器地址
    func updateServerURL(_ string: String)

    // —— 登录态联动 ——
    /// 登录 / 注册 / 邀请加入成功、`session.setSession` 之后调用：启动聊天、预载分类、重放离线队列
    func didSignIn() async
    /// 联网恢复 / 回到前台 / 启动时尝试重放离线队列（1 秒去抖由调用方保证）
    func replayPending() async
    /// RootView 在 `session.scope` 变化时调用：换账号则丢弃编辑器草稿并关闭全部根级 Sheet
    func identityChanged(from oldScope: String, to newScope: String)

    // —— 应用锁（Face ID / 密码，settings.biometricLockEnabled）——
    /// 为 true 时 RootView 覆盖 AppLockView
    private(set) var isLocked: Bool = false
    /// 开启了应用锁则置为锁定
    func lockIfNeeded()
    /// 系统生物识别 / 密码验证；成功解除锁定，失败保持锁定
    func unlock() async

    var currentMemberID: Int? { session.user?.id }
}
```

**`ChatStore` 契约**（任务 B9 实现；A6 只按下面的签名引用）：

```swift
enum ChatConnection: Hashable, Sendable { case connecting, connected, offline }

@MainActor @Observable
final class ChatStore {
    init(api: APIClient, chat: ChatService, session: SessionStore)   // 身份取自 session.current
    /// 未读数（悬浮聊天按钮角标）
    private(set) var unread: Int = 0
    private(set) var connection: ChatConnection = .connecting
    func start()      // 登录 / 会话恢复后：同步状态、连 SSE、轮询
    func stop()       // 登出：断流、清空
    func resume()     // 回到前台
    func pause()      // 进入后台
}
```

**深链 `handleURL`**（scheme `familybills`，以及 `https://<服务器域名>/...`）

| 路径 | 行为 |
| --- | --- |
| `join/<token>` | 未登录 → `router.pendingJoinToken = token`（AuthFlowView 直接显示邀请加入页）；已登录 → `sheets.present(.join(token: token))` |
| `chat` | `sheets.present(.chat)` |
| `statement?month=YYYY-MM` | `router.showLedgerStatement(month:)` |
| `review?month=YYYY-MM` | `router.open(.review(initialMonth: month))` |
| `report/<year>` | `router.open(.report(year:))` |
| `statistics` / `settings` / `ledger` | 切换到对应 Tab |

---

## 5. 视图命名契约（并行开发的接口面）

**路由目的地**（`RouteDestinationView(route:)` 内部按此构造，各功能任务提供这些类型）：

| Route | 视图初始化 | 提供者 |
| --- | --- | --- |
| （Tab 根） | `LedgerView()` | B1 |
| （Tab 根） | `StatisticsView()` | B4 |
| （Tab 根） | `SettingsHomeView()` | A7 |
| `.review(initialMonth:)` | `ReviewView(initialMonth: String?)` | B5 |
| `.report(year:)` | `ReportView(year: Int)` | B5 |
| `.netWorth` | `NetWorthView()` | B5 |
| `.accountFlow(accountID:)` | `AccountFlowView(accountID: Int)` | B5 |
| `.family` | `FamilySettingsView()` | B10 |
| `.categories` | `CategorySettingsView()` | B7 |
| `.tags` | `TagsSettingsView()` | B7 |
| `.budget` | `BudgetSettingsView()` | B6 |
| `.subscriptions` | `SubscriptionsView()` | B8 |
| `.recurring` | `RecurringSettingsView()` | B6 |
| `.accounts` | `AccountsSettingsView()` | B6 |
| `.goals` | `GoalSettingsView()` | B7 |
| `.receivables` | `ReceivablesView()` | B8 |
| `.trash` | `TrashView()` | B3 |
| `.importCSV` | `ImportView()` | B11 |
| `.weight` | `WeightSettingsView()` | B7 |
| `.security` | `SecuritySettingsView()` | B10 |
| `.system` | `SystemSettingsView()` | B11 |
| `.help` | `HelpView()` | A7 |

**根级 Sheet 内容**（`AppSheetView(sheet:)` 内部按此构造）：

| AppSheet | 视图初始化 | 提供者 |
| --- | --- | --- |
| `.editor(mode)` | `EntryEditorSheet(mode: EditorMode)` | B2 |
| `.recovery(entry)` | `RecoveryEditorSheet(source: Entry)` | B3 |
| `.receivableEditor(context)` | `ReceivableEditorSheet(context: ReceivableEditorContext)` | B3 |
| `.entryDetail(entry)` | `EntryDetailSheet(entry: Entry)` | B3 |
| `.transfers(month:start:end:)` | `TransferManagerSheet(month: String, start: String, end: String)` | B1 |
| `.statement(id)` | `StatementSheet(statementID: Int)` | B8 |
| `.chat` | `ChatSheet()` | B9 |
| `.join(token:)` | `JoinView(token: String, embedded: false)` | A7 |

**其它被壳引用的类型**：`AuthFlowView()`（A7，登录 / 注册 / 邀请加入的容器）、
`DemoLedgerView()` / `DemoStatsView()`（A7，示例模式）、`AppLockView()`（A7，应用锁遮罩）、`ChatStore`（B9）。
以上视图**全部只依赖环境里的 `AppModel`**，不再要求其它入参。

**壳自身拥有**（A6）：`FamilyBillsApp`、`RootView`、`BootView`、`ConnectionGateView`、`MainTabView`、
`FloatingControls`、`RouteDestinationView`、`AppSheetView`。

---

## 6. 生命周期一览

| 时机 | 动作 |
| --- | --- |
| 启动 | `RootView.task { await app.bootstrap() }` |
| `scenePhase == .active` | `app.didBecomeActive()`（聊天恢复；>30s 则刷新会话、`resumeTick + 1`） |
| `scenePhase == .background` | `app.didEnterBackground()`（聊天暂停） |
| `onOpenURL` | `app.handleURL(url)` |
| 任一请求 401 | `app.handleUnauthorized()` → `session.clear()` → 回登录页；编辑器状态留在内存，同一用户重登后继续 |
| 登录成功 | `session.setSession(session)` → `chat.start()`、预载分类 |
| 退出登录 | `app.signOut()` |
| 外观 | `RootView.preferredColorScheme(app.settings.colorScheme)` |
| 隐私模式 | 金额视图统一使用 `.privacyRedacted()`（设计系统） |


## 修订 · 2026-12-10 审计修复

- **应用锁**改用独立的顶层窗口 `PrivacyShield`（`App/PrivacyShield.swift`）：
  根视图上的 overlay 盖不住 `.sheet` / `.fullScreenCover` / 系统分享面板，它们都显示在根视图之上。
  `PrivacyShield.Mode`：`hidden` / `cover`（纯色遮罩）/ `lock`（应用锁），由 `RootView.shieldMode` 推导：
  `app.isLocked` → `.lock`；否则 `scenePhase != .active && settings.biometricLockEnabled` → `.cover`
  （进入后台时系统会抓多任务快照，所以要赶在 `.inactive` 就遮住）；其余 `.hidden`。
- 上锁只在进入后台时发生（`didEnterBackground` / `bootstrap`）；`didBecomeActive` 只负责解锁。
  以前每次从 `.inactive` 回到 `.active` 都会上锁，拉一下控制中心也要重新验证。
- `AppLockView` 只在 App 处于前台时自动尝试验证（`PrivacyShield.isForegroundActive()`）。
- `AppModel.handleUnauthorized()`：被登出前有会话才提示「登录已过期，请重新登录」；并置 `editor.parksDraftOnSignOut = true`。
- `AppModel.signOut()`：额外清除本服务器地址下的 Cookie（注销请求可能没到达服务器，否则下次启动会自动登录）；
  主动退出不留草稿（`editor.parksDraftOnSignOut = false`、`parkedDraft = nil`）。
- `AppModel.identityChanged(from:to:)`：同一账号重新登录且留有草稿（`editor.parkedDraft`）时自动打开编辑器恢复；
  换账号则丢弃草稿。删除无人调用的 `markResume()`。
- `EditorState` 新增：
  - `parkedDraft: ParkedDraft?`：登录过期被登出时，没保存的新建记账表单；
  - `parksDraftOnSignOut: Bool`（默认 true）：被登出时是否把草稿存下来。
- 新增值类型 `ParkedDraft`：`ownerUserID`、`isTransfer`、`entryType`、`amount`、`categoryID`、`memberID`、
  `beneficiary`、`accountID`、`outAccountID`、`inAccountID`、`feeAmount`、`occurredOn`、`occurredTime`、`note`、
  `discountAmount`、`markKind`。编辑器侧：`EntryEditorModel.parkIfNeeded(_:)`、`restore(_:)`、`restoredFromParked`；
  `EntryEditorSheet` 在消失时调用 `parkIfNeeded`。
- `SheetCoordinator.handleDismissed()`：`current` 非空时不再覆盖（关闭动画期间已经打开了新 Sheet 的情况）。
- `AppModel.handleURL`：`join` 的 token 必须是 43 位 base64url，否则忽略（它会原样拼进请求路径）。
- `SecuritySettingsView`：设备没有锁屏密码时禁用「Face ID 解锁」开关（`SecurityModel.deviceAuthAvailable`）。

## 修订 · 2026-12-11 界面修整

- `FloatingControls` 已删除：叠在内容上的「聊天 / 记一笔」悬浮按钮会挡住金额和图表。两个操作改成导航栏右上角的
  `ChatToolbarButton` / `AddEntryToolbarButton`（`DesignSystem/Components/PrimaryActions.swift`），由三个 Tab 首页各自的 toolbar 放置；
  `MainTabView.tabRoot` 不再叠加 overlay。`.floatingControlsInset()` 一并去掉。
- 截图支持（仅 DEBUG、带 `-uitest` 启动参数）：`App/UITestSupport.swift` 用 `UITestStubURLProtocol` 把全部接口请求交给
  `UITestFixtures`（`tools/gen_uitest_fixtures.py` 从模型定义生成的假数据），并按 `-uitest-tab / -uitest-route / -uitest-sheet / -uitest-appearance`
  摆好界面。正常运行和 Release 包不走这里。
