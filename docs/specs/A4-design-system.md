# 任务 A4 · 设计系统（Liquid Glass 令牌、玻璃修饰器、通用组件）

项目根目录：`D:\workspace\idea\familyBills`（iOS 应用 FamilyBills；源码根 `FamilyBills/`）
Web 源（只读参考）：`D:\workspace\idea\jizhang\frontend\src\style.css`（令牌）、
`components/{AppIcon,AnimatedMoney,SummaryCards,BudgetBar,AsyncState,PageSkeleton}.vue`、`lib/{beneficiary,hashtags}.ts`

## 必读（按顺序）

1. `docs/04-WORKER-RULES.md`（全文）
2. `docs/02-DESIGN-SYSTEM.md`（全文——分层模型、令牌、API 速查、**§6 就是你的规格**）
3. `docs/01b-CONTRACT-CORE.md` §1.2（`LedgerDate`）、§2.2（`APIClient.data`）
4. `docs/01a-CONTRACT-MODELS.swift` 的 `Totals`、`Member`、`AccountOption`（§2、§3、§5）
5. 上面列出的 Web 组件（文案与数值口径照搬）

## 目标

实现 `FamilyBills/DesignSystem/` 下的全部文件——全 App 通用的颜色令牌、玻璃修饰器、环境背景与 20 余个组件。
**所有功能页面都只会用你这里的组件来拼界面**，所以组件要稳、要好看、要完整适配深浅色与动态字体。

## 你负责的文件（路径相对 `FamilyBills/DesignSystem/`）

`Theme.swift`、`Glass.swift`、`PrivacyRedacted.swift`、`AmbientBackground.swift`、
`Components/CategoryIconView.swift`、`Components/MoneyText.swift`、`Components/SummaryCards.swift`、
`Components/Avatars.swift`、`Components/TaggedNoteText.swift`、`Components/PanelCard.swift`、
`Components/AsyncStateView.swift`、`Components/MonthPicker.swift`、`Components/Pickers.swift`、
`Components/AuthenticatedImage.swift`、`Components/ToastOverlay.swift`。

（`Glass.swift` 里放 4 个 View 扩展修饰器中的 `glassCapsule / glassCircle / cardSurface / floatingControlsInset`；
`privacyRedacted` 放 `PrivacyRedacted.swift`。）

## 实现要点

### Theme

* 每个令牌 = 深浅两色（`02 §2` 表格）→ `Color(uiColor: UIColor { traits in … })`；写一个私有辅助函数与 `UIColor(hex:)`。
* `creditTagBackground` = 令牌色 + 透明度（浅色 0.16 / 深色 0.18）。
* `Color(hex:)`：支持 `#RRGGBB` / `#RRGGBBAA`（也容忍没有 `#`）；解析失败回退 `Theme.primary` 不可行（递归）→ 回退 `.systemTeal`。
* `Theme.categoryColor(nil)` / 非法串 → `Theme.primary`。
* `BeneficiaryTone.color`：`.home → Theme.primary`、`.child → Theme.beneficiaryChild`、`.owner → Theme.memberOwner`、`.partner → Theme.memberPartner`。

### 玻璃修饰器（`02 §1` 规则）

* `glassCapsule(tint:)`：`padding(.horizontal, 14).padding(.vertical, 8)` + `.glassEffect(tint.map { Glass.regular.tint($0) } ?? .regular, in: .capsule)`。
* `glassCircle(tint:interactive:)`：`frame(minWidth: 56, minHeight: 56)` + `.glassEffect(interactive ? .regular.interactive() : .regular, in: .circle)`（`tint` 同上）。
* `cardSurface(radius:)`：圆角矩形 `Theme.panel` 填充 + 1pt `Theme.borderLight` 描边 + 轻阴影（`Color.black.opacity(0.04)`，radius 8，y 2）。
* `floatingControlsInset()`：`.contentMargins(.bottom, 170, for: .scrollContent)`。
* `privacyRedacted()`：`ViewModifier`，`@Environment(AppModel.self)` 读 `app.settings.privacyOn` →
  `.redacted(reason: privacyOn ? .privacy : [])` + `.accessibilityHidden(privacyOn)`。
  （`AppModel` 由任务 A6 实现；你只写 `@Environment(AppModel.self) private var app`。）

