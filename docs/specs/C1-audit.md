# 任务 C1 · 契约与编译风险审查（全量）

项目根目录：`D:\workspace\idea\familyBills`（iOS 应用 FamilyBills；源码根 `FamilyBills/`）

## 必读（按顺序）

1. `docs/04-WORKER-RULES.md`（全文）
2. `docs/01-ARCHITECTURE.md`、`01a-CONTRACT-MODELS.md`、`01b-CONTRACT-CORE.md`、`01c-CONTRACT-APP.md`、`02-DESIGN-SYSTEM.md`（契约）
3. `docs/00-DEVELOPMENT-PLAN.md`（了解全部任务与状态）

## 目标

全项目第一次（也是唯一一次）「人工编译」：开发机上没有 Xcode，你要用工具 + 通读，把能在本地发现的编译错误与契约不一致**全部找出来并修掉**。
你可以修改 `FamilyBills/` 下的**任何**源码文件（最小改动；不要重写别人的设计）。

## 步骤

### 1. 机器检查（全部清零）

```text
python -I tools/check_swift.py --strict      → ERROR 0 / WARN 0 / MISS 0
python -I tools/check_usage.py               → 问题 0
python -I tools/check_usage.py --types       → 问题 0
```

### 2. 通读审查（逐文件，按下面的清单打勾）

对 `FamilyBills/` 下每个 `.swift` 文件通读一遍，重点核对：

* **隔离与并发**
  * [ ] 所有 View 结构体都是 `@MainActor struct …: View`；`UIViewRepresentable` / `UIViewControllerRepresentable` 包装及其 Coordinator 没有被标 `@MainActor`，其代理方法在非主线程回调时用 `Task { @MainActor in … }` 或 `MainActor.assumeIsolated` 回到主线程。
  * [ ] 所有 `@Observable` 类、Service、`XxxModel` 都是 `@MainActor final class`。
  * [ ] `nonisolated` 上下文（文件级自由函数、`Codable` 的 `init(from:)` / 全局闭包、`Canvas` 的 renderer、`URLSession` 委托）里没有直接访问主线程隔离的成员。
  * [ ] 没有 `Task.detached`、`actor`、`@unchecked Sendable`、`Timer`、`DispatchQueue.main`。
  * [ ] `Task { … }` / `.task { … }` 闭包里对 `self`（结构体 View）的捕获没有造成循环引用或「 escaping closure captures mutating self 」。
* **契约一致**
  * [ ] `RouteDestinationView` / `AppSheetView` / `MainTabView` 用到的视图类型与 init 签名，与各功能文件里的真实声明一致。
  * [ ] 每个 `app.services.xxx.yyy(…)` 的参数标签、返回类型使用正确（例如返回值被忽略的 `-> SavingsGoal` 等加 `_ =` 或使用返回值；`async throws` 调用都有 `try await`）。
  * [ ] 所有 `AppSheet` / `Route` / `EditorMode` 的 `switch` 穷举（含 `default` 或全部 case）。
* **SwiftUI 常见编译错误**
  * [ ] `ForEach` 的数据是 `Identifiable` 或提供了 `id:`；`id` 类型匹配。
  * [ ] `Picker` 的 `selection` 类型与所有 `Tag` 一致（`Int?` 与 `Int` 混用、`String` 与枚举混用）。
  * [ ] `Binding` 的构造处（`Binding(get:set:)`）在结构体里读写的都是 `@State` / `@Binding`，没有对 `let` 常量赋值。
  * [ ] `ViewBuilder` 里没有 `return`、没有空 `if` 分支、没有只含 `let` 的分支。
  * [ ] `some View` 的计算属性 / 函数里最多一个表达式，或多表达式均在 `@ViewBuilder` 下。
  * [ ] `switch` 表达式、`if` 表达式等新语法糖未被使用（若使用了，确认 Swift 6 下可编译；不确定就改写为传统写法）。
  * [ ] 可选值拼接：`String + String?`、插值里的可选值（会被打印成 `Optional(...)` 而不是报错——发现即修）。
  * [ ] `Decimal` 与 `Int` / `Double` 混算（`Decimal * Double` 不合法）。
  * [ ] `NavigationLink(value:)` 所在的 `NavigationStack` 声明了对应的 `navigationDestination(for:)`。
  * [ ] `.toolbar { ToolbarItem(placement: .principal) { … } }` 等放置位置的写法正确；同一视图里没有重复的 `navigationTitle` 冲突。
  * [ ] `.sheet` / `.confirmationDialog` / `.fileImporter` 的绑定变量已声明且唯一。
* **业务规则**：抽查 `03-MIGRATION-MAP.md` §3 每个小节的前 3 条在对应文件里有实现痕迹。

### 3. 修复原则

* 最小改动：能加一个修饰符 / 改一个类型解决，就不要重排代码。
* 改动处加一行注释 `// C1：…` 说明原因。
* 不改契约文档；发现契约本身的错误时在汇报里列出。

## 自检与汇报

重新运行步骤 1 的三条命令，全部为 0；按 `docs/04-WORKER-RULES.md` §5 汇报，并额外列出：

* 「发现并修复的问题」清单（文件:行号、问题、修法）
* 「无法确定、需要在 Xcode 上验证」的清单（尽量短；逐条给出判断依据）
