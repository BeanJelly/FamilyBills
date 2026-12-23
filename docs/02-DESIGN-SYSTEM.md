# 02 · 设计系统（Liquid Glass）

> 任务 **A4** 实现「组件契约」一节；所有任务的界面都**只能**使用这里的组件与令牌拼装。
> 目标：严格遵循 iOS 26 Liquid Glass 设计语言，深 / 浅色与动态字体完整适配。

---

## 1. 分层模型（内容层 vs 控制层）

Web 端既定原则：**内容层保持实底——可读性是记账工具的底线**；玻璃只给「浮在内容之上的控件」。
原生端把这条原则映射成三层：

| 层 | 内容 | 实现 |
| --- | --- | --- |
| **氛围层**（最底） | 3 个低饱和径向渐变（翡翠 / 青蓝 / 金），极慢漂移 | `AmbientBackground`（RootView 最底层） |
| **内容层** | 列表、明细、表单、图表面板、摘要卡 | 实底：`Theme.panel` 卡面 / 系统 `List` 分组背景；**不加 glassEffect** |
| **控制层** | 导航栏与工具栏按钮、TabBar、悬浮按钮（记一笔 / 聊天）、月份选择胶囊、分段控件、筛选 / 排序胶囊、批量操作条、Toast、Sheet | 系统 Liquid Glass（导航栏 / TabBar / Menu / Picker / Sheet / 搜索栏由系统自动应用）；自绘浮动控件用 `glassEffect` |

**玻璃使用规则**

1. 玻璃只用于**浮动在内容之上**的控件。承载文字、数字、表单的卡片一律实底。
2. 一屏内的自绘玻璃控件放进同一个 `GlassEffectContainer(spacing:)`；**玻璃不嵌套玻璃**。
3. 自绘玻璃默认胶囊：`.glassEffect(.regular, in: .capsule)`；圆形：`.glassEffect(.regular, in: .circle)`；
   主 CTA（悬浮「记一笔」）：`.glassEffect(.regular.tint(Theme.primary).interactive(), in: .circle)`。
4. 导航栏、工具栏、TabBar、Sheet、Menu、分段 `Picker`、搜索栏、日期选择器由系统自动应用 Liquid Glass——
   **不要**再用 `.ultraThinMaterial` 等大面积毛玻璃自绘底来「模拟玻璃」。
5. 不给整页 / 整个 `List` 加 `.glassEffect`；滚动边缘效果保持系统默认。
6. `Info.plist` 不得加入 `UIDesignRequiresCompatibility`（会让系统退回 iOS 18 外观）。

---

## 2. 色彩令牌（`Theme`）

来自 Web 端 `style.css` 的 `:root` / 深色变量，全部实现为**随深浅色自动切换**的动态颜色
（`Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? 深色 : 浅色 })`）。

| 令牌 | 浅色 | 深色 | 用途 |
| --- | --- | --- | --- |
| `primary` | `#0E7A5E` | `#3ECF9A` | 主色（支出、选中态、主按钮） |
| `primaryDark` | `#0C6B52` | `#35B989` | 主色强调（渐变深端、峰值） |
| `primarySoft` | `#E3F2EC` | `#173028` | 主色浅背景（选中态） |
| `text` | `#1C2622` | `#E2EBE6` | 主文字 |
| `textSecondary` | `#5A6960` | `#9DB0A6` | 次级文字（面板标题、表头） |
| `textMuted` | `#647262` | `#7E8F85` | 提示文字 |
| `textFaint` | `#8D988F` | `#5D6B61` | 仅装饰元素（分隔点、装饰线） |
| `textHeading` | `#18221E` | `#DCE7E1` | 大标题、金额大字 |
| `onPrimary` | `#FFFFFF` | `#0A1F16` | 主色上的文字 |
| `income` | `#0E7D8C` | `#4CC3D4` | 收入、下降（省钱） |
| `danger` | `#C2483D` | `#E5735F` | 危险、超支、上升 |
| `dangerBackground` | `#FCEEEA` | `#33201D` | 危险浅背景 |
| `warning` | `#8F610E` | `#D4A05C` | 预警（80% 预算） |
| `pageBackground` | `#F6F8F7` | `#0C110F` | 页面底 |
| `panel` | `#FFFFFF` | `#141A17` | 卡片 / 面板 |
| `subtleBackground` | `#EEF3F0` | `#1C2420` | 次级背景（标签、选中态） |
| `insetBackground` | `#F2F5F0` | `#1A221E` | 内嵌输入区 |
| `warmBackground` | `#F8F4EC` | `#2B2620` | 暖色提示条（离线 / 待同步） |
| `border` | `#DFE7E2` | `#26302A` | 描边 |
| `borderLight` | `#E9EFEA` | `#202823` | 细分隔线 |
| `borderStrong` | `#D3DCD6` | `#313C35` | 强描边 |
| `memberOwner` | `#8F6B1F` | `#B08A37` | 第 1 位成员（金） |
| `memberPartner` | `#A85D6E` | `#C08A97` | 第 2 位成员（玫） |
| `creditTag` | `#5E4D8F` | `#A99BD4` | 信用卡标签 |
| `creditTagBackground` | `#7A6CA8` @16% | `#A99BD4` @18% | 信用卡标签底 |
| `beneficiaryChild` | `#5F7D8C` | `#8FB0BF` | 归属「孩子」 |

约定：金额颜色——支出 / 普通数字 `Theme.textHeading`；收入 `Theme.income`；负结余 `Theme.danger`；
「上升 / 超支」`Theme.danger`，「下降 / 结余」`Theme.income`。分类颜色用 `Theme.categoryColor(hex)`。

---

## 3. 字体与动态字体（Dynamic Type）

1. 只用语义字体：`.largeTitle .title .title2 .title3 .headline .body .callout .subheadline .footnote .caption .caption2`。
2. 金额数字一律 `.monospacedDigit()`；Hero 金额字号用 `@ScaledMetric(relativeTo: .largeTitle) var heroSize: CGFloat = 34`
   并加 `.minimumScaleFactor(0.6)` + `.lineLimit(1)`，超大字号下不截断。
