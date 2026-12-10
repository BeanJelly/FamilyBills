# 任务 A6 · 应用壳（入口 / AppModel / 路由 / 根级 Sheet / 根视图）

项目根目录：`D:\workspace\idea\familyBills`（iOS 应用 FamilyBills；源码根 `FamilyBills/`）
Web 源（只读参考）：`D:\workspace\idea\jizhang\frontend\src\App.vue`、`components\AppLayout.vue`、`router.ts`、`stores/ui.ts`

## 必读（按顺序）

1. `docs/04-WORKER-RULES.md`（全文）
2. `docs/01-ARCHITECTURE.md`（全文）
3. `docs/01c-CONTRACT-APP.md`（全文——**这就是你的规格**，类型 / 属性 / 方法签名逐字实现）
4. `docs/02-DESIGN-SYSTEM.md` §1、§3、§4、§5（分层、动态字体、触觉、API 速查）
5. `docs/01b-CONTRACT-CORE.md` §3.10、§4（仓库的签名）
6. 上面列出的 Web 源（AppLayout 的生命周期 / 全局监听 / 离线重放逻辑要移植到 `AppModel`）
7. **真实源码**（已由 A1–A5 落地，写之前先读）：`FamilyBills/Core/**`、`FamilyBills/DesignSystem/**`

## 目标

把应用的「骨架」搭起来：`@main` 入口、唯一依赖容器 `AppModel`、三 Tab 导航、路由表、根级 Sheet 排队、生命周期与全局联动、
悬浮液态玻璃按钮。**所有功能页面由别的任务实现**——你只负责把它们按契约名字接进来。

> **注意**：任务 A5（`Core/Stores/` 下的 `SessionStore / OfflineQueue / OfflineCache / QuickEntryStore / ToastCenter / ConnectivityMonitor`）
> 可能与你同时进行——这些类型若还没出现在源码里，**一律按 `docs/01b-CONTRACT-CORE.md` §4 的签名调用**（不要自己实现它们，也不要创建占位）。
> A5 可能修正契约笔误：若它的源码已存在，以源码为准并在汇报里指出差异。

## 自检（在写代码之前先跑一次）

`python -I tools/check_usage.py --only FamilyBills/App`：核对你对 `app.*` 链、枚举 case、构造调用的写法与真实声明一致，问题数必须为 0（A5 未落地导致的缺失可忽略，落地后复核）。

## 你负责的文件（`FamilyBills/App/`，共 9 个）

| 文件 | 内容 |
| --- | --- |
| `FamilyBillsApp.swift` | `@main struct FamilyBillsApp: App`（`01-ARCHITECTURE.md` §3） |
| `AppSettings.swift` | `AppConfig`、`AppearanceSetting`、`AppSettings` |
| `Router.swift` | `AppTab`、`Route`、`Router` |
| `SheetCoordinator.swift` | `EntrySeed`、`TransferSeed`、`ReceivableMarkSource`、`EditorMode`、`ReceivableEditorContext`、`AppSheet`、`EditorState`、`SheetCoordinator` |
| `AppModel.swift` | `AppModel` |
| `RootView.swift` | `RootView`、`BootView`、`ConnectionGateView` |
| `MainTabView.swift` | `MainTabView`、`FloatingControls` |
| `RouteDestinationView.swift` | `RouteDestinationView` |
| `AppSheetView.swift` | `AppSheetView` |

不要创建其它文件；不要实现任何功能页面。

## 实现要点

### AppSettings

* `init()` 从 `UserDefaults.standard` 读回：键 `settings.serverURL`（String）、`settings.appearance`（rawValue）、
  `settings.privacy`（Bool）、`settings.biometricLock`（Bool）、`settings.onboardingSkipped`（Bool）；缺省用契约默认值。
  任一属性变化（`didSet`）立即写回。
* `baseURL`：`URL(string: serverURLString)`，去掉末尾 `/`；为空串时用 `AppConfig.defaultServerURLString`；仍失败 → `nil`。
* `colorScheme`：`.light → .light`、`.dark → .dark`、`.system → nil`。

### Router

* `paths` 初值三个空数组；`binding(for:)` = `Binding(get: { paths[tab, default: []] }, set: { paths[tab] = $0 })`。
* `open(_ route:)`：`selectedTab = route.tab`；若 `paths[tab]` 已含该路由（`==` 比较；带关联值的比较整体相等）则 pop 到它，
  否则 push。
* `showLedgerStatement(month:)`：`selectedTab = .ledger`、`paths[.ledger] = []`、`ledgerStatementMonth = month`；
  `consumeStatementRequest()` 置 nil。
