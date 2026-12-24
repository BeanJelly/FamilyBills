# 00 · 开发计划与进度（FamilyBills iOS · 小家账本）

> 图例：`[ ]` 未开始 · `[~]` 进行中 / 待验收 · `[x]` 已完成并通过协调者验收
> 开发由 Orca worker（`claude` agent + **glm-5.3-flash**）执行；协调者负责方案、规格、验收与打勾。
> 每完成一项，在这里勾选一项。
> **并发约束（用户要求）：同一时刻最多运行 3 个 worker**（2026-12-10 起由 2 个放宽到 3 个）；空出一个、验收后补一个。

## 1. 目标

把现有 Web 应用（Vue 3 + Vant + ECharts，对接 Spring Boot `/api`）**完全重构为 100% 原生 SwiftUI 应用**：

- Swift 6 + SwiftUI，`@Observable` + `async/await`，零第三方依赖，**不用 WKWebView**；
- 严格采用 iOS 26 **Liquid Glass** 视觉语言，深 / 浅色与动态字体完整适配；
- Web 交互转译为原生习惯（`NavigationStack` / `.sheet` / `.sensoryFeedback` / SF Symbols / ShareLink…）；
- XcodeGen（`project.yml`）管理工程；GitHub Actions 云端编译 Release 并导出**无签名 `.ipa`**（可自签 / TrollStore 安装）。

## 2. 里程碑与任务

### M0 · 方案与脚手架（协调者）

- [x] `project.yml`（XcodeGen）与手写 `FamilyBills/Support/Info.plist`
- [x] `.github/workflows/build-ipa.yml`（`xcode-27` 镜像 + Xcode 27 / iOS 27 SDK → XcodeGen → 无签名 Release → iOS 模拟器执行 `FamilyBillsTests` 阻塞单测 → ad-hoc 嵌入 HealthKit 能力打包 `.ipa` → `upload-artifact v7` → GitHub Release `latest`；2026-12-10 由 `macos-latest` + Xcode 26 切换）
- [x] 资源：`AppIcon`（1024，无 alpha）、`AccentColor`（深浅色）
- [x] 方案文档：`01` 架构 · `01a` 模型 · `01b` Core · `01c` 应用壳 · `02` 设计系统 · `03` 迁移映射与业务规则 · `04` 开发约定
- [x] 自检脚本 `tools/check_swift.py`（括号配对 / 禁用写法 / 契约符号）与 `tools/check_usage.py`（调用点核对）

### M1 · 基座（7 个任务）

| # | 任务 | 产出 | 验收标准 | 状态 |
| --- | --- | --- | --- | --- |
| A1 | 数据模型 | `Core/Models/*.swift`（14 个文件） | 与 `01a` 逐字一致；`check_swift.py` 契约中 Models 全部命中 | [x] · 19 处文档笔误已修正并同步回 `01a` |
| A2 | 网络 + 基础工具 | `Core/Networking/{APIError,APIClient,MultipartBody}.swift`、`Core/Utilities/{Money,LedgerDate,KeyValueStore}.swift` | 请求头 / Cookie / 401 / 错误映射 / 宽容时间解析符合 `01b §1–2` | [x] · 逐文件通读验收；去掉 `UploadProgressDelegate` 的 Sendable 声明（NSObject 超类非 Sendable） |
| A3 | 服务层 | `Core/Services/*.swift`（15 个）、`FeaturesStore`、`UsageTracker` | 方法与路径逐条对应 `01b §3` | [x] · 签名与路径逐条对照 `01b` 通过；`Features` DTO 落在 `FeaturesStore.swift` |
| A4 | 设计系统 | `DesignSystem/**`（Theme、玻璃修饰器、氛围背景、通用组件） | `02 §6` 组件全部存在；令牌深浅色齐全；无自绘毛玻璃 | [x] · 逐文件通读验收；补 `@MainActor`、负结余对比度、金额配色对齐 Web、`MonthPicker` 样式；`check_usage` 0 问题 |
| A5 | 仓库 + 业务工具 | `Core/Stores/{SessionStore,OfflineCache,OfflineQueue,QuickEntryStore,ToastCenter,ConnectivityMonitor}.swift`、`Core/Utilities/{Arithmetic,RecurringMath,Hashtags,QuickTags,Beneficiary,CSVImportParser,ImageCompression}.swift` | 忠实移植对应 `.ts`；签名与 `01b` 一致 | [x] · 逐文件通读验收；`OfflineQueue` 的异步闭包类型补 `@MainActor`；`RecurringMath` 与 `recurring.ts` 口径逐函数核对 |
| A6 | 应用壳 | `App/{FamilyBillsApp,AppModel,AppSettings,Router,SheetCoordinator,RootView,MainTabView,RouteDestinationView,AppSheetView}.swift` | `01c` 契约完整；三 Tab + 路由 + 根级 Sheet 排队 + 生命周期 | [x] · 9 文件逐个通读验收；`AppModel` / `Router` / `SheetCoordinator` 与 `01c` 契约一致；根级 Sheet 内补 Toast 层；`check_usage` 0 问题 |
| A7 | 登录 / 我的 / 帮助 / 示例 | `Features/Auth/*`、`Features/Settings/SettingsHomeView.swift`、`Features/Help/HelpView.swift`、`Features/Demo/*` | 登录 / 注册 / 邀请加入 / 退出 / 改昵称 / 外观 / 服务器地址可用 | [x] · 9 个文件逐个通读验收，成员与标签逐项对照真实声明，无需修改 |

### M2 · 功能（11 个任务）