3. 不给 `Text` 设固定高度；多行文案用 `fixedSize(horizontal: false, vertical: true)`；胶囊 / 标签内文字 `.lineLimit(1)`。
4. `dynamicTypeSize.isAccessibilitySize` 时：分类 / 图标网格列数 5 → 3；并排双列布局改单列
   （用 `@Environment(\.dynamicTypeSize)` 判断，或 `ViewThatFits(in: .horizontal)`）。
5. 可点击控件最小 44×44pt：图标按钮写 `.frame(minWidth: 44, minHeight: 44)` 或 `contentShape` + padding。
6. 所有图标用 SF Symbols（`Image(systemName:)`），不用自定义图标字体。

---

## 4. 触觉与动效

| 场景 | 写法 |
| --- | --- |
| 保存 / 删除成功 | `.sensoryFeedback(.success, trigger: model.successTick)` |
| 操作失败 | `.sensoryFeedback(.error, trigger: model.errorTick)` |
| 切换收支类型 / 选中分类 | `.sensoryFeedback(.selection, trigger: model.type)` |
| 轻点玻璃胶囊按钮 | `.sensoryFeedback(.impact(weight: .light), trigger: model.tapTick)` |
| 预警（超支 / 逾期） | `.sensoryFeedback(.warning, trigger: model.warningTick)` |

* `trigger` 必须是 `Equatable`；用「每次事件 +1 的计数器」，不要用消息字符串当 trigger。
* 动画：`withAnimation(.snappy)` / `.smooth`；数字滚动 `.contentTransition(.numericText(value:))`；
  列表增删 `.animation(.default, value: collection)`。不要在布局关键路径写自定义弹簧动画。
* 氛围层漂移在 `accessibilityReduceMotion` 时静止。

---

## 5. 已核实的 API 速查（按 iOS 26 SDK 核实，现用 iOS 27 SDK 编译；**只能用这里列出的**，不确定的不要用）

