# 小家账本 · FamilyBills（iOS 原生版）

把现有的 Web 版「小家账本」（Vue 3 + Vant）重构为 **100% 原生 SwiftUI** 的 iPhone 应用：Swift 6 + SwiftUI，
采用 iOS 26 的 **Liquid Glass** 视觉语言，零第三方依赖，不含任何网页套壳（没有 WKWebView）。
用 **Xcode 27（Swift 6.4、iOS 27 SDK）** 编译。

- **工程管理**：XcodeGen（`project.yml`），仓库里不提交 `.xcodeproj`
- **云端打包**：GitHub Actions 在 `xcode-27` 镜像（macOS 27 + Xcode 27）上编译 Release、在 iOS 模拟器运行单元测试门禁并导出**无签名 `.ipa`**
- **部署目标**：iOS 26.0（iOS 26、iOS 27 的设备都能装），仅 iPhone、仅竖屏

## 功能

三个 Tab：

| Tab | 内容 |
| --- | --- |
| 账单 | 按月账单（按日分组 / 金额排序）、筛选、搜索与历史、批量改分类 / 删除、导出 CSV / Excel、转账管理、月度对账单入口、离线缓存与离线写队列、新家庭引导 |
| 统计 | 月 / 年 / 自定义区间收支、分类趋势、归属明细、热力图、资金流向（桑基）、月度复盘、年度报告（可生成长图分享）、家庭净资产、账户流水 |
| 我的 | 家庭成员与邀请、分类 / 标签 / 预算 / 订阅与日历 / 周期账单 / 资金账户 / 储蓄目标 / 体重记录（支持 Apple 健康 HealthKit 双向同步）、提醒与通知（每日记账 / 称重提醒、周期账单 / 信用卡 / 待收回三通道到期提醒、预算 80% / 超支预警、聊天未读提醒）、待收回、回收站、导入账单、使用帮助、账号与安全（改密、Face ID 应用锁、通行密钥查看与删除、API 令牌、全量备份）、系统管理 |

另有：登录 / 注册 / 邀请加入、记账编辑器（截图识别、常用组合、连续记账、待报销 / 代垫标记）、账目详情与历史、
退款与待收回结算、家庭聊天（SSE 实时 + 轮询兜底 + 附件）、主屏长按快捷动作（记一笔 / 记体重 / 家庭聊天 / 本月统计）、
URL Scheme 深链（`familybills://join/<token>` 等）、全局金额隐私打码与切后台防快照遮罩、示例模式（不联网的只读演示数据）、深浅色与动态字体。

## 目录结构

```text
project.yml                     XcodeGen 工程描述（唯一事实来源，不要手改 .xcodeproj）
.github/workflows/build-ipa.yml 云端编译、运行单元测试门禁并导出无签名 IPA
FamilyBills/
  App/                          入口、AppModel（全局依赖容器）、路由、根级 Sheet 协调、本地通知、主屏快捷动作、隐私遮罩、根视图、Tab
  Core/
    Models/                     接口 DTO（与后端契约逐字对应）
    Networking/                 APIClient（Cookie 会话、统一请求头、错误映射、SSE、上传、下载）
    Services/                   按业务划分的服务层（对应 Web 端 lib/*Api.ts，含 Apple 健康 HealthKit 体重同步服务）
    Stores/                     SessionStore、离线缓存、离线写队列、最近输入、Toast、连通性
    Utilities/                  金额 / 日期 / 算式 / 标签 / 附件压缩等纯函数工具
  DesignSystem/                 主题令牌、玻璃修饰器、氛围背景、通用组件
  Features/                     各页面（Auth / Ledger / Editor / Statistics / Review / Report / NetWorth /
                                Accounts / Recurring / Budget / Categories / Tags / Goals / Weights / Notifications /
                                Receivables / Statements / Subscriptions / Chat / Security / Family / Admin / Import / Trash …）
  Resources/                    AppIcon（浅色 / 夜间 / 色调三态）、AccentColor
  Support/                      手写的 Info.plist（含主屏快捷动作与权限说明）与 FamilyBills.entitlements（HealthKit 能力）
FamilyBillsTests/               单元测试（Swift Testing，22 个文件 / 214 个 @Test / 35 个 @Suite）：网络、金额、日期、周期、导入、缓存/队列、聊天、通知、快捷动作、健康同步、状态机、图标映射、预算百分比、图表与性能等
docs/                           方案、契约、设计系统、迁移映射、开发约定、逐任务规格、进度表
tools/                          无 Xcode 环境下的静态自检脚本
```

