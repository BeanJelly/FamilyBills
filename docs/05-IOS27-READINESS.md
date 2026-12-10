# 05 · iOS 27 适配记录（2026-12-10，12-11 首次编译通过）

> **现状：工程用 Xcode 27（Swift 6.4、iOS 27 SDK）编译，部署目标仍是 iOS 26.0。** iOS 26 和 iOS 27 的设备都能装。
> 这是用户的决定（2026-12-10）：跳过「先用 Xcode 26 首编」，直接切到 iOS 27。
> 标注「官方」的事实来自 Apple 文档或 GitHub 官方公告；标注「第三方」的只作参考，不作为依据。
> **2026-12-11 首次真实编译通过**（GitHub Actions `xcode-27` 镜像，run #9），产出无签名 `.ipa`，单元测试也能编译。
> 对照文档检查源码时没发现、由真实编译器报出来的问题共 39 条，分三轮修完，分类见 `00-DEVELOPMENT-PLAN.md` §5；
> 其中和 iOS 27 SDK 有关的 3 条记在 §3「编译器确认的 iOS 27 SDK 差异」。
> **编译通过不等于运行正常**：App 还没有在真机上跑过，单元测试也还没有运行过。

## 1. 这次改了什么

| # | 改动 | 文件 | 依据 |
| --- | --- | --- | --- |
| 1 | CI 换到 `xcode-27` 镜像，删掉「选择 Xcode」那一步和 `XCODE_VERSION` | `.github/workflows/build-ipa.yml` | 镜像里只有 Xcode 27 一个大版本，默认已选中（官方） |
| 2 | `options.xcodeVersion` 改成 `"27.0"` | `project.yml` | 与 CI 工具链一致 |
| 3 | **Chart 内容里的 `if` 全部去掉**（2 处） | `Features/Statistics/TrendChartView.swift`、`Features/Statistics/CategoryTrendSheet.swift` | iOS 27 Release Notes「Swift Charts」（官方） |
| 4 | **双指缩放改用 `MagnifyGesture`**（2 处） | `Features/Chat/ChatPreviewSheet.swift`、`Features/Ledger/AttachmentGrid.swift` | SwiftUI 更新页（官方）：`MagnificationGesture` 在 iOS 27 起弃用 |
| 5 | 检查脚本新增两条规则：拦 Chart 内容里的 `if` / `switch`、拦弃用的手势类型 | `tools/check_swift.py`、`tools/selftest_checkers.py` | 防止以后改回去 |
| 6 | **首次编译（2026-12-11）后补改的 iOS 27 SDK 相关代码（3 处）**，见 §3「编译器确认的 iOS 27 SDK 差异」 | `Features/Recurring/RecurringSettingsView.swift`、`Features/Statistics/FundFlowView.swift`、`Core/Utilities/ImageCompression.swift` | Xcode 27 编译器报错 |
| 7 | 并排双柱的 x 值从区间改成「数值 + 固定柱宽」 | `Features/Statistics/TrendChartView.swift` | `ClosedRange` 不符合 Charts 的 `Plottable` |

部署目标**没有**改成 27.0：代码里没有任何 iOS 27 独有的 API，抬高部署目标只会让 iOS 26 的设备装不了，没有好处。

### 第 3 条的来龙去脉

iOS 27 Release Notes「Swift Charts」：部署目标低于 27.0 的工程，在 `Chart` 的内容闭包里写条件语句，会有运行时崩溃风险。
本工程部署目标是 26.0，正好在这个范围里。改动：

```swift
// TrendChartView：选中线原来是 `if let selected = selectedMonth { RuleMark(…) }`
ForEach(selectedMonth.map { [$0] } ?? [], id: \.self) { selected in   // 为 nil 时数组为空，什么都不画
    RuleMark(x: .value("选中", selected))
        .foregroundStyle(Theme.textSecondary)
        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4]))
}

// CategoryTrendSheet：当前月的数据点原来是用 `if` 再画一个更大的 PointMark
let isCurrentMonth = point.index + 1 == currentMonthNumber && year == LedgerDate.currentYear()
PointMark(x: .value("x", Double(point.index)), y: .value("金额", point.value.doubleValue))
    .foregroundStyle(isCurrentMonth ? Theme.primaryDark : Theme.primary)
    .symbolSize(isCurrentMonth ? 60 : 30)
```

另外两个图表（`NetWorthView`、`WeightSettingsView`）的 Chart 内容里没有条件语句，不用改。

### 第 4 条的来龙去脉

