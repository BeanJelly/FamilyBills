# 04 · 开发者约定（每个 worker 必读、必守）

> 你在一个**没有 Xcode 的 Windows 机器**上写 Swift，**无法编译**。所以：
> **只用你有 100% 把握存在的 API；拿不准就换更基础的写法，或去读仓库里已有的同类实现。**

## 0. 开工前的固定动作

1. 通读本文件与 `02-DESIGN-SYSTEM.md`（设计系统、API 速查）。
2. 读你的任务规格（`docs/specs/<任务号>-*.md`）指定的契约文档章节与 Web 源文件。
3. **先看再写**：同一仓库里别人负责的类型，一律先 `Grep` / `Read` 真实声明再调用（签名以源码为准，文档与源码不一致时在汇报里指出）。

## 1. 硬性规则

| # | 规则 |
| --- | --- |
| 1 | 只创建 / 修改规格里「你负责的文件」。**不要动** `docs/`、`project.yml`、`.github/`、`tools/`、`FamilyBills/Support/`、`FamilyBills/Resources/`，也不要动别的任务的文件。 |
| 2 | 不运行任何 `git` 命令；不生成 `.xcodeproj`；不创建规格之外的文件。 |
| 3 | 不引入第三方依赖；不 `import WebKit`；不用 `UIViewRepresentable` 包网页。允许的 import：`SwiftUI` `Foundation` `Charts` `PhotosUI` `UIKit` `LocalAuthentication` `Network` `CryptoKit` `ImageIO` `AVKit` `AVFoundation`（相机权限：`AVCaptureDevice.authorizationStatus(for: .video)`，见 `ImageSources.swift`） `UniformTypeIdentifiers` `CoreGraphics` `HealthKit` `UserNotifications` `Observation` `os` `AuthenticationServices`（仅 B10 明确允许时）；单元测试目标 `FamilyBillsTests/` 另允许 `Testing`。 |
| 4 | 所有 `@Observable` 类、Service、`XxxModel` 标 `@MainActor`；DTO 用契约里的现成类型，不重复定义。 |
| 5 | UI 文案**逐字沿用** Web 端中文（去对应的 `.vue` / `.ts` 里抄）。 |
| 6 | 组件只用 `02-DESIGN-SYSTEM.md` §6 列出的；颜色只用 `Theme.*`；不写字面量颜色（白色 `Color.white` / `.clear` / 渐变两端除外）。 |
| 7 | API 调用只走 `app.services.xxx`（契约 `01b §3`）。需要契约外的接口 → 在**自己的文件**里写 `extension XxxService { func … }`，并在汇报里列出。 |
| 8 | 禁止：`try!`、`as!`、`fatalError`、`Timer`、`DispatchQueue.main`、`Task.detached`、`actor`、`@unchecked Sendable`、`TODO/FIXME`、强制解包 `!`（除 `@FocusState` 的 `Bool?` 等语言要求的写法）、`async let` / 任务组（`withTaskGroup` 等：子任务是 `@Sendable` 非隔离闭包，捕获不了 MainActor 隔离的 `app` / model；需要并发请求时写成 `let t = Task { try await app.services.xxx() }` 再 `try await t.value`）、`assumeIsolated`、`nonisolated(unsafe)`、`@preconcurrency import`。 |
| 9 | 每个 `@Observable` 类里「不需要驱动 UI 的成员」（任务句柄、代数计数器）加 `@ObservationIgnored`。 |
| 10 | 修改已有文件只用「整文件重写」或精确的小范围替换，不要把文件截断。 |
| 11 | **所有 View 结构体一律写成 `@MainActor struct XxxView: View`**（含 `@MainActor private struct …`）。原因：工程是 `SWIFT_DEFAULT_ACTOR_ISOLATION = nonisolated`，Swift 6 下只有 `body` 是主线程隔离的，结构体里其它方法（如 `private func load() async`、`func displayName(_:)`）默认 nonisolated，一旦访问 `@State` / `@Environment` / Model / AppModel 就编译失败。标了 `@MainActor` 后全部成员都是主线程隔离。`UIViewRepresentable` / `UIViewControllerRepresentable` 的包装结构体除外（不要给它们加 `@MainActor`，其 Coordinator 也不要）。 |
| 12 | **耗时的同步工作不放主线程**：读文件、JSON / CSV 解析、图片解码 / 压缩 / 转 JPEG、大数组排序分组。写法：放进一个**非隔离的 `static func xxxInBackground(…) async`**（返回值必须 `Sendable`），调用处 `await`。本工程是默认 nonisolated，这类函数会自动到后台执行；不要用 `Task.detached`。现成的：`FileReading.readInBackground`、`ImageCompression.*InBackground`、`CSVImportParser.parseInBackground`。 |
| 13 | **隐私模式**：凡是手拼的金额文本（`Text("¥" + Money.format(…))`、`Text(… + Money.signed(…))` 等）都要在 `Text` 上紧跟 `.privacyRedacted()`（`Text` 与 `Text` 用 `+` 拼接时加在整句外面）。`MoneyText` 自带打码，不用再加。由 `ImageRenderer` 渲染的视图（环境里没有 AppModel）不能加。 |
| 14 | **不要往内容上叠悬浮按钮**（会挡住金额、图表）。Tab 首页的「记一笔 / 聊天」在导航栏右上角：`ToolbarItem(placement: .topBarTrailing) { HStack(spacing: 0) { ChatToolbarButton(); AddEntryToolbarButton() } }`。页面底部不用留空。**一行里放不下的信息就分层**：固定宽度的内容（金额、占比）各占一列右对齐，可变长度的（名称）单独一行；带标签的行要留出标签的位置。 |
| 15 | **盖住一切的层（应用锁、隐私遮罩）不能放在根视图的 overlay 上**：`.sheet` / `.fullScreenCover` / 系统分享面板都显示在它之上。统一走 `App/PrivacyShield.swift` 的顶层窗口。 |
| 16 | **`Chart { … }` 的内容里（含 `ForEach` 的内容闭包）不写 `if` / `switch`**：工程用 iOS 27 SDK 编译、部署目标是 26.0，iOS 27 Release Notes 说这种写法在部署目标低于 27.0 时有运行时崩溃风险。「可选的一个图元」用 `ForEach(一个数组)` 表达；「同一个图元按条件变样」把条件写进修饰符的三元表达式。照抄 `02-DESIGN-SYSTEM.md` §5 的配方 (a)(b)。 |
| 17 | 双指缩放用 `MagnifyGesture()`，倍率写 `value.magnification`；旋转用 `RotateGesture()`，角度写 `value.rotation`。手势的取值是结构体，不能直接当 `CGFloat` 用；`MagnificationGesture` / `RotationGesture` 在 iOS 27 起弃用，不要用。 |
| 18 | **自定义 `init` 里给 `@State` 赋初值**：声明处不写初值，`init` 里写 `_x = State(initialValue: …)`（仓库里现有 15 处都是这个写法，在 Xcode 27 的 `@State` 宏下可以编译）。声明处已经带初值的 `@State`，不要在 `init` 里再赋值（Xcode 27 下部分写法不再编译）；`@State` 不和别的属性包装器 / 宏写在同一个声明上；初值表达式要能一眼看出类型（不要写 `.constant(…)`、不带类型标注的 `[]` 这类靠推断的写法）。 |