方案与决策记录在 `docs/`：`00-DEVELOPMENT-PLAN.md`（进度）、`01-ARCHITECTURE.md`、`01a/01b/01c`（契约）、
`02-DESIGN-SYSTEM.md`、`03-MIGRATION-MAP.md`、`04-WORKER-RULES.md`、`05-IOS27-READINESS.md`（iOS 27 SDK 逐项对照）。

## 本地构建

需要 Apple 芯片的 Mac + macOS 26.6 以上 + Xcode 27（Swift 6.4、iOS 27 SDK）与 XcodeGen 2.47 以上
（Xcode 27 只能装在 Apple 芯片、macOS 26.6 以上的机器上）：

```bash
brew install xcodegen
xcodegen generate --spec project.yml
open FamilyBills.xcodeproj            # 选 FamilyBills → 我的 iPhone，直接 Run
```

命令行编译：

```bash
xcodebuild -project FamilyBills.xcodeproj -scheme FamilyBills -configuration Debug \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

### 连接自己的服务器

应用通过 `/api` 访问后端（Spring Boot，Sa-Token Cookie 会话）。默认服务器地址写在
`FamilyBills/App/AppSettings.swift` 的 `AppConfig.defaultServerURLString`；也可以在登录页底部
「服务器」里临时改成别的地址（仅保存在本机）。

非 HTTPS 的内网地址需要自行调整 `Info.plist` 的 `NSAppTransportSecurity`（当前只放开了本地网络）。

## 云端打包（无签名 IPA）

`.github/workflows/build-ipa.yml`：推送到 `main`、提 PR 或手动触发（workflow_dispatch）时，
在 GitHub 托管 Runner 的 `xcode-27` 镜像（macOS 27 + Xcode 27.x，默认 27.1，iOS 27 SDK）上执行：

1. `brew install xcodegen` → `xcodegen generate --spec project.yml`
2. `xcodebuild … -configuration Release -sdk iphoneos CODE_SIGNING_ALLOWED=NO build`
3. 动态探测当前 `xcode-27` Runner 上可用的 iPhone 模拟器，实际执行 `xcodebuild test … -only-testing:FamilyBillsTests`（阻塞门禁，失败会阻断后续打包与 Release 发布）
4. 把 `.app` 放进 `Payload/`，使用 `FamilyBills/Support/FamilyBills.entitlements` 做 ad-hoc 签名以嵌入并校验 HealthKit 能力，随后压成 `.ipa`
5. 上传为构建产物（保留 14 天，在 Actions 页面该次运行底部的 Artifacts 里，需要登录才能下载）
6. 发布到两个 GitHub Release（用的是工作流自带的 `GITHUB_TOKEN`，不需要另外配置密钥）——只在这次推送
   改了 App 代码时才发（2026-12-23 起：只改 CI / 工具 / 测试 / 文档的推送照样编译、跑单测、截图，但不发版）：
   - `latest`：附件名固定 `FamilyBills.ipa`，`main` 上带 App 改动的构建编译与单测通过后原地更新（固定下载地址指向它）；
   - `v<版本号>`（如 `v1.0.1`）：每个版本一个，内容固定，不会被之后的构建覆盖。
7. 版本号自动递增：改了 App 代码的构建打包成功（编译、单测、打包都通过）并发版之后，CI 把 `project.yml` 里的
   `MARKETING_VERSION` 补丁号加 1（`1.0.1` → `1.0.2`）、`CURRENT_PROJECT_VERSION` 加 1，并提交推回 `main`。
   递增做在最新的 `main` 上，构建期间别人推了提交也能推上去；`main` 上的版本已经被改过（比如手工补过递增）就不动。
   这个提交带 `[skip ci]`，不会再触发构建；发版后本地要先 `git pull` 才能继续推送。
   只改 CI / 工具 / 测试 / 文档的推送不递增，版本号留给下一次改了 App 的构建。
   要发大版本，把 `project.yml` 里的版本手动改成 `1.1.0` / `2.0.0` 再推送，之后的构建从那里继续递增。
   「只改了工具」按改动文件的路径判断：`tools/`、`.github/`、`docs/`、`Design/`、两个测试目标目录、
   截图假数据 `UITestFixtures+Generated.swift`、Markdown 文件、`.gitignore`；不在清单上的一律算 App 改动。
   要给一个没改 App 的提交补发版本，在 Actions 页面手动 Run workflow（手动触发一律按「有 App 改动」处理）。

编译或单元测试失败时，工作流除了输出错误摘要并上传失败日志 Artifact，还会把错误清单和完整日志提交到仓库的 `ci-log` 分支
（`ci-errors.txt` / `ci-build.log` / `ci-tests.log`）——下载运行日志需要登录 GitHub，读这个分支不需要。

如果某次运行显示 cancelled、步骤列表是空的、持续约 15 分钟：这不是编译错误，是 `xcode-27` 托管 Runner 当时抢不到机器
（job 注释是 `The job was not acquired by Runner of type hosted…`）。「Retry when no runner」工作流会在这次运行
结束后自动重跑没抢到机器的那个任务（最多试到第 48 次，约 12 小时，不重新编译已经成功的任务、不多发版本）；
等不及可以在 Actions 页面点 **Re-run failed jobs**。

### 安装

在仓库的 **Releases** 页面下载 `FamilyBills.ipa`，或者直接用固定地址（总是 `main` 最新一次编译通过的版本，不用登录）：

```text
https://github.com/BeanJelly/FamilyBills/releases/latest/download/FamilyBills.ipa
```

它是**无签名** IPA，不能直接安装，需要二选一：

- **自签**：用 Sideloadly / AltStore 等工具用自己的 Apple ID 重签后安装（如需启用 Apple 健康体重同步，须使用支持 HealthKit 的付费开发者证书；免费 Apple ID 不支持健康能力）；
- **TrollStore** 等支持安装未签名 / 自签 IPA 的环境（安装包已通过 ad-hoc 嵌入 HealthKit 能力声明，可直接使用）。

版本号在 `project.yml` 的 `MARKETING_VERSION`（版本，如 `1.0.1`）和 `CURRENT_PROJECT_VERSION`（构建号）里，
改了 App 代码的构建发版之后 CI 会自动加 1（见上面「云端打包」第 7 条）；「我的」页底部显示的版本读的就是它（`AppConfig.appVersion`）。

### 改成正式签名

工作流末尾的注释「附录：正式签名扩展位」给出了步骤：导入证书与描述文件 → `xcodebuild archive` →
`xcodebuild -exportArchive` 配合 `ExportOptions.plist`。同时把 `project.yml` 里的
`CODE_SIGN_STYLE`、`DEVELOPMENT_TEAM` 等改成你的开发者账号信息。

## UI 界面测试与假数据模式

CI 自动截图任务（`screenshots` → `ci-screens` 分支）在提交 `e9cb144`（2026-12-11）被移除，2026-12-21 起恢复：
`main` 上每次构建成功，在模拟器里把主要页面、二级页和弹层逐个截图（89 张上下，含深色、小屏机型和超大字号），孤儿提交到 `ci-screens` 分支，
每次整体覆盖。这个任务和发布任务并行、互不依赖，失败不影响安装包和 Release；一张都没截到时任务才标红，日志同样发到那个分支。

- 取图不用登录：`https://raw.githubusercontent.com/BeanJelly/FamilyBills/ci-screens/SOURCE.txt` 记着这批图对应的提交，
  `shots/<场景名>.png` 是截图，`logs/ui-test.log` 是测试日志，`logs/uitest.log` 是 App 的诊断日志（缺了哪条假数据）。
