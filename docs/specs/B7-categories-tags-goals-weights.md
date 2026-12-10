# 任务 B7 · 分类管理 / 标签管理 / 储蓄目标 / 体重记录

项目根目录：`D:\workspace\idea\familyBills`（iOS 应用 FamilyBills；源码根 `FamilyBills/`）
Web 源（只读参考，**逐段移植对象**）：`D:\workspace\idea\jizhang\frontend\src\components\{CategoryManager,GoalSettingsView 之外的 WeightManager}.vue`、
`views\settings\{GoalSettingsView,WeightSettingsView,TagsSettingsView}.vue`、`components\CategoryManager.vue`、`components/WeightManager.vue`

## 必读（按顺序）

1. `docs/04-WORKER-RULES.md`（全文）
2. `docs/02-DESIGN-SYSTEM.md`（全文——体重趋势用 **§5 图表配方 (b)**）
3. `docs/03-MIGRATION-MAP.md` §2、**§3.7**（你的业务规则清单）
4. `docs/01c-CONTRACT-APP.md` §2–§4（`Route`、`AppModel`）
5. `docs/01b-CONTRACT-CORE.md` §1.1–§1.2、§3.2、§3.7、§4.1（`EntryService` 的分类 / 标签、`SavingsService`、`WeightService`、`SessionStore.setCategories`）
6. `docs/01a-CONTRACT-MODELS.md` §3、§9、§10、§11（`Category`、`TagOption`、`Recurring`、`SavingsGoal`、`WeightItem`、`BodyProfile`）
7. 上面列出的 Web 源
8. **真实源码**：`FamilyBills/Core/**`、`FamilyBills/DesignSystem/**`、`FamilyBills/App/**`

## 目标

「我的」下的四个设置页：分类、标签、储蓄目标、体重记录。

## 你负责的文件（只能创建这些）

| 文件 | 内容 |
| --- | --- |
| `FamilyBills/Features/Categories/CategorySettingsView.swift` | `CategorySettingsView` + `CategoriesModel` |
| `FamilyBills/Features/Categories/CategoryFormSheet.swift` | `CategoryFormSheet(editing: Category?, type: EntryType)` + `CategoryFormModel` |
| `FamilyBills/Features/Tags/TagsSettingsView.swift` | `TagsSettingsView` + `TagsModel` |
| `FamilyBills/Features/Goals/GoalSettingsView.swift` | `GoalSettingsView` + `GoalsModel` |
| `FamilyBills/Features/Goals/GoalFormSheet.swift` | `GoalFormSheet(goal: SavingsGoal?)` + `GoalFormModel` |
| `FamilyBills/Features/Weights/WeightSettingsView.swift` | `WeightSettingsView` + `WeightsModel` |

## 分类管理 `CategorySettingsView`（`CategoryManager.vue`）

* `.navigationTitle("分类管理")`；`task`：`await app.session.loadCategories(force: true)`（失败 → 错误 + 重试）。
* 两个分组：「支出分类（n 个）」+「添加」、「收入分类（n 个）」+「添加」；每组是分类 chip 网格（`CategoryIconView(name:color:size: 16)` + 名称，
  预置分类 `Theme.panel` 底 + `Theme.border` 描边；自定义分类 `Theme.subtleBackground` 底）。
  * 点击**自定义**分类（`familyId != nil`）→ 本地 Sheet `CategoryFormSheet(editing:category, type:)`；预置分类不可改。
  * 自定义分类长按 / 侧滑：删除（确认「删除自定义分类？/「{name}」将被移除。已被账目使用的分类无法删除。」→ `deleteCategory`；
    `CATEGORY_IN_USE` → toast「该分类已被账目使用，无法删除」；成功「已删除」）。
* 收入分类为空：「还没有收入分类。点右上「添加」，把工资、奖金这类收入来源加进来。」
* **CategoryFormSheet**：名称（≤ 24，占位「如：宠物、咖啡」）、（新建时）「类型：支出 / 收入」、图标选择（20 个，见 `02 §6.3` 映射表里的键，
  每个按钮 `.accessibilityLabel("图标：餐具")`…）、色板（14 色，色块圆点 + 选中描边，`.accessibilityLabel("颜色：陶土")`…）、取消 / 保存。
  图标键与中文名、色板与色名照 `CategoryManager.vue` 的 `ICONS / ICON_LABELS / COLORS / COLOR_LABELS`。
  成功 toast「分类已更新 / 分类已添加」→ `app.session.loadCategories(force: true)` + `app.dataChanged()`。

## 标签管理 `TagsSettingsView`（`TagsSettingsView.vue`）

* `.navigationTitle("标签管理")`；`PanelCard`（`tag` 图标 + 「标签」+「来自账目备注里的 #词 · {家庭名}」）+ 说明「记账时在备注里写 #标签 即自动归集（如「#装修 买了灯」）。
  重命名会同步改写相关账目备注；删除只摘除井号词，不动账目。」