原来的写法是 `MagnificationGesture().updating($pinch) { value, state, _ in state = value }`，把手势取值直接当 `CGFloat` 用。
手势取值是结构体，倍率是 `value.magnification`——这一点对不上是**编译错误**，不只是弃用警告。
Apple 的 `MagnifyGesture` 文档示例（iOS 17 起）就是 `gestureState = value.magnification`。

## 2. 已核实的事实

| 事实 | 来源 |
| --- | --- |
| Xcode 27 自带 Swift 6.4 和 iOS 27 SDK；只能装在 Apple 芯片、macOS 26.6 以上的 Mac 上 | [Xcode 27 Release Notes（官方）](https://developer.apple.com/documentation/xcode-release-notes/xcode-27-release-notes) |
| GitHub 托管 Runner 的 `xcode-27` 标签（另有 `xcode-27-xlarge`），2026-10-15 起 GA：macOS 27.0.1，自带 Xcode 27.0 / 27.1（默认）/ 27.2 和 iOS 27.0–27.2 SDK；`macos-latest` 仍是 macOS 26 + Xcode 26 | [runner-images README（官方）](https://github.com/actions/runner-images)、[GA 公告（官方）](https://blog.github.com/changelog/2026-10-15-xcode-27-runner-image-generally-available)、[xcode-27 镜像清单（官方）](https://github.com/actions/runner-images/blob/main/images/macos/xcode-27-arm64-Readme.md) |
| Xcode 27 同时支持旧的 `.pbxproj` 和新的 `.xcproj`（JSON）工程格式；XcodeGen 2.47.0 起支持 Xcode 27，默认仍生成 `.pbxproj` | [Updating your Xcode project configuration file format（官方）](https://developer.apple.com/documentation/xcode/updating-your-xcode-project-configuration-file-format)、[XcodeGen Releases](https://github.com/yonaskolb/XcodeGen/releases) |
| 用 27.0 SDK 或更新 SDK 构建的 App 必须带启动屏：`Info.plist` 要有 `UILaunchStoryboardName` / `UILaunchStoryboards` / `UILaunchScreen` / `UILaunchScreens` 之一 | [iOS & iPadOS 27 Release Notes（官方）](https://developer.apple.com/documentation/ios-ipados-release-notes/ios-ipados-27-release-notes) |
| 用最新 SDK 构建的 App 必须采用 scene 生命周期，否则无法启动；`canOpenURL:` 弃用 | 同上 |
| 用 Xcode 27 构建时 `@State` 变成 Swift 宏，列出 4 类已知不兼容写法 | 同上、[State() 宏文档（官方）](https://developer.apple.com/documentation/swiftui/state()) |
| 部署目标低于 27.0 时，`Chart` 内容里的条件语句有运行时崩溃风险 | 同上（「Swift Charts」） |
| `MagnificationGesture` / `RotationGesture` 在 iOS 27 起弃用，改用 `MagnifyGesture` / `RotateGesture` | [SwiftUI 更新页（官方）](https://developer.apple.com/documentation/updates/swiftui)、[MagnifyGesture（官方）](https://developer.apple.com/documentation/swiftui/magnifygesture) |
| `tabBarMinimizeBehavior(_:)` 在 iOS 27 未被弃用 | [tabBarMinimizeBehavior（官方）](https://developer.apple.com/documentation/swiftui/view/tabbarminimizebehavior(_:)) |
| Swift 6.4 改了合成 `init` 的规则：带初值的 `private` 属性不再把合成 `init` 拖成 `private`；旧写法留了一个兼容重载 | [SE-0502](https://github.com/apple/swift-evolution/blob/main/proposals/0502-exclude-private-from-memberwise-init.md) |
| iPhone Duo（折叠屏）建议用最新 Xcode 构建；系统在某些姿态下把导航栏、工具栏、Tab 栏竖排在屏幕一侧 | [Preparing your app for iPhone Duo（官方）](https://developer.apple.com/documentation/technologyoverviews/preparing-your-app-for-iphone-duo) |

## 3. 逐项对照源码的结果

### iOS 27 SDK 的硬性要求

| 要求 | 本工程 |
| --- | --- |
| 必须带启动屏 | `FamilyBills/Support/Info.plist` 有 `UILaunchScreen` |
| 必须用 scene 生命周期 | 入口是 SwiftUI `App` + `WindowGroup` |
| `canOpenURL:` 弃用 | 没有使用 |

### `@State` 变成宏（全仓 165 处 `@State` 声明）

| Xcode 27 的规则 | 核对结果 |
| --- | --- |
| 声明处带初值、`init` 里又赋值 → 部分写法不再编译 | 0 处 |
| 全 `private` 成员的 struct 在 extension 里调用合成的 init → 不再编译 | 0 处。含 `@State` 又没写 init 的 48 个 struct 里，没有默认值的存储属性只有两类：`@Environment` / `@FocusState` 这类由系统初始化的，以及普通的 `let` / `var`（走合成 init 传参，和 `@State` 无关）。没有任何 struct 靠合成的 init 给 `@State` 传参 |
| 与别的属性包装器 / 宏叠用 → 不支持 | 0 处；`@State` 也没有出现在 `init` 的参数上 |
| 泛型推断更死 → 初值要写明类型 | 165 处的初值都是字面量、`XxxModel()`、带类型标注的集合字面量，没有 `.constant(…)`、裸 `[]` 这类靠推断的写法 |

**15 处 `_x = State(initialValue:)` 保持不动，首次真实编译已确认这 15 处全部通过。** Apple 的文档没有提这种写法。
第三方在 Xcode 27.0 正式版（27A266a）上实测：`init` 里写 `_page = State(initialValue: …)`，声明处带不带初值都能编译；
宏展开后 `_page` 仍是 `State<T>` 类型的存储属性（[来源（第三方）](https://blakecrosley.com/blog/state-macro-xcode-27)）。
27A266a 就是 `xcode-27` 镜像里的 Xcode 27.0（镜像默认是更新的 27.1）。15 处的清单：

`DesignSystem/Components/MoneyText.swift`、`Features/Accounts/AccountFormSheet.swift`、`Features/Accounts/ReconcileSheet.swift`、
`Features/Categories/CategoryFormSheet.swift`、`Features/Editor/EntryEditorSheet.swift`、`Features/Goals/GoalFormSheet.swift`、
`Features/Ledger/EntryDetailSheet.swift`、`Features/Ledger/ReceivableEditorSheet.swift`、`Features/Ledger/RecoveryEditorSheet.swift`、
`Features/Ledger/TransferManagerSheet.swift`、`Features/NetWorth/AccountFlowView.swift`、`Features/Recurring/RecurringFormSheet.swift`、
`Features/Report/ReportView.swift`、`Features/Review/ReviewView.swift`、`Features/Statements/StatementSheet.swift`。

### 编译器确认的 iOS 27 SDK 差异（对照文档时没查到，首次编译才报出来）

| iOS 27 SDK | 原来的写法 | 改成 |
| --- | --- | --- |
| `Text` 没有 `weight` 方法（`value of type 'Text' has no member 'weight'`） | `Text("…").weight(.semibold)` | `Text("…").bold()`；要指定字重时把 `.fontWeight` 加在整段拼接的外面 |
| `Text` 上的 `.lineLimit` 不能再当作「仍然返回 `Text`」来用 | `context.draw(Text(x).… .lineLimit(1), at: …)`——`GraphicsContext.draw` 只收 `Text`，报 `no exact matches in call to instance method 'draw'` | 需要保持 `Text` 类型的链里不写 `.lineLimit`（`FundFlowView` 的桑基图节点标签去掉了这一处截断） |
| `UIImage.byPreparingForDisplay()` 是 async（`expression is 'async' but is not marked with 'await'`） | `return image.byPreparingForDisplay() ?? image` | `return await image.byPreparingForDisplay() ?? image` |

另外两条首次编译报的错和 SDK 版本无关，是名字写错了：图片宽度的属性键是 `kCGImagePropertyPixelWidth`（iOS 4.0 起；原来写成了不存在的 `kCGImageSourcePixelWidth`），
`HTTPCookieStorage` 删 Cookie 的方法是 `deleteCookie(_:)`（原来写成了 `delete`）。

### iOS 27 SDK 带来的行为变化（用 27 SDK 编译后生效）

| 变化 | 本工程 |
| --- | --- |
| `TabView` 的选中项必须是可见 Tab，否则可能崩溃 | 三个 Tab 始终可见，选中项只会是三者之一 |
| `.textSelection(.enabled)` 改用系统选择界面，多了选择手势 | 3 处都是纯文本，没有叠点按手势 |
| `controlSize` 等环境值在 sheet / popover 里恢复默认 | 42 处 `.controlSize(.small)` 全部加在单个控件上，没有靠外层传进 sheet 的 |
| UIKit：27.1 起 `UIView` 默认布局边距为 0 | 只有一个 `UIViewControllerRepresentable`（系统相机），不涉及边距 |
| 已弃用的状态栏访问器、`UIScreen.main`、`FileDocument`、`toolbarMinimizeBehavior` | 都没有使用 |

### Swift 6.3 / 6.4 的语言变化

把 SE-0460 到 SE-0579 共 114 份提案的状态和「源码兼容性」说明过了一遍。其中标了「已在 Swift 6.3 / 6.4 实现」的有 35 份，
可能影响现有代码的只有下面几条，逐条核对后都不需要改代码（其余是新增 API、SwiftPM、非复制类型这些纯增量内容）：

| 提案 | 影响 | 核对结果 |
| --- | --- | --- |
| [SE-0502](https://github.com/apple/swift-evolution/blob/main/proposals/0502-exclude-private-from-memberwise-init.md)（6.4）合成 init 不再包含带初值的 `private` 属性 | 只有「在 extension 里手写了一个和新合成 init 同签名的 init」才不兼容 | 工程里没有在 extension 里给 struct 写 init |
| [SE-0508](https://github.com/apple/swift-evolution/blob/main/proposals/0508-array-expression-trailing-closures.md)（6.4）数组 / 字典字面量后面可以跟尾随闭包 | 只影响「数组字面量后面紧跟一个独立闭包」这类罕见写法 | 没有这种写法 |
| [SE-0520](https://github.com/apple/swift-evolution/blob/main/proposals/0520-discardableresult-task-initializers.md)（6.4）没接住结果的抛错 `Task { }` 会告警 | 只多出警告 | 不影响编译 |
| [SE-0481](https://github.com/apple/swift-evolution/blob/main/proposals/0481-weak-let.md)（6.3）`[weak x]` 捕获变成不可变 | 给弱捕获变量赋值会编译失败 | 22 处 `[weak self]` 闭包里都没有给 `self` 赋值 |

另外查了三种不写在「源码兼容性」里的冲突，也都没有：和新增类型同名的声明（`Ref`、`UniqueBox`、`Iterable` 等）、
`::` 选择子、冗余的 `Hashable` 一致性（SE-0514 起会告警）。

### 编译设置

`SWIFT_DEFAULT_ACTOR_ISOLATION: nonisolated`、`SWIFT_APPROACHABLE_CONCURRENCY: NO`、`SWIFT_STRICT_CONCURRENCY: complete`、
`SWIFT_VERSION: "6"` 都保持不变。后台执行的写法（非隔离的 `static func xxxInBackground`）依赖前两项，不能删。

## 4. 还没有验证的

- **真机运行。** App 没有在任何设备上跑过。`.ipa` 是无签名的，要先自签（见 README「安装」）。
- **单元测试。** 只确认了能编译，没有运行过。
- **iOS 26 设备上的运行。** 用 iOS 27 SDK 编译、部署目标 26.0，在 iOS 26 系统上的表现没有验证过。
- **iOS 27 设备上的外观。** 用 27 SDK 编译后的界面表现（Liquid Glass、sheet、导航栏、Tab 栏）只能真机看。
- **编译警告。** 成功那次运行的完整日志需要登录才能下载，本机没有凭据，所以有几条警告、都是什么，没有看过。
- **iPhone Duo（折叠屏）**：本工程只支持竖屏，在这台设备上的具体表现 Apple 文档没有写明。

已经验证掉的：首次真实编译（2026-12-11 通过）；15 处 `_x = State(initialValue:)` 在 Xcode 27 的 `@State` 宏下能编译。

## 5. 没有做、以后可以做的

| 事项 | 说明 |
| --- | --- |
| iPhone Duo 适配 | 放开横屏、按尺寸调布局、给工具栏项配图标和标题。是一轮独立的界面工作 |
| `alert(_:item:)` / `confirmationDialog(_:item:)`（iOS 27 新增，可回溯到 iOS 15 目标） | 可以替掉几十处「一个布尔变量 + 手写 Binding」的样板代码。首次编译已通过，可以做了 |
| `visibilityPriority` / `ToolbarOverflowMenu` / `topBarPinnedTrailing` | 账单页工具栏项目多，空间不够时让重要的留在前面 |
| `AsyncImage(request:)` + `asyncImageURLSession(_:)` | 有机会替掉自己写的 `AuthenticatedImage` |

App Store 从 2027 年 4 月起要求 iOS 27 SDK：只有[第三方来源](https://useffect.sh/en/xcode-27-app-store-requirement)这么说，
没在 Apple 页面上核实。本项目自签安装、不上架，不受影响。
