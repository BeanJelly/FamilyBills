# 规格：iOS 26/27 现代通知与提醒系统（UserNotifications）

> **设计背景与平台边界**：
> 本项目当前采用无签名 IPA 构建（`CODE_SIGNING_ALLOWED=NO`，无付费 Apple Developer `aps-environment` 权限，且后端暂无 APNs 设备注册接口）。
> 因此本方案基于 Apple **iOS 17–26/27 最新 `UserNotifications` 标准** 构建完整的原生本地通知与交互体系——**无签名自签 / TrollStore / 正式签名全环境开箱即用**，同时为后续接入正式签名 APNs 远程推送预留清晰扩展位。

---

## 一、iOS 26/27 现代标准核心特性

1. **Swift Concurrency 原生异步接口（零旧版弃用 API）**
   - 使用 `UNUserNotificationCenter.current().requestAuthorization(options:)`、`notificationSettings()`、`add(_:)`、`pendingNotificationRequests()`。
   - **角标管理**使用 iOS 17+ 现代异步 API：`try? await UNUserNotificationCenter.current().setBadgeCount(count)`（绝不使用已弃用的 `UIApplication.shared.applicationIconBadgeNumber`）。
   - **代理协议严格适配 Swift 6.4 并发**（`SWIFT_DEFAULT_ACTOR_ISOLATION = nonisolated`、`SWIFT_STRICT_CONCURRENCY = complete`）：使用无可变状态的 `final class NotificationCenterDelegate: NSObject, UNUserNotificationCenterDelegate, Sendable`，实现现代 `async` 协议方法 `willPresent` 与 `didReceive`，通过 `await NotificationCoordinator.shared...` 安全切换至 `@MainActor`（零 `@unchecked Sendable`、零 `DispatchQueue.main`、零 `nonisolated(unsafe)`）。
2. **专注模式与通知摘要友好（`interruptionLevel` + `relevanceScore` + `threadIdentifier`）**
   - 日常习惯提醒（每日记账、每日称重）：`interruptionLevel = .active`，`relevanceScore = 0.55`，`threadIdentifier = "familybills.daily"`。
   - 财务到期与预算预警（周期账单、信用卡还款、待收回逾期、预算 80%/100%）：`interruptionLevel = .active`，`relevanceScore = 0.85`，`threadIdentifier = "familybills.bills"` / `"familybills.budget"`。
   - 家庭聊天新消息：`interruptionLevel = .active`，`relevanceScore = 0.9`，`threadIdentifier = "familybills.chat"`（前台已处于聊天 Sheet 时自动抑制重复横幅）。
3. **长按可交互通知按钮（`UNNotificationCategory` + `UNNotificationActionIcon`）**
   - 全部 Category 在 App 启动阶段（`FamilyBillsAppDelegate.application(_:didFinishLaunchingWithOptions:)`）注册完成，并配现代 SF Symbol 图标（`UNNotificationActionIcon(systemImageName:)`）：
     - `fb.cat.dailyLedger`：主操作「记一笔」（`plus.circle` → 打开 `.editor(.newEntry)`）
     - `fb.cat.dailyWeight`：主操作「记体重」（`scalemass` → 跳转 `.weight`）
     - `fb.cat.billDue`：「去记账」（`plus.circle`）、「查看详情」（`list.bullet` → 按通知路由跳转 `.recurring` / `.accounts` / `.receivables`）
     - `fb.cat.budget`：「查看预算」（`wallet.pass` → 跳转 `.budget`）
     - `fb.cat.chat`：「打开聊天」（`bubble.left.and.bubble.right` → 打开 `.chat`）
4. **冷启动 / 热启动 / Face ID 应用锁安全路由**
   - 复用与 `QuickActions` 相同的 `@MainActor @Observable` 桥接模型（`NotificationCoordinator.shared`）：
     - 点击通知或通知操作按钮后，先解析为 `NotificationDestination` 入队；
     - 等 `AppModel.hasBootstrapped && session.phase == .signedIn && !isLocked` 全部满足后才消费跳转，**绝不绕过 Face ID 应用锁**，同时遵守未保存记账草稿保护（`editor.isDirty || editor.isBusy`）。