规则 19–25 来自 2026-12-10 的首次真实编译（Xcode 27 / iOS 27 SDK，共报 39 条错误）。检查脚本查不出这些，只能靠记住。

| # | 规则 |
| --- | --- |
| 19 | **`Text + Text` 拼接的链里只能用仍然返回 `Text` 的修饰符**（已确认可用：`foregroundColor`、`fontWeight`、`bold`）。iOS 27 SDK 里 `Text` 没有 `weight`；`Text` 上的 `.lineLimit` 不能再当作返回 `Text`，要传给 `context.draw(_ text: Text, at:)` 的 `Text` 链里不要写 `.lineLimit`。 |
| 20 | 自定义 `init` 里，**所有存储属性赋值完成之前不能调用实例方法、不能读实例属性**，没写 `self.` 也算。只用参数的辅助函数声明成 `static`。 |
| 21 | **不要在同一语句里对同一个可选链既读又写**：`a?.b = (a?.b ?? "") + x` 是排他性访问冲突。先把旧值读到局部变量。 |
| 22 | **可选值的 `map` 要加括号**：`(family?.id).map { … }`。写成 `family?.id.map { … }` 会作用在 `id` 上（报 `'Int' has no member 'map'`）。可选的 `String?` 进 `Text(…)` 前先解包（`?? ""`）。 |
| 23 | Chart：`BarMark` / `LineMark` 的 `x`、`y` 值类型必须符合 `Plottable`（数值、`Date`、`String`……），`ClosedRange` 不行。并排柱写「数值 x 偏移 + `width: .fixed(n)`」。 |
| 24 | `let t = Task { [weak self] in await self?.foo() }` 的闭包返回类型是 `Void?`，这样的 `t` 存不进 `Task<Void, Never>?`。闭包里写成 `_ = await self?.foo()`。 |
| 25 | 调用工程里的 async 接口（如 `app.api.data(…)`）必须 `await`；`.frame(alignment:)` 要的是 `Alignment`（`.leading` / `.trailing`），不是 `HorizontalAlignment`；`strokeBorder` 是 `InsettableShape` 的方法，返回形状的属性要声明成 `some InsettableShape`。 |
| 26 | **SDK 里的名字先查再用**（本工程不能本地编译，写错要等一轮 CI 才知道）：图片属性的键是 `kCGImageProperty*` 一族（宽度 `kCGImagePropertyPixelWidth`），`kCGImageSource*` 一族只有缩略图选项；`HTTPCookieStorage` 删 Cookie 用 `deleteCookie(_:)`。已经编译通过的写法不要顺手改。 |
| 27 | **字符串里插值整数一律写 `\(String(…))`**（`.count`、年份、笔数……）。`Text("…\(year)…")`、`navigationTitle`、`confirmationDialog` 的字符串都按千分位格式化整数，会显示成「我们的 2,026」。`check_swift.py` 按写法拦：`.count`、`Int(…)`、名字里有 year / count / total / usage / days / line 等。 |
| 28 | **比一个图标宽的自定义控件放导航栏中间（`ToolbarItem(placement: .principal)`），不放左上角**。右侧有 3–4 个按钮时左上角只有 80 多 pt，`‹ 12月 ›` 这种胶囊会被压扁，文字成空白。中间放了控件，页面标题就不再显示。 |
| 29 | **多条 `AreaMark` 默认会堆叠**（两位成员的体重面积叠在一起）。每个系列写 `AreaMark(x:y:series: .value("系列", id), stacking: .unstacked)`。 |
| 30 | **`@Sendable` 的闭包里不能调用 `@MainActor` 的函数 / 方法**（2026-12-15，运行 49502800211）。`PhotosPicker(selection:matching:) { … }` 的 label 闭包类型是 `@Sendable () -> Label`，不继承主线程隔离；在里面调用主线程隔离的函数会报 `non-Sendable 'some View'-typed result can not be returned from main actor-isolated … to nonisolated context`。普通的 `@ViewBuilder () -> Content` 闭包（`Button` 的 label、`swipeActions`、`contextMenu`、`PanelCard` 等）会继承主线程隔离，不受影响。给这类闭包用的样式抽成**不加 `@MainActor` 的文件级函数**（只拼视图、不访问 Model 即可），或写成一个小的 `View` 结构体。闭包参数的类型以 Apple 文档为准，拿不准先查 `developer.apple.com/tutorials/data/documentation/<路径>.json` 里的声明。 |
| 31 | **金额类图表的 Y 轴刻度只能用 `ChartStyle.amountTicks(min:max:baselineAtZero:maxIntervals:)`，刻度文字用 `ChartStyle.axisAmountLabel(_:step:)`**（2026-12-15，用户真机截图）。`niceRangeTicks` 是体重图的小量级步长表（最大到 100），分类走势误用它，月峰值近万元时算出 107 个刻度糊成一团。不要给 `AxisMarks(values:)` 传不限制个数的刻度数组；`niceAxisTicks` 已删除。 |
| 32 | **四类检查脚本查不出来的编译错误**（2026-12-20，运行 #56，提交 `90c0936` 的代码复查整改带进来 9 处）。① `guard let detail, …` 的简写绑定的是**局部常量**，后面写 `detail = …` 改的是局部副本（报 `cannot assign to value: 'detail' is a 'let' constant`），要改属性就写 `self.detail = …`；② `PanelCard` 的 `action` 是泛型 `Action: View`，不能传 `any View` / `AnyView`——要在「有 / 没有操作」之间切换，把包它的方法写成泛型 `func card<Action: View>(action: Action?)`，没有操作时传 `Optional<EmptyView>.none`；③ 文件内 `private` 的类型不能直接用在内部类型的存储属性上（报 `property must be declared fileprivate because its type uses a private type`），给属性加 `fileprivate`，或把类型改成 internal；④ 可选值传给非可选参数前先解包（`if …, let entryType, …`），`categories(of:)`、`preferredCategory(_:)` 收的都是 `EntryType`；⑤ 单元测试里写 `#expect(try …)` / `#require(try …)`，**所在的测试函数必须声明 `throws`**（`func x() throws { … }`），否则宏展开处报 `errors thrown from here are not handled`、整个测试目标编译失败（2026-12-20 运行 #57）；不想让测试函数 `throws` 就写 `#expect(throws: E.self) { try … }` 或先 `try?`。`check_swift.py` 会拦⑤。 |
| 33 | **单元测试在 CI 里是真跑的（模拟器、阻塞发布），断言必须对着实现逐条推演**（2026-12-20 运行 #58，174 个测试里 6 个失败，都是没在本地跑过的测试）。踩到的四种：① 被测结构加了字段（`NoteSegment.index`）后，旧断言里的字面量要跟着补；② 输入数据写错（`"…\reven: …"` 少了 t，不是 `event:` 行），或者和自己的桩矛盾（第一轮本该全部失败，闭包却放行）；③ 断言凭印象写常数（`Decimal.greatestFiniteMagnitude` 在 Foundation 里是 128 位全 1 尾数 × 10¹²⁷，不是 2⁹⁶ − 1）——跟着被测值的描述串走，别写死；④ 断言的是旧契约（失败卡「满即停止」在 `90c0936` 改成了轮换，见 `specs/A5-stores.md`）。本地跑不了测试时，先用 Python 把被测逻辑镜像一遍核对期望，再写断言。 |
| 34 | **版本号由 CI 自动递增，不要手动改小**（2026-12-20，用户要求「每次打包成功后版本号加 1」）：**只改 CI / 工具 / 测试 / 文档的提交不用带跳过构建的标记**（2026-12-23，用户要求）：它们照样编译、跑单测、截图（验证这些改动本身），但工作流里的 `changes` 任务会发现安装包不会变，于是不发版、不递增版本号。判断按改动文件的路径：`tools/`、`.github/`、`docs/`、`Design/`、`FamilyBillsTests/`、`FamilyBillsUITests/`、`FamilyBills/App/UITestFixtures+Generated.swift`、Markdown、`.gitignore`；不在清单上的一律算 App 改动（宁可多发一个版本）。改了 App 代码的构建发版之后，CI 把 `project.yml` 的 `MARKETING_VERSION` 补丁号加 1、`CURRENT_PROJECT_VERSION` 加 1，并把提交（`chore(release): … [skip ci]`，由 `github-actions[bot]` 推送）推回 `main`——所以发版之后本地要先 `git pull` / `fetch` 才能继续推送。递增做在最新的 `main` 上：`main` 上的版本已经不是这次发出去的那个（手工补过递增、或前一次构建已经递增过）就不动。要发大版本，手动把 `MARKETING_VERSION` 改成 `1.1.0` / `2.0.0` 再推送，之后的构建从那里继续递增。每个版本同时发布到 `v<版本号>` Release（内容固定）和固定地址的 `latest`（原地更新）。 |
| 35 | **提交信息的标题和正文里都不要出现「跳过构建」的标记**（方括号里的 `skip ci` / `ci skip` / `no ci` / `skip actions` / `actions skip` 五种写法，以及结尾的 `skip-checks: true` 尾注）：GitHub 只要看到就不为这次推送触发 `push` / `pull_request` 工作流，在正文里解释机制时原样写出来也算（2026-12-21，提交 `70a1f89` 因此没跑构建，白等了 45 分钟）。提交前跑 `python -I -X utf8 tools/check_commit_msg.py <提交信息文件>`；要描述这个机制就写「跳过构建的标记」，别把标记原样写进提交信息。CI 自己推的版本递增提交是故意带标记的，那个不用管。 |
| 36 | **改了界面就看 CI 截图，不要只凭编译通过交付**（2026-12-21，用户要求界面问题由协调者自己看图核对；截图任务已恢复）：推送后等 `UI screenshots` 任务结束，`python -I -X utf8 tools/ci_fetch_screens.py` 取图到 `.ci-screens/<提交号>`，用 `python -I tools/contact_sheet.py` 拼图通览，再放大可疑的几张。`logs/uitest.log` 里出现「截图假数据没有这个接口」，要去 `tools/gen_uitest_fixtures.py` 补路由（生成文件不要手改）。新增页面 / 弹层要往 `FamilyBillsUITests/ScreenshotTests.swift` 的场景表里加。**取图后先看 `SOURCE.txt`**：`tests:` 不是 `success`，或者 `count:` 比上一批少了一大截，先看 `logs/ui-test.log` 的末尾再下结论（截图任务不因为测试方法失败而标红）。**小屏和超大字号的场景（2026-12-24 起）**：`small-*` 是在另一台更窄的 iPhone 模拟器上截的（`tools/pick_simulator.py --small`；没有比主机型更窄的机型时整组跳过，`SOURCE.txt` 的 `small:` 一行记着那一轮的结论、`devices:` 一行记着两台机型——「最窄」只是相对主机型而言：2026-12-24 的 xcode-27 镜像里主机型是 440pt 的 iPhone 18 Pro Max，挑到的最窄机型是 402pt 的 iPhone 18 Pro——只窄约 9%，没有 SE / mini 那种真正的小屏手机；两台机型的名字看 `devices:` 这一行），`ax-*` 是辅助功能字号里最大的一档 AX5（UIKit 的启动参数 `-UIPreferredContentSizeCategoryName UICTContentSizeCategoryAccessibilityXXXL`，只作用于那一次启动，App 代码不用管）。改了排布（尤其是换成流式 / 自适应布局）的页面，把这几张一起看了再交付；要加页面就往 `ScreenshotTests.swift` 的 `largeTextScenes` / `smallScenes` 里加。 |
| 37 | **图表 X 轴的标签不要用 `.chartXAxis` 里的 `AxisValueLabel`，用透明 `RuleMark(x:)` 的底部注释**（2026-12-22，运行 #71 / #72 / #74 的截图逐像素量的）。连续数值轴的系统标签是从刻度处起向右排、左对齐的：标签左缘在刻度右侧约 5pt，文字多宽都不变，`anchor: .top` 对横向排布没有任何作用（Apple 文档：`centered` 参数「离散数据默认 true、连续数据默认 false」）；超出图表边界的标签整条不显示（分类走势抽屉没有「12」，体重图没有当天的日期）。写法照 `02-DESIGN-SYSTEM.md` §5 的图表配方 (a)(b) 和四个图表（`TrendChartView`、`CategoryTrendSheet`、`NetWorthView`、`WeightTrendCard`）：每个刻度一条 `RuleMark(x:).foregroundStyle(Color.clear)`，标签挂 `.annotation(position: .bottom, alignment: .center, spacing: ChartStyle.xLabelSpacing, overflowResolution: .init(x: .disabled, y: .disabled))` 上，`.chartXAxis(.hidden)`，`.chartPlotStyle { plotArea in plotArea.padding(.bottom, ChartStyle.xLabelAreaHeight) }` 留出标签行。`overflowResolution` 要显式关掉（iOS 17 起的参数，默认的自动处理会调整超出绘图区的注释）。间距取 9pt 是有意的：净资产、体重图第一个刻度离绘图区左边缘不到半个标签宽，标签会探进 Y 轴标签那一列的下方，间距小了会和左下角的刻度挤在一起。Y 轴标签不受影响（系统默认右对齐贴轴）。**改了界面要在新截图里量过、看过才算生效**：`anchor: .top` 那一轮任务书和汇报都写成了「已修复」，实际标签那一行一个像素都没动。 |
| 38 | **从 Web 版移植纯函数（日期、金额、周期之类的计算）时，逐式对照 Web 源文件，两边各跑一遍边界输入再写断言**（2026-12-23，周频「下次扣款日」晚一天）。`RecurringMath.nextDue` 周频分支把 Web 的 `((dayOfWeek - isoToday + 6) % 7) + 1`（`frontend/src/lib/recurring.ts` 的 `nextRecurringDue`）写成了 `((wanted - isoToday) % 7 + 7) % 7 + 1`，多出一天：周二看「每周一」的规则，「下次」是下周二，周期账单页和到期提醒都受影响；原有的单元测试只覆盖了月频和间隔频。Web 源在 `D:\workspace\idea\jizhang\frontend\src`，后端契约在 `D:\workspace\idea\jizhang\backend`。本机跑不了 Swift：日期算法先用 Python 把两边的式子各算一遍（几个固定日期 + 一整年逐日），确认一致再写 `#expect`。 |
| 39 | **截图用的假数据（`tools/gen_uitest_fixtures.py`）要自洽，四条注意**（2026-12-23）：① stub 按「查询参数子集」匹配路由、排在前面的先命中，越具体的越要排前面，最后放一条不带查询条件的兜底（`GET /statistics` 按今年每个月 / 去年同月 / 整年 × 家庭 / 我 / 老婆共 46 条）；② 全局随机数序列的顺序不能动——排在前面的假数据先生成，后面的净资产走势、体重靠的是同一条序列，新造的月份放进 `_IsolatedRNG` 里生成；③ 枚举值以 Swift 模型为准（财务体检的 `level` 只认 `good` / `warn` / `bad` / `unknown`），后端给的清单以 Java 源为准（自动化任务）。④ 「今天」按北京时间取（`SHANGHAI` 时区；App 的 `LedgerDate.today()` 用上海时区，CI 的 runner 是 UTC，凌晨跑截图时两边会差一天）。改完在 `git archive` 的副本上把新旧生成器各跑一遍、逐条对比路由，再写成应用脚本提交；生成文件 `UITestFixtures+Generated.swift` 不要手改。假数据自相矛盾时，看图核对的人会把它当成 App 的问题。 |
| 40 | **截图假数据里「账目之间、账目和其它页面」的对应关系由生成器自检 `story_problems()` 把关，改生成器后必须让它保持通过**（2026-12-23，第三轮逐页复核运行 #82 + 数据扫描）：① 写了备注的账目按备注自己的范围抽金额（`NOTE_AMOUNTS`），不按分类抽——否则会出现「和朋友聚餐 ¥8.01」「共享单车 ¥65.84」；② 退款只退退款日**之前**买的衣服鞋子（「尺码不合适」只配衣服鞋子），报销只报报销日之前 ¥10 以上的打车、停车费——来源用 `spent_before()` 取，日期严格早于退款 / 报销日，人和账户沿用原账目的；③ 优惠券只给随手记的普通支出（¥20 以上、不超过金额的一半）；④ 周期规则里「到期自动记」的扣款每一期都要在账单里（`recurring_entries()`），这些账目的备注在 `FIXED_NOTES` 里：不能当退款 / 报销的来源，也不能挪进回收站；⑤ 结算类的三个收入分类（退款 / 报销回款 / 代垫收回）照后端的全局种子分类，报销到账记在「报销回款」下；应收详情里的回款记录对应账单里的「代垫收回」流水；⑥ 信用卡账单的四个数和卡的余额从账目实算（口径同后端 `AccountService.creditBills`：已出账 =（上个账单日，这个账单日] 的净消费，未出账 = 出账日之后的净消费，已还 = 出账日之后转入这张卡的转账；余额 = −（未还 + 未出账）），转账只列已经到日子的，兜底路由用 `transfer_rows()` 而不是页面列表；⑦ 成句的文案（复盘摘要）按真实数字写：主因在全部分类里找、方向和总支出一致，同向的变化都不明显时说「有涨有跌」，都很小才说「差不多」；标着「净支出」的地方（复盘页的分类异动）用 `category_net()`，不用 `by_category()` 的毛支出。**复现某一批 CI 截图对应的数据，要把「此刻」钉在 CI「Regenerate UI-test fixtures」那一步的北京时间**（今天的账目截止到上一个整点、餐饮的备注按时刻选池子，池子长度一变后面的随机数全变）：在 `git archive` 的副本上import 生成器、把 `now_shanghai` 换成固定时刻、调 `build_routes()`，再用 `dump_routes.py` 的办法把路由倒成 JSON。核对用的事实表从路由 JSON 生成，要列上优惠券合计、账单的四个数这类页面上看得到的数——手写的会错。改完生成器的固定动作：LF / CRLF 两份副本各演练一次、五个检查、边界冒烟（月初月末、跨年、闰日、周一和 15 号撞在一起的日子 × 凌晨 / 上班前 / 深夜）——第 6 轮的冒烟就抓到过「月初转账列表为空」的崩溃。各账户的余额和流水累计并不相等（为了让截图能演示「应急金不足」这类状态，余额是定值），这一点没有改。 |
| 41 | **三处「编译器不管」的坑**（2026-12-23，修截图假数据时查出的 App 问题）：① **SF Symbol 的名字写错不会报编译错**，只在运行时显示成空白——新增 `CategorySymbols` 的映射后，`CategorySymbolsTests` 会在 CI 里逐个核对（`UIImage(systemName:)` 不是 nil）；给后端种子分类加图标时键名照后端的分类种子（`receipt`、`hand-coins`…）。② **`Layout` 协议不是主线程隔离的**（`@preconcurrency protocol Layout: Sendable, Animatable`）：自定义布局（`FlowLayout`）不要标 `@MainActor`，Swift 6 下标了协议见证会报错；长短不一的名字要横排换行用它，不要用等宽的 `LazyVGrid`。③ 从 Web 管理页搬过来的说明文字，如果说的是**服务器端**的行为（推送、定时任务），要写明是服务器端——iPhone 本机的通知是另一套（见 `NotificationTypes`），不写明读起来像两处说法打架。移植 Web 的卡片时，Web 显示真实数值的地方（年度预算卡的百分比）iOS 也显示真实值，不要顺手封顶。④ **嵌套类型的名字不要用 Item / Row 这种常见名字**：`check_types` 的符号表是平的，别处用 `Item` 当泛型参数名时会被它认成这个私有类型，一次报出十几条「private 类型在别的文件里使用」——改成 PlacedItem 这种不重复的名字（`FlowLayout` 里就是这么做的）；`check_usage` 现在认得 `Layout` 类型的尾随闭包（`FlowLayout(spacing: 8) { … }`），这是它的 `callAsFunction`，不是 init 的参数。 |