```swift
// —— Liquid Glass ——
.glassEffect(.regular, in: .capsule)                       // shape: .capsule / .circle / .rect(cornerRadius:) / RoundedRectangle(cornerRadius:)
.glassEffect(.regular.tint(Theme.primary).interactive(), in: .circle)
GlassEffectContainer(spacing: 24.0) { ... }
.glassEffectID("add", in: namespace)                       // 配合 @Namespace 做形变过渡
.buttonStyle(.glass)                                       // 还有 .glassProminent、.glass(.regular.tint(.orange))
.tabBarMinimizeBehavior(.onScrollDown)                     // TabView：下滑收起 TabBar
.scrollEdgeEffectStyle(.soft, for: .top)                  // 滚动边缘效果（默认即 .soft，一般无需写）
.toolbarBackgroundVisibility(.hidden, for: .navigationBar)

// —— 导航 ——
TabView(selection: $app.router.selectedTab) {
    Tab("账单", systemImage: "book.closed", value: AppTab.ledger) { ... }
    Tab("统计", systemImage: "chart.bar.xaxis", value: AppTab.statistics) { ... }
    Tab("我的", systemImage: "person.2", value: AppTab.settings) { ... }
}
NavigationStack(path: app.router.binding(for: .ledger)) { ... }
    .navigationDestination(for: Route.self) { RouteDestinationView(route: $0) }
.navigationTitle("家庭账单") .navigationBarTitleDisplayMode(.inline)
.toolbar { ToolbarItem(placement: .topBarTrailing) { ... }; ToolbarItem(placement: .principal) { ... } }
NavigationLink(value: Route.budget) { ... }

// —— 弹层 / 对话框 ——
.sheet(item: $item, onDismiss: { ... }) { ... }
.presentationDetents([.medium, .large])  .presentationDragIndicator(.visible)
.interactiveDismissDisabled(busy)        .presentationBackgroundInteraction(.disabled)
.confirmationDialog("删除这笔账目？", isPresented: $confirm, titleVisibility: .visible) {
    Button("确认删除", role: .destructive) { ... }
    Button("取消", role: .cancel) { ... }
} message: { Text("…") }
.alert("标题", isPresented: $show) { ... } message: { Text("…") }

// —— 输入 ——
TextField("0.00", text: $amount).keyboardType(.decimalPad)
Picker("排序", selection: $sort) { ... }.pickerStyle(.menu)        // 同分段：.pickerStyle(.segmented)
DatePicker("发生日期", selection: $date, displayedComponents: .date)
DatePicker("", selection: $date, in: start...end, displayedComponents: .date).labelsHidden()
Toggle("推送提醒", isOn: $on)
@FocusState private var isFocused: Bool?    // TextField(...).focused($isFocused)
Menu { Button("导出 CSV") { ... } } label: { Image(systemName: "ellipsis") }
.searchable(text: $keyword, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "搜索备注或 #标签")
.searchSuggestions { ForEach(history, id: \.self) { Text($0).searchCompletion($0) } }
.onSubmit(of: .search) { apply() }

// —— Text 拼接（iOS 27 SDK 下首次编译核实）——
// `Text + Text` 的链里只能用仍然返回 Text 的修饰符。已确认可用：foregroundColor、fontWeight、bold。
Text(a).foregroundColor(c) + Text(b).bold()
Text(x).fontWeight(.semibold)
// ✗ Text(x).weight(.semibold)            // iOS 27 SDK：Text 没有 weight 方法
// ✗ Text(x).lineLimit(1) 之后再传给 context.draw(_:at:)   // draw 只收 Text；带 .lineLimit 的链传不进去

// —— 状态与反馈 ——
.task { await model.load() }   .task(id: app.revision) { await model.reload() }   .refreshable { await model.refresh() }
.onChange(of: value) { oldValue, newValue in ... }
ProgressView()   ProgressView(value: 0.4)   ContentUnavailableView("空", systemImage: "book", description: Text("…"))
.redacted(reason: .placeholder)       // 骨架屏
.sensoryFeedback(.success, trigger: tick)
.contentTransition(.numericText())  +  withAnimation { value = newValue }
 ShareLink(item: url)   ShareLink(item: urlString)     // url: URL / String
.fileImporter(isPresented: $show, allowedContentTypes: [.commaSeparatedText, .plainText, .data]) { result in ... }
PhotosPicker(selection: $item, matching: .images) { ... }     // import PhotosUI；item.loadTransferable(type: Data.self)

// —— 布局 ——
ScrollView { LazyVStack(alignment: .leading, spacing: Theme.spacing) { ... } }
List { Section { ... } header: { Text("…") } }   .listStyle(.insetGrouped) / .plain
LazyVGrid(columns: [GridItem(.adaptive(minimum: 64), spacing: 10)], spacing: 10) { ... }
.safeAreaPadding(.horizontal, 16)    .contentMargins(.bottom, 170, for: .scrollContent)
ViewThatFits(in: .horizontal) { ... }   @ScaledMetric(relativeTo: .largeTitle) var x: CGFloat = 34

// —— 手势 ——
MagnifyGesture()                               // iOS 17+；MagnificationGesture 在 iOS 27 起弃用
    .updating($pinch) { value, state, _ in state = value.magnification }   // value 是结构体：倍率取 .magnification，不能直接赋给 CGFloat
    .onEnded { value in scale = min(max(scale * value.magnification, 1), 6) }
SpatialTapGesture().onEnded { value in let point = value.location }   // 需要点击坐标时用
.onTapGesture(count: 2) { ... }                // 双击复位

// —— 图表配方（import Charts）——照抄，不要自创 API 组合 ——
// 规矩：Chart { … } 的内容里（含 ForEach 的内容闭包）不写 if / switch。部署目标低于 iOS 27 时，
// Chart 内容里的条件语句有运行时崩溃风险（iOS 27 Release Notes「Swift Charts」）。
// 「可选的一个图元」用 ForEach 一个数组表达；「同一图元按条件变样」把条件写进修饰符的三元表达式。
// X 轴标签不走 .chartXAxis 里的 AxisValueLabel（规则 37）：数值轴的系统标签是从刻度处起左对齐向右排的，
// 对不准数据点，anchor: .top 也不起作用，超出图表边界的还整条不显示。每个刻度一条透明 RuleMark，
// 标签挂它的底部注释上，写法见 (a)(b)。
// (a) 分组双柱（收入 / 支出）：x 用月序号 ±0.2 的数值 + 固定柱宽 → 两根柱并排；RuleMark 画选中月竖线
//     注意：x 的值必须符合 Plottable（数值、Date、String……），ClosedRange 不行（首次编译报的错）
Chart {
    ForEach(months, id: \.month) { item in
        BarMark(x: .value("月", Double(item.month) - 0.2),
                y: .value("收入", item.income.doubleValue),
                width: .fixed(14))
            .foregroundStyle(Theme.income)
            .cornerRadius(3, style: .continuous)
        BarMark(x: .value("月", Double(item.month) + 0.2),
                y: .value("支出", item.expense.doubleValue),
                width: .fixed(14))
            .foregroundStyle(Theme.primary)
            .cornerRadius(3, style: .continuous)
    }
    ForEach(selectedMonth.map { [$0] } ?? [], id: \.self) { selected in   // selectedMonth: Double?；为 nil 时数组为空
        RuleMark(x: .value("选中", selected))
            .foregroundStyle(Theme.textSecondary)
            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4]))
    }
    // X 轴月份标签：每个刻度一条透明标线，标签挂它的底部注释上——注释按标线居中，正好对准柱组
    ForEach((1...12).map { Double($0) }, id: \.self) { month in
        RuleMark(x: .value("月份标签", month))
            .foregroundStyle(Color.clear)
            .annotation(position: .bottom, alignment: .center, spacing: ChartStyle.xLabelSpacing,
                        overflowResolution: .init(x: .disabled, y: .disabled)) {
                ChartMonthLabel(month: Int(month), isActive: selectedMonth == month)   // 选中月是胶囊，其余是灰数字
            }
    }
}
.chartXAxis(.hidden)                                    // 系统轴标签收掉，标签由上面的注释画
.chartPlotStyle { plotArea in plotArea.padding(.bottom, ChartStyle.xLabelAreaHeight) }   // 给标签行留出高度
.chartYAxis { AxisMarks { AxisGridLine().foregroundStyle(Theme.borderLight); AxisValueLabel() } }
.chartXSelection(value: $selectedMonth)       // 点击柱子选中，替代 Web 的 hover 提示（iOS 17+）
.chartLegend(.hidden)
.frame(height: 220)

// (b) 折线 + 面积 + 数据点（x = 点序号 Double）。带 X 轴标签时要写成 Chart { ForEach(数据) {…} ForEach(刻度) {…} }，
//     标签那段放在 Chart 内容的顶层（真实代码见 NetWorthView.swift）
Chart {
    ForEach(points, id: \.index) { point in
        AreaMark(x: .value("x", Double(point.index)), y: .value("金额", point.value.doubleValue))
            .interpolationMethod(.catmullRom)
            .foregroundStyle(.linearGradient(colors: [Theme.primary.opacity(0.25), .clear],
                                             startPoint: .top, endPoint: .bottom))
        LineMark(x: .value("x", Double(point.index)), y: .value("金额", point.value.doubleValue))
            .interpolationMethod(.catmullRom)
            .lineStyle(StrokeStyle(lineWidth: 2.5))
            .foregroundStyle(Theme.primary)
        let isCurrentMonth = point.index + 1 == currentMonthNumber && year == LedgerDate.currentYear()   // 当前月的点加大加深
        PointMark(x: .value("x", Double(point.index)), y: .value("金额", point.value.doubleValue))
            .foregroundStyle(isCurrentMonth ? Theme.primaryDark : Theme.primary)   // 按条件变样：写进三元
            .symbolSize(isCurrentMonth ? 60 : 30)
    }
    // X 轴标签同 (a)：每隔一个点显示一个，文字取那个点的 label
    ForEach(stride(from: 0, to: points.count, by: 2).map { Double($0) }, id: \.self) { tick in
        RuleMark(x: .value("月份标签", tick))
            .foregroundStyle(Color.clear)
            .annotation(position: .bottom, alignment: .center, spacing: ChartStyle.xLabelSpacing,
                        overflowResolution: .init(x: .disabled, y: .disabled)) {
                Text(points[Int(tick)].label)
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(Theme.textMuted)
            }
    }
}
.chartXAxis(.hidden)
.chartPlotStyle { plotArea in plotArea.padding(.bottom, ChartStyle.xLabelAreaHeight) }
.chartYAxis { AxisMarks { AxisGridLine().foregroundStyle(Theme.borderLight); AxisValueLabel() } }
.frame(height: 220)

// (c) 堆叠柱、热力图、桑基图：**不要**用 Charts 的堆叠 API，用纯 SwiftUI 自绘
//     （HStack(alignment: .bottom) + VStack 里按比例高度的色块 / 懒加载网格 / Path）
```