* `requestLedgerSearchFocus()`：切到账单 Tab，`ledgerSearchFocusTick += 1`。
* `requestLedgerFilter(_:)`：切到账单 Tab，`paths[.ledger] = []`，`ledgerFilterRequest = request`；
  `consumeFilterRequest()` 置 nil。`LedgerFilterRequest` 定义在 `Router.swift`（`01c §2`）。
* `Route.title`：见 `01c §5`（「月度复盘」「年度报告」「家庭净资产」「家庭成员与邀请」「分类管理」「标签管理」「预算管理」「订阅与日历」
  「周期账单」「资金账户」「储蓄目标」「待收回」「回收站」「导入账单」「体重记录」「账号与安全」「系统管理」「使用帮助」；
  `.accountFlow` → `"账户流水"`）。

### SheetCoordinator

* `private var queue: [AppSheet] = []`（`@ObservationIgnored`）。
* `present`：`current == nil` → `current = sheet`；否则 `queue.append(sheet)`（去重：队列里已有相等的则不重复加）。
* `replace(with:)`：`queue.insert(sheet, at: 0)` 再 `dismiss()`。
* `dismiss()`：`current = nil`。
* `handleDismissed()`：`current = queue.isEmpty ? nil : queue.removeFirst()`。
* `dismissAll()`：`queue.removeAll(); current = nil`。
* `AppSheet.id`：`"<case 名>-<关联值>"`（用 `String(describing:)` 拼即可）。

### AppModel（`01c §4` + 下面的行为细节）

* `init()`：按依赖顺序创建全部成员（`AppSettings` → `APIClient` → `Services` → 各仓库 → `ChatStore(api:chat:session:)`）；最后设置
  `api.onUnauthorized = { [weak self] in self?.handleUnauthorized() }`；`offlineQueue = OfflineQueue(send: { item in
  try await api.requestEmpty(.post, item.path, body: item.body) })`。
* `bootstrap()`：`connectivity.start()` → `await session.initialize()` → 已登录：`await didSignIn()`、`lockIfNeeded()`
  （锁定后立即 `Task { await unlock() }` 触发系统验证）。
* `didSignIn()`：`chat.start()`；`await session.loadCategories()`；`await replayPending()`。
* `replayPending()`：`connectivity.isOnline && offlineQueue.pendingCount > 0 && offlineQueue.belongsToCurrent(userId: currentMemberID)`
  才执行 `await offlineQueue.replay()`；成功 > 0 → `usage.track(.offlineReplay)`、`toast.success("已同步 N 笔离线记账")`、`dataChanged()`；
  失败 > 0 → `toast.show("有 N 笔离线记账未能同步，请在账单页处理", style: .warning)`。
* `didBecomeActive()`：`chat.resume()`；`lockIfNeeded()`（已开启且当前未在验证中 → `isLocked = true` 并 `Task { await unlock() }`）；
  离开超过 30 秒 → `Task { try? await session.refresh() }` 且 `resumeTick += 1`。
* `didEnterBackground()`：`chat.pause()`；记录时间；`lockIfNeeded()`。
* `identityChanged(from:to:)`：`old` 非空且 `old != new` 时，若 `editor.ownerUserID != currentMemberID` →
  `editor.isDirty = false; editor.isBusy = false; editor.pendingScreenshot = nil; sheets.dismissAll()`；
  `to` 非空 → `Task { await didSignIn() }`，`to` 为空 → `chat.stop()`。
* `handleUnauthorized()`：`chat.stop()`；`session.clear()`（编辑器状态保留在内存）。
* `signOut()`：`try? await services.auth.logout()`；`sheets.dismissAll()`；`editor` 复位；`demo = false`；`chat.stop()`；`session.clear()`。
* `dataChanged(_:)`：`revision += 1`；`entry` 非空时 `recentEntry = entry`。
* `handleURL`：把 URL 归一成「路径段数组」= `[host] + pathComponents`（去掉空串与 `/`），查询项用 `URLComponents(url:resolvingAgainstBaseURL:false)?.queryItems`：
  * `["join", token]` → 按 `01c §4`；
  * `["chat"]` → `sheets.present(.chat)`；
  * `["statement"]` + `month` 合法 → `router.showLedgerStatement(month:)`；
  * `["review"]` + `month` → `router.open(.review(initialMonth: month))`；
  * `["report", year]` → `router.open(.report(year: Int(year) ?? 当前年))`；
  * `["statistics"] / ["settings"] / ["ledger"]` → 切 Tab。未登录时除 join 外一律忽略。