| # | 任务 | 产出目录 | 覆盖的 Web 源 | 状态 |
| --- | --- | --- | --- | --- |
| B1 | 账单页 | `Features/Ledger/{LedgerView,LedgerModel,LedgerFilterSheet,TransferManagerSheet,…}` | `LedgerView.vue`（列表 / 筛选 / 搜索 / 批量 / 导出 / 对账单入口 / 待同步 / 引导卡）、`TransferManager.vue`、`SummaryCards`/`BudgetBar` 的使用 | [x] · 7 文件逐个通读验收；协调者补两处契约缺口（`searchFocused` 消费搜索聚焦指令、导出成功埋点 `usage.track(.exportFile)`） |
| B2 | 记账编辑器 | `Features/Editor/*` | `EntryEditor.vue`（含模板、截图识别、离线入队、重复 / 冲突处理、连续记账、记完标记） | [x] · 7 文件逐个通读验收；协调者修 2 处编译错误（`init` 在存储属性未初始化前调用实例方法、`Transfer` 没有 `noteText`）；发生日期改回设计系统的 `DateField`；脏检查签名补手续费与记完标记 |
| B3 | 账目详情 / 退款 / 待收回编辑 / 回收站 | `Features/Ledger/{EntryDetailSheet,EntryHistoryView,RecoveryEditorSheet,ReceivableEditorSheet}`、`Features/Trash/*` | `LedgerView.vue` 详情弹层、`EntryHistory.vue`、`RecoveryEditor.vue`、`ReceivableEditor.vue`、`TrashView.vue` | [x] · C1 逐文件通读；三个检查脚本 0 问题 |
| B4 | 收支统计 | `Features/Statistics/*` | `StatisticsView.vue`、`CategoryTrendDrawer.vue`、`BeneficiaryDetailDrawer.vue` | [x] · C1 逐文件通读；Canvas 闭包为非 Sendable 闭包、继承主线程隔离（已对照 Apple 文档）；`SpatialTapGesture` 为 iOS 18+ 公开 API |
| B5 | 复盘 / 年报 / 净资产 / 流水 | `Features/{Review,Report,NetWorth}/*` | `ReviewView.vue`、`ReportView.vue` + `reportCard.ts`、`NetWorthView.vue`、`AccountFlowView.vue` | [x] · 协调者修了 2 处 `async let`（ReportView、AccountFlowView：子任务捕获不了主线程隔离的 app）；C1 逐文件通读 |
| B6 | 资金账户 / 周期账单 / 预算 | `Features/{Accounts,Recurring,Budget}/*` | `AccountManager.vue`、`RecurringManager.vue`、`BudgetManager.vue`、`BudgetYearlyCard.vue` | [x] · `check_types.py` 查出并修了 2 处漏写参数标签（`remainingDuration` 的 `remainingPeriods:`）；C1 逐文件通读 |
| B7 | 分类 / 标签 / 储蓄目标 / 体重 | `Features/{Categories,Tags,Goals,Weights}/*` | `CategoryManager.vue`、`TagsSettingsView.vue`、`GoalSettingsView.vue`、`WeightManager.vue` | [x] · C1 逐文件通读；三个检查脚本 0 问题 |
| B8 | 待收回 / 对账单 / 订阅日历 | `Features/{Receivables,Statements,Subscriptions}/*` | `ReceivablesView.vue`、`StatementDrawer.vue`、`SubscriptionsView.vue` | [x] · 协调者修了 1 处 `async let`（SubscriptionsView）；C1 逐文件通读 |
| B9 | 家庭聊天 | `Features/Chat/*` | `stores/chat.ts`、`ChatPanel.vue`、`ChatAttachmentList.vue`、`chatApi.ts`、`chatState.ts` | [x] · 协调者通读 ChatStore 并修 1 处（`followingLatest` 被 ChatSheet 赋值但声明成了 `private(set)`）；C1 修 1 处（`through = last` 把整条消息赋给了 String，应为 `last.seq`）并通读其余文件 |
| B10 | 安全 / 家庭 | `Features/{Security,Family}/*` | `SecuritySettingsView.vue`、`TokenManager.vue`、`FamilySettingsView.vue`（+ 原生 Face ID 应用锁） | [x] · C1 逐文件通读；三个检查脚本 0 问题 |
| B11 | 系统管理 / 导入 | `Features/{Admin,Import}/*` | `SystemSettingsView.vue`、`settings/ImportView.vue` | [x] · C1 逐文件通读；三个检查脚本 0 问题 |

### M3 · 收尾

| # | 任务 | 内容 | 状态 |
| --- | --- | --- | --- |
| C1 | 契约与编译风险审查 | `check_swift.py --strict` 清零；逐页核对视图对契约的调用；通读高风险文件（网络、并发、Sheet 协调、图表）并修复 | [x] · 逐文件通读全部待审文件 + 全仓扫描；修 1 处真实编译错误（ChatStore），业务规则抽查 03 §3.1–§3.10 全部有实现痕迹；四项机器检查 0 |
| C2 | 文档 | `README.md`（本地构建、云端打包、安装、签名扩展位、已知差异） | [x] `README.md` 由协调者编写（功能、目录、本地构建、云端打包、安装、签名扩展位、静态自检、单元测试、与 Web 版的差异） |

## 3. 明确不做（见 `03-MIGRATION-MAP.md` §4）

- Web Push 推送（需 APNs + 后端改动）；PWA / Service Worker；
- 原生通行密钥注册 / 登录（需 Associated Domains + 正式签名；保留列表与删除）；
- 键盘快捷键；iPad / 横屏布局（`TARGETED_DEVICE_FAMILY=1`）。

## 4. 验证方式

1. **机器自检**（仓库根目录）：
   - `python -I tools/check_swift.py --strict`：括号配对、禁用写法、View 的 `@MainActor`、契约符号；
   - `python -I tools/check_usage.py`：构造调用 / `app.` 链 / 静态成员 / 枚举 case 与真实声明是否一致；
   - `python -I tools/check_types.py`：轻量类型推断——局部变量 / 参数 / 闭包参数访问的成员、方法调用的参数标签、
     实参类型（工程内类型不符、可选值传给非可选形参）、`类型名.成员`、init 里存储属性的初始化顺序、
     跨文件使用 `private` / 赋值 `private(set)` 成员、`switch` 是否穷举；
   - `python -I tools/selftest_checkers.py`、`python -I tools/ct_selftest.py`：检查脚本自身的回归用例。
2. **协调者验收**：逐任务通读产出文件、跑三个检查脚本、对照真实声明核对成员与参数标签、抽查业务规则、修掉发现的问题、打勾。
3. **云端编译与单测门禁**：推送到 `BeanJelly/FamilyBills` 的 `main`、提 PR 或手动触发时自动运行 `Build IPA`（`xcode-27` 镜像，Xcode 27 / iOS 27 SDK）：编译无签名 Release、动态探测可用 iPhone 模拟器执行 `FamilyBillsTests`（阻塞门禁，失败阻断打包与发布）、嵌入并校验 HealthKit entitlements 后产出 `.ipa` 并更新 `main` 的 `latest` Release。
   编译或单测失败时，错误清单和完整日志会自动提交到 `ci-log` 分支（`ci-errors.txt` / `ci-build.log` / `ci-tests.log`）并上传失败日志 Artifact，按它修完再推。
   注意：job 显示 cancelled、steps 全空、持续约 15 分钟，不是编译错误——是 `xcode-27` 托管 runner 抢不到机器，重新触发即可。

## 5. 执行记录