**不要用**（语义不确定或与本设计冲突）：`Glass.clear`、`.tabViewBottomAccessory`、`ToolbarSpacer`、
`UIViewRepresentable` 包网页、自定义 `UIBlurEffect` 模拟玻璃、`GeometryReader` 包整页做绝对定位。

---

## 6. 组件契约【A4 实现；路径相对 `FamilyBills/DesignSystem/`】

### 6.1 `Theme.swift`

```swift
import SwiftUI

enum Theme {
    // 品牌
    static let primary: Color
    static let primaryDark: Color
    static let primarySoft: Color
    // 文字
    static let text: Color
    static let textSecondary: Color
    static let textMuted: Color
    static let textFaint: Color
    static let textHeading: Color
    static let onPrimary: Color
    // 语义
    static let income: Color
    static let danger: Color
    static let dangerBackground: Color
    static let warning: Color
    // 背景
    static let pageBackground: Color
    static let panel: Color
    static let subtleBackground: Color
    static let insetBackground: Color
    static let warmBackground: Color
    // 描边
    static let border: Color
    static let borderLight: Color
    static let borderStrong: Color
    // 成员 / 标签
    static let memberOwner: Color
    static let memberPartner: Color
    static let creditTag: Color
    static let creditTagBackground: Color
    static let beneficiaryChild: Color

    /// "#rrggbb" → 颜色；nil / 无法解析 → Theme.primary
    static func categoryColor(_ hex: String?) -> Color

    // 尺寸
    static let spacing: CGFloat = 14
    static let cardRadius: CGFloat = 16
    static let chipRadius: CGFloat = 10
}

extension Color {
    /// "#RRGGBB" 或 "#RRGGBBAA"
    init(hex: String)
}

extension BeneficiaryTone {
    var color: Color { get }
}
```

### 6.2 `Glass.swift` · `PrivacyRedacted.swift` · `AmbientBackground.swift`

```swift
extension View {
    /// 浮动胶囊（Toast 等）：内边距 + 液态玻璃（in: .capsule）
    func glassCapsule(tint: Color? = nil) -> some View
    /// 导航栏里的紧凑胶囊（月份切换、「全部日期」）：外层只包一层薄玻璃
    func glassPill() -> some View
    /// 内容层实底卡面
    func cardSurface(radius: CGFloat = Theme.cardRadius) -> some View
    /// 隐私模式开启时把文字替换为占位（redacted），并对读屏隐藏
    func privacyRedacted() -> some View
}

/// 氛围背景层：3 个低饱和径向渐变（翡翠 / 青蓝 / 金）+ 90 秒极慢漂移；Reduce Motion 时静止
struct AmbientBackground: View
```

`privacyRedacted()` 需要 `@Environment(AppModel.self)` 读 `app.settings.privacyOn` → `.redacted(reason: .privacy)`
并 `.accessibilityLabel("已隐藏")`。

### 6.3 `Components/CategoryIconView.swift`

```swift
/// Web 端 lucide 图标名 → SF Symbols
enum CategorySymbols {
    static func symbol(for name: String) -> String
}

/// 分类 / 账户图标：圆角方底 + 白色符号
struct CategoryIconView: View {
    /// color 为分类 / 账户的颜色串；nil 时用中性底
    init(name: String, color: String? = nil, size: CGFloat = 20)
}
```

映射表（找不到的键一律回退 `"square.grid.2x2"`）：

| 键 | SF Symbol | 键 | SF Symbol |
| --- | --- | --- | --- |
| utensils | fork.knife | house | house.fill |
| carrot | carrot | shopping-bag | bag.fill |
| train | tram.fill | coffee | cup.and.saucer.fill |
| heart-pulse | cross.case.fill | book-open | book.fill |
| gamepad | gamecontroller | gift | gift.fill |
| shapes | square.grid.2x2 | briefcase | briefcase.fill |
| award | rosette | trending-up | chart.line.uptrend.xyaxis |
| rotate-ccw | arrow.uturn.backward | wallet | wallet.pass.fill |
| credit-card | creditcard.fill | banknote | banknote |
| smartphone | iphone | message-circle | message.fill |
| piggy-bank | piggy.bank | landmark | building.columns.fill |
| plane | airplane | film | film.fill |
| paw-print | pawprint.fill | car | car.fill |

### 6.4 `Components/MoneyText.swift`

```swift
enum MoneySign: Hashable, Sendable { case none, expense, income }

/// 金额文本：自动等宽数字 + 隐私打码
struct MoneyText: View {
    /// sign：.expense → 前缀 "−"；.income → 前缀 "+"；colorized：金额用 Theme.textHeading（Web 端 .income-text 即标题色，收支金额不按方向着色）
    init(_ value: Decimal, sign: MoneySign = .none, showsCurrency: Bool = false,
         colorized: Bool = false, font: Font = .body)
}

/// 数字滚动（contentTransition(.numericText())）；nil 显示 "—"
struct AnimatedMoneyText: View {
    init(value: Decimal?, font: Font = .largeTitle)
}
```

### 6.5 `Components/SummaryCards.swift`（移植 `SummaryCards.vue`、`BudgetBar.vue`）

