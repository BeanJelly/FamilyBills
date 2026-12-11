# 规格：方案 B 新图标（含夜间/色调适配）与主屏长按快捷功能（Quick Actions）

> **执行说明（交由 `glm-5.3-flash` 实现）**：
> 本文是可直接落地的完整实现规格。所有新图标 PNG 资产已预先生成并校验尺寸与色域，保存在 `Design/AppIcon/` 目录中；请严格按照本文的改动清单、代码契约与 Swift 6 并发约束逐项实现，并在完成后运行仓库自检脚本。
>
> **必读前提**：遵循 `docs/04-WORKER-RULES.md`（Swift 6.4、`SWIFT_DEFAULT_ACTOR_ISOLATION = nonisolated`、`SWIFT_STRICT_CONCURRENCY = complete`、部署目标 iOS 26.0、Xcode 27 / iOS 27 SDK）。
> **例外授权**：本任务明确需要修改 `FamilyBills/Resources/Assets.xcassets/AppIcon.appiconset/` 与 `FamilyBills/Support/Info.plist`，不修改 `project.yml`。

---

## 一、改动范围总览

| 类型 | 文件路径 | 说明 |
| --- | --- | --- |
| 替换资源 | `FamilyBills/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png` | 从 `Design/AppIcon/AppIcon.png` 拷贝（浅色默认，1024×1024 RGB PNG，无 Alpha） |
| 新增资源 | `FamilyBills/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-Dark.png` | 从 `Design/AppIcon/AppIcon-Dark.png` 拷贝（夜间模式，1024×1024 RGB PNG，无 Alpha） |
| 新增资源 | `FamilyBills/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-Tinted.png` | 从 `Design/AppIcon/AppIcon-Tinted.png` 拷贝（色调模式灰度图，1024×1024 RGB PNG，无 Alpha） |
| 修改配置 | `FamilyBills/Resources/Assets.xcassets/AppIcon.appiconset/Contents.json` | 声明 `any`（浅色）+ `dark`（夜间）+ `tinted`（色调）三态图标 |
| 修改配置 | `FamilyBills/Support/Info.plist` | 新增 `UIApplicationShortcutItems` 静态快捷菜单（4 项） |
| 新增代码 | `FamilyBills/App/QuickActions.swift` | `QuickAction` 枚举、`QuickActionBridge`、`FamilyBillsAppDelegate`、`FamilyBillsSceneDelegate` |
| 修改代码 | `FamilyBills/App/FamilyBillsApp.swift` | 接入 `@UIApplicationDelegateAdaptor(FamilyBillsAppDelegate.self)` |
| 修改代码 | `FamilyBills/App/AppModel.swift` | 增加 `hasBootstrapped`、`consumePendingQuickActionIfReady()`、`performQuickAction(_:)`，并在 `bootstrap()` / `signOut()` / `handleUnauthorized()` 联动 |
| 修改代码 | `FamilyBills/App/RootView.swift` | 监听 `QuickActionBridge.shared.pending`、`app.isLocked`、`app.session.phase`，在就绪后消费快捷操作 |
| 新增测试 | `FamilyBillsTests/QuickActionTests.swift` | Swift Testing 单元测试：验证 4 个 shortcutType 解析、非法值返回 nil、队列入队/取出/清空行为 |

> 注：`project.yml` 已通过 `sources: - path: FamilyBills` 和 `FamilyBillsTests` 自动收录目录内所有 `.swift` 文件，**无需修改 `project.yml`**。

---

## 二、部分 1：方案 B 新图标 + 夜间 / 色调模式适配

### 2.1 拷贝图标资产

将以下 3 个已校验（`1024×1024`、sRGB `RGB`、不含 Alpha 通道）的文件原样拷贝到 `FamilyBills/Resources/Assets.xcassets/AppIcon.appiconset/`：

- `Design/AppIcon/AppIcon.png` → `FamilyBills/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png`
- `Design/AppIcon/AppIcon-Dark.png` → `FamilyBills/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-Dark.png`
- `Design/AppIcon/AppIcon-Tinted.png` → `FamilyBills/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-Tinted.png`

> 注意：不要再运行旧的 `tools/make-app-icon.mjs`（它会用旧的 `Design/favicon.svg` 覆盖新 `AppIcon.png`）。

### 2.2 更新 `AppIcon.appiconset/Contents.json`

整文件替换为以下标准 iOS 18+ / 26 / 27 `AppIcon` 配置：

