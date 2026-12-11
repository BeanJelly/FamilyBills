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

    @MainActor func load(_ app: AppModel) async {
        loadError = ""
        do {
            tags = try await app.services.entries.tags()
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            errorTick += 1
            loadError = APIError.message(error)
        }
        isLoading = false
    }

    /// 重命名：去前导 #，空 / 未变 → 取消；越界或含空白 / 井号 → 提示
    @MainActor func rename(_ app: AppModel, _ item: TagOption, draft: String) async -> Bool {
        var name = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.hasPrefix("#") || name.hasPrefix("＃") {
            name.removeFirst()
        }
        if name.isEmpty || name == item.name { return true }  // 空 / 未变 → 直接取消行内编辑（同 Web）
        if name.count > 20 || name.contains(where: { $0 == " " || $0 == "#" || $0 == "＃" || $0 == "\t" }) {
            app.toast.show("标签名需 1–20 个字符，不含空格或井号", style: .warning)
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
    /// 行内编辑中的标签 id（nil = 无）
    @State private var editingID: Int?
    @State private var editingName = ""
    @FocusState private var editFocused: Bool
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
                        } else if model.isLoading {
                            Text("加载中…")
                                .font(.caption)
                                .foregroundStyle(Theme.textMuted)
                        } else if model.tags.isEmpty {
                            Text("还没有在用的标签。先去记账时在备注里加上 #标签 试试。")
                                .font(.caption)
                                .foregroundStyle(Theme.textMuted)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            VStack(alignment: .leading, spacing: 0) {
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
        .navigationTitle(Route.tags.title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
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
                editRow(item)
            } else {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        // 井号用主色，标签名用标题色，提升辨识度
                        (Text("#").foregroundColor(Theme.primary)
                            + Text(item.name).foregroundColor(Theme.textHeading))
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Text("\(String(item.usage)) 笔账目")
                            .font(.caption)
                            .foregroundStyle(Theme.textMuted)
                    }
                    Spacer(minLength: 8)
                    HStack(spacing: 2) {
                        Button {
                            editingName = item.name
                            editingID = item.id
                            Task { editFocused = true }
                        } label: {
                            Image(systemName: "pencil")
                                .font(.subheadline)
                                .foregroundStyle(Theme.textSecondary)
                        }
                        .buttonStyle(.plain)
                        .frame(minWidth: 44, minHeight: 44)
                        .disabled(model.busy)
                        .accessibilityLabel("重命名标签 " + item.name)
                        Button {
                            deleting = item
                        } label: {
                            Image(systemName: "trash")
                                .font(.subheadline)
                                .foregroundStyle(Theme.danger)
                        }
                        .buttonStyle(.plain)
                        .frame(minWidth: 44, minHeight: 44)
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

    private func editRow(_ item: TagOption) -> some View {
        HStack(spacing: 8) {
            TextField("新标签名", text: Binding(
                get: { editingName },
                set: { editingName = String($0.prefix(21)) }
            ))
            .font(.body)
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: Theme.chipRadius)
                    .fill(Theme.insetBackground)
            )
            .focused($editFocused)
            .submitLabel(.done)
            .onSubmit {
                submitRename(item)
            }
            Button("保存") {
                submitRename(item)
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Theme.primary)
            .buttonStyle(.plain)
            .disabled(model.busy)
            Button("取消") {
                cancelEdit()
            }
            .font(.footnote)
            .foregroundStyle(Theme.textSecondary)
            .buttonStyle(.plain)
        }
        .padding(.vertical, 6)
    }

    private func submitRename(_ item: TagOption) {
        guard !model.busy else { return }
        let draft = editingName
        Task {
            if await model.rename(app, item, draft: draft) {
                cancelEdit()
            }
        }
    }

    private func cancelEdit() {
        editingID = nil
        editingName = ""
        editFocused = false
    }
}
