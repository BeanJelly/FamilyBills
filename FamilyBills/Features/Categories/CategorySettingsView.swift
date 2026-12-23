import SwiftUI

// 任务 B7 · 分类管理（移植 Web 端 components/CategoryManager.vue）
// 两个分组（支出 / 收入）+ 分类 chip 网格；仅自定义分类（familyId != nil）可编辑 / 删除。

/// 分类页模型：自己拉分类拿真实错误（SessionStore.loadCategories 失败是静默的，
/// 只保留旧值）；无缓存且为空 → 错误态 + 重试，有缓存则提示条叠加在列表上
@MainActor
@Observable
final class CategoriesModel {
    var isLoading = false
    private(set) var isDeleting = false
    var loadError = ""
    /// 有缓存可展示、但本次刷新失败（保留旧值）时的提示
    var refreshError = ""
    var successTick = 0
    var errorTick = 0
    @ObservationIgnored private var gate = GenerationGate()
    /// 已带着最新数据返回时记录的 categories 版本号：本页写操作 dataChanged 后
    /// task(id:) 重触发比对它跳过，不再重复拉取
    @ObservationIgnored var loadedRevision = -1

    /// true = 拿到在线新数据且仍是最新一代请求；失败 / 被顶掉 → false（调用方不盖版本号，让 task(id:) 重试）
    @discardableResult
    @MainActor func load(_ app: AppModel) async -> Bool {
        let token = gate.next()
        let targetRevision = app.revisions.categories
        isLoading = true
        loadError = ""
        refreshError = ""
        defer {
            if gate.isCurrent(token) {
                isLoading = false
            }
        }
        do {
            let list = try await app.services.entries.categories()
            guard gate.isCurrent(token) else { return false }
            app.session.setCategories(list)
            loadedRevision = targetRevision
            return true
        } catch {
            guard gate.isCurrent(token) else { return false }
            if (error as? APIError)?.isCancelled == true { return false }
            if app.session.categories.isEmpty {
                loadError = APIError.message(error)
            } else {
                refreshError = "分类刷新失败，当前展示的是最近一次缓存"
            }
            errorTick += 1
            return false
        }
    }

    /// 静默刷新分类列表（删除后调用；失败保留旧值 + 提示，不吞掉删除成功）。
    /// true = 刷新成功
    @discardableResult
    @MainActor func refreshQuietly(_ app: AppModel) async -> Bool {
        let token = gate.next()
        do {
            let list = try await app.services.entries.categories()
            guard gate.isCurrent(token) else { return false }
            app.session.setCategories(list)
            return true
        } catch {
            guard gate.isCurrent(token) else { return false }
            if (error as? APIError)?.isCancelled == true { return false }
            refreshError = "分类列表刷新失败，稍后重新进入本页即可恢复"
            errorTick += 1
            return false
        }
    }

    /// 删除自定义分类；CATEGORY_IN_USE → 专用提示
    @MainActor func remove(_ app: AppModel, _ category: Category) async {
        guard !isDeleting else { return }
        isDeleting = true
        defer { isDeleting = false }
        do {
            try await app.services.entries.deleteCategory(id: category.id)
            successTick += 1
            app.toast.success("已删除")
            // 只有刷新确实拿到新数据才盖版本号：失败时 task(id:) 会重拉（旧列表 + 提示条保留）
            let refreshed = await refreshQuietly(app)
            app.dataChanged(domains: .categories)
            if refreshed {
                loadedRevision = app.revisions.categories
            }
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            errorTick += 1
            if (error as? APIError)?.code == "CATEGORY_IN_USE" {
                app.toast.show("该分类已被账目使用，无法删除", style: .warning)
            } else {
                app.toast.error(APIError.message(error))
            }
        }
    }
}

/// 本地 Sheet 的打开目标（编辑某分类 / 新建某类型）
struct CategoryFormTarget: Identifiable, Hashable {
    let editing: Category?
    let type: EntryType

    var id: String { (editing.map { String($0.id) } ?? "new") + "-" + type.rawValue }
}