### AmbientBackground

`ZStack`：`Theme.pageBackground` 打底 + 3 个大圆形 `RadialGradient`（翡翠 `Theme.primary` 左上、青蓝 `Theme.income` 右下、
金 `Theme.memberOwner` 中下），各自 `.blur(radius: 40)`；透明度浅色约 0.12、深色约 0.17；`ignoresSafeArea()`；
出现时 `withAnimation(.easeInOut(duration: 90).repeatForever(autoreverses: true))` 做小幅位移漂移，
`accessibilityReduceMotion` 时静止。`.allowsHitTesting(false)`。

### 组件

* **CategoryIconView**：`Theme.categoryColor(color)` 圆角方底（圆角 = size × 0.32），白色 `Image(systemName:)`；
  `color == nil` → `Theme.subtleBackground` 底 + `Theme.textSecondary` 图标。映射表见 `02 §6.3`。
* **MoneyText**：`sign` 前缀（`−` / `+`）+（`showsCurrency` 时 `¥`）+ `Money.format(value)`；`.monospacedDigit()`；
  `colorized` 时收入 `Theme.income`、其余 `Theme.textHeading`；自动 `.privacyRedacted()`。
  **AnimatedMoneyText**：`nil` → `"—"`；有值时 `Text(Money.format(value))` + `.contentTransition(.numericText())`，
  值变化用 `withAnimation(.easeOut(duration: 0.45))`；`.monospacedDigit()`；`.privacyRedacted()`。
* **SummaryCards**（`SummaryCards.vue`）：品牌渐变实底卡（`LinearGradient(Theme.primaryDark → Theme.primary)`，圆角 `Theme.cardRadius`）：
  左侧 `expenseLabel` + `¥` + 大号 `AnimatedMoneyText`（字号 `@ScaledMetric(relativeTo: .largeTitle) var heroSize = 34`，
  `minimumScaleFactor(0.6)`、`lineLimit(1)`）；收入、结余两项（结余为负 → `−¥` 且 `Theme.danger`）；
  宽度不够时自动上下排列（`ViewThatFits(in: .horizontal)` 或 `@Environment(\.dynamicTypeSize)`）。
  文字颜色 `Theme.onPrimary`。`pending` 时数字为 `.redacted(reason: .placeholder)` 的占位。
* **BudgetBar**（`BudgetBar.vue`）：`available = budget + carry`，`pct = available > 0 ? max(spent / available × 100, 0) : 0`；
  状态 ok / warn（≥80）/ over（≥100）决定进度条与状态文字颜色；一行：标签「净支出预算」（`carry != 0` 时加「 · 含结转」）
  + `ProgressBar` + 「剩余 ¥x / 超支 ¥x」；点击展开详情（已用 / 可用 /（预算 + 结转）+「调整预算」按钮调 `onAdjust`）；
  可选 `note` 一行小字。仅当 `budget > 0` 渲染。
* **AvatarView**：圆形 `tone.color` 底 + `Theme.onPrimary` 首字（`String(name.prefix(1))`，空名回退 `"?"`）。
* **TaggedNoteText**：用 `Hashtags.segments` 把 `Text` 拼接（标签段 `.foregroundColor(Theme.primary)` + `.bold()`）；
  `onTapTag` 非空时标签另起一行横向滚动胶囊按钮（`Button { onTapTag(tag) } label: Text("#\(tag)")`，`Theme.primarySoft` 底）。
* **PanelCard**：`VStack(alignment: .leading, spacing: 12)`；头部 = 可选图标（`Theme.primary`）+ 标题（`.headline`，`Theme.textHeading`）
  + 说明（`.caption`，`Theme.textMuted`）+ 右侧 `action`；内容区 `.cardSurface()`，内边距 16；横向页边距 16 由调用方给。
* **ProgressBar**：`GeometryReader` 只在进度条内部使用允许；圆角胶囊，`min(max(progress, 0), 1)`。
* **StatusChip**：小胶囊（`.caption`，`Theme.chipRadius`）。
* **AsyncStateView**：`VStack` 居中：图标（loading → `ProgressView()`；error → `wifi.slash`；empty → `book.closed`）+
  标题（`.headline`）+ 说明（`.subheadline`，`Theme.textMuted`）+ 可选按钮（`.buttonStyle(.glass)`，busy 时 `ProgressView`）。
  最小高度 220，`.frame(maxWidth: .infinity)`。
