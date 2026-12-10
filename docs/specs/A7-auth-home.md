# 任务 A7 · 登录 / 注册 / 邀请加入 / 应用锁 + 「我的」+ 使用帮助 + 示例模式

项目根目录：`D:\workspace\idea\familyBills`（iOS 应用 FamilyBills；源码根 `FamilyBills/`）
Web 源（只读参考，文案与流程照搬）：
`D:\workspace\idea\jizhang\frontend\src\views\{LoginView,RegisterView,JoinView,SettingsView,HelpView}.vue`、
`components\{DemoLedger,DemoStats}.vue`、`lib\demoData.ts`、`stores\ui.ts`（示例模式）

## 必读（按顺序）

1. `docs/04-WORKER-RULES.md`（全文）
2. `docs/01c-CONTRACT-APP.md`（全文；`AppModel` / `Router` / `AppSettings` 是你要用的）
3. `docs/02-DESIGN-SYSTEM.md`（全文）
4. `docs/01b-CONTRACT-CORE.md` §3.1（`AuthService`）、§3.10（`FeaturesStore`）、§4（`SessionStore`）
5. 上面列出的 Web 源（逐个完整读）
6. **真实源码**：`FamilyBills/App/*`（A6）、`FamilyBills/DesignSystem/**`（A4）、`FamilyBills/Core/**`——写之前 `Grep` 确认签名。

## 目标

未登录时的全部界面、应用锁遮罩、登录后的「我的」首页、使用帮助、示例模式（只读演示数据）。

## 你负责的文件

| 文件 | 内容 |
| --- | --- |
| `FamilyBills/Features/Auth/AuthFlowView.swift` | `AuthFlowView`（容器：登录 / 注册 / 邀请加入 之间切换） |
| `FamilyBills/Features/Auth/LoginView.swift` | `LoginView`、`AuthHeader`（品牌 + 标语的公共头部）、`ServerAddressSheet` |
| `FamilyBills/Features/Auth/RegisterView.swift` | `RegisterView` |
| `FamilyBills/Features/Auth/JoinView.swift` | `JoinView(token: String, embedded: Bool)` |
| `FamilyBills/Features/Auth/AppLockView.swift` | `AppLockView` |
| `FamilyBills/Features/Settings/SettingsHomeView.swift` | `SettingsHomeView`（+ 页面私有的 `SettingsHomeModel`） |
| `FamilyBills/Features/Help/HelpView.swift` | `HelpView` |
| `FamilyBills/Features/Demo/DemoData.swift` | `DemoData`（移植 `demoData.ts`：示例账目、汇总、月度、分类、预算） |
| `FamilyBills/Features/Demo/DemoViews.swift` | `DemoLedgerView`、`DemoStatsView`、`DemoExitPill` |

> `JoinView` 的第二个参数在契约里名为 `embedded`：`JoinView(token: String, embedded: Bool)`；
> `AppSheetView`（A6）调用的是 `JoinView(token: token, embedded: false)`。`embedded == false` 时右上角有「关闭」→ `app.sheets.dismiss()`；
> `embedded == true` 时无关闭按钮（嵌在 `AuthFlowView` 里，左上角「返回登录」）。

> **续做说明（2026-12-10 恢复）**：
> * A6（`FamilyBills/App/*`：`AppModel` / `Router` / `SheetCoordinator` / `AppSettings` / `AppSheetView`）**已全部落地**——
>   一律先读真实源码确认签名再调用，不要按文档猜。
> * 上次中断前已写出 `FamilyBills/Features/Demo/DemoData.swift`（130 行，自检通过）。先通读它：符合本规格与 `lib\demoData.ts`
>   就保留，不符合就修正，不要推倒重写；然后完成其余文件。
> * 与你同时进行的还有 B1（只动 `Features/Ledger/` 里的账单页与转账管理）、B2（只动 `Features/Editor/`），互不相干，不要碰它们的文件。
> * 完成前在仓库根目录运行 `python -I tools/check_usage.py --only Features/Auth`（以及 `Features/Settings`、`Features/Help`、
>   `Features/Demo`），问题数必须为 0。

## 功能要求

### AuthFlowView（容器）