```swift
/// 收支摘要：支出大字（品牌渐变实底卡）+ 收入 / 结余
struct SummaryCards: View {
    init(totals: Totals?, pending: Bool = false,
         expenseLabel: String = "本月支出", incomeLabel: String = "收入")
}

/// 净支出预算条：可用 = 预算 + 结转；≥80% 预警、≥100% 超支
struct BudgetBar: View {
    /// note：摘要卡下方的退款说明（可选）
    init(budget: Decimal, spent: Decimal, carry: Decimal = 0, note: String? = nil,
         onAdjust: (() -> Void)? = nil)
}
```

* `SummaryCards`：支出标签 + `¥` + 大号数字（`AnimatedMoneyText`）；右侧（窄屏在下方）收入与结余；
  结余为负时显示 `−¥…` 且用 `Theme.danger`；`pending` 时数字为占位块；全部金额应用 `privacyRedacted()`。
  卡面：`LinearGradient(Theme.primaryDark → Theme.primary)` 实底，文字 `Theme.onPrimary`。
* `BudgetBar`：一行「净支出预算 · 含结转」+ 进度条 + 「剩余 ¥x / 超支 ¥x」；点击展开
  「已用 ¥x / 可用 ¥y（预算 ¥b + 结转 ¥c）」与「调整预算」（`onAdjust`）；可选 `note`。

### 6.6 `Components/Avatars.swift` · `Components/TaggedNoteText.swift`

```swift
/// 首字头像
struct AvatarView: View {
    init(name: String, tone: BeneficiaryTone = .owner, size: CGFloat = 32)
}

/// 备注文本，#标签 用主色高亮；onTapTag 非空时标签以胶囊按钮形式排在文本下方（可横向滚动）
struct TaggedNoteText: View {
    init(_ note: String, font: Font = .subheadline, onTapTag: ((String) -> Void)? = nil)
}
```

### 6.7 `Components/PanelCard.swift`

```swift
/// 实底卡面 + 可选头部（图标 / 标题 / 说明 / 右侧操作）。
/// 操作区是泛型 Action（不用 AnyView / any View，保留 SwiftUI 结构身份）：有操作传具体视图，没有操作用第二个构造
struct PanelCard<Content: View, Action: View>: View {
    init(title: String? = nil, caption: String? = nil, systemImage: String? = nil,
         action: Action?, @ViewBuilder content: () -> Content)
    init(title: String? = nil, caption: String? = nil, systemImage: String? = nil,
         @ViewBuilder content: () -> Content) where Action == EmptyView
}

struct ProgressBar: View {
    /// progress 0…1，超出会被截断
    init(progress: Double, tint: Color = Theme.primary, height: CGFloat = 8)
}

struct StatusChip: View {
    init(_ text: String, background: Color = Theme.subtleBackground,
         foreground: Color = Theme.textSecondary)
}
```

### 6.8 `Components/AsyncStateView.swift`（移植 `AsyncState.vue`、`PageSkeleton.vue`）

```swift
struct AsyncStateView: View {
    enum Kind { case empty, error, loading }
    init(kind: Kind = .empty, title: String, message: String? = nil,
         actionTitle: String? = nil, busy: Bool = false, action: (() -> Void)? = nil)
}

/// 行内错误 / 离线提示条（暖色底）
struct ErrorBanner: View {
    init(message: String, actionTitle: String? = nil, action: (() -> Void)? = nil)
}

/// 列表骨架屏
struct SkeletonListView: View {
    init(rows: Int = 5)
}
```

### 6.9 `Components/MonthPicker.swift` · `Components/Pickers.swift`

```swift
/// 月份切换：‹  [2026 年 12 月 ▾]  ›；胶囊内用 Menu + 两个 Picker（年 / 月）直接跳转
struct MonthPicker: View {
    init(month: Binding<String>, allowFuture: Bool = false)
}

struct MemberPicker: View {
    /// Picker(.menu)；自己那一位显示「（我）」
    init(title: String, selection: Binding<Int>, members: [Member])
}

struct AccountPicker: View {
    /// allowNone = true 时首项「不指定」；已归档账户仅在 includeArchivedIDs 中出现
    init(title: String, selection: Binding<Int?>, accounts: [AccountOption],
         allowNone: Bool = true, includeArchivedIDs: Set<Int> = [])
}

/// 金额输入（decimalPad，等宽数字，右对齐）
struct AmountField: View {
    init(_ title: String, text: Binding<String>, placeholder: String = "0.00")
}

/// 日期行（紧凑 DatePicker；range 限制可选范围）
struct DateField: View {
    init(_ title: String, date: Binding<Date>, in range: ClosedRange<Date>? = nil)
}

/// 时刻行（时:分；绑定值为 "HH:mm"）
struct TimeField: View {
    init(_ title: String, time: Binding<String>)
}
```

### 6.10 `Components/AuthenticatedImage.swift` · `Components/ToastOverlay.swift`

```swift
/// 需要 Cookie 的图片（票据缩略图 / 聊天图片）；内存缓存（NSCache）
struct AuthenticatedImage: View {
    init(path: String, query: APIClient.Query = [:], chatUser: Int? = nil,
         contentMode: ContentMode = .fill)
    init(attachmentID: Int, thumb: Bool = true, contentMode: ContentMode = .fill)
    init(chatAttachmentID: String, user: Int, thumb: Bool = true, contentMode: ContentMode = .fill)
}

/// 顶部悬浮的 Toast（液态玻璃胶囊）；读取 app.toast.current
struct ToastOverlay: View
```

### 6.11 `Components/CommonChrome.swift` · 图例（`Components/ChartStyle.swift`）