## 2. Swift 6 写法要点（照抄即可，不要发挥）

```swift
// ✅ 页面模型：依赖通过方法参数传入（@State 初始化时拿不到环境）
@MainActor
@Observable
final class BudgetModel {
    var total = ""
    var isLoading = false
    var loadError = ""
    var successTick = 0
    var errorTick = 0
    @ObservationIgnored private var loadedOnce = false

    func load(_ app: AppModel) async { … }
    func save(_ app: AppModel) async { … }
}

// ✅ 页面（View 结构体必须 @MainActor）
@MainActor
struct BudgetSettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var model = BudgetModel()

    var body: some View {
        Form { /* … */ }
            .navigationTitle(Route.budget.title)
            .navigationBarTitleDisplayMode(.inline)
            .task { await model.load(app) }
            .onChange(of: app.revision) { _, _ in
                Task { await model.reloadIfLoaded(app) }
            }
            .sensoryFeedback(.success, trigger: model.successTick)
            .sensoryFeedback(.error, trigger: model.errorTick)
    }
}

// ✅ 调接口 + 错误处理
func save(_ app: AppModel) async {
    formError = ""
    isSaving = true
    defer { isSaving = false }
    do {
        try await app.services.budgets.save(month: scope, request)
        app.session.invalidateBudget()
        await app.session.loadBudget(force: true)
        successTick += 1
        app.toast.success("默认预算已保存")
    } catch {
        if (error as? APIError)?.isCancelled == true { return }
        errorTick += 1
        formError = APIError.message(error)
    }
}

// ✅ 确认弹层
.confirmationDialog("删除这笔账目？", isPresented: $confirmDelete, titleVisibility: .visible) {
    Button("确认删除", role: .destructive) { Task { await model.remove(app, entry) } }
    Button("保留账目", role: .cancel) {}
} message: {
    Text("\(entry.categoryName) ¥\(Money.format(entry.amount))，删除后不再计入收支统计。")
}

// ✅ 状态三件套
if model.isLoading && model.items.isEmpty {
    SkeletonListView()
} else if let error = model.loadError, model.items.isEmpty {
    AsyncStateView(kind: .error, title: "账单还没加载出来", message: error,
                   actionTitle: "重新加载", action: { Task { await model.load(app) } })
} else if model.items.isEmpty {
    AsyncStateView(kind: .empty, title: "这个范围里还没有记录", message: "换个日期、分类或成员再看看。",
                   actionTitle: "清除筛选", action: { model.resetFilters() })
} else {
    /* 列表 */
}

// ✅ 分页：最后一行出现时加载下一页
List {
    ForEach(model.items) { item in row(item) }
    if model.hasNext {
        Color.clear.frame(height: 1)
            .task { await model.loadMore(app) }
    }
}
.listStyle(.plain)

// ✅ 打开 / 关闭根级 Sheet
Button("记一笔") { app.sheets.present(.editor(.newEntry)) }
Button { app.sheets.replace(with: .editor(.editEntry(entry))) } label: { Text("编辑") }
Button { app.sheets.dismiss() } label: { Image(systemName: "xmark") }   // 根级 Sheet 的关闭按钮

// ✅ 本地 Sheet（某个页面自己弹出的）
@State private var showForm = false
.sheet(isPresented: $showForm) { AccountFormSheet(account: nil) }      // 内部用 @Environment(\.dismiss)

// ✅ 循环等待（轮询）：放在 .task { } 里，视图消失时自动取消；不要用 Timer
while !Task.isCancelled {
    try? await Task.sleep(for: .seconds(30))
    await sync(app)
}
```

