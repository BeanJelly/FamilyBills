import SwiftUI
import UIKit

// 任务 B10 · 家庭成员与邀请（移植 Web 端 views/settings/FamilySettingsView.vue）。
// 家庭卡：家庭名（创建者可改名）+ 成员列表（金 / 玫头像、自己「我」、共同记账）。
// 邀请区：仅「成员数 < 上限 且 当前用户是创建者」可见；链接可复制 / 系统分享，24 小时有效仅一次。
// 上限来自 GET /features 的 system.familyMaxMembers（缺省 2）。

@MainActor
@Observable
final class FamilySettingsModel {
    /// 家庭人数上限（管理员可在系统管理调整；载入前按服务端默认 2 处理）
    var maxMembers = 2
    var invitation: CreatedInvitation?
    var inviteBusy = false
    var inviteError = ""
    var copied = false
    var successTick = 0
    var errorTick = 0

    @ObservationIgnored private var featuresLoaded = false

    @MainActor func load(_ app: AppModel) async {
        if featuresLoaded { return }
        // 只有拉到 features 才记「已加载」，失败留给下次 task(id:) 重试
        if let features = try? await app.features.get() {
            featuresLoaded = true
            maxMembers = features.system.familyMaxMembers
        }
    }

    /// 生成 / 重新生成邀请（已有时由视图先确认再调用）
    @MainActor func generateInvite(_ app: AppModel) async {
        guard !inviteBusy else { return }
        inviteBusy = true
        inviteError = ""
        defer { inviteBusy = false }
        do {
            invitation = try await app.services.auth.createInvitation()
            copied = false
            successTick += 1
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            inviteError = APIError.message(error)
            errorTick += 1
            // 失败刷新会话（可能是会话过期），吞错（同 Web 端）
            try? await app.session.refresh()
        }
    }

    func copyInviteLink(_ app: AppModel) {
        guard let invitation else { return }
        UIPasteboard.general.string = invitation.url
        copied = true
        app.toast.success("邀请链接已复制")
    }
}