- 开发机上一次取全：`python -I -X utf8 tools/ci_fetch_screens.py`（下载到 `.ci-screens/<提交号>`，不占匿名 API 额度）；
  `python -I tools/contact_sheet.py 输出.png 每行列数 图…` 把几张图拼成一张通览。
- 没抢到 `xcode-27` runner 时这个任务会被取消（任务里没有任何步骤），分支上留的是上一批图，以 `SOURCE.txt` 为准。
- 截图测试按类别分成 5 个测试方法，失败的方法由 `xcodebuild test -retry-tests-on-failure` 自动再跑一次
  （模拟器偶发卡住时某个场景的 `launch()` 会等 180 秒后失败，所在的方法就地中止；分组之后只丢这一组）。
  `SOURCE.txt` 的 `tests:` 一行记录最终结果，`success` 才是全部成功；`ci_fetch_screens.py` 遇到失败会提示。
  这个任务不因为测试方法失败而标红（截图不影响发布），运行页上是一条警告。

本地的 UI 测试与假数据配套，也可在有 Xcode 环境时手工运行：

- App 带 `-uitest` 启动参数启动时（仅 DEBUG）不连服务器，全部接口由 `FamilyBills/App/UITestSupport.swift` 用假数据回答；
  假数据由 `python -I tools/gen_uitest_fixtures.py` 按 `Core/Models` 的字段类型生成，生成文件不要手改。