**易错点**

* `Decimal`：比较 `<` `==`、加减乘都可直接用；转 `Double` 用 `doubleValue`；**不要** `Decimal(someDouble)`。
* `String` 拼接里有可选项：先 `?? ""`。`Int` → `String(n)`；字符串插值里的整数也一样，写成 `\(String(n))`（规则 27）。
* `onChange(of:) { oldValue, newValue in }`（两个参数）；`.task(id:)` 首次出现也会执行——需要「仅变化时刷新」用 `onChange`。
* `List` 里不要嵌套 `ScrollView`；长表单用 `Form` + `Section`。
* **View 结构体里的辅助方法**（`private func` / `private var …: some View`）：所在结构体已标 `@MainActor` 即可；文件级的自由函数若访问 `AppModel` / Model，必须标 `@MainActor func`。
* 纯数据的辅助类型（`struct ChartPoint`、`enum SortMode` 等）不加 `@MainActor`（它们要能被随意构造与比较）。
* **异步闭包**类型的属性 / 参数必须写成 `@MainActor (…) async throws -> Void`（在主线程上下文创建的闭包转成非隔离的 async 函数类型会「loses global actor」编译失败）；同步闭包 `(() -> Void)?` 不用标。
* `Picker` 的 `selection` 类型必须与每个 `Tag` 一致（可选值用 0 之类的哨兵再映射）。
* 闭包里调用模型方法：`Task { await model.load(app) }`（主线程继承，不需要再写 `@MainActor in`）。
* 枚举 `switch` 必须穷举（加 `default` 或逐个 case 并 `return`）。
* 不用 `switch` 表达式、`if` 表达式等新语法糖；不用宏；不用 `Regex` 字面量（需要正则用 `NSRegularExpression` 或 `range(of:options:.regularExpression)`）。
* 日期 ↔ 字符串只走 `LedgerDate`；金额格式化只走 `Money`。