```swift
/// 分区标题（List 分组的 header）；替代各页自己包一层的 sectionHeader(_:caption:)
@MainActor struct SectionHeader: View {
    init(title: String, caption: String? = nil)
}

/// 表单 Sheet 底部「取消 / 保存」操作栏：pageBackground 实底 + 顶部细线；
/// 取消 = .glass，保存 = .glassProminent + tint(Theme.primary)；保存中转圈并禁用
@MainActor struct SheetActionBar: View {
    init(cancelTitle: String = "取消", saveTitle: String = "保存", isSaving: Bool = false,
         isSaveDisabled: Bool = false, onCancel: @escaping () -> Void, onSave: @escaping () -> Void)
}

/// 带忙碌态的整行宽按钮，外观就是系统 Liquid Glass 按钮：
/// primary = glassProminent + tint(Theme.primary)，secondary / destructive = glass + 对应文字色；
/// busy 时显示转圈并禁用
enum AsyncActionButtonStyle: Hashable, Sendable { case primary, secondary, destructive }
@MainActor struct AsyncActionButton: View {
    init(title: String, systemImage: String? = nil, style: AsyncActionButtonStyle = .primary,
         busy: Bool = false, disabled: Bool = false, action: @escaping () -> Void)
}

/// 常规字号横排、无障碍大字号自动改纵排（同一组子视图只写一遍）
@MainActor struct AdaptiveHStack<Content: View>: View {
    init(alignment: VerticalAlignment = .center, spacing: CGFloat = 10,
         axSpacing: CGFloat? = nil, axAlignment: HorizontalAlignment = .leading,
         @ViewBuilder content: () -> Content)
}

/// 流式布局：子视图按各自内容的宽度从左到右排，排不下就换行（Layout 协议，不要标 @MainActor）
struct FlowLayout: Layout {
    init(spacing: CGFloat = 8)
}

/// 图例：实心圆点 / 虚线示意
@MainActor struct ChartLegendDot: View { init(color: Color, label: String) }
@MainActor struct ChartLegendDashed: View { init(color: Color, label: String) }
```

### 6.12 使用约定

* 金额一律用 `MoneyText` / `AnimatedMoneyText`（自带隐私打码）；不要自己拼 `"¥" + 字符串`。
* 页面状态三件套统一：加载中 `SkeletonListView` / `ProgressView`；无数据 `AsyncStateView(kind: .empty, …)`；
  失败 `AsyncStateView(kind: .error, …)` 或保留旧数据 + `ErrorBanner`。
* 实底卡片用 `PanelCard` 或 `.cardSurface()`；行内小标签用 `StatusChip`。
* **不要往内容上叠悬浮按钮**。「记一笔 / 聊天」在 Tab 首页导航栏右上角（`AddEntryToolbarButton` / `ChatToolbarButton`，
  在 `DesignSystem/Components/PrimaryActions.swift`）；页面底部不用再留空。
* **整行宽的保存 / 提交 / 主操作按钮一律用 `AsyncActionButton`**，表单 Sheet 底部的「取消 / 保存」用 `SheetActionBar`。
  两个组件的外观固定为系统 Liquid Glass，**不要改成 `.buttonStyle(.plain)` 加自绘圆角底色**——全 App 的操作按钮是同一套玻璃外观，
  改扁了会和其余 40 多处对不上。图标按钮（只有图标、不撑满整行）和小号文字链接不在此列。
* 「常规字号横排、无障碍大字号纵排」用 `AdaptiveHStack`，不要在调用点把 `VStack` / `HStack` 两套布局各抄一遍。
* 长短不一的名字要横排、排不下换行时用 `FlowLayout`（分类管理页的分类格子），不要用等宽的 `LazyVGrid`——
  系统分类里有四个字的名字（「报销回款」「投资收益」），等宽的格子会把它截成「报…」。
* 新增 SF Symbol 映射（`CategorySymbols`）之后看一眼单元测试 `CategorySymbolsTests`：SF Symbol 的名字写错不会报编译错，
  只在运行时显示成空白，这个测试会在 CI 里逐个核对。
* `PanelCard` 的 `action` 是泛型参数，**不能传 `any View` / `AnyView`**。要在「有操作 / 没有操作」之间切换，把包它的方法写成泛型
  （`func card<Action: View>(action: Action?)`），没有操作时传 `Optional<EmptyView>.none`（见 `SubscriptionsView` 的 `FinanceCalendar.calendarCard`）。


## 修订 · 2026-12-10 审计修复

- 删除无人使用的令牌 `Theme.warningBackground`。
- `floatingControlsInset(single:)` 新增参数：`single: true` 表示该页面右下角只有聊天按钮（留 100pt），
  默认是聊天 + 「记一笔」两个按钮（留 170pt）。所有 Tab 级页面（非弹层）的滚动容器都要加；弹层显示在悬浮按钮之上，不需要。
- 隐私模式：手拼的金额文本（`Text("¥" + Money.format(…))` 这类）必须在 `Text` 上紧跟 `.privacyRedacted()`；
  `Text` 与 `Text` 用 `+` 拼接时加在整句外面。年报分享长图（`ReportCardView`）里不要加——
  它由 `ImageRenderer` 渲染，环境里没有 AppModel。
- `AmbientBackground` 的光斑不再叠 `blur`（径向渐变本身就是软的；带模糊的图层持续漂移很耗电）。
- `AuthenticatedImage` 的图片缓存设了 120MB 的总量上限（按解码后的字节数计费），图片在后台解码。

## 修订 · 2026-12-10 切到 iOS 27 SDK

- **Chart 内容里不写 `if` / `switch`**（§5 配方 (a)(b) 已改）。部署目标是 26.0，低于 27.0，正落在
  iOS 27 Release Notes「Swift Charts」说的条件语句崩溃风险里。`TrendChartView` 的选中线改成 `ForEach` 一个数组，
  `CategoryTrendSheet` 的当前月数据点改成修饰符里的三元。`check_swift.py` 会拦这种写法。
- **双指缩放改用 `MagnifyGesture`**（`ChatPreviewSheet`、`AttachmentPreviewSheet`）。`MagnificationGesture` 在 iOS 27 起弃用；
  手势的取值是结构体，倍率要写 `value.magnification`，原来直接把取值当 `CGFloat` 用是编译不过的。§5 补了「手势」一节。
- 按 iOS 27 Release Notes 的弃用 / 移除清单核对，§5 列出的其余 API 都不在其中；逐项对照见 `05-IOS27-READINESS.md`。

## 修订 · 2026-12-11 首次真实编译（Xcode 27）之后