```json
{
  "images" : [
    {
      "filename" : "AppIcon.png",
      "idiom" : "universal",
      "platform" : "ios",
      "size" : "1024x1024"
    },
    {
      "appearances" : [
        {
          "appearance" : "luminosity",
          "value" : "dark"
        }
      ],
      "filename" : "AppIcon-Dark.png",
      "idiom" : "universal",
      "platform" : "ios",
      "size" : "1024x1024"
    },
    {
      "appearances" : [
        {
          "appearance" : "luminosity",
          "value" : "tinted"
        }
      ],
      "filename" : "AppIcon-Tinted.png",
      "idiom" : "universal",
      "platform" : "ios",
      "size" : "1024x1024"
    }
  ],
  "info" : {
    "author" : "xcode",
    "version" : 1
  }
}
```

---

## 三、部分 2：主屏长按图标快捷功能（Home Screen Quick Actions）

### 3.1 快捷项定义（4 项，上限为 iOS 规定的 4 项）

| 顺序 | 标题 | 副标题 | `UIApplicationShortcutItemType` | SF Symbol (`UIApplicationShortcutItemIconSymbolName`) | 目标动作 |
| --- | --- | --- | --- | --- | --- |
| 1 | 记一笔 | 快速记录一笔收支 | `net.wangmazi.familybills.quick.addEntry` | `plus.circle` | 弹出根级 Sheet `.editor(.newEntry)` |
| 2 | 记体重 | 记录今日体重与体脂 | `net.wangmazi.familybills.quick.recordWeight` | `scalemass` | 路由跳转 `router.open(.weight)` |
| 3 | 家庭聊天 | 查看与发送家庭消息 | `net.wangmazi.familybills.quick.openChat` | `bubble.left.and.bubble.right` | 弹出根级 Sheet `.chat` |
| 4 | 本月统计 | 查看收支趋势与占比 | `net.wangmazi.familybills.quick.openStatistics` | `chart.bar.xaxis` | 切换到统计 Tab（`router.selectedTab = .statistics`，若在二级页则 `popToRoot(.statistics)`） |

> SF Symbol 均与工程现有界面保持一致（`scalemass` 见 `SettingsHomeView.swift:117`，`bubble.left.and.bubble.right` 见 `PrimaryActions.swift:39`，`chart.bar.xaxis` 见 `MainTabView.swift:22`）。

### 3.2 修改 `FamilyBills/Support/Info.plist`

在顶层 `<dict>` 内（例如 `CFBundleURLTypes` 之后）新增 `UIApplicationShortcutItems` 数组（静态注册，**安装后无需打开过 App 即生效**；不要添加 `UIDesignRequiresCompatibility`）：

```xml
	<!-- 主屏长按图标快捷功能（最多 4 项，静态注册安装即生效） -->
	<key>UIApplicationShortcutItems</key>
	<array>
		<dict>
			<key>UIApplicationShortcutItemType</key>
			<string>net.wangmazi.familybills.quick.addEntry</string>
			<key>UIApplicationShortcutItemTitle</key>
			<string>记一笔</string>
			<key>UIApplicationShortcutItemSubtitle</key>
			<string>快速记录一笔收支</string>
			<key>UIApplicationShortcutItemIconSymbolName</key>
			<string>plus.circle</string>
		</dict>
		<dict>
			<key>UIApplicationShortcutItemType</key>
			<string>net.wangmazi.familybills.quick.recordWeight</string>
			<key>UIApplicationShortcutItemTitle</key>
			<string>记体重</string>
			<key>UIApplicationShortcutItemSubtitle</key>
			<string>记录今日体重与体脂</string>
			<key>UIApplicationShortcutItemIconSymbolName</key>
			<string>scalemass</string>
		</dict>
		<dict>
			<key>UIApplicationShortcutItemType</key>
			<string>net.wangmazi.familybills.quick.openChat</string>
			<key>UIApplicationShortcutItemTitle</key>
			<string>家庭聊天</string>
			<key>UIApplicationShortcutItemSubtitle</key>
			<string>查看与发送家庭消息</string>
			<key>UIApplicationShortcutItemIconSymbolName</key>
			<string>bubble.left.and.bubble.right</string>
		</dict>
		<dict>
			<key>UIApplicationShortcutItemType</key>
			<string>net.wangmazi.familybills.quick.openStatistics</string>
			<key>UIApplicationShortcutItemTitle</key>
			<string>本月统计</string>
			<key>UIApplicationShortcutItemSubtitle</key>
			<string>查看收支趋势与占比</string>
			<key>UIApplicationShortcutItemIconSymbolName</key>
			<string>chart.bar.xaxis</string>
		</dict>
	</array>
```

### 3.3 新增 `FamilyBills/App/QuickActions.swift`

**关键架构说明（避免 SwiftUI Scene 生命周期与 Swift 6 常见坑）**：

