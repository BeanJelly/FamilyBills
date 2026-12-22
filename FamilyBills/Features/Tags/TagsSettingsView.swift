import SwiftUI

// 任务 B7 · 标签管理（移植 Web 端 views/settings/TagsSettingsView.vue）
// 标签派生自账目备注里的 #词：重命名会改写相关账目备注，删除只把 #词 从备注摘除。
// 行内编辑（点铅笔变输入框，回车提交）保持少弹层。

@MainActor
@Observable
final class TagsModel {
    var tags: [TagOption] = []
    var isLoading = true
    var loadError = ""
    var busy = false
    var errorTick = 0
    var successTick = 0
    /// 已带着最新数据返回时的 tags 版本号：本页写操作后就地重载并同步它，
    /// task(id:) 因 dataChanged 重触发时比对跳过，不再为同一次变更连拉两遍
    @ObservationIgnored private(set) var loadedRevision = -1

    /// 使在途 load 过期（重命名 / 删除后的重拉与旧响应不得互相覆盖）
    @ObservationIgnored private var generation = 0

    @MainActor func load(_ app: AppModel) async {
        generation += 1
        let request = generation
        let targetRevision = app.revisions.tags
        isLoading = true
        loadError = ""
        defer {
            if request == generation {
                isLoading = false
            }
        }
        do {
            let list = try await app.services.entries.tags()
            guard request == generation else { return }
            tags = list
            loadedRevision = targetRevision
        } catch {
            guard request == generation else { return }
            if (error as? APIError)?.isCancelled == true { return }
            errorTick += 1
            loadError = APIError.message(error)
        }
    }

    /// 重命名：去前导 #，空 / 未变 → 取消；越界或含空白 / 井号 → 提示
    @MainActor func rename(_ app: AppModel, _ item: TagOption, draft: String) async -> Bool {
        var name = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.hasPrefix("#") || name.hasPrefix("＃") {
            name.removeFirst()
        }
        if name.isEmpty || name == item.name { return true }  // 空 / 未变 → 直接取消行内编辑（同 Web）
        // 任意位置的空白或井号都拒绝（去前导 # 后中间再来一个 # 的名字服务端也存不干净）
        if name.count > 20 || name.contains(where: { $0.isWhitespace || $0 == "#" || $0 == "＃" }) {
            app.toast.show("标签名需 1–20 个字符，不含空格或井号", style: .warning)
            errorTick += 1
            return false
        }
        guard !busy else { return false }
        busy = true
        defer { busy = false }
        do {
            try await app.services.entries.renameTag(id: item.id, name: name)
            successTick += 1
            app.toast.success("已重命名，相关账目备注已更新")
            app.usage.track(.tagManage)
            app.dataChanged(domains: .tagsAndEntries)
            await load(app)
            return true
        } catch {
            if (error as? APIError)?.isCancelled == true { return false }
            errorTick += 1
            app.toast.error(APIError.message(error))
            return false
        }
    }

    @MainActor func remove(_ app: AppModel, _ item: TagOption) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await app.services.entries.deleteTag(id: item.id)
            successTick += 1
            app.toast.success("标签已删除")
            app.dataChanged(domains: .tagsAndEntries)
            await load(app)
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            errorTick += 1
            app.toast.error(APIError.message(error))
        }
    }
}