- **`Text` 没有 `weight` 方法**；`Text` 上的 `.lineLimit` 不能再当作「仍然返回 `Text`」。§5 补了「Text 拼接」一节。
- **配方 (a) 改了**：`BarMark` 的 `x` 值必须符合 `Plottable`，原来的区间写法编译不过；现在是「数值 x（月序号 ±0.2）+ `width: .fixed(14)`」。
- `UIImage.byPreparingForDisplay()` 在 iOS 27 SDK 里是 async，要 `await`。
- 这些是对照文档检查时没发现、编译器才报出来的。详见 `05-IOS27-READINESS.md` §3。

## 修订 · 2026-12-11 界面修整（用户真机截图之后）

开发机看不到界面，第一批真机截图暴露出的问题。规则：

- **悬浮按钮挪进导航栏**：右下角的「聊天」「＋」两个悬浮圆钮压住金额、图表和日期，已删除（`FloatingControls`、
  `floatingControlsInset` 一并去掉）。「记一笔 / 聊天」改成导航栏右上角的 `AddEntryToolbarButton` / `ChatToolbarButton`；
  月份切换胶囊收紧（当年只显示「N月」）。
- **一行里放不下的信息就分层**：统计页「钱花在哪里」每行改成「名称 …… 金额 | 占比」「占满整行的占比条」「环比 / 预算」三层；
  以前名称、环比、预算标签、金额挤在一行，带预算的行会折成三行。
- **并列的数字用等宽网格**：体重页「起始 / 当前 / 体脂」改成三列、每列「小标题在上、数值在下」。以前三列结构不同又按首行基线对齐。
- **图表**：数值标在左边（放右边会压到最右的数据点）；12 根柱只标 6 个月份；折线颜色用品牌绿 / 青蓝，不用金 / 玫。
- **卡面上不加彩色徽标**：汇总卡结余的负号就是一个减号字符。

## 修订 · 2026-12-11 模拟器截图之后

CI 每次推送都会在模拟器里截一批图（见 README「自动截图」），对着图又改了这些：

- **宽的自定义控件放导航栏中间（`principal`），不放左上角**：右侧有 3–4 个按钮时，左上角位置只有 80 多 pt，
  `‹ 12月 ›` 胶囊被压扁，两个箭头占满后文字成了空白（对照实验的结论，见 `MonthPicker.swift` 里的注释）。
  账单页、统计页的月份 / 年份胶囊放回中间；中间放了控件，页面标题就不再显示（底部 Tab 已经标明页面）。
- **用 `safeAreaInset(edge: .bottom)` 放的按钮要有底色**：内容会从它下面滚过，没有底色时按钮像浮在输入框上
  （记一笔弹层）。底色用 `Theme.pageBackground`，一直铺到屏幕底边，顶部一条细线。
- **字符串里插值整数要包 `String(…)`**：`Text("我们的 \(year)")` 会显示成「我们的 2,026」（`Text`、
  `navigationTitle`、`confirmationDialog` 的字符串都按千分位格式化整数）。`check_swift.py` 会按写法拦。
- **多条 `AreaMark` 默认堆叠**：两位成员的体重面积叠在了一起。每位成员一条 `series`，并写 `stacking: .unstacked`。
- **年报「月度节奏」**：12 根柱子太窄，柱顶的金额和柱底的「全年最高」放不下。改成月份只标数字，最高的月份写在柱子下面。
- **账目详情的录入 / 修改时间**用 `LedgerDate.shortStamp`（「Hel · 12-11 14:06」），不再折行。
- **统计页维度卡**的两排分段控件撑满整行。

## 修订 · 2026-12-15 全页面复查（接续 2026-12-14 的业务修复）

- **公共组件收口**：§6.11 新增，§6.12 补了两条约定。`AsyncActionButton` / `SheetActionBar` 的外观定死为系统 Liquid Glass
  （中途有一版做成了扁平填充，和全 App 其余玻璃按钮对不上，已改回）。登录 / 注册 / 导入 / 记账 / 各设置页手写的
  「ProgressView + 文字 + glassProminent」都并进了 `AsyncActionButton`；「大字号纵排」并进了 `AdaptiveHStack`。
- **二级推入页的 `.contentMargins(.bottom, 96, for: .scrollContent)` 保留**（`specs/ui-polish-plan.md` #14、
  `specs/deep-audit-polish-plan.md` §3 明确要求补的），示例模式的两个 Tab 根视图同样要有。
- **周期账单的写操作按领域广播**：新增 / 编辑 / 立即记账会广播 `entries` + `accounts` + `recurring`（本期扣款日已到时服务端会立刻补记一笔），
  跳过 / 停用广播 `recurring`。账单页、订阅日历、「我的」的周期账单计数与到期提醒随之刷新。
- 从备份恢复后作废并重取预算 / 分类的会话缓存，不再等下次登录才更新。

## 修订 · 2026-12-15 自适应 Y 轴（用户真机截图之后）

统计页「分类走势」的 Y 轴在真机上糊成一团：2026-12-13 的深度审计让它复用了体重图的 `ChartStyle.niceRangeTicks`
（步长表最大到 100），月峰值接近万元时算出 107 个刻度，全挤在 196pt 高的图里。按用户要求「Y 轴自适应，其他统计图表也一样」：

- **金额类图表的 Y 轴刻度一律用 `ChartStyle.amountTicks(min:max:baselineAtZero:maxIntervals:)`**：步长在
  1 / 2 / 5 × 10ⁿ 里选「放得进 `maxIntervals`（默认 4）格的最小一个」，刻度最多 5 个，从几元到几百万元都适用。
  柱状图传 `baselineAtZero: true`（区间一定含 0）；折线图传 `false`（贴着数据上下留白，有负值才下探到 0 以下）。
  接入方式照抄 `CategoryTrendSheet.lineChart`、`TrendChartView.chart`、`StructureChartView.plotArea`。
- **刻度文字用 `ChartStyle.axisAmountLabel(_:step:)`**（步长取 `ChartStyle.tickStep(ticks)`）：步长比「万 / 千」
  的精度还细时自动补小数位，相邻刻度不会显示成同一个数。图里的注释胶囊（「月均 4千」）要的是约数，仍用 `compactAxisAmount`。
- `niceRangeTicks` 只给体重这类小量级用；固定 3 条横线的 `niceAxisTicks` 已删除（柱子最矮只到一半高）。
  `check_swift.py` 会拦「金额图表用 `niceRangeTicks`」。
