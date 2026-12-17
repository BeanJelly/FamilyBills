# 01 · 架构总览（FamilyBills iOS）

> 契约由一组文档共同构成，**全项目唯一依据**：
> `01-ARCHITECTURE.md`（本文，总览）· `01a-CONTRACT-MODELS.md`（DTO）· `01b-CONTRACT-CORE.md`（工具/网络/服务/仓库）·
> `01c-CONTRACT-APP.md`（应用壳/路由/Sheet）· `02-DESIGN-SYSTEM.md`（设计系统与组件）·
> `03-MIGRATION-MAP.md`（Web→iOS 映射与业务规则）· `04-WORKER-RULES.md`（编码约定，必读）。
>
> 任何 worker 新增的类型、属性、方法都必须与契约一致；需要契约之外的接口时，用 `extension` 写进
> **你自己负责的文件**，不要改别人负责的文件。
>
> 源项目（只读参考，禁止修改）：`D:\workspace\idea\jizhang\frontend\src`（Vue 3 + TS）。
> 后端（只读，仅用于核对接口形状）：`D:\workspace\idea\jizhang\backend\src\main\java\dev\familyledger`。

---

## 1. 技术基线

| 项 | 取值 |
| --- | --- |
| 语言 / 框架 | Swift 6（`SWIFT_VERSION 6`，严格并发）+ SwiftUI，iOS 26.0 起步 |
| 状态管理 | `@Observable` + `@MainActor`；视图用 `@Environment(AppModel.self)` 取依赖 |
| 异步 | `async/await`；视图内用 `.task` / `.task(id:)` / `Task { }` |
| 工程 | XcodeGen（`project.yml`），**不手写** `.xcodeproj` |
| 第三方依赖 | **零**（仅使用 Apple 原生框架：`SwiftUI` / `Foundation` / `Charts` / `PhotosUI` / `UIKit` / `LocalAuthentication` / `Network` / `CryptoKit` / `ImageIO` / `CoreGraphics` / `UniformTypeIdentifiers` / `HealthKit` / `UserNotifications` / `Observation` / `os` 等，详见 `04-WORKER-RULES.md` 规则 3） |
| 禁止 | `WKWebView`、`SFSafariViewController`、任何网页套壳；任何 SPM / CocoaPods 包 |
| 设备 | iPhone 竖屏（`TARGETED_DEVICE_FAMILY=1`） |
| 账本时区 | 业务上的「今天 / 本月」一律按 `Asia/Shanghai` 计算（与后端、Web 端一致） |
| 签名 | 默认不签名（`CODE_SIGNING_ALLOWED=NO`），GitHub Actions 导出 `.ipa` |

### 1.1 Swift 6 全局隔离规则（必须遵守）

1. 所有 `@Observable` 类、所有 Service、`APIClient`、所有 ViewModel（`XxxModel`）一律标注 `@MainActor`。
2. DTO 是纯值类型：`struct ... : Decodable, Hashable, Sendable`。
3. 不写 `actor`、`Task.detached`、全局可变变量、`@unchecked Sendable`（系统委托类如 `UploadProgressDelegate`、`FamilyBillsAppDelegate`、`NotificationCenterDelegate` 等可按需继承 `NSObject`，但不得用 `@unchecked Sendable` 绕过并发检查）。
   对于耗时的同步工作（文件读写、大响应 JSON 解码、CSV 解析、图片解码 / 压缩 / 转码、HealthKit 查询等），**允许且应当**通过非隔离的 `nonisolated` `async` 静态或辅助函数（典型命名为 `*InBackground`，入参与返回值均须满足 `Sendable`，如 `FileReading.readInBackground`、`APIJSON.decodeInBackground`、`MultipartBody.buildInBackground`、`ImageCompression.*InBackground`、`CSVImportParser.parseInBackground`、`HealthWeightService.*`）卸载到后台执行，调用处直接 `await`（详见 `04-WORKER-RULES.md` 规则 12）；不要在任意业务代码里滥用非隔离并发或 `Task.detached`。