| 时间 | 事项 |
| --- | --- |
| 2026-12-10 | A1–A6 完成并通过协调者验收（逐文件通读 + 两个检查脚本）。 |
| 2026-12-10 | 额度用尽，按用户要求暂停：A7 只写出 `Demo/DemoData.swift`，B1 无产出。 |
| 2026-12-10 | 恢复，并发上限由 2 个放宽到 3 个。A7、B1 用 `--retry-of` 续做，B2 新启动。 |
| 2026-12-10 | A7、B1、B2 交付并验收通过（协调者修了 B2 的 2 处编译错误、补了 B1 的 2 处契约缺口）。 |
| 2026-12-10 | 检查脚本修掉三类误报（关键字外部标签、尾随闭包、`@MainActor` 类型内的成员函数）；新增 `tools/selftest_checkers.py`。 |
| 2026-12-10 | 新增 `tools/check_types.py`（词法分析 + 类型索引 + 作用域遍历的轻量类型检查）。全仓首跑即查出 B6 两处真实的参数标签错误（已修）；现全仓 0 问题。 |
| 2026-12-10 | B3–B11 全部交付。协调者验收中修掉的真实编译错误：B6 两处漏写参数标签；B5 / B8 三处 `async let`（子任务捕获不了主线程隔离的 app，改成 `Task { }.value`）；B9 两处（`ChatSeq.compare` 传了整条消息、`followingLatest` 在别的文件里被赋值）。`check_types.py` 增加实参类型、访问级别（`private` / `private(set)` 跨文件）、`switch` 穷举检查，并把 `async let` / 任务组 / `assumeIsolated` 列为禁用写法。全仓 147 个 Swift 文件：三个脚本均 0 问题。 |
| 2026-12-10 | C1 全量审查完成：逐文件通读 B3–B11 的全部文件，修 1 处编译错误（ChatStore `through = last` 应为 `last.seq`），其余未发现问题。协调者随后给 `check_types.py` 补上「赋值类型」检查（同一类错误以后能机器查出），全仓 0 问题。`README.md` 完成。**所有任务打勾。** |
| 2026-12-10 | 全仓审计（应用锁、离线队列、隐私模式、性能等 17 条 + 1 条）并全部修复，详见各契约文档末尾的「修订 · 2026-12-10 审计修复」；新增单元测试目标 `FamilyBillsTests`（4 个套件，尚未在 Xcode 上运行）。全仓 149 个 Swift 文件：三个检查脚本均 0 问题。 |
| 2026-12-10 | **切到 iOS 27**（用户决定跳过 Xcode 26 首编）：CI 换 `xcode-27` 镜像并删掉选 Xcode 的步骤，`project.yml` 的 `xcodeVersion` 改 `27.0`，部署目标保持 26.0。对照 Apple 文档逐项核对后改了 4 处源码：Chart 内容里的 2 处 `if`（部署目标低于 iOS 27 时有崩溃风险）、2 处 `MagnificationGesture`（iOS 27 起弃用，且原来把取值当 `CGFloat` 用是编译错误）。检查脚本新增两条规则。全仓 149 个 Swift 文件：三个检查脚本均 0 问题。详见 `05-IOS27-READINESS.md`。 |
| 2026-12-10 | **首次提交并推送**：`git init -b main`，提交 `3774a3b`（208 个文件），远端 `git@github.com:BeanJelly/FamilyBills.git`（SSH；本机没有 HTTPS 凭据、`gh` 未装）。`Build IPA` 首次运行：工具链、XcodeGen、工程生成在 `xcode-27` 上都通过，编译步骤失败。 |
| 2026-12-10 | 工作流加「Collect build errors」：编译失败时把错误清单和完整日志提交到 `ci-log` 分支。GitHub 的运行日志和工件下载都要认证，开发机没有 token，只能匿名读 raw 文件。 |
| 2026-12-10 | **第 1 轮：34 处编译错误**（19 个文件），全部修复（`c4ca74b`）。分类见下方「首次编译暴露的问题」。 |
| 2026-12-10 | **第 2 轮：3 处**（`4622253`）：`Text` 传了 `String?`；`trendPoints` 的 `private` 挡住了同文件的另一个类型；`ClosedRange` 不符合 `Plottable`（双柱改成数值 x + 固定柱宽）。 |
| 2026-12-11 | **第 3 轮：2 处**（`6445461`）。都是类型检查全部通过之后才报的 SIL 级诊断：`components?.path` 在同一语句里读写（排他性访问冲突）；`init` 里在存储属性赋值完成前调用了实例方法。 |
| 2026-12-11 | 之后 4 次运行都没真正编译：job 等了 15 分钟被放弃（steps 全空），check-run 注释是「The job was not acquired by Runner of type hosted even after multiple attempts」——`xcode-27` 托管 runner 池抢不到机器。用户决定继续等 `xcode-27`，于是加了定时触发错峰重试（`f748c94`）。第 9 次运行抢到 runner。 |
| 2026-12-11 | **首次编译通过**（07:30–07:36，run #9，提交 `f748c94`）：编译、打包、上传 `.ipa`、单元测试编译四步全部成功。随后收尾：删定时触发器、恢复 `concurrency`、`actions/checkout` / `actions/upload-artifact` 升到 v7、检查脚本固化 3 条新规则。 |
| 2026-12-11 | **自己引入的一次回归（run #10 失败）**：收尾时把图片宽度属性键从「能编译的字符串键」改成了凭记忆写的 `kCGImageSourcePropertyPixelWidth`，这个名字也不存在。对照 Apple 文档确认正确的是 `kCGImagePropertyPixelWidth`（iOS 4.0 起），已改正；检查脚本现在同时拦两个错误名字。教训：开发机不能编译，凡是 SDK 名字都要先查文档再写，不要为了「更好看」去动已经编译通过的东西。 |
| 2026-12-11 | **run #11 编译通过**（07:47–07:54，提交 `3e7419e`）：编译、打包、上传 `.ipa`、单元测试编译全部成功，GitHub 官方 action 的 Node 版本告警也已消除（升到 v7 之后）。`main` 的最新提交是可编译的。 |
| 2026-12-11 | **IPA 发布到 Releases**（用户要求）：工作流加「Publish to GitHub Release」一步——`main` 编译成功后用自带的 `GITHUB_TOKEN` 重建 tag 为 `latest` 的 Release，附件固定叫 `FamilyBills.ipa`。开发机没有 token，没法手动建 Release，只能走这条路；Artifacts 要登录才能下载且 14 天过期，Release 附件不用登录、不过期。 |
| 2026-12-11 | **界面修整开始**：用户装上 `.ipa` 后发来 4 张真机截图（「样式问题太严重」）。第一轮（`11a00c3`）：右下角的悬浮按钮挪进导航栏右上角；统计页排行行、体重页指标网格、图表数值标重新排版。 |
| 2026-12-11 | **CI 自动截图**（`da57a13`）：开发机没有模拟器，工作流加 `screenshots` 任务——App 带 `-uitest` 参数启动时全部接口用假数据回答，XCUITest 在模拟器里截 63 张图发到 `ci-screens` 分支。顺带发现 `project.yml` 里 target 级 scheme 的写法不对，测试目标从未配置；修好后单元测试第一次真正编译。 |
| 2026-12-11 | **分工调整（用户要求）**：glm-5.4 只出方案、看图验收；盯 CI、修编译错误、按任务书改码交给 glm-5.3-flash 的 Orca worker。UI-02（`9482e5d`）：假数据的金额改成数字（此前页面显示「无法解析的数据」）。 |
| 2026-12-11 | **月份胶囊空白的定因**（UI-03，`9d5e337`）：对照实验证明和 Menu 的写法无关——同一个控件放在页面里、右上角都正常，只有左上角位置被导航栏压到 80 多 pt，文字被挤掉。 |
| 2026-12-11 | **UI-04**：月份 / 年份胶囊放回导航栏中间；记一笔保存栏加底色；体重趋势图不堆叠；年报月份柱状图、账目详情时间、帮助文案修正；字符串里的整数插值全仓统一包 `String(…)`（60 多处），检查脚本加规则。详见 `02-DESIGN-SYSTEM.md` 最后一次修订。 |
| 2026-12-14 | **全仓业务审计与修复**（`426731f`，另一会话；80 个文件）：核心业务缺陷（聊天 SSE 帧边界被吞、断网打开 App 会清光到期提醒、周期账单期数 / 日历漏日、转账非法手续费被静默归零等）；按领域通知的版本号 `DataDomain` / `DataRevisions` 与公共原语 `GenerationGate` / `OrderedPageMerger`；拆分体重 / 年报 / 复盘 / 净资产 / 导入的巨型文件；`APIClient` 注入接缝与 6 套单元测试。CI：#41 没抢到 runner；#42 报 1 处（`OfflineQueue` 静态常量的隔离，`bb9548d`）；#43 的 IPA 已发布，单元测试编译因重名类型失败（`a7784d3`）；#44 全绿。 |
| 2026-12-15 | **全页面复查收口**（本次提交）：接续中断的「全页面审查」。复核了上一轮未提交的 60 个文件，补完剩余二级页面（周期账单 / 订阅日历 / 安全 / 对账单 / 回收站 / 体重），75 个 Swift 文件净减约 400 行。公共组件 `AsyncActionButton` / `SheetActionBar` / `SectionHeader` / `AdaptiveHStack` 收口（`02-DESIGN-SYSTEM.md` §6.11–6.12）。复核时纠正了三处：示例模式底部留白被误删、共用按钮被改成扁平样式、导入刚启动就离开时误报成功。顺带修了：周期账单停用 / 跳过后「我的」计数与订阅日历不刷新、备份恢复后预算与分类缓存不更新、撤销 Token 后多余的整表重拉。三个检查脚本对 170 个文件均 0 问题。推送后 CI（运行 49502800211）报 1 处：`PhotosPicker` 的 label 闭包是 `@Sendable`、不继承主线程隔离，`@MainActor` 的文件级函数不能在里面调用（规则 30）；去掉该函数的 `@MainActor`（`d2606b4`）后运行 #46（49514890189）全绿：编译、打包、Release 发布、单元测试编译都成功。 |
| 2026-12-15 | **自适应 Y 轴**（用户真机截图之后）：「分类走势」的 Y 轴糊成一团——2026-12-13 的深度审计让它复用了体重图的 `niceRangeTicks`（步长表最大到 100），月峰值近万元时算出 107 个刻度。新增 `ChartStyle.amountTicks`（步长按 1 / 2 / 5 × 10ⁿ 自适应、最多 5 个刻度）和按步长补精度的 `axisAmountLabel`，趋势双柱、结构堆叠柱、分类走势折线统一改用；删除固定 3 条线的 `niceAxisTicks`，`check_swift.py` 加规则。净资产走势（系统自动刻度）和体重图不变（`d285081`）。推送后 CI 运行 #47（49529062362）一轮全绿：编译、打包、Release 发布、单元测试编译都成功。刻度算法在开发机上用 Python 镜像跑过 20 万组随机数据（本机没有 Swift 工具链，当时 CI 也只编译、不运行单元测试）；界面效果等用户装新包后在真机上确认。详见 `02-DESIGN-SYSTEM.md` 最后一次修订。 |
| 2026-12-17 | **补齐 CI 单测阻塞门禁并同步基线文档（HEL-2）**：将 `.github/workflows/build-ipa.yml` 的 `Compile unit tests (non-blocking)` 升级为动态探测可用 iPhone 模拟器并实际执行 `FamilyBillsTests`（16 个文件 / 117 个 `@Test`）的阻塞步骤（位于打包与 Release 发布之前，失败一并写入 `ci-log` 与失败 Artifact）；同步修正 `README.md`、`docs/00-DEVELOPMENT-PLAN.md`、`docs/01-ARCHITECTURE.md`、`docs/04-WORKER-RULES.md` 中关于已移除的 CI 自动截图（`e9cb144`）、真机实测记录、单测数量、原生能力清单、`nonisolated async` 后台函数及允许 import 框架的漂移描述。 |
| 2026-12-20 | **修 `90c0936` 带来的编译错误**（用户贴来 CI 日志）：「comprehensive code review remediation」推送后运行 #56 在 Release 编译一步失败，9 处错误 / 4 个文件，都是检查脚本查不出来的类型错误。`ReceivableDetailSheet.swift` 两处 `guard let detail` 之后给局部常量赋值，改成 `self.detail = …`；`PanelCard` 的 `action` 改成泛型后 `SubscriptionsView.swift` 的 `calendarCard` 还在传 `any View`，改成泛型方法；`FundFlowView.swift` 三个属性用了文件内 private 的 `SankeyColumn`，标 `fileprivate`；`EntryEditorModel.swift` 的 `loadCategories` 把可选的 `entryType` 直接传给了非可选参数，补上解包。规则见 `04-WORKER-RULES.md` 规则 32，`PanelCard` 的真实签名同步进了 `02-DESIGN-SYSTEM.md` §6.7。推送后运行 #57（`b82522c`）：App 的 Release 编译通过，但 CI 的单测目标编译失败——`APIClientTests.swift` 的 `pathSegmentValidationAndEncoding` 写了 `#expect(try …)` 却没声明 `throws`（5 处），补上 `throws`；`check_swift.py` 加规则拦这类写法（规则 32 ⑤）。推送后运行 #58（`f18c85e`）：测试目标编译通过，174 个测试真跑，6 个测试 16 处断言失败，都是 `90c0936` 新写的测试本身有问题，逐个对着实现改断言（第 3 轮）：SSE「裸 `\r`」测试的数据少了字母且不符合「空行才是帧边界」；Hashtags 断言没带新加的 `index`；大数金额断言把 `Decimal.greatestFiniteMagnitude` 当成了 2⁹⁶ − 1；离线队列一个测试钉着已被改掉的旧契约（失败卡满即停止），另一个的桩和第一轮的预期矛盾。`specs/A5-stores.md` 同步了失败卡轮换的契约，规则 33 记下这四类。第 3 轮（`19a8ea7`）推送后运行 #59（50633547408）全绿：编译、模拟器单测（174 个测试）、打包、Release 发布都成功。 |
| 2026-12-20 | **发布 1.0.1**（用户决定：失败卡保持「满了轮换最旧的、继续出队」，并修掉轮换分支的问题）：`OfflineQueue.replayCore` 在没有历史失败卡、单次重放里 21 条以上永久失败时，轮换掉的是本轮最新的一张（`newFailures.removeLast()`），改成 `removeFirst()`，留下的是最新 20 张；补测试「25 条全部失败 → 留 f5 … f24」。版本号 `1.0.0` → `1.0.1`、构建号 `1` → `2`（`project.yml` 的 `MARKETING_VERSION` / `CURRENT_PROJECT_VERSION`），`AppConfig.appVersion` 的兜底值、`01c` 契约文档、README 同步。推送后运行 #60（50638546997，`bb5934a`）全绿：编译、模拟器单测（175 个测试）、打包、Release 发布都成功；`latest` Release 的包已更新，下载后核对包内 `CFBundleShortVersionString` = `1.0.1`、`CFBundleVersion` = `2`。 |
| 2026-12-20 | **按版本号发布 + 打包成功后自动递增版本号**（用户要求「每次打包成功后都需要版本号加 1」）：工作流加两处。① `build` 任务在上传产物之后新增「Bump version」：`main` 且非 PR 时把 `project.yml` 的补丁号和构建号各加 1，连同 `AppConfig.appVersion` 的兜底值提交推回 `main`（提交信息带 `[skip ci]`，且是 `GITHUB_TOKEN` 推的，不会再触发构建）；放在 `build` 任务里是因为它有并发组，下一次构建检出时一定看得到这次递增。② `release` 任务新增「从包内 Info.plist 读版本号」和「按版本号的 Release」：每个版本发一个 `v<版本号>` Release（`--latest=false`，不抢占固定地址指向的 `latest`）；`latest` 的说明里写明版本。README、规则 34 同步。 |
| 2026-12-21 | **发布自动化的第一次实跑没有跑起来**：`70a1f89` 推送后 GitHub 没有登记任何运行（worker 等了 45 分钟）。原因是提交说明的正文里解释版本递增机制时，把 GitHub 用来跳过构建的标记原样写了进去，GitHub 据此跳过了那次推送的构建。补救：补一个会触发构建的提交重新实跑；新增 `tools/check_commit_msg.py`（提交前检查提交信息文件，正文里出现标记就报错，确实要跳过时加 `--allow-skip`），`tools/ci_wait.py` 在「还没登记」时提示这种可能和确认办法，规则 35，工作流里加注释。补救后 `caf32d3` 触发运行 #61（50651606463）全绿，四个新步骤都成功：`v1.0.1` Release 已发布（标签指向 `caf32d3`；下载核对包内 `CFBundleShortVersionString` = `1.0.1`、`CFBundleVersion` = `2`），`latest` 同步更新且仍是「Latest」；CI 随后把 `main` 推进到 `b771a21`（`github-actions[bot]`：版本递增到 `1.0.2`、构建号 `3`），这条提交没有再触发构建（运行总数仍是 61）。 |
| 2026-12-21 | **恢复 CI 界面截图任务**（用户要求：界面问题由协调者自己看图核对；任务在 2026-12-11 的 `e9cb144` 被移除）：工作流重新加上 `screenshots` 任务——`main` 且非 PR、构建成功后在模拟器里跑 `FamilyBillsUITests`，把截图（长边 1280）、测试日志和 App 诊断日志孤儿提交到 `ci-screens` 分支。和发布任务并行、互不依赖；`xcodebuild test` 那一步 `continue-on-error`，一张截图都没有才把任务标红。模拟器改用 `tools/pick_simulator.py --any`（不写死机型名）。README、规则 36 同步。 |
| 2026-12-21 | **看图核对第 1 轮（提交 `52303de` 的 74 张截图）**：通览了全部 Tab、20 个二级页、6 个弹层和深色模式，多数页面没有问题；上次的 Y 轴修复在三张金额图上都生效了。改了统计页四处：`ChartStyle.amountTicks` 的步长加上 3 和 4（分类走势的峰值从占图高约三分之二提到约 86%）；分类走势抽屉的图表上方留 10pt（最上面的刻度原来紧贴标题小字）；「钱为谁花」的图例胶囊改成两行（金额原来折成 `9,256.` / `31`）；`ChartReferenceTag` 改实底。假数据对年 / 月两种统计请求回的是同一份数据，年模式汇总卡的数字和月模式一样——那是假数据的问题，不是 App 的。 |
| 2026-12-21 | **看图核对第 1 轮的结果 + 截图任务加固**：运行 #63（`53e84b7`）全绿，四处修复在新截图里都生效了（分类走势是 `0 / 3千 / 6千 / 9千 / 1.2万`、最上面的刻度和标题有了空隙；「钱为谁花」胶囊两行、名称完整）。但这一批只有 50 张截图：体重页那一次 `launch()` 等了 180 秒后报 `Application … does not have a process ID`，所有场景在同一个测试方法里，后面 24 张全没了；而任务因为「有截图就不算失败」显示成功。加固（`94a3841`）：`ScreenshotTests` 按类别拆成 5 个测试方法；`xcodebuild test` 加 `-retry-tests-on-failure -test-iterations 2`（只重跑失败的方法）；`SOURCE.txt` 记 `tests:` 结果，仍有失败时任务里挂一条警告，`ci_fetch_screens.py` 遇到失败会提示。推送后运行 #64（50708529788）：5 个测试方法全部通过，`count: 74`、`tests: success`，截图任务约 22 分钟。 |
| 2026-12-21 | **看图核对第 2 轮：二级页小字细节逐页放大核对**（用户要求：协调者出方案和最终审查，glm-5.3-flash 执行和测试）：40 张截图各切成上下两块、放大 3 倍，20 个页分 5 组交给 5 个 flash worker 逐块看，每条问题都附局部截图；协调者逐条复核证据图并查代码。共报 31 条：真问题 4 条（都是轻微的排版 / 文案问题）——资金账户行的副标题折行、待收回行的「待收」和金额被拆成两行、订阅日历图例的「周期扣款」和圆点颜色对不上、体重页「175cm」缺空格，已改；其余是假数据的数字口径问题、设计如此，或者是放大截图的视觉误差（全角括号紧挨标点时被排成半宽，源码里是全角）（明细见 `02-DESIGN-SYSTEM.md` 最后一次修订）。第 1 轮（统计页四处）早前已核对生效。推送后运行 #65（50720039698，`213c8fa`）全绿，`count: 74`、`tests: success`；协调者取新截图逐处放大核对，四处都已生效。这一轮截图测试里 `testRouteScreenshotsFirstHalf` 第一次因为模拟器瞬态错误（终止 App 失败）没过，自动重跑后通过——`94a3841` 加的分组重试第一次在真实运行里起了作用。 |
| 2026-12-22 | **看图核对第 3 轮：运行 #71 / #72 / #74 的截图。前一轮的 6 项修复有 5 项生效，X 轴对齐那项没生效，重做了一次**。运行 #71（`4cd5cc5`）的 74 张截图核对出 4 处真缺陷，加上截图任务超时（13 步全过但 30 分 15 秒超过 30 分钟上限）和 6 条编译警告，合批修复 `2d23165`（12 个文件）→ 运行 #72 全绿，`v1.0.7`：截图任务上限提到 45 分钟、循环里不再抓整棵无障碍树（26 分 56 秒，编译 warning 0 条）；年度预算卡恢复（`.task(id:)` 原来挂在求值为 `EmptyView` 的 `Group` 上，永不触发）；转账弹窗的账户下拉补了「请选择账户」占位。**X 轴对齐没生效**：新截图里标签那一行和修复前逐像素相同——连续数值轴的 `AxisValueLabel` 是从刻度处起左对齐向右排的，`anchor: .top` 不起作用。重做（`5d034b8`，5 个文件）：每个刻度一条透明 `RuleMark(x:)`，标签挂它的底部注释上（居中对准数据点），系统轴收掉、`chartPlotStyle` 留出标签行，共用的「胶囊 / 灰数字」抽成 `ChartMonthLabel`。运行 #73：编译、单测、发版成功（`v1.0.8`），截图任务没抢到 runner；用 `9c8638b`（只改 `ci_wait.py` 的说明文字）重新触发 → 运行 #74 全绿（`v1.0.9`；5 个测试方法一次全过，1027 秒）。新截图逐像素量过（`ORCA_CHAT_SCRATCH_DIR/x-axis/measure.py`）：四个图表的标签全部居中（墨迹中心离刻度不超过 1.7px），分类走势抽屉有了「12」，统计页选中月的胶囊落回自己的柱组下面，体重图补回了原来被丢掉的当天日期。规则 37，`02-DESIGN-SYSTEM.md` 的图表配方已改写。没改的假数据问题：统计「按年」模式的顶部卡片还是 12 月的数据、`route-review-1` 信用卡的「健康」结论、订阅页四条规则共用 `娱乐` 图标。 |
| 2026-12-23 | **假数据自洽 + 周频「下次扣款日」修复 + 没抢到 runner 时自动重试**（用户 2026-12-22 深夜要求「假数据的问题也一并修掉」）。假数据（`a5c8386`，生成器的机制和注意事项见规则 39）：`GET /statistics` 按查询条件各回各的数据，按年模式的顶部卡片从 12 月的数据变成全年数（支出 ¥173,237.87 / 收入 ¥395,010.85，和图表卡、预算页对得上），「与去年同期」不再是持平；财务体检三个指标从同一份假数据实算（应急金 0.5 个月、信用卡 0.2 个月支出、储蓄率 68%），`level` 改成模型认的 good / warn / bad（原来的 `WARN` / `OK` 让三行圆点全是灰的）；复盘的「异常」标给涨跌超过一半的分类；周期规则各归各的分类、「即将扣款」按规则周期算日期；自动化任务清单换成后端真实的五项。**顺带发现 App 的 bug**：`RecurringMath.nextDue` 周频的间隔比 Web 的 `nextRecurringDue` 晚一天（规则 38），改成同式并补了单元测试。运行 #75：编译、单测、发版成功（`v1.0.10`），截图任务没抢到 runner。**CI 自动重试**：新增 `retry-no-runner.yml`（「Retry when no runner」）——Build IPA 结束后，某个任务「被取消且一步都没执行」并带着平台的「The job was not acquired by Runner」注释时重跑它（编译、截图都管），已经成功的任务不重跑、不多发版本；`ci_wait.py` 改成只认 Build IPA（同一个提交触发的重试工作流曾被当成构建成功）。运行 #76、#77 的编译任务三次尝试都没抢到 runner（GitHub 状态页正常，是这个池子当晚一直没机器），重试上限从 3 次提到第 48 次（约 12 小时），`0336060` 触发的运行 #78 在后台自动重试。运行 #78：第 1 次尝试编译任务没抢到 runner，「Retry when no runner」把它重跑，第 2 次尝试编译、单测、发版、截图全绿（`v1.0.11`，应用代码和 `v1.0.10` 相同）——自动重试在真实环境里走通了。**截图核对（`0336060` 的 74 张）都生效**：按年模式的顶部卡片是全年数（支出 ¥173,237.87 / 收入 ¥395,010.85 / 结余 ¥221,772.98，和图表卡一致）；月模式显示「同比去年 40%」；复盘页的「异常」标在餐饮（−73%）上，居住「持平」不再挂标记；财务体检是应急金 0.5 个月（红）、信用卡 0.2 个月支出（绿）、储蓄率 68%（12 月收入 ¥32,305.92、支出 ¥10,346.06，和统计页一致）；订阅页四条规则四个图标，「即将扣款」按 12-28 / 01-01 / 01-15 / 03-03 的倒计时排序；周期账单页周频的「下次」是 2026-12-28（周一）；系统管理页的自动化任务是五个中文名。核对时又发现两处、已修：① 假数据的「今天」按 UTC 算，北京时间 0–8 点跑截图时比 App 晚一天（订阅页「6 天后」对周期账单页「5 天后」），生成器改成按北京时间取（`72c002b`）；② 运行 #78 排队期间推了只改文档的 `740320f`，CI 的版本递增提交被拒没推上来，手工补成 1.0.12 / 构建号 13（`1ed8fca`）。这两个提交只动工具和版本号，带了跳过构建的标记，不消耗版本。截图测试里 `testTabScreenshots` 第一次因 `Timed out while evaluating UI query` 失败、重跑通过；`dark-tab-ledger.png` 抓在金额淡入动画的中途（数字是半透明的），属于截图时机问题（运行 #79 的截图里正常）。 |
| 2026-12-23 | **CI 发版规则两处修改（用户确认「需要」）**：① 只改 CI / 工具 / 测试 / 文档的推送不再发版、不递增版本号。新增 `changes` 任务（ubuntu，和编译任务并行）：取推送前后的两个提交，`git diff --no-renames --name-only` 列出改动文件，去掉「不影响安装包」清单上的路径（`tools/`、`.github/`、`docs/`、`Design/`、两个测试目标、截图假数据、Markdown、`.gitignore`）后还有剩下的才算 App 改动；`release` 和 `bump-version` 改成 `needs: [build, changes]` 且要求 `app_changed == 'true'`。编译、单测、截图照常跑，所以工具和测试的改动仍然会被验证。手动触发不是 push，一律按有 App 改动处理，可以用来补发版本。② 版本递增做在最新的 `main` 上：先取 `origin/main`，在它上面改版本号再推；`main` 上的版本已经不是这次发出去的那个（手工补过递增的情况）就只打一条 notice 不动。原因是运行 #78 排队时推了只改文档的提交，旧逻辑从运行自己的提交上推递增被拒、任务却显示成功。`ci_wait.py` 给被跳过的任务区分「依赖的任务失败」和「按条件跳过」。演练：两种换行的副本各应用一次结果一致，23 段脚本 `bash -n` 通过；判断脚本用本地 git 仓库跑了 13 种情况（只改工具 / 改 App / 混着改 / 只改测试 / 只改假数据 / 只改 CI 和文档 / 删 App 文件 / App 文件挪走 / 新增目录 / 拿不到推送前的提交 / 手动触发 / 空推送），递增脚本跑了 4 种情况（main 没动 / 期间推了文档提交 / main 上版本已被改过 / 推送被拒）。README「云端打包」第 6、7 条和规则 34 同步。这个提交自己只改了 CI、工具和文档，是第一条按新规则走的推送：运行 #79（第 1 次尝试没抢到 runner，自动重试后第 2 次）编译、截图都成功，`Publish latest IPA` 和 `Bump version` 被按条件跳过，版本号停在 1.0.12、没有新的机器人提交和标签——新规则按预期生效。同一批截图里 `dark-tab-ledger.png` 正常，订阅页和周期账单页的倒计时一致（都是「5 天后」），账单页的「今天」是 12-23，说明假数据按北京时间取「今天」的修复（`72c002b`）也生效了。 |
| 2026-12-23 | **假数据第 2～6 轮：全面自洽、三轮逐页复核、按「账目之间 / 账目和其它页面」的对应关系整改**（用户上午要求「剩下的假数据问题也一并修掉」；中午会话的上下文爆了，下午接手续完）。**第 2 轮 `353b3b8`**：网络桩支持查询参数通配（值写成 `*`）和 SSE 长连接回答（聊天页不再显示「重连」）；统计按年份 / 自定义区间 / 更早的月份各回各的数据，没造数据的区间回「没有账目」；结构图 / 同比 / 资金流向 / 分类走势都取真实账目；备注按分类取、只用标签表里有的标签；回收站的账目不再同时出现在账单里；应收款引用的原账目真实存在；信用卡账单期和还款日一致；截图场景加「自定义区间」（74 → 77 张）→ 运行 #80 全绿。flash 分 7 组逐页复核这 77 张（对照从路由 JSON 生成的事实表），报出结构图少给了两个分类、餐饮备注和时刻不搭、按账户筛选的账单路由被月份路由抢先命中 → **第 3 轮 `b7d3bc5`**；最后一组又报出备份时刻、对账单只有 2 份，协调者自查发现重写路由时漏掉了 `GET admin/automation` → **第 4 轮 `be60dca`** → **运行 #82 全绿**（77 张）。第 3 轮复核（运行 #82 的截图）：62 张里的数字全部和事实表对上，报出复盘页两处真问题——摘要「各分类和上月差不多」紧挨着「交通 +765% 异常」、「分类异动」标的是净支出而给的是毛支出；账单页报出「共享单车 ¥65.84」、周期规则写着「到期自动记」而账单里没有扣款。协调者又写了几个脚本从数据侧扫「备注 × 金额 × 时刻」「退款 / 报销的来源」「优惠券」「标签」「信用卡账单」，查出同一类的一批问题。**第 5 轮 `9f1eeff`**（运行 #83 全绿，5 个测试方法一次全过）：金额跟着备注走（`NOTE_AMOUNTS`）；退款只退退款日之前买的衣服鞋子、报销只报报销日之前 ¥10 以上的打车停车费；优惠券只给随手记的普通支出（¥20 以上、不超过一半）；下午两三点不记晚饭火锅、电影票不记在 9 点前、一次性备注同日不重复；周期规则的到期扣款每一期都记进账单（自动续费 / 健身卡 / #团购）并补上标签「团购」；结算类的三个收入分类照后端的全局种子分类补进分类表，报销记在「报销回款」下，「朋友小王」已收的 ¥100 有一笔「代垫收回」流水；今天记的固定项不晚于现在；复盘页改按净支出、摘要的主因在全部分类里找；**新增自检 `story_problems()`**（违反就退出码 1，CI 的截图任务直接报错）。**第 6 轮 `dfdb647`**（运行 #84，第 5 次尝试才成功——前 4 次编译任务都没抢到 runner，自动重试工作流一路重跑过来）：退款记在原账目的人和账户下；信用卡账单的四个数和卡的余额改成从账目实算（口径同后端 `AccountService.creditBills`）；转账只列已经到日子的、信用卡还款挪到出账日之后；冒烟测试抓到这一轮自己引入的一个错误（月初几天转账列表为空时兜底路由抛异常）并修掉。演练办法和复现某一 CI 批次数据的做法见规则 40。第五轮逐页复核（运行 #84 的 77 张里不重复的 61 张，7 组）：假数据问题 0 处，唯一一条待确认是 App 自己的文案问题（系统管理页和通知页对到期提醒的说法不一致，见下）。数据侧三项扫描（备注 × 金额 × 时刻、引用关系、成句文案）也是 0：1003 笔账目、25 笔回款类流水的人和账户都与原账目一致且日期严格在后。**顺带查出 4 处 App 自己的问题（没改，等用户定）**：预算页年度预算卡的百分比封顶 100%（实际 147% 时统计页显示 147%）；系统管理页和通知页对「到期提醒提前几天」的说法不一致（实现是到期前 1 天）；后端种子分类「报销回款」「代垫收回」的图标（`receipt` / `hand-coins`）在 `CategorySymbols` 里没有映射；分类管理页的格子放不下三个字以上的分类名（显示成「报…」，后端默认的「投资收益」同样）。 |
| 2026-12-24 | **修 4 处 App 问题（用户看完上一条末尾的清单后说「进行修复 4 个 APP 问题」）**，提交 `8994606`，运行 #85（编译任务连丢 3 次 runner，第 4 次尝试才成功）编译、单测、截图、发版全部成功，**`v1.0.12` 已发**（`latest` 的固定下载地址是同一个包），版本递增到 1.0.13 / 构建号 14。① **分类管理页**：分类格子从等宽网格（`LazyVGrid(.adaptive(minimum: 84))`）换成新增的流式布局 `FlowLayout`（SwiftUI `Layout` 协议：子视图按内容宽度排、排不下换行，`DesignSystem/Components/FlowLayout.swift`）——后端自带的四个字分类名（「报销回款」「代垫收回」，默认的「投资收益」同样）以前被截成「报…」。记账弹层和「改到哪个分类」的格子是图标在上、名字在下，四个字放得下，没有动。② **分类图标**：`CategorySymbols` 从 `switch` 改成映射表，补上后端种子分类用的 `receipt`、`hand-coins`；新增 `CategorySymbolsTests`，在 CI 里核对映射到的每个 SF Symbol 都存在（名字写错不会报编译错，只在运行时显示成空白）。③ **年度预算卡**：超支后显示真实的百分比（和 Web 端 `BudgetYearlyCard.vue`、统计页的年预算进度一致；以前也封在 100），新增 `BudgetYearlyCardTests`。④ **系统管理页「到期提醒」的说明**：原文照搬 Web 管理页，说的是服务器推送给全家的提醒（提前 3 天、1 天，信用卡还款日当天再提醒一次，和后端 `DueReminderService` 一致），事实没有错；只是没说清，读起来像和通知页的「到期前 1 天上午 9 点」打架——现在写明服务器推送和 iPhone 本机提醒是两套。静态检查脚本配套改了两处（带自测）：`check_usage.py` 认得 `Layout` 类型的尾随闭包；`FlowLayout` 里的嵌套类型不用 `Item` / `Row` 这种名字（`check_types` 的符号表是平的）。README 的测试数量按实际更新为 22 个文件 / 214 个 `@Test` / 35 个 `@Suite`（原来写的 174 已经过期）。截图核对（`.ci-screens/8994606`）：分类页「报销回款」「代垫收回」完整显示、图标正常；预算页年度预算卡显示 144%（红色）；系统管理页的说明是新文字；账单里「代垫收回」「报销回款」两行的图标不再是通用方块。规则 41、`02` §6.11。 |
| 2026-12-24 | **截图场景加小屏机型和超大字号，并核对一轮（用户要求「加上小屏和大字号的截图场景，核对一轮」）**，提交 `f8a9f15`（场景）、`cc27629`、`3c4cd6a`（截图流程的加固），都不发版。**场景**：`ax-*` 5 张（分类管理页首屏加两屏滑动、预算页、系统管理页；辅助功能字号里最大的一档 AX5，用 UIKit 的启动参数 `-UIPreferredContentSizeCategoryName UICTContentSizeCategoryAccessibilityXXXL` 只作用于那一次启动，App 代码不用动）；`small-*` 7 张（同样三个页面 + 小屏叠加大字号的分类管理页），在另一台更窄的模拟器上单独跑 `testSmallScreenScreenshots`（`tools/pick_simulator.py --small` 挑最窄的 iPhone）。一批 89 张；`SOURCE.txt` 多了 `small:`（小屏那一轮的结论）和 `devices:`（机型）两行，`tests:` 两轮都成功才是 success。这个镜像里主机型是 440pt 的 iPhone 18 Pro Max，最窄的是 402pt 的 iPhone 18 Pro——只窄约 9%，没有 SE / mini 那种真正的小屏手机。**核对结果（12 张都看过）**：分类管理页在三种条件下都排得开（AX5 每行两个、小屏每行四个、小屏叠加 AX5 时四个字的各占一行，不截断不重叠），上一轮换的 `FlowLayout` 成立；系统管理页正常；预算页常规字号在窄屏上正常（年度卡片的长句换成两行）。**预算页年度卡片在 AX5 下有三处问题（App 原有的，没改，等用户定）**：① 红色进度条压在迷你柱状图顶上——`BudgetYearlyCard.miniBars` 外面是固定的 `.frame(height: 44)`，字号放大后「柱 + 标签」比它高，内容向上溢出；② 月份标签 10 / 11 / 12 被截成「…」（12 列等分，两位数放不进自己那一列）；③ 标题「2026 年度预算」折成「2026 年 / 度预算」。修复脚本已备好并在副本上演练过（`minHeight: 44`、`minimumScaleFactor`、「年度预算」之间加单词连接符），改的是 App 代码，会发版。**过程里截图流程暴露并修掉三个毛病**：① 小屏那一步第一次启动 App 超时（第二台模拟器冷启动、主机型那台还开着），而这一步一开始没带失败重试（运行 #86 一张 `small-*` 都没有）→ 先 `xcrun simctl bootstatus -b` 等模拟器就绪、带失败重试；② 主批次的测试进程在准备阶段崩溃（运行 #87：The test runner crashed while preparing to run tests，一个测试方法都没开始，`-retry-tests-on-failure` 管不了，整批 0 张而任务照样显示 success）→ 失败、而且日志里没有任何「Test Case … started」、也没有截图文件时整个重来一遍（这段逻辑本机没法用真的 xcodebuild 验证，用假的 xcodebuild 跑了 22 条）；③ 小屏那一轮的第一个场景拍在账单页的加载占位图上（冷启动慢，固定等 2 秒不够）→ 先空跑一次预热。另外：截图任务超时上限 45 → 60 分钟（运行 #86 用了 43 分 40 秒）；机型名写进 `SOURCE.txt`。**运行 #88 全绿：89 张，`tests: success`、`small: success`、`devices: iPhone 18 Pro Max / iPhone 18 Pro`**；`ax-*` 五张和运行 #86 的逐像素相同。更正：一开始把 `AccessibilityXXXL` 当成 AX3，实际是 AX5（注释和规则 36 已改）。 |