5. **锁屏隐私模式联动（`app.settings.privacyOn`）**
   - 所有通知文案构造器均显式接收 `privacyOn: Bool`；隐私模式开启时，通知自动隐藏具体金额、交易对手与聊天正文预览（仅展示通用提示，如「有一笔周期账单明天到期」「收到一条新的家庭消息」）。
6. **64 条挂起上限安全治理 & 命名空间隔离**
   - 统一使用 `fb.` 标识符前缀（`fb.daily.ledger`、`fb.daily.weight`、`fb.bill.recurring.*`、`fb.bill.credit.*`、`fb.bill.receivable.*`、`fb.budget.*`、`fb.chat.*`、`fb.test`）。
   - 到期账单类通知按日期升序取未来 30 天内最近的 **最多 24 条**，远低于 iOS 64 条挂起上限；重新排期前精准移除对应前缀旧请求，不留僵尸通知。

---

## 二、5 项具体通知能力与触发规则

| 能力 | 默认状态 | 触发规则 | 点击目标 |
| --- | --- | --- | --- |
| 1. 每日记账提醒 | 默认关闭（用户主动开启后请求权限） | 每天自定义时刻（默认 `21:00`）循环触发（`UNCalendarNotificationTrigger(repeats: true)`） | `.addEntry`（打开记账编辑器） |
| 2. 每日称重提醒 | 默认关闭 | 每天自定义时刻（默认 `08:30`）循环触发 | `.recordWeight`（打开体重记录页） |
| 3. 账单与还款到期提醒 | 默认开启（获授权后生效） | 登录/回前台/数据变更时自动拉取 `recurring.list()`、`accounts.creditBills()`、`settlement.receivables(progress: "open", size: 50)`，为未来 30 天内的到期项在**到期日前 1 天 09:00**（若就是今天/明天则顺延至合法未来时刻，过期不补发）排期，最多 24 条 | 周期账单→`.openRecurring`；信用卡→`.openAccounts`；待收回→`.openReceivables` |
| 4. 月度预算预警 | 默认开启（获授权后生效） | 记账/数据刷新后检查当月净支出占可用预算（`budgetTotal + budgetCarry`）比例，达到 80% / 100% 时各触发 1 次（`UserDefaults` 按 `yyyy-MM` 键值去重，绝不刷屏） | `.openBudget` |
| 5. 家庭聊天消息提醒 & 角标 | 默认开启（获授权后生效） | `ChatStore` 同步发现未读数上升且聊天面板未打开时触发本地横幅（遵守隐私模式）；同时通过 `UNUserNotificationCenter.current().setBadgeCount(unread)` 同步主屏未读角标（登出时清 0） | `.openChat` |

---

## 三、文件改动清单