- 生成器每次运行都会自检：`validate_all` 对照 Swift 模型查字段和枚举值，`story_problems` 查账目之间、账目和其它页面的对应关系（退款 / 报销的来源、周期规则的扣款、信用卡账单的实算等）；不通过就以退出码 1 结束，CI 的截图任务会直接报错。
  假数据和「此刻」有关（今天的账目截止到上一个整点、餐饮的备注按时刻选），要复现某一 CI 批次截图对应的数据，得把生成器的 `now_shanghai()` 钉在 CI「Regenerate UI-test fixtures」那一步的时间（做法见 `docs/04-WORKER-RULES.md` 规则 40）。
- `FamilyBillsUITests/` 定义了主要页面与弹层的 XCUITest 场景，可在本地通过 `-only-testing:FamilyBillsUITests` 单独执行。

## 单元测试

`FamilyBillsTests/` 是单元测试目标（Swift Testing），目前包含 **22 个单测文件 / 214 个 `@Test` 用例**（35 个 `@Suite`），覆盖网络契约、核心纯逻辑、存储与系统集成规则：

- **网络与数据模型**：`APIClientTests`（7）、`CoreBusinessModelsTests`（7）、`AppConfigTests`（2）
- **金额、日期与账单规则**：`MoneyTests`（11）、`LedgerDateTests`（15）、`RecurringMathTests`（9）、`CSVImportParserTests`（6）
- **离线存储与同步队列**：`OfflineCacheTests`（7）、`OfflineQueueTests`（18）、`QuickEntryStoreTests`（6）
- **状态机与系统集成**：`CoreStateMachineTests`（14）、`SessionStoreIntegrationTests`（3，Mock 网络集成）
- **家庭聊天**：`ChatWindowTests`（13）、`ChatSSEParserTests`（6）
- **原生系统能力**：`NotificationTests`（10，本地通知路由/隐私打码/排期阈值）、`WeightHealthSyncTests`（12，HealthKit 体重导入规划与错误分类）、`QuickActionTests`（3，主屏快捷动作与桥接器）
- **图表与性能回归**：`ChartStyleTests`（4）、`PerfCoreUtilsTests`（14）、`PerfLedgerTests`（7）

在 Xcode 里选 `FamilyBills` scheme、Product → Test，或命令行仅运行单元测试：

```bash
xcodebuild test -project FamilyBills.xcodeproj -scheme FamilyBills \
  -only-testing:FamilyBillsTests \
  -destination 'platform=iOS Simulator,name=<你的模拟器名>'
```

`.github/workflows/build-ipa.yml` 已在每次推送 `main`、提 PR 或手动触发时，自动探测 `xcode-27` Runner 上可用的 iPhone 模拟器并**实际运行全部 `FamilyBillsTests` 单元测试**，作为阻塞门禁（任一失败将阻断 `.ipa` 打包与 Release 发布）。

## 静态自检

本仓库在没有 Xcode 的环境里开发，`tools/` 下有三个 Python 脚本做最低限度的机器检查（改代码后请都跑一遍）：

```bash
python -I tools/check_swift.py --strict   # 括号配对、禁用写法（含 Chart 内容里的条件语句）、View 的 @MainActor、契约符号
python -I tools/check_usage.py            # 构造调用 / app. 链 / 静态成员 / 枚举 case 与真实声明是否一致
python -I tools/check_types.py            # 轻量类型推断：成员、方法标签、实参类型、init 初始化顺序、访问级别、switch 穷举
python -I tools/selftest_checkers.py      # 上面脚本自身的回归用例
python -I tools/ct_selftest.py
```

它们只是辅助：能在本地发现的错误大多能查出来，但**不能替代真实编译**。

## 与 Web 版的差异

- 不做 Web Push / 远程离线推送、PWA / Service Worker（远程推送需要 APNs 与后端配合）；本地提醒已通过 iOS `UserNotifications` 实现（每日记账 / 称重提醒、到期账单、预算预警与前台聊天未读横幅）；
- 不做原生通行密钥的注册与登录（需要 Associated Domains 与正式签名），保留通行密钥列表与删除；
- 不做键盘快捷键；不做 iPad / 横屏布局；
- 聊天与对账单的「对方手机会收到提醒」依赖服务端推送，原生端在前台时通过 SSE / 轮询即时获知。

## 说明

- 代码已在 GitHub Actions 上用 Xcode 27 / iOS 27 SDK **真实编译通过**并已多次导出 `.ipa` 在**真机 iPhone 上安装实测**（详见 `docs/00-DEVELOPMENT-PLAN.md` 执行记录）。
- `docs/` 与 `tools/` 不参与 App 构建。