**首次编译暴露的问题（三轮共 39 条错误，按根因分类；绝大多数是静态检查脚本查不出来的）**：

- **iOS 27 SDK 和 iOS 26 SDK 不一样的地方（3 处）**：`Text` 没有 `weight`（改 `bold()`）；带 `.lineLimit` 的 `Text` 传不进 Canvas 的 `context.draw`（它只收 `Text`）；
  `UIImage.byPreparingForDisplay()` 变成了 async（要 `await`）。
- **写错的常量 / 方法名（3 处）**：图片宽度的属性键是 `kCGImagePropertyPixelWidth`（原来写成了不存在的 `kCGImageSourcePixelWidth`）；`HTTPCookieStorage` 的方法是 `deleteCookie` 不是 `delete`。
- **SDK 类型口径（8 处）**：`strokeBorder` 要 `InsettableShape`；空字典字面量要 `[:]`；`Unicode.Scalar` 的构造要传 `UInt32`；
  Chart 的 `x` 值要符合 `Plottable`（`ClosedRange` 不行）；`let t = Task { [weak self] in await self?.x() }` 的返回类型是 `Void?`；
  `.frame(alignment:)` 要 `Alignment` 不是 `HorizontalAlignment`。
- **漏写 `await`（1 处）**：调用工程里的 async 接口没加 `await`。
- **访问级别与作用域（10 处）**：private 类型的成员 / 参数 / 返回值，成员也要 private 或 fileprivate（9 处，其中 1 处是第 1 轮修复时把本该 fileprivate 的写成了 private）；
  实例上下文里调 static 成员要写 `Self.`（1 处）。