- 净资产走势用的是系统自动刻度（`AxisMarks(position: .leading)` 不传 `values`），个数由系统按空间决定，不会堆叠，没有改。

## 修订 · 2026-12-20 `PanelCard` 的操作区改成泛型之后

`90c0936` 把 `PanelCard` 的 `action` 从 `(any View)?` 改成泛型 `Action: View`（不再用 `AnyView`，保留结构身份），
但调用方 `FinanceCalendar.calendarCard` 没跟着改，本文档 §6.7 也还是旧签名，运行 #56 编译失败。这次补上：
调用方改成泛型方法，§6.7 同步成真实签名，§6.12 加了一条约定（`04-WORKER-RULES.md` 规则 32）。

## 修订 · 2026-12-21 看了 CI 截图之后

截图任务恢复后的第一批（运行 #62，74 张）通览一遍，多数页面没有问题；统计页改了四处：

- **金额 Y 轴的步长加上 3 和 4**（`ChartStyle.amountTicks`，现在是 1 / 2 / 3 / 4 / 5 × 10ⁿ）：只有 1 / 2 / 5 时，
  峰值落在两档之间会让图上方空出三分之一（分类走势峰值 ¥10,281，顶上是 ¥15,000）；现在顶在 ¥12,000，曲线占满约 86%。
- **分类走势抽屉的图表上方留 10pt**：最上面那个刻度原来紧贴标题小字，读起来像小字折了行。
- **「钱为谁花」的图例胶囊改成两行**（名称一行、金额与占比一行）：一行排在 160pt 宽的胶囊里放不下「家庭公共 + 9,256.31 + 90%」，
  金额会在千分位后面折行、名称被截成「家庭…」。
- 参考线注释胶囊（`ChartReferenceTag`）改成实底：半透明底会让曲线从文字后面透出来。

## 修订 · 2026-12-21 二级页小字细节逐页放大核对之后

20 个二级页的截图（首屏 + 滑动后）逐块放大 3 倍核对了一遍（glm-5.3-flash 执行、协调者逐条复核证据图）。
多数是假数据造成的数字口径问题，不算界面问题；改了四处：

- **资金账户页的账户行**：副标题（期初 / 对账时间、账单日 / 还款日）单独占一行、横跨整行，左边缩进到名称的起点。
  原来夹在图标和余额列之间，宽度不够，会把「对账 12-01 17:30」的尾巴折到下一行。
- **待收回页的列表行**：「约定 · 已收 · 待收」一句单独占一行、横跨整行。原来夹在左侧内容和右边的日期列之间，
  「待收」和它的金额被拆到两行。——这是「一行里放不下的信息就分层」的第 14 条规则的又一次应用：说明性文字不要和固定宽度的列争一行。
- **订阅日历的图例**：「周期扣款」改成「周期扣款（分类色）」。圆点用的是规则所属分类的颜色，图例却固定画主色，日历上找不到绿色的点。
- **体重记录的身体档案**：`175cm` → `175 cm`，和同页 `83.86 kg`、`34 岁` 的写法一致（Web 版原样是 `175cm`，这里有意改掉）。

不改的（核对过，属于设计或假数据）：预算输入框里的金额不带千分位（要编辑的原始数字）；API 令牌只显示前缀加省略号；
导入页副标题的「随手记·钱迹」（同 Web 版，指同一种通用格式）；回收站里账目日期和删除时间的格式不同（一个是账目日期、一个是时间戳）；
系统管理页「自动化任务」的行标题（`ok: 04:35`）是接口给的文字，真实后端给的是任务名，截图里那样是假数据造的。

**看放大截图时的一个坑**：全角括号紧挨着另一个全角标点时（「），」「。（」）会被排成半宽，看着像「括号一全一半」，
其实源码里是全角——核对这类问题要查源码里的字符，不能只看截图（使用帮助和系统管理页各报了一条，都是这样）。

## 修订 · 2026-12-22 图表 X 轴标签对准数据点（CI 截图逐像素量过之后）

运行 #72 的新截图里，四个图表（统计页月度趋势、分类走势抽屉、净资产走势、体重走势）的 X 轴标签都排在数据点右边。
原因是连续数值轴的 `AxisValueLabel` 从刻度处起左对齐向右排：标签左缘在刻度右侧约 5pt，文字多宽都不变；
上一轮加的 `anchor: .top` 对横向排布没有任何作用（修复前后标签那一行逐像素相同）。超出图表边界的标签还会整条不显示：
分类走势抽屉没有「12」，体重图没有当天的日期。改法：

- **X 轴标签改挂在透明标线的底部注释上**：每个刻度一条 `RuleMark(x:).foregroundStyle(Color.clear)`，
  标签挂 `.annotation(position: .bottom, alignment: .center, spacing: ChartStyle.xLabelSpacing,
  overflowResolution: .init(x: .disabled, y: .disabled))` 上——注释按标线居中，正好对准数据点。
  系统轴用 `.chartXAxis(.hidden)` 收掉，标签行的高度用
  `.chartPlotStyle { plotArea in plotArea.padding(.bottom, ChartStyle.xLabelAreaHeight) }` 留出来。§5 的配方 (a)(b) 已按这个改写。
- **新增 `ChartMonthLabel`**（选中月是胶囊、其余是灰数字），统计页和分类走势抽屉共用；
  `ChartStyle.xLabelSpacing`（9pt）/ `xLabelAreaHeight`（25pt）。
- `overflowResolution` 要显式关掉（iOS 17 起的参数）：默认的自动处理会调整超出绘图区的注释。
  间距取 9pt 是有意的——净资产、体重图第一个刻度离绘图区左边缘不到半个标签宽，标签会探进 Y 轴标签那一列的下方，
  间距小了会和左下角的刻度挤在一起。
- 结果（运行 #74，提交 `9c8638b` 的截图）：四个图表的标签全部居中（墨迹中心离刻度不超过 1.7px），
  「12」和体重图当天的日期都回来了。规则见 `04-WORKER-RULES.md` 第 37 条。