* `@State` 记录当前页：登录（默认）/ 注册 / 邀请加入（`app.router.pendingJoinToken` 非空时默认进入）。
* `Scroll`/`NavigationStack` 包裹；页面间切换用 `NavigationLink` / `router` 风格的内部状态 + `withAnimation`，
  或直接用一个 `NavigationStack` + 本文件私有的 `enum AuthRoute: Hashable { case register, join(String) }`。
* 进入帮助：`app.router.open(.help)` 在未登录时不可用（MainTabView 未显示），所以帮助以 **Sheet** 形式呈现：`AuthFlowView` 内
  `.sheet(isPresented:) { NavigationStack { HelpView().toolbar { 关闭 } } }`。
* 读取 `features`：`task` 里 `try? await app.features.get()`，决定是否显示「注册创建新的家庭账本」入口与注册页是否要邀请码。

### LoginView（`LoginView.vue`）

* 版式：上部 `AuthHeader`（品牌方块「小家账本」、大标题「两个人的账，\n记得清清楚楚。」、副文案
  「随手记一笔，月底对清账——\n谁付的、花在哪，两个人都看得见。」、简笔示意卡「这个月的账」两行 + 「合计 ¥56.00」——用 SwiftUI 重绘，
  纯装饰），下部玻璃感表单卡（`.cardSurface()`）。
* 字段：账号（`textContentType(.username)`、`textInputAutocapitalization(.never)`、≤ 32）、密码（`SecureField` + 显隐眼睛按钮、≤ 64）。
* 提交：「进入小家账本」按钮（`app.settings.biometricLockEnabled` 与本页无关）；校验非空；
  `app.services.auth.login(LoginRequest(username:, password:, device: AppConfig.loginDevice))` 成功 →
  `app.session.setSession(session)` → `await app.didSignIn()`；失败 → 行内 `formError`。
* 底部帮助文案：「第一次使用？请通过家人发来的邀请链接加入，或 **注册创建新的家庭账本**，或 **先看看使用帮助**。」
  （注册入口仅在 `features.system.registrationOpen` 时显示）。
* 「粘贴邀请链接」入口：读取 `UIPasteboard.general.string`，用正则 `/join/([A-Za-z0-9_-]{43})` 提取 token → 进入邀请加入页；没有则提示「剪贴板里没有邀请链接」。
* 「服务器」入口（表单下方的小字按钮）：`ServerAddressSheet`——一个 `TextField` +「保存」；保存调 `app.updateServerURL(text)`；
  非法的 URL 用行内错误提示「服务器地址格式不正确」。

### RegisterView（`RegisterView.vue`）

* `features == nil` 且加载失败 → 错误态（可重试）；`registrationOpen == false` → `AsyncStateView(kind: .error, title: "当前未开放注册",
  message: "小家账本采用邀请制：请联系家庭成员获取邀请链接，即可加入他们的账本。", actionTitle: "回到登录", …)`。
* 字段：昵称（≤ 24）、登录账号（3–32 位字母数字下划线，`textInputAutocapitalization(.never)`）、密码（8–64）、确认密码、
  家庭名（选填，≤ 40，占位「默认为「昵称的家」」）、邀请码（`features.system.inviteCodeRequired` 时必填，自动转大写）。
* 校验「两次输入的密码不一致」；成功流程同登录（`setSession` → `didSignIn`）。
* 底部「已经有账号？直接登录」。

### JoinView（`JoinView.vue`）

* 进入时 `GET invitations/{token}` 取预览；`410` → 不可重试；其它失败可「重新加载」。
* 标题「一起记下我们的小日子」+「{inviterNickname} 邀请你加入「{familyName}」」。
* **已登录**（`app.session.current != nil`）：提示「你已登录「{nickname}」（{familyName}）。」，主按钮「以 {nickname} 加入这个家」
  → `joinExisting(token:, device:)`；可展开「改为创建新账号加入」显示注册表单。
* **未登录**：昵称 / 登录账号 / 密码 / 确认密码 → `join(token:input:)`。
* 成功：`app.session.setSession`、`app.router.pendingJoinToken = nil` → `await app.didSignIn()`；`embedded == false`（独立 Sheet）时 `app.sheets.dismiss()`。
* 失败文案含「已有数据」时追加提示「可先去「账单 → 更多 → 导出账单」备份数据，再回来处理。」

