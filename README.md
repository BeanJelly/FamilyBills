# 小家账本 · FamilyBills（iOS 原生版）

把现有的 Web 版「小家账本」（Vue 3 + Vant）重构为 **100% 原生 SwiftUI** 的 iPhone 应用：Swift 6 + SwiftUI，
采用 iOS 26 的 **Liquid Glass** 视觉语言，零第三方依赖，不含任何网页套壳（没有 WKWebView）。
用 **Xcode 27（Swift 6.4、iOS 27 SDK）** 编译。

- **工程管理**：XcodeGen（`project.yml`），仓库里不提交 `.xcodeproj`
- **云端打包**：GitHub Actions 在 `xcode-27` 镜像（macOS 27 + Xcode 27）上编译 Release 并导出**无签名 `.ipa`**
- **部署目标**：iOS 26.0（iOS 26、iOS 27 的设备都能装），仅 iPhone、仅竖屏

## 功能

三个 Tab：

| Tab | 内容 |
| --- | --- |
| 账单 | 按月账单（按日分组 / 金额排序）、筛选、搜索与历史、批量改分类 / 删除、导出 CSV / Excel、转账管理、月度对账单入口、离线缓存与离线写队列、新家庭引导 |
| 统计 | 月 / 年 / 自定义区间收支、分类趋势、归属明细、热力图、资金流向（桑基）、月度复盘、年度报告（可生成长图分享）、家庭净资产、账户流水 |
| 我的 | 家庭成员与邀请、分类 / 标签 / 预算 / 订阅与日历 / 周期账单 / 资金账户 / 储蓄目标 / 体重记录、待收回、回收站、导入账单、使用帮助、账号与安全（改密、Face ID 应用锁、API 令牌、全量备份）、系统管理 |

另有：登录 / 注册 / 邀请加入、记账编辑器（截图识别、常用组合、连续记账、待报销 / 代垫标记）、账目详情与历史、
退款与待收回结算、家庭聊天（SSE 实时 + 轮询兜底 + 附件）、示例模式（不联网的只读演示数据）、深浅色与动态字体。

## 目录结构