@MainActor
struct FamilySettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var model = FamilySettingsModel()
    // —— 改名 Sheet ——
    @State private var renameOpen = false
    @State private var renameDraft = ""
    @State private var renameError = ""
    @State private var isRenaming = false
    // —— 重新生成邀请确认 ——
    @State private var showRegenerateConfirm = false

    var body: some View {
        List {
            if let family = app.session.family {
                familySection(family)
                inviteSection(family)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(Route.family.title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await model.load(app)
        }
        .sensoryFeedback(.success, trigger: model.successTick)
        .sensoryFeedback(.error, trigger: model.errorTick)
        .sheet(isPresented: $renameOpen) {
            renameSheet
        }
        .confirmationDialog("重新生成邀请？", isPresented: $showRegenerateConfirm, titleVisibility: .visible) {
            Button("确认") {
                Task { await model.generateInvite(app) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("旧邀请链接会立即失效，新链接有效期为 24 小时。")
        }
    }

    // MARK: - 家庭卡

    private func familySection(_ family: Family) -> some View {
        Section {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(family.name)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.textHeading)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    if app.session.isOwner {
                        Text("家庭名称可随时修改")
                            .font(.caption)
                            .foregroundStyle(Theme.textMuted)
                    }
                }
                Spacer(minLength: 8)
                if app.session.isOwner {
                    Button {
                        renameDraft = family.name
                        renameError = ""
                        renameOpen = true
                    } label: {
                        Image(systemName: "pencil")
                            .font(.system(size: 15, weight: .medium))
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.textSecondary)
                    .accessibilityLabel("修改家庭名称")
                }
            }
            .padding(.vertical, 4)
            ForEach(Array(family.members.enumerated()), id: \.element.id) { index, member in
                memberRow(member, family: family, index: index)
            }
        }
    }

    /// 头像（序号 0 金 / 其余玫）+ 昵称（自己加「我」）+ 角色 + 右侧「共同记账」
    private func memberRow(_ member: Member, family: Family, index: Int) -> some View {
        HStack(spacing: 12) {
            AvatarView(name: member.nickname, tone: index == 0 ? .owner : .partner, size: 36)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(member.nickname)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    if member.id == app.session.user?.id {
                        StatusChip("我", background: Theme.primarySoft, foreground: Theme.primary)
                    }
                }
                Text(member.id == family.ownerId ? "家庭创建者" : "家庭成员")
                    .font(.caption)
                    .foregroundStyle(Theme.textMuted)
            }
            Spacer(minLength: 8)
            HStack(spacing: 4) {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .semibold))
                    .accessibilityHidden(true)
                Text("共同记账")
            }
            .font(.caption2)
            .foregroundStyle(Theme.textMuted)
        }
        .padding(.vertical, 3)
        // 分隔线从列表左边缘起画，不再缩进错位
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
    }

    // MARK: - 邀请区 / 满员 / 非创建者

    @ViewBuilder
    private func inviteSection(_ family: Family) -> some View {
        let count = family.members.count
        if count < model.maxMembers && app.session.isOwner {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Text("邀请家人，一起记账")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.textSecondary)
                    Text("对方通过链接创建独立账号，即可共享这个账本（\(String(count)) / \(String(model.maxMembers)) 位成员）。")
                        .font(.footnote)
                        .foregroundStyle(Theme.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    Button {
                        if model.invitation != nil {
                            showRegenerateConfirm = true
                        } else {
                            Task { await model.generateInvite(app) }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            if model.inviteBusy {
                                ProgressView()
                                    .controlSize(.small)
                            }
                            Text(model.inviteBusy ? "正在生成…" : (model.invitation != nil ? "重新生成邀请" : "生成邀请链接"))
                                .font(.body.weight(.semibold))
                                .foregroundStyle(Theme.onPrimary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(Theme.primary)
                    .disabled(model.inviteBusy)
                    if let invitation = model.invitation {
                        invitationResult(invitation)
                    }
                    if !model.inviteError.isEmpty {
                        Text(model.inviteError)
                            .font(.footnote)
                            .foregroundStyle(Theme.danger)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 4)
            }
        } else if count >= model.maxMembers {
            Section {
                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: "checkmark.circle")
                        .foregroundStyle(Theme.textMuted)
                        .accessibilityHidden(true)
                    Text("成员已满员（\(String(count)) 人）。如需扩容，请联系管理员在「系统管理」中调整上限。")
                        .font(.footnote)
                        .foregroundStyle(Theme.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } else if !app.session.isOwner {
            Section {
                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: "checkmark.circle")
                        .foregroundStyle(Theme.textMuted)
                        .accessibilityHidden(true)
                    Text("\(String(count)) 位成员，共同记账。邀请由家庭创建者发起。")
                        .font(.footnote)
                        .foregroundStyle(Theme.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// 链接只读展示 + 复制 / 分享 + 有效期说明
    private func invitationResult(_ invitation: CreatedInvitation) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("邀请链接")
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
            Text(invitation.url)
                .font(.footnote)
                .foregroundStyle(Theme.text)
                .textSelection(.enabled)
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: Theme.chipRadius)
                        .fill(Theme.insetBackground)
                )
            HStack(spacing: 10) {
                Button {
                    model.copyInviteLink(app)
                } label: {
                    Label(model.copied ? "已复制" : "复制链接",
                          systemImage: model.copied ? "checkmark" : "doc.on.doc")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.glass)
                ShareLink(item: invitation.url) {
                    Label("分享", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.glass)
            }
            Text("有效期至 \(LedgerDate.timestamp(invitation.expiresAt))，仅可使用一次。")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(Theme.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 2)
    }

    // MARK: - 改名 Sheet

    private var renameSheet: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("如：我们的小日子", text: $renameDraft)
                        .foregroundStyle(Theme.text)
                        .onChange(of: renameDraft) { _, newValue in
                            if newValue.count > 40 {
                                renameDraft = String(newValue.prefix(40))
                            }
                        }
                } header: {
                    Text("家庭名称")
                } footer: {
                    Text("家庭名须为 1–40 字")
                }
                if !renameError.isEmpty {
                    Section {
                        Text(renameError)
                            .font(.footnote)
                            .foregroundStyle(Theme.danger)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .navigationTitle("修改家庭名称")
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .interactiveDismissDisabled(isRenaming)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        renameOpen = false
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .disabled(isRenaming)
                    .accessibilityLabel("关闭")
                }
            }
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 10) {
                    Button {
                        renameOpen = false
                    } label: {
                        Text("取消")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.glass)
                    .disabled(isRenaming)
                    Button {
                        Task { await submitRename() }
                    } label: {
                        HStack(spacing: 8) {
                            if isRenaming {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(Theme.onPrimary)
                            }
                            Text(isRenaming ? "保存中…" : "保存名称")
                                .foregroundStyle(Theme.onPrimary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(Theme.primary)
                    .disabled(isRenaming)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 8)
                .background(Theme.pageBackground.ignoresSafeArea(edges: .bottom))
                .overlay(alignment: .top) {
                    Rectangle()
                        .fill(Theme.borderLight)
                        .frame(height: 1)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func submitRename() async {
        guard !isRenaming else { return }
        let name = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty || name.count > 40 {
            renameError = "家庭名须为 1–40 字"
            return
        }
        isRenaming = true
        renameError = ""
        defer { isRenaming = false }
        do {
            try await app.services.auth.renameFamily(name: name)
            try await app.session.refresh()
            renameOpen = false
            model.successTick += 1
            app.toast.success("家庭名称已更新")
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            renameError = APIError.message(error)
        }
    }
}