## 3. 根级 Sheet 的返回约定

| 你要做的 | 写法 |
| --- | --- |
| 关闭当前根级 Sheet | `app.sheets.dismiss()` |
| 关闭当前并打开另一个根级 Sheet | `app.sheets.replace(with: …)` |
| 关闭并跳到某页面 | `app.sheets.dismissAll(); app.router.open(.receivables)` |
| 写操作成功 | `app.dataChanged(entry?)`（列表 / 统计会自动重载） |

## 4. 完成前自检（逐项执行，结果写进汇报）

1. 在仓库根目录运行 `python -I tools/check_swift.py --only <你的目录名>`（可多次换关键字），**ERROR 必须清零**；`[MISS]` 里属于你负责的类型也必须为 0。
2. 逐个文件**从头到尾通读一遍**：括号配对、`var/let` 拼写、参数标签、`return` 路径。
3. 对你用到的每个契约符号，`Grep` 真实源码确认名称与参数标签一致（`app.`、`Theme.`、`Money.`、`LedgerDate.`、组件 init）。
4. 在仓库根目录运行 `python -I tools/check_usage.py --only <你的目录名>`：核对你对 `app.*`、`Theme.*`、枚举 case、组件构造调用的写法与真实声明一致，**问题数必须为 0**（属于别人文件里的问题可忽略）。
5. 对照 `03-MIGRATION-MAP.md` §3 里你负责的小节逐条核对业务规则；无法实现的写明原因。
6. 确认没有创建规格之外的文件、没有改动别人的文件（`Glob` 你的目录）。
7. **检查脚本只是辅助**：它报的问题先对照真实声明判断。确认是脚本误报（不是代码问题）就写进汇报的「不确定的 API」，
   **不要为了过检查换掉设计系统组件或改写调用方式**（例如把 `DateField` 换成裸 `DatePicker`）。`[WARN]` 若确认是误报可保留并在汇报里说明。
8. 在仓库根目录运行 `python -I tools/check_types.py --only <你的目录名>`：它给局部变量、参数、闭包参数做类型推断，
   核对成员是否存在、方法调用的参数标签、`类型名.成员`、init 里存储属性的初始化顺序，**问题数必须为 0**。
   典型它能抓到的错误：`transfer.noteText`（`Transfer` 只有 `note`）、漏写外部参数标签
   （如 `remainingDuration(item, remainingPeriods: n)` 的 `remainingPeriods:`）、`init` 在属性赋初值前调用实例方法。

## 5. 汇报格式（最终回复必须包含）

```text
## 完成情况
- 创建/修改的文件：<相对路径>（<行数> 行）…

## 对外类型（供其它任务引用）
- LedgerModel：init()；func load(_ app: AppModel) async …
- …

## 契约偏差（应为空；有则逐条说明）
- …

## 业务规则自检（03 §3.x）
- [x] …   [ ] 未做：<原因>

## 不确定的 API（请协调者复核）
- …

## 自检结果
- tools/check_swift.py：ERROR 0 / WARN n（列出）/ MISS（仅列出属于本任务的）
- tools/check_usage.py --only <目录>：问题 0
- tools/check_types.py --only <目录>：问题 0
```