| 类型 | 文件 | 说明 |
| --- | --- | --- |
| 新增 | `FamilyBills/App/Notifications.swift` | `NotificationDestination`、`NotificationPayloadBuilder`（纯函数可单测）、`NotificationCoordinator`、`NotificationCenterDelegate`、`NotificationScheduler`（全量排期、预算去重预警、聊天提醒、测试通知、角标同步） |
| 新增 | `FamilyBills/Features/Notifications/NotificationSettingsView.swift` | iOS 26 Liquid Glass「通知与提醒」设置页（权限状态卡 + 跳系统设置 + 日常提醒开关与时间选择 + 财务/消息开关 + 隐私联动说明 + 3 秒测试通知与手动重同步 + APNs 正式签名说明） |
| 修改 | `FamilyBills/App/AppSettings.swift` | 持久化通知偏好键：`dailyLedgerReminderEnabled` / `dailyLedgerReminderMinutes`（默认 21:00 = 1260）、`dailyWeightReminderEnabled` / `dailyWeightReminderMinutes`（默认 08:30 = 510）、`billDueReminderEnabled`（默认 true）、`budgetAlertEnabled`（默认 true）、`chatNotificationEnabled`（默认 true） |
| 修改 | `FamilyBills/App/QuickActions.swift` | 在 `FamilyBillsAppDelegate` 中添加 `private let notificationDelegate = NotificationCenterDelegate()`，并在 `application(_:didFinishLaunchingWithOptions:)` 注册 `UNUserNotificationCenter.current().delegate` 与 `NotificationScheduler.registerCategories()` |
| 修改 | `FamilyBills/App/Router.swift` | `Route` 新增 `.notifications`（`tab = .settings`，`title = "通知与提醒"`） |
| 修改 | `FamilyBills/App/RouteDestinationView.swift` | `switch route` 新增 `case .notifications: NotificationSettingsView()` |
| 修改 | `FamilyBills/App/UITestSupport.swift` | `parseRoute` 补充 `case "notifications": return .notifications`（如存在） |
| 修改 | `FamilyBills/App/AppModel.swift` | 接入 `consumePendingNotificationIfReady()`、`performNotification(_:)`、`syncNotifications()`（在 `didSignIn()` / `didBecomeActive()` / `dataChanged()` 防抖调度，登出时清空挂起通知与角标 0）；接入聊天未读变化通知回调与预算预警检查 |
| 修改 | `FamilyBills/App/RootView.swift` | 同步 `NotificationCoordinator.shared.isChatSheetOpen`、监听 `NotificationCoordinator.shared.pendingDestination`、`app.isLocked`、`app.session.phase`、`app.chat.unread`（同步角标与新消息本地通知） |
| 修改 | `FamilyBills/Features/Settings/SettingsHomeView.swift` | 在「通用」分组新增入口行：`navigationRow(.notifications, icon: "bell.badge", title: "通知与提醒", value: notificationStatusText)` |
| 新增 | `FamilyBillsTests/NotificationTests.swift` | Swift Testing 单元测试：路由解析（含点击正文与点击各 Action 按钮）、隐私模式文案脱敏、未来 30 天到期排期与 24 条上限裁剪、预算 80%/100% 阈值判定、每日时间分钟数换算、`NotificationCoordinator` 入队/消费/清空 |

> 注意：**不修改 `project.yml`、不新增 `.entitlements` 文件、不调用 `registerForRemoteNotifications()`**，确保无签名 IPA 在 GitHub Actions `xcode-27` 上零错误编译。

---

## 四、Swift 6 关键避坑清单（实现必守）

1. `NotificationCenterDelegate` 必须是无存储属性的 `final class ...: NSObject, UNUserNotificationCenterDelegate, Sendable`，只实现 `async` 版 `willPresent` 与 `didReceive`——**切勿**加 `@MainActor` 到 `NotificationCenterDelegate` 上，否则会与 `UNUserNotificationCenterDelegate` 的 nonisolated 协议要求冲突！
2. 禁止使用已弃用的 `UIApplication.shared.applicationIconBadgeNumber`；一律用 `try? await UNUserNotificationCenter.current().setBadgeCount(max(0, count))`。
3. 所有 `View` 结构体（含 `private struct`）一律标 `@MainActor struct ...: View`；所有 `@Observable` 类标 `@MainActor`；不驱动 UI 的任务句柄/节流时间戳加 `@ObservationIgnored`。
4. 字符串里插值整数一律写 `\(String(...))`（Rule 27）；禁止 `try!`、`as!`、`fatalError`、`Timer`、`DispatchQueue.main`、`Task.detached`、`actor`、`@unchecked Sendable`、`async let`、`withTaskGroup`、`assumeIsolated`、`nonisolated(unsafe)`、`@preconcurrency import`。
5. `AppSettings` 新增字段使用 `defaults.object(forKey:) == nil` 区分「从未设置过（取默认 `true`/默认分钟数）」与「用户主动设为 `false`/0」。
6. `NotificationSettingsView` 严格遵守 `docs/02-DESIGN-SYSTEM.md` 与 `oil-ui`：实底卡片 `.cardSurface()`、`Toggle(...).tint(Theme.primary)`、`minHeight: 44`、`.contentMargins(.bottom, 96, for: .scrollContent)`、`.sensoryFeedback`。