* **ErrorBanner**：`Theme.warmBackground` 圆角条 + `wifi.slash` 图标 + 文案 + 可选「重试」按钮。
* **SkeletonListView**：`rows` 行占位（圆形 + 两条灰条 + 右侧数字条），颜色 `Theme.subtleBackground`，
  `.redacted(reason: .placeholder)` 风格。
* **MonthPicker**：`HStack(spacing: 4)`：`Button(chevron.left)` · `Menu { Picker("年", selection: yearBinding) {…}; Picker("月", selection: monthBinding) {…} } label: { Text(LedgerDate.monthLabel(month)) }` ·
  `Button(chevron.right)`；整体 `.glassCapsule()`；图标按钮 `.frame(minWidth: 32, minHeight: 32)`；
  `!allowFuture && month >= LedgerDate.currentMonth()` 时右箭头禁用；上界 `9999-12`、下界 `1900-01`。
  年份可选范围：`当前年 - 10 … 当前年`（若当前月不在范围内则追加）。
* **MemberPicker / AccountPicker**：`Picker(title, selection:)` + `.pickerStyle(.menu)`，放在一行里（左标题右值），
  供 `Form` 的 `Section` 与普通 `VStack` 两处使用；`AccountPicker` 的 nil 选择用哨兵 tag `0` 再映射；
  文案带「（信用卡）」「（已归档）」后缀。
* **AmountField**：一行：标题（左）+ `TextField(placeholder, text:)`（右对齐、`.monospacedDigit()`、`.keyboardType(.decimalPad)`）。
* **DateField / TimeField**：`DatePicker` 紧凑样式；`DateField` 用 `Binding<Date>`；`TimeField` 内部把 `"HH:mm"` 与 `Date` 互转
  （日期部分固定今天）。
* **AuthenticatedImage**：`@State private var image: UIImage?`；`.task(id: key)` 里 `app.api.data(path, query:, chatUser:)`
  → `UIImage(data:)`；内存缓存用文件内私有的 `@MainActor final class ImageCache`（`NSCache<NSString, UIImage>`）；
  加载中 `Theme.subtleBackground` 底 + `ProgressView()`；失败显示 `Theme.textFaint` 的 `photo` 图标。
  三个 init 的默认 `path`：
  `attachmentID:` → `"attachments/\(id)/content"`、query `["thumb": thumb ? "true" : ""]`；
  `chatAttachmentID:user:` → `"chat/attachments/\(id)/content"`、query `["user": String(user), "thumb": …]`、`chatUser: user`。
* **ToastOverlay**：读 `app.toast.current`；顶部居中玻璃胶囊（`glassCapsule(tint:)`）：图标 + 文案；
  颜色：success → `Theme.primary`、error / warning → `Theme.danger` / `Theme.warning`、info → `Theme.textSecondary`；
  出现 / 消失动画 `.move(edge: .top).combined(with: .opacity)`；`.task(id: toast.id)` 睡 `duration` 后 `app.toast.dismiss()`；
  忽略安全区顶部点击（`allowsHitTesting(false)`）；顶部留出安全区（约 8pt）。

## 视觉质量要求

* 深色模式下所有文字对比度足够（令牌已保证，不要引入 `Color.black` / `Color.white` 作为文字色，`onPrimary` 除外）。
* 所有组件在 `dynamicTypeSize` 为 `xSmall…accessibility2` 时布局不破（用 `ViewThatFits` / 自适应网格）。
* 图标按钮点击区 ≥ 44pt；给纯图标按钮写 `.accessibilityLabel`。
* 每个组件文件写完都要在脑中「渲染」一遍深 / 浅两种外观。

## 自检

1. `python -I tools/check_swift.py --only DesignSystem`：`ERROR 0`、`WARN 0`。
2. `check_swift.py` 的 `[MISS]` 中，分组 `DesignSystem` 的类型与 `Theme` 成员为 0。
3. 对照 `02 §6` 的每个 init：参数标签、默认值、类型一字不差。

## 汇报

按 `docs/04-WORKER-RULES.md` §5（「对外类型」一节请把每个组件的 init 签名完整列出）。