```text
project.yml                     XcodeGen 工程描述（唯一事实来源，不要手改 .xcodeproj）
.github/workflows/build-ipa.yml 云端编译并导出无签名 IPA
FamilyBills/
  App/                          入口、AppModel（全局依赖容器）、路由、根级 Sheet 协调、根视图、Tab
  Core/
    Models/                     接口 DTO（与后端契约逐字对应）
    Networking/                 APIClient（Cookie 会话、统一请求头、错误映射、SSE、上传、下载）
    Services/                   按业务划分的服务层（对应 Web 端 lib/*Api.ts）
    Stores/                     SessionStore、离线缓存、离线写队列、最近输入、Toast、连通性
    Utilities/                  金额 / 日期 / 算式 / 标签 / 附件压缩等纯函数工具
  DesignSystem/                 主题令牌、玻璃修饰器、氛围背景、通用组件
  Features/                     各页面（Auth / Ledger / Editor / Statistics / Review / Report / NetWorth /
                                Accounts / Recurring / Budget / Categories / Tags / Goals / Weights /
                                Receivables / Statements / Subscriptions / Chat / Security / Family / Admin / Import / Trash …）
  Resources/                    AppIcon、AccentColor
  Support/Info.plist            手写的 Info.plist（经 INFOPLIST_FILE 引用）
FamilyBillsTests/               单元测试（Swift Testing）：金额、日期解析、离线写队列、聊天窗口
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
3. 把 `.app` 放进 `Payload/` 压成 `.ipa`
4. 上传为构建产物（保留 14 天，在 Actions 页面该次运行底部的 Artifacts 里，需要登录才能下载）
5. 发布到 GitHub Release：tag 为 `latest`，附件名固定 `FamilyBills.ipa`，每次 `main` 编译成功后自动更新
   （用的是工作流自带的 `GITHUB_TOKEN`，不需要另外配置密钥）

编译失败时，工作流除了输出错误摘要，还会把去重后的错误清单和完整日志提交到仓库的 `ci-log` 分支
（`ci-errors.txt` / `ci-build.log`）——下载运行日志需要登录 GitHub，读这个分支不需要。

如果某次运行显示 cancelled、步骤列表是空的、持续约 15 分钟：这不是编译错误，是 `xcode-27` 托管 Runner 当时抢不到机器
（job 注释是 `The job was not acquired by Runner of type hosted…`）。在 Actions 页面点 **Re-run all jobs** 即可。

### 安装

在仓库的 **Releases** 页面下载 `FamilyBills.ipa`，或者直接用固定地址（总是 `main` 最新一次编译通过的版本，不用登录）：

```text
https://github.com/BeanJelly/FamilyBills/releases/latest/download/FamilyBills.ipa
```

它是**无签名** IPA，不能直接安装，需要二选一：

- **自签**：用 Sideloadly / AltStore 等工具用自己的 Apple ID 重签后安装；
- **TrollStore** 等支持安装未签名 / 自签 IPA 的环境。

### 改成正式签名

工作流末尾的注释「附录：正式签名扩展位」给出了步骤：导入证书与描述文件 → `xcodebuild archive` →
`xcodebuild -exportArchive` 配合 `ExportOptions.plist`。同时把 `project.yml` 里的
`CODE_SIGN_STYLE`、`DEVELOPMENT_TEAM` 等改成你的开发者账号信息。

## 自动截图

每次推送到 `main`（有代码改动时），工作流会在 iOS 模拟器里把三个 Tab、主要二级页和弹层各截一张图
（浅色 + 深色），推到仓库的 `ci-screens` 分支：`shots/*.png`、`logs/ui-test.log`、`SOURCE.txt`（记录是哪个提交的截图）。

- App 带 `-uitest` 启动参数启动时（仅 DEBUG）不连服务器，全部接口由 `FamilyBills/App/UITestSupport.swift` 用假数据回答；
  假数据由 `python -I tools/gen_uitest_fixtures.py` 按 `Core/Models` 的字段类型生成，生成文件不要手改。
- 看图不用登录：`https://raw.githubusercontent.com/BeanJelly/FamilyBills/ci-screens/shots/<场景名>.png`。
- 取到本地：`python -I -X utf8 tools/ci_fetch_screens.py [输出目录]`（默认 `.ci-screens/<提交号前 7 位>/`）。

## 单元测试

`FamilyBillsTests/` 是单元测试目标（Swift Testing），覆盖最容易出错、又没法靠点界面发现的纯逻辑：

- `MoneyTests`：金额四舍五入、千分位、负零、合法性校验、解析与设备地区无关；
- `LedgerDateTests`：接口时间戳的各种写法（时区偏移 / `Z` / 任意位数小数秒）、非法日期、闰年与跨年换算；
- `OfflineQueueTests`：离线队列重放时哪些错误保留队列、哪些进失败卡、落盘与换账号保护；
- `ChatWindowTests`：聊天消息窗口的去重、排序、裁剪和已读游标。

在 Xcode 里选 `FamilyBills` scheme、Product → Test，或命令行：

```bash
xcodebuild test -project FamilyBills.xcodeproj -scheme FamilyBills \
  -destination 'platform=iOS Simulator,name=<你的模拟器名>'
```

这些测试**能在 Xcode 27 下编译**（CI 已确认），但**还没有运行过**（开发机没有 Xcode）。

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

- 不做 Web Push 推送、PWA / Service Worker（需要 APNs 与后端配合）；
- 不做原生通行密钥的注册与登录（需要 Associated Domains 与正式签名），保留通行密钥列表与删除；
- 不做键盘快捷键；不做 iPad / 横屏布局；
- 聊天与对账单的「对方手机会收到提醒」依赖服务端推送，原生端在前台时通过 SSE / 轮询即时获知。

## 说明

- 代码已在 GitHub Actions 上用 Xcode 27 / iOS 27 SDK **真实编译通过**（2026-12-11）；**还没有在真机上运行过**。
- `docs/` 与 `tools/` 不参与 App 构建。