@MainActor
struct TagsSettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var model = TagsModel()
    /// 行内编辑中的标签 id（nil = 无；草稿由 TagEditRow 自持，键入只重渲染编辑行）
    @State private var editingID: Int?
    /// 待确认删除的标签
    @State private var deleting: TagOption?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.spacing) {
                PanelCard {
                    VStack(alignment: .leading, spacing: 12) {
                        // 导航栏已有标题，卡内只放说明与列表
                        Text("来自账目备注里的 #词 · " + (app.session.family?.name ?? ""))
                            .font(.caption)
                            .foregroundStyle(Theme.textMuted)
                        Text("记账时在备注里写 #标签 即自动归集（如「#装修 买了灯」）。重命名会同步改写相关账目备注；删除只摘除井号词，不动账目。")
                            .font(.caption)
                            .foregroundStyle(Theme.textMuted)
                            .fixedSize(horizontal: false, vertical: true)
                        Divider()
                        if !model.loadError.isEmpty && model.tags.isEmpty {
                            ErrorBanner(message: model.loadError,
                                        actionTitle: "重试",
                                        action: { Task { await model.load(app) } })
                        } else if model.isLoading && model.tags.isEmpty {
                            // 已有数据时不整页换骨架：刷新失败/加载中保留旧列表
                            SkeletonListView(rows: 4)
                        } else if model.tags.isEmpty {
                            AsyncStateView(kind: .empty,
                                           title: "还没有在用的标签",
                                           message: "先去记账时在备注里加上 #标签 试试。")
                        } else {
                            // 刷新失败但已有数据：顶部横幅给重试，不把旧列表藏掉
                            if !model.loadError.isEmpty {
                                ErrorBanner(message: model.loadError,
                                            actionTitle: "重试",
                                            action: { Task { await model.load(app) } })
                            }
                            // 惰性容器：标签多时只物化可见行
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(model.tags) { item in
                                    row(item)
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
        }
        .background(Theme.pageBackground)
        .contentMargins(.bottom, 96, for: .scrollContent)
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(Route.tags.title)
        .navigationBarTitleDisplayMode(.inline)
        // 标签领域变化（账单页新建标签 / 别处改名）时重拉列表，不再只在进页时加载一次；
        // 本页写操作已就地重载并同步 loadedRevision，重触发直接跳过
        .task(id: app.revisions.tags) {
            guard model.loadedRevision != app.revisions.tags else { return }
            await model.load(app)
        }
        .sensoryFeedback(.success, trigger: model.successTick)
        .sensoryFeedback(.error, trigger: model.errorTick)
        .confirmationDialog(
            deleting.map { "删除标签「\($0.name)」？" } ?? "删除标签？",
            isPresented: Binding(
                get: { deleting != nil },
                set: { if !$0 { deleting = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                if let deleting {
                    Task { await model.remove(app, deleting) }
                }
                self.deleting = nil
            }
            Button("取消", role: .cancel) { deleting = nil }
        } message: {
            if let deleting {
                Text("将从 \(String(deleting.usage)) 笔账目的备注里摘除 #\(deleting.name)（账目本身不受影响）。")
            }
        }
    }

    // MARK: - 行（展示 / 行内编辑）

    @ViewBuilder
    private func row(_ item: TagOption) -> some View {
        Group {
            if editingID == item.id {
                TagEditRow(model: model, item: item) {
                    editingID = nil
                }
            } else {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        // 井号用主色，标签名用标题色，提升辨识度（iOS 26 起弃用 Text + Text，改为插值）
                        Text("\(Text("#").foregroundColor(Theme.primary))\(Text(item.name).foregroundColor(Theme.textHeading))")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Text("\(String(item.usage)) 笔账目")
                            .font(.caption)
                            .foregroundStyle(Theme.textMuted)
                    }
                    Spacer(minLength: 8)
                    HStack(spacing: 2) {
                        Button {
                            editingID = item.id
                        } label: {
                            Image(systemName: "pencil")
                                .font(.subheadline)
                                .foregroundStyle(Theme.textSecondary)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(model.busy)
                        .accessibilityLabel("重命名标签 " + item.name)
                        Button {
                            deleting = item
                        } label: {
                            Image(systemName: "trash")
                                .font(.subheadline)
                                .foregroundStyle(Theme.danger)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(model.busy)
                        .accessibilityLabel("删除标签 " + item.name)
                    }
                }
            }
        }
        .padding(.vertical, 6)
        // 相邻标签行之间的细分隔线（首行不加）
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Theme.borderLight)
                .frame(height: 1)
                .opacity(model.tags.first?.id == item.id ? 0 : 1)
        }
    }
}

/// 行内编辑行：草稿名与焦点由本行自持，键入只重渲染这一行，
/// 不再逐字符重算整张标签卡。出现时自动聚焦（等价原「点铅笔即聚焦」）。
@MainActor
private struct TagEditRow: View {
    let model: TagsModel
    let item: TagOption
    let onCancel: () -> Void

    @Environment(AppModel.self) private var app
    @State private var draft: String
    @FocusState private var focused: Bool

    init(model: TagsModel, item: TagOption, onCancel: @escaping () -> Void) {
        self.model = model
        self.item = item
        self.onCancel = onCancel
        // State 初值只在首次插入时生效，之后键入不会因父级重渲染被重置
        _draft = State(initialValue: item.name)
    }

    var body: some View {
        HStack(spacing: 8) {
            TextField("新标签名", text: Binding(
                get: { draft },
                set: { draft = String($0.prefix(21)) }
            ))
            .font(.body)
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: Theme.chipRadius)
                    .fill(Theme.insetBackground)
            )
            .focused($focused)
            .submitLabel(.done)
            .onSubmit {
                submit()
            }
            Button {
                submit()
            } label: {
                Text("保存")
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Theme.primary)
            .buttonStyle(.plain)
            .disabled(model.busy)
            Button {
                onCancel()
            } label: {
                Text("取消")
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .font(.footnote)
            .foregroundStyle(Theme.textSecondary)
            .buttonStyle(.plain)
        }
        .padding(.vertical, 6)
        .task {
            focused = true
        }
    }

    private func submit() {
        guard !model.busy else { return }
        let name = draft
        Task {
            if await model.rename(app, item, draft: name) {
                onCancel()
            }
        }
    }
}