### AppLockView

* 不透明整屏（`Theme.pageBackground`）：品牌方块 + 「小家账本已锁定」+ 说明「开启应用锁后，每次回到 App 都需要验证。」
  + 按钮「用面容 ID / 密码解锁」→ `Task { await app.unlock() }`；`.task` 出现时自动尝试解锁一次。
  `ignoresSafeArea()`；不提供任何绕过入口。

### SettingsHomeView（`SettingsView.vue`）

* `.navigationTitle("我的家庭")`，大标题；`List` + `.listStyle(.insetGrouped)`，`Section` 头为分组标题。
* 用户卡（可展开）：头像（首字）+ 昵称 + 「{familyName} · {username}」；展开后「登录账号」（只读）、「昵称」（≤ 24）、「保存昵称」
  → `auth.updateProfile(nickname:)` 成功 → `app.session.setSession` + toast「昵称已更新」。
* 分组与条目（每条 `NavigationLink(value: Route.xxx)` 或 `Button`）：

  | 分组 | 条目 → 右侧值 |
  | --- | --- |
  | 家庭 | 家庭成员与邀请 → `{n} 位成员` |
  | 记账设置 | 分类管理 → `{n} 个` · 标签管理 → `备注 #词 归集` · 预算管理 → `¥x/月` 或 `未设置` · 订阅与日历 → `固定支出 · 财务日历` · 周期账单 → `{n} 笔`（进行中）· 资金账户 → `{n} 个` · 储蓄目标 → `共同存钱计划` |
  | 通用 | 待收回（报销）· **隐私模式**（`Toggle`，绑定 `app.settings.privacyOn`）· 外观（分段：跟随系统 / 浅色 / 深色）· 回收站 · 导入账单 → `微信 / 支付宝 CSV` · 使用帮助 · 体重记录 → `每日称重` · 系统管理（仅 `user.admin`） |
  | 账号与安全 | 修改密码与 API 令牌（`Route.security`） |
  | — | 退出登录（红色，确认「退出当前账号？只退出当前设备，其他设备仍可使用。」→ `await app.signOut()`） |

* 摘要值：分类数、预算取自 `app.session`；周期账单 / 账户在 `task` 里各自请求一次（失败显示「加载中」不报错）。
* 页脚：「小家账本 · v\(AppConfig.appVersion)」。
* 数据刷新：`.task(id: app.revision)` 重取摘要值。

### HelpView（`HelpView.vue`）

原样保留各节文字，做以下原生适配：删掉「装到主屏幕，开启提醒」一节；「三步上手」里去掉键盘快捷键说明，改为悬浮「＋」；
「截图识别」一节改为原生三入口（相册 / 拍照 / 粘贴）；增加一节「Face ID 解锁」（账号与安全里开启）。放在 `ScrollView` + `PanelCard` 中。

### 示例模式（`DemoLedger.vue` / `DemoStats.vue` / `demoData.ts`）

* `DemoData`：静态示例数据，日期相对「今天」回看（`LedgerDate.today()` / `shiftDays`）；数值照搬。
* `DemoLedgerView`：汇总（本月支出 / 收入 / 结余 / 预算提示）+ 按天分组的只读列表（两位成员各自付款、一笔退款）。
* `DemoStatsView`：近 12 个月收支双柱（SwiftUI 自绘条形）+ TOP 分类 + 谁付的钱。
* 两页顶部都有 `DemoExitPill`（「示例模式 · 点击退出」→ `app.exitDemo()`），底部说明「示例数据只在这里存在——退出示例，这些都会消失，你的真实账本不受影响。」
* 不发任何网络请求。

## 自检

1. `python -I tools/check_swift.py --only Features/Auth`、`--only Features/Settings`、`--only Features/Help`、`--only Features/Demo`：
   `ERROR 0`、`WARN 0`。
2. `check_swift.py` 的 `[MISS]`：`AuthFlowView`、`SettingsHomeView`、`HelpView`、`DemoLedgerView`、`DemoStatsView`、`AppLockView`、`LoginView` 为 0。
3. 所有中文文案与 Vue 源逐字对照。

## 汇报

按 `docs/04-WORKER-RULES.md` §5。