4. `JSONDecoder` / `JSONEncoder` 不是 `Sendable`：主线程轻量读写复用 `@MainActor enum APIJSON` 的静态单例；后台解码通过 `APIJSON.makeDecoder()` / `APIJSON.decodeInBackground` 每次在非隔离上下文独立创建实例。
5. 定时 / 轮询一律用 `Task.sleep` 循环，不用 `Timer`、不用 `NotificationCenter` 回调。
6. UI 文案沿用 Web 端中文原文，不自行改写措辞（原生交互调整见 `03-MIGRATION-MAP.md`）。

---

## 2. 目录结构与文件归属

```text
familyBills/
├── project.yml                      XcodeGen 工程（协调者维护，worker 勿改）
├── .github/workflows/build-ipa.yml  云端打包与单测门禁（协调者维护，worker 勿改）
├── tools/check_swift.py             语法/契约自检（协调者维护）
├── docs/                            方案与任务规格（协调者维护，worker 勿改）
└── FamilyBills/
    ├── Support/                     手写 Info.plist 与 FamilyBills.entitlements（勿改）
    ├── Resources/Assets.xcassets    AppIcon / AccentColor（勿改）
    ├── App/                         应用壳：入口、AppModel、路由、根视图、Sheet 协调
    ├── Core/
    │   ├── Models/                  全部 DTO（Codable 结构体）
    │   ├── Networking/              APIClient / APIError / multipart 上传 / SSE
    │   ├── Services/                按领域分组的接口调用（Auth/Entry/Account/...）
    │   ├── Stores/                  跨页面共享状态：Session / Features / 离线队列 / 离线缓存 / 快捷记账 / Toast
    │   └── Utilities/               纯函数工具：金额、日期、算式、周期、标签、CSV、图片压缩
    ├── DesignSystem/                Theme、玻璃修饰器、环境背景、通用组件
    └── Features/                    按功能分目录：Auth / Ledger / Editor / Statistics / Chat / ...
```

**命名约定**

| 种类 | 约定 | 示例 |
| --- | --- | --- |
| 页面 | `XxxView: View`，纯布局 | `LedgerView` |
| 页面状态与逻辑 | `@MainActor @Observable final class XxxModel` | `LedgerModel` |
| 弹层页面 | `XxxSheet: View` | `EntryDetailSheet` |
| 接口调用 | `@MainActor final class XxxService` | `EntryService` |
| DTO | 名词，`Decodable` 结构体 | `Entry`、`EntriesPage` |
| 请求体 | `XxxRequest` / `XxxInput`，`Encodable` | `EntryInput` |

**页面 = Model + View**：每个页面一个 `XxxModel`（状态 + 异步逻辑 + 动作），一个 `XxxView`（只读 model 做布局）。
View 内用 `@State private var model = LedgerModel()` 持有（`@Observable` 类可直接放进 `@State`）。

---

## 3. 依赖注入与状态

```swift
@main
struct FamilyBillsApp: App {
    @State private var app = AppModel()      // 唯一容器

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
        }
    }
}
```

- **唯一环境对象**是 `AppModel`（`@MainActor @Observable final class`）。所有视图统一写：
  `@Environment(AppModel.self) private var app`。
- `AppModel` 持有全部基础设施与共享状态（见 `01c-CONTRACT-APP.md`），视图通过 `app.session`、`app.services.entries` 等访问。
- Sheet 会继承呈现它的视图的环境，所以弹层里同样用 `@Environment(AppModel.self)`。
- 页面私有状态放该页面的 `XxxModel`，不要塞进 `AppModel`。

```text
View  ──读──▶  AppModel.session / features / offlineQueue / ...
  │
  └─调用─▶  XxxModel（页面状态机）──调用─▶  app.services.xxx（接口）──▶ APIClient ──▶ /api/*
                                                │
                              成功：app.dataChanged(entry?) → revision+1，各页面据此重载
                              失败：APIError → toast / 内联错误（保留旧数据）
```

---

## 4. 后端接口约定（原生客户端必须满足）