* 应用锁：`lockIfNeeded()` = `if settings.biometricLockEnabled { isLocked = true }`；
  `unlock()`：`LAContext`，`canEvaluatePolicy(.deviceOwnerAuthentication)` 为 false → `isLocked = false`；
  否则 `evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "解锁小家账本")`（completion 形式 + `withCheckedContinuation`），
  成功 `isLocked = false`，失败保持 `true`。`import LocalAuthentication`。

### RootView

```text
ZStack {
    AmbientBackground()
    switch app.session.phase {
        case .booting:        BootView()               // 品牌方块 + “正在翻开你们的账本…” + ProgressView
        case .unreachable:    ConnectionGateView()     // AsyncStateView(kind: .error, title: "暂时连接不上账本", …, actionTitle: "重新连接")
        case .signedOut:      AuthFlowView()           // A7
        case .signedIn:       MainTabView()
    }
}
.overlay { if app.isLocked { AppLockView() } }         // A7
.overlay(alignment: .top) { ToastOverlay() }
.sheet(item: <见 01c §3>, onDismiss: { app.sheets.handleDismissed() }) { AppSheetView(sheet: $0) }
.preferredColorScheme(app.settings.colorScheme)
.task { await app.bootstrap() }
.onChange(of: scenePhase) { _, phase in … }              // active → didBecomeActive；background → didEnterBackground
.onChange(of: app.session.scope, initial: false) { old, new in app.identityChanged(from: old, to: new) }
.onChange(of: app.connectivity.isOnline) { _, online in if online { Task { await app.replayPending() } } }
.onOpenURL { app.handleURL($0) }
```

`ConnectionGateView` 的「重新连接」：`busy` 期间显示进度；调 `await app.session.initialize(force: true)`，
成功（`session.phase == .signedIn`）则什么都不做，仍连不上则 `toast`。

### MainTabView 与 FloatingControls

* `TabView(selection: $app.router.selectedTab)`，三个 `Tab(_:systemImage:value:)`：账单 `book.closed`、统计 `chart.bar.xaxis`、我的 `person.2`；
  `.tabBarMinimizeBehavior(.onScrollDown)`。
* 每个 Tab：`NavigationStack(path: app.router.binding(for: tab)) { 根视图.navigationDestination(for: Route.self) { RouteDestinationView(route: $0) } }`，
  再 `.overlay(alignment: .bottomTrailing) { FloatingControls(tab: tab) }`。
  根视图：`.ledger → app.demo ? DemoLedgerView() : LedgerView()`；`.statistics → app.demo ? DemoStatsView() : StatisticsView()`；`.settings → SettingsHomeView()`。
  （三个类型 + 两个 Demo 类型由别的任务实现，**不要创建占位或桩**。）
* `FloatingControls(tab:)`：
  * 聊天按钮：`app.demo` 时隐藏；图标 `message`，右上角未读角标（`app.chat.unread > 0`，`Theme.danger` 圆 + 白字，> 99 显示 `99+`）；
    点击 `app.sheets.present(.chat)`；`.accessibilityLabel(app.chat.unread > 0 ? "聊天，N 条未读消息" : "打开聊天")`。
  * 记一笔按钮：`!app.demo` 且（`tab != .settings` 或 `tab == .settings` 且当前路径末项是 `.trash` / `.receivables`）时显示；
    图标 `plus`，`glassCircle(tint: Theme.primary)`（60pt）；点击 `app.sheets.present(.editor(.newEntry))`。
  * 两个按钮放进同一个 `GlassEffectContainer(spacing: 20)`，`VStack(alignment: .trailing, spacing: 12)`，
    `.padding(.trailing, 20).padding(.bottom, 12)`。
* `RouteDestinationView` / `AppSheetView`：按 `01c §5` 两张表 `switch` 构造对应视图（`.join(token:)` → `JoinView(token: token, embedded: false)`）。

## 自检

1. `python -I tools/check_swift.py --only FamilyBills/App`：`ERROR 0`、`WARN 0`。
2. `check_swift.py` 的 `[MISS]`：`App` 分组类型、`AppModel` / `Router` / `SheetCoordinator` / `EditorState` / `AppSettings` /
   `AppConfig` / `Route` / `AppSheet` / `EditorMode` 的成员为 0（`Features`、`Chat` 分组的缺失是别的任务，忽略）。
3. 对照 `01c` 把每个类型、每个成员逐个打勾。

## 汇报

按 `docs/04-WORKER-RULES.md` §5。