* 列表：`#{name}` + 「{usage} 笔账目」；右侧「重命名」（铅笔）/「删除」按钮。重命名 = 行内变成输入框（`TextField`，回车提交，「保存」「取消」）：
  去掉前导 `#` / `＃`；空或未变 → 取消；> 20 字或含空格 / 井号 → toast「标签名需 1–20 个字符，不含空格或井号」；成功「已重命名，相关账目备注已更新」+ `usage.track(.tagManage)` + 重载。
  删除确认「删除标签「{name}」？/ 将从 {usage} 笔账目的备注里摘除 #{name}（账目本身不受影响）。」→「标签已删除」。
* 空态「还没有在用的标签。先去记账时在备注里加上 #标签 试试。」

## 储蓄目标 `GoalSettingsView`（`GoalSettingsView.vue`）

* `.navigationTitle("储蓄目标")`；`PanelCard`（`bankdollarsign`… 用 `piggy.bank` 图标 + 「储蓄目标」+「共同存钱的小目标，记进度不动钱」）+ 右上「新建目标」；
  说明「只在这里记「为这个目标存了多少」作为进度追踪；真正的资金移动（比如转去储蓄卡）请照常用「转账」记账，两边互不影响。」
* 目标项（未归档）：名称（「已达成」chip）+ 编辑 / 归档按钮；进度条（达成时金色渐变）；「¥已存 / ¥目标 · pct%」；目标日期（「目标日期 M 月 D 日 · 还有 n 天 / · 已到期」）；
  「目标已达成，继续存入也照常累计。」；备注；「记一笔存入」+「存入历史（n）」。
  * 内联存入表单：金额、日期（`DateField`，≤ 今天）、备注 → `contribute` → 用返回的目标替换列表项 → toast「已存入，离目标更近一步」。
  * 历史：每条 日期 · ¥金额 · 备注 · 记录人；「撤销」（确认「撤销这笔存入？/ 撤销后目标进度会相应减少。」→ `removeContribution`）。
  * 归档确认「归档「{name}」？/ 归档后从主列表移除，可在「已归档」中查看与恢复。」；彻底删除（仅归档态）确认文案含已存金额合计 → `deleteGoal`。
* 「已归档（n）」分组：名称 + 已存 / 目标 + 「删除」「恢复」。
* 空态 + 「定第一个目标」；**GoalFormSheet**：目标名称（≤ 40）、目标金额、目标日期（选填，≥ 今天）、备注（选填）；校验文案见 Web。

## 体重记录 `WeightSettingsView`（`WeightManager.vue`）

* `.navigationTitle("体重记录")`；`task`：`weights.list()`；错误态 / 骨架。
* **关键指标**：每位有记录的成员一张卡：昵称、变化（`−x kg` 绿 / `+x kg` 红 /「持平」）、起始 / 当前（大字 + 日期）/ 体脂（等级色）。
* **记录卡**：体重（kg，20–500）+ 记录日期（默认今天，可补记，≤ 今天）+「记下」；提示「重记同一天直接覆盖；改日期可补记历史」；
  成功 toast「已记录 · 体脂 x%」或「已记录」；默认体重 = 上次记录值。
* **身体档案**（`DisclosureGroup`，首次加载：已设档案收起、未设展开）：摘要「{身高}cm · 男/女 · {年龄} 岁」或「去设置，解锁体脂率」；
  说明「体脂率按身高·性别·年龄估算（Deurenberg 公式），每次记体重自动计算」；身高（80–250）/ 性别 Picker / 年龄（10–100）+ 保存 / 更新；
  「修改档案后，历史记录会按新档案重新计算体脂率。」
* **趋势**：`Chart`（配方 (b)）每位成员一条折线（颜色按序号 `Theme.memberOwner` / `Theme.memberPartner`；x = 该成员记录按日期升序的序号；
  x 轴标签取去重日期，间隔标注）；仅 1 天记录时显示预告「已记录 1 天——再记一天，或把之前的体重补记进来，就能看到体重趋势线。」
* **明细**（倒序）：日期 · 昵称 · 「x kg · 体脂 y%」；仅本人记录可删（确认 Sheet「删除这条记录？」）。

## 自检

1. `python -I tools/check_swift.py --only Features/Categories`、`Features/Tags`、`Features/Goals`、`Features/Weights`：`ERROR 0`、`WARN 0`。
2. `[MISS]`：`CategorySettingsView`、`TagsSettingsView`、`GoalSettingsView`、`WeightSettingsView` 为 0。
3. 逐条核对 `03 §3.7`；文案逐字对照。

## 汇报

按 `docs/04-WORKER-RULES.md` §5。