| 约定 | 说明 |
| --- | --- |
| Base URL | `AppSettings.serverURLString`（默认 `https://money.wangmazi.net`），接口路径一律在其后拼接 `/api/...` |
| 鉴权 | Sa-Token **Cookie**（`family_session`，HttpOnly / SameSite=Lax / 90 天，剩余 <30 天自动续期）。原生端用 `URLSession` 默认共享 Cookie 存储即可，**不要**自己读写 Cookie，也不要用 `X-API-Token` |
| 写请求头 | 非 GET 请求必须带 `X-Requested-With: FamilyLedger`；所有请求带 `X-Ledger-Client-Protocol: 2`；**不要**发送 `Origin` 头 |
| 聊天请求头 | `/chat/*` 需带 `X-Chat-User: <当前用户 id>` |
| 成功响应 | 直接是 JSON 对象 / 数组（无包装）；`204` 或空体的写接口按成功处理 |
| 失败响应 | HTTP 非 2xx，正文 `{ "code": "...", "message": "..." }`；疑似重复时额外带 `existing: Entry[]` |
| 401 | `UNAUTHENTICATED` → 清会话回到登录页（编辑中的草稿保留在内存） |
| 时间 | 日期 `yyyy-MM-dd`、时刻 `HH:mm:ss`（字符串，保持字符串）；时间戳 `OffsetDateTime`（带 `+08:00`，小数秒位数不固定）→ `Date` |
| 金额 | 响应为 JSON 数字 → `Decimal`；请求一律用**字符串**（如 `"12.50"`） |
| 登录设备 | `device: "MOBILE"`（同类型设备互斥：原生登录会挤掉 iPhone 上 PWA 的会话，反之亦然） |

---

## 5. 导航结构

```text
RootView
├── BootView                      启动中（会话未初始化）
├── ConnectionGateView            无缓存会话且连不上服务器：全屏「重新连接」
├── AuthFlowView                  未登录：登录 / 注册 / 邀请加入
└── MainTabView                   已登录
    ├── Tab 账单    NavigationStack(path: router[.ledger])     → LedgerView
    ├── Tab 统计    NavigationStack(path: router[.statistics]) → StatisticsView
    └── Tab 我的    NavigationStack(path: router[.settings])   → SettingsHomeView
```

- 三个 Tab 各自一个 `NavigationStack`，路径类型统一为 `Route`（`01c §3`）。
- 账单详情 / 记账 / 退款 / 转账管理 / 对账单 / 聊天是**根级 Sheet**，由 `AppModel.sheets`（`SheetCoordinator`）
  统一排队呈现：同一时刻只有一个根级 Sheet；在它里面打开另一个 = `replace(with:)`。
- 仅在某个 Sheet 内部使用的二级 Sheet（如编辑器里的「标记待报销」）由该 Sheet 自己 `.sheet` 呈现。

---

## 6. 关键数据流

| 机制 | 对应 Web 实现 | 原生实现 |
| --- | --- | --- |
| 写操作成功后通知列表/统计刷新 | `ui.revision++` / `ui.recentEntry` | `app.dataChanged(entry?)` → `revision` +1，页面 `.task(id: app.revision)` 或 `onChange` 重载 |
| 切回前台 >30s 静默刷新 | `visibilitychange` + `ui.markResume()` | `scenePhase == .active` → `app.didBecomeActive()` → `resumeTick` +1 |
| 登录态恢复 | `localStorage[jz_session_v1]` | `SessionStore` 把会话与分类缓存到 Application Support |
| 60s 去重的分类 / 预算 / 功能开关 | `session.loadCategories()` / `loadBudget()` / `fetchFeatures()` | `SessionStore.loadCategories(force:)` / `loadBudget(force:)` / `FeaturesStore.get()` |
| 离线只读降级 | `offlineCache.ts` | `OfflineCache`（文件，Application Support） |
| 离线写队列 | `offlineQueue.ts` | `OfflineQueue`（文件，FIFO 串行重放，requestId 幂等） |
| 疑似重复 / 编辑冲突 | `DUPLICATE_SUSPECTED` / `EDIT_CONFLICT` | `APIError.code` 同名判断 |
| 401 登录过期 | `auth-expired` 事件 | `APIClient.onUnauthorized` → `SessionStore.clear()` |