@MainActor
struct CategorySettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var model = CategoriesModel()
    @State private var formTarget: CategoryFormTarget?
    /// 待确认删除的分类（确认弹层）
    @State private var deleting: Category?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.spacing) {
                if model.isLoading && app.session.categories.isEmpty {
                    SkeletonListView(rows: 5)
                        .cardSurface()
                } else if !model.loadError.isEmpty && app.session.categories.isEmpty {
                    AsyncStateView(kind: .error, title: "分类还没加载出来", message: model.loadError,
                                   actionTitle: "重试", action: { Task { await model.load(app) } })
                } else {
                    Text("添加自己的分类，比如“宠物”“咖啡”")
                        .font(.caption)
                        .foregroundStyle(Theme.textMuted)
                    if !model.refreshError.isEmpty {
                        ErrorBanner(message: model.refreshError)
                    }
                    section(type: .expense)
                    section(type: .income)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
        }
        .background(Theme.pageBackground)
        .contentMargins(.bottom, 96, for: .scrollContent)
        .navigationTitle(Route.categories.title)
        .navigationBarTitleDisplayMode(.inline)
        // 分类领域变化（识别回填新分类 / 别处增删）时重拉列表；本页写操作已就地刷新并同步版本号，跳过
        .task(id: app.revisions.categories) {
            if model.loadedRevision == app.revisions.categories { return }
            await model.load(app)
        }
        .sensoryFeedback(.success, trigger: model.successTick)
        .sensoryFeedback(.error, trigger: model.errorTick)
        .sheet(item: $formTarget) { target in
            CategoryFormSheet(editing: target.editing, type: target.type)
        }
        .confirmationDialog("删除自定义分类？", isPresented: Binding(
            get: { deleting != nil },
            set: { if !$0 { deleting = nil } }
        ), titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let deleting {
                    Task { await model.remove(app, deleting) }
                }
                self.deleting = nil
            }
            Button("取消", role: .cancel) { deleting = nil }
        } message: {
            if let deleting {
                Text("「\(deleting.name)」将被移除。已被账目使用的分类无法删除。")
            }
        }
    }

    // MARK: - 分组（独立 PanelCard：标题 + 个数 + 添加 + chip 流式排布）

    @ViewBuilder
    private func section(type: EntryType) -> some View {
        let list = app.session.categories(of: type)
        PanelCard(title: type == .expense ? "支出分类" : "收入分类",
                  caption: "\(String(list.count)) 个",
                  action: addButton(type: type)) {
            // 按内容宽度排、排不下换行：系统分类的名字有两个字的也有四个字的（「报销回款」「投资收益」），
            // 以前的等宽网格放不下，四个字的被截成「报…」
            FlowLayout(spacing: 8) {
                ForEach(list) { category in
                    chip(category)
                }
            }
            if type == .income && list.isEmpty {
                Text("还没有收入分类。点右上「添加」，把工资、奖金这类收入来源加进来。")
                    .font(.caption)
                    .foregroundStyle(Theme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
            }
        }
    }

    private func addButton(type: EntryType) -> some View {
        Button {
            formTarget = CategoryFormTarget(editing: nil, type: type)
        } label: {
            Label("添加", systemImage: "plus")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.primary)
                // 命中区放 label 内部：点空白处也能触发，读屏框与视觉一致
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(type == .expense ? "添加支出分类" : "添加收入分类")
    }

    @ViewBuilder
    private func chip(_ category: Category) -> some View {
        let custom = category.familyId != nil
        Group {
            if custom {
                Button {
                    formTarget = CategoryFormTarget(editing: category, type: category.type)
                } label: {
                    chipLabel(category, custom: true)
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button(role: .destructive) {
                        deleting = category
                    } label: {
                        Label("删除分类", systemImage: "trash")
                    }
                }
                // 长按菜单（contextMenu）对读屏不总是可达：给自定义 chip 一个显式的删除辅助操作
                .accessibilityAction(named: "删除分类") {
                    deleting = category
                }
            } else {
                chipLabel(category, custom: false)
            }
        }
    }

    private func chipLabel(_ category: Category, custom: Bool) -> some View {
        HStack(spacing: 6) {
            CategoryIconView(name: category.icon, color: category.color, size: 14)
            Text(category.name)
                .font(.footnote)
                .foregroundStyle(Theme.text)
                // 名字比一行还长时自己换行，不截断
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
            if custom {
                Spacer(minLength: 4)
                // 可编辑提示：细铅笔，不打扰主信息
                Image(systemName: "pencil")
                    .font(.caption2)
                    .foregroundStyle(Theme.textMuted)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        // 格子按内容宽度排（不再撑满网格的一格）；高度跟着换行后的文字走
        .frame(minHeight: custom ? 44 : nil, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(
            RoundedRectangle(cornerRadius: Theme.chipRadius)
                .fill(custom ? Theme.panel : Theme.subtleBackground)
        )
        // 仅自定义（可编辑）chip 描边；系统 chip 只留底色
        .overlay(
            RoundedRectangle(cornerRadius: Theme.chipRadius)
                .strokeBorder(Theme.border, lineWidth: 1)
                .opacity(custom ? 1 : 0)
        )
    }
}