- **初始化与可选值笔误（11 处）**：`init` 里属性没初始化完就调实例方法；`AnimatedMoneyText` 引用了不存在的属性；
  `a?.b.map { }` 的优先级（要写成 `(a?.b).map { }`）；View 里直接写了 Model 的属性名（少了 `model.`）；可选的 `String?` 没解包；
  `catch` 里的 `error` 变量遮蔽了同名属性。
- **排他性访问（1 处）**：同一语句里对 `components?.path` 既读又写。
- **表达式太复杂（2 处）**：`Text + Text` 长拼接、带 `.privacyRedacted()` 的 `Text` 传参——类型检查超时或诊断失败，拆成局部变量或简化。

**当前状态（2026-12-17）**

- `main` 上每次有代码改动（以及 PR / 手动触发），GitHub Actions 都会用 **Xcode 27 / iOS 27 SDK** 编译无签名 Release，并在动态探测的 iPhone 模拟器上实际执行 `FamilyBillsTests` 单元测试（阻塞门禁）；编译与单测均通过后自动嵌入 HealthKit entitlements 打包 `FamilyBills.ipa`，并在 `main` 上更新 Release 里的 `FamilyBills.ipa`（固定下载地址见 README「安装」）。CI 自动截图任务（`screenshots` → `ci-screens`）已于 `e9cb144`（2026-12-11）移除，不再随推送自动运行。
- 单元测试（`FamilyBillsTests/` 共 16 个文件 / 117 个 `@Test` 用例）已由早期「仅编译且不阻塞」升级为 CI 模拟器实际运行并作为阻塞门禁。App 已多次在真机 iPhone 上安装实测，并按真机反馈持续迭代（见上面执行记录）。
- 工具链：Xcode 27（Swift 6.4、iOS 27 SDK），部署目标 iOS 26.0（iOS 26、27 的设备都能装）。逐项对照见 `docs/05-IOS27-READINESS.md`。

**全部任务已完成**：M0、A1–A7、B1–B11、C1、C2 都通过协调者验收，三个静态检查脚本对全仓 170 个 Swift 源码文件均 0 问题；本地通知体系（`c5a2c0c`）、主屏快捷动作与三态图标（`e9cb144`）、Apple 健康体重双向同步与 HealthKit entitlements 校验（`fef8492` / `31e7863`）等原生能力也已落地。

**下一步**

1. 依托已接入阻塞门禁的 CI 单测与真机实测持续推进专项质量与体验迭代。
2. 可选：iPhone Duo 适配、改用 iOS 27 新接口（`05-IOS27-READINESS.md` §5）。

> 本机是 Windows、没有 Xcode：`tools/` 下的检查脚本只能查出部分错误，真实编译以 GitHub Actions 为准。