1. **必须同时覆盖冷启动与热启动**：
   - 在基于 `UIScene` 的 SwiftUI `App` 中，`UIApplicationDelegate.application(_:performActionFor:completionHandler:)` **不会被系统调用**。
   - **热启动**走 `UIWindowSceneDelegate.windowScene(_:performActionFor:completionHandler:)`。
   - **冷启动**走 `UIApplicationDelegate.application(_:configurationForConnecting:options:)` 中的 `options.shortcutItem` 以及 `UIWindowSceneDelegate.scene(_:willConnectTo:options:)` 中的 `connectionOptions.shortcutItem`。
   - `FamilyBillsSceneDelegate` **不要**创建或接管 `UIWindow`，保持 SwiftUI `WindowGroup` 自主管理主窗口（避免破坏 `PrivacyShield`）。
2. **Swift 6 严格并发约束**：
   - `QuickAction` 是纯值类型枚举（`Hashable, Sendable, CaseIterable`），**不加** `@MainActor`。
   - `QuickActionBridge`、`FamilyBillsAppDelegate`、`FamilyBillsSceneDelegate` 均显式标 `@MainActor`。
   - 不使用 `DispatchQueue.main`、`NotificationCenter` 弱类型字典、`nonisolated(unsafe)` 或 `@unchecked Sendable`。

完整参考实现：

```swift
import SwiftUI
import UIKit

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
```

### 3.4 修改 `FamilyBills/App/FamilyBillsApp.swift`

添加 `@UIApplicationDelegateAdaptor(FamilyBillsAppDelegate.self)`：

```swift
import SwiftUI

// 任务 A6 · 应用入口（docs/01-ARCHITECTURE.md §3）：唯一容器 AppModel 注入环境。

@main
struct FamilyBillsApp: App {
    @UIApplicationDelegateAdaptor(FamilyBillsAppDelegate.self) private var appDelegate
    @State private var app = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
        }
    }
}
```

### 3.5 修改 `FamilyBills/App/AppModel.swift`

#### 关键边界与竞态处理（必须实现）

1. **避免冷启动抢跑应用锁**：
   - `bootstrap()` 中先执行 `await session.initialize()`，再执行 `lockIfNeeded()`。
   - 新增状态 `private(set) var hasBootstrapped = false`（或 `@ObservationIgnored` 即可，因触发点均由 `bootstrap()` 末尾及 `RootView` 显式调用）。
   - `bootstrap()` 无论是否已登录，都在完成 `lockIfNeeded()` 后置 `hasBootstrapped = true`，然后再调用 `consumePendingQuickActionIfReady()`：
     - 若未开启应用锁：`isLocked == false`，立即执行待处理的快捷动作；
     - 若开启了应用锁：`isLocked == true`，此时暂不消费，等 Face ID / 密码解锁把 `isLocked` 置为 `false` 后立即自动续行！
2. **保护未保存的记账草稿**：
   - 若当前已经打开了记账编辑器且 `editor.isDirty || editor.isBusy`，切勿用 `sheets.dismissAll()` 强行关掉草稿：
     - 触发 `.addEntry` 时若当前已是 `.editor(.newEntry)` 则什么都不做；若正在编辑别的草稿且有未保存内容，保持当前编辑器并弹出轻提示 `toast.show("请先保存或关闭当前记账草稿", style: .warning)`。
     - 触发 `.recordWeight` / `.openChat` / `.openStatistics` 时，若 `editor.isDirty || editor.isBusy`，同样不丢弃草稿并给出提示；否则先安全关闭/替换非编辑类 Sheet 再执行目标动作。
3. **示例模式与未登录状态**：
   - 未登录（`session.phase != .signedIn`）：暂不消费（停留在登录页；若用户随后立即登录成功，`phase` 变为 `.signedIn` 后自动续行；若在 `signOut()` / `handleUnauthorized()` 时则清空 `QuickActionBridge.shared.clear()`，避免陈旧动作误触发）。
   - 示例模式（`demo == true`）：示例模式下不支持真实记账 / 记体重 / 聊天接口；若在示例模式下触发快捷功能，仅 `.openStatistics` 可切换到统计 Tab，其余 3 项消费后提示 `toast.show("示例模式下不支持该操作，请先退出示例并登录", style: .warning)`。

#### 需在 `AppModel.swift` 中新增 / 修改的代码点

1. 新增属性（位于 `isLocked` 附近）：
   ```swift
   @ObservationIgnored private var hasBootstrapped = false
   ```

2. 修改 `bootstrap()`：
   ```swift
   func bootstrap() async {
       connectivity.start()
       await session.initialize()
       guard session.phase == .signedIn else {
           hasBootstrapped = true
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
           consumePendingQuickActionIfReady()
       }
   }
   ```

3. 在 `handleUnauthorized()` 与 `signOut()` 中清空陈旧快捷动作：
   ```swift
   QuickActionBridge.shared.clear()
   ```

4. 新增 `MARK: - 主屏快捷功能` 分区：
   ```swift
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

       let hasUnsavedEditor = editor.isDirty || editor.isBusy

       switch action {
       case .addEntry:
           if sheets.current == .editor(.newEntry) {
               return
           }
           if hasUnsavedEditor {
               toast.show("当前有未保存的记账草稿，请先处理", style: .warning)
               return
           }
           if sheets.current != nil {
               sheets.replace(with: .editor(.newEntry))
           } else {
               sheets.present(.editor(.newEntry))
           }

       case .recordWeight:
           if hasUnsavedEditor {
               toast.show("当前有未保存的记账草稿，请先处理", style: .warning)
               return
           }
           if sheets.current != nil {
               sheets.dismissAll()
           }
           router.open(.weight)

       case .openChat:
           if sheets.current == .chat {
               return
           }
           if hasUnsavedEditor {
               toast.show("当前有未保存的记账草稿，请先处理", style: .warning)
               return
           }
           if sheets.current != nil {
               sheets.replace(with: .chat)
           } else {
               sheets.present(.chat)
           }

       case .openStatistics:
           if hasUnsavedEditor {
               toast.show("当前有未保存的记账草稿，请先处理", style: .warning)
               return
           }
           if sheets.current != nil {
               sheets.dismissAll()
           }
           router.popToRoot(.statistics)
           router.selectedTab = .statistics
       }
   }
   ```

### 3.6 修改 `FamilyBills/App/RootView.swift`

在 `RootView.body` 的 `.onOpenURL { ... }` 之后追加 3 个轻量 `.onChange` 监听，覆盖热启动、应用锁解锁与登录完成：

```swift
.onChange(of: QuickActionBridge.shared.pending, initial: true) { _, action in
    if action != nil {
        app.consumePendingQuickActionIfReady()
    }
}
.onChange(of: app.isLocked) { _, locked in
    if !locked {
        app.consumePendingQuickActionIfReady()
    }
}
.onChange(of: app.session.phase) { _, phase in
    if phase == .signedIn {
        app.consumePendingQuickActionIfReady()
    }
}
```

> 说明：因为 `QuickActionBridge.shared` 是 `@Observable`，SwiftUI 会在 `pending` 变化时自动触发 `.onChange`。且 `AppModel.bootstrap()` 里只有执行完 `lockIfNeeded()` 才会把 `hasBootstrapped` 置为 `true`，所以冷启动开启应用锁时绝不会提前消费。

---

## 四、单元测试要求（`FamilyBillsTests/QuickActionTests.swift`）

参考现有 `FamilyBillsTests/ChatWindowTests.swift` 的 Swift Testing（`import Testing`、`@testable import FamilyBills`、`@Suite("主屏快捷功能", .serialized)` + `@Test` + `#expect`）写法，覆盖：

1. 4 个 `QuickAction` 的 `rawValue` 与 `QuickAction(shortcutType:)` 一一对应，且包含 `addEntry` / `recordWeight` / `openChat` / `openStatistics`。
2. 未知 `shortcutType`（如 `""`、`"unknown"`）返回 `nil`。
3. `@MainActor` 测试 `QuickActionBridge.shared` 的 `enqueue` → `takePending()`（取出后自动置 `nil`，不重复消费）→ `clear()` 行为；测试末尾调用 `QuickActionBridge.shared.clear()` 清理全局状态。

---

## 五、验收与自检清单（`glm-5.3-flash` 完成前必跑）

1. **资源检查**：确认 `FamilyBills/Resources/Assets.xcassets/AppIcon.appiconset/` 下包含：
   - `AppIcon.png`（1024×1024，RGB 无 Alpha）
   - `AppIcon-Dark.png`（1024×1024，RGB 无 Alpha）
   - `AppIcon-Tinted.png`（1024×1024，RGB 无 Alpha）
   - `Contents.json`（合法 JSON，含 `any` / `dark` / `tinted` 3 条记录）
2. **Plist 合法性**：用 Python `plistlib.load` 验证 `FamilyBills/Support/Info.plist` 可正常解析，且 4 个 `UIApplicationShortcutItemType` 与 `QuickAction` 枚举的 `rawValue` 完全一致；确认未引入 `UIDesignRequiresCompatibility`。
3. **静态检查脚本（全部 0 ERROR / 0 问题）**：
   ```powershell
   python -I tools/check_swift.py --only App
   python -I tools/check_usage.py --only App
   python -I tools/check_types.py --only App
   python -I tools/check_swift.py --strict
   ```
4. **注意不要改动**：`project.yml`、`PrivacyShield.swift`、旧业务页面文件，以及不要提交 `.xcodeproj`。
