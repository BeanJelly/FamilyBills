import SwiftUI
import UIKit
import UniformTypeIdentifiers

// 任务 B10 · API Token 管理（移植 Web 端 components/TokenManager.vue，嵌入账号与安全页）。
// 新 Token 只显示一次，复制走 UIPasteboard；未复制就再次生成需确认；撤销需确认。
// 列表行：前缀 + 创建时间 / 最近使用或「未使用」；空态指向使用帮助。

@MainActor
@Observable
final class TokenManagerModel {
    var tokens: [TokenRow] = []
    /// 完整 Token 值只在创建响应里出现一次
    var newToken = ""
    var isLoading = false
    var loadError = ""
    var isGenerating = false
    /// 正在撤销的 Token id（非 nil = 撤销进行中，禁止并发第二笔）
    private(set) var revokingID: Int?
    var copied = false
    var successTick = 0
    var errorTick = 0

    /// 竞态守卫：旧一轮 load 不覆盖新一轮结果
    @ObservationIgnored private var generation = 0

    @MainActor func load(_ app: AppModel) async {
        generation += 1
        let request = generation
        isLoading = true
        loadError = ""
        defer {
            if request == generation {
                isLoading = false
            }
        }
        do {
            let list = try await app.services.tokens.list()
            guard request == generation else { return }
            tokens = list
        } catch {
            guard request == generation else { return }
            if (error as? APIError)?.isCancelled == true { return }
            loadError = APIError.message(error)
            errorTick += 1
        }
    }

    @MainActor func generate(_ app: AppModel) async {
        // 与 revoke 互斥：撤销进行中不再生成（生成响应回来可能覆盖掉刚被撤销对象的展示状态）
        guard !isGenerating, revokingID == nil else { return }
        isGenerating = true
        loadError = ""
        defer { isGenerating = false }
        do {
            let result = try await app.services.tokens.create()
            newToken = result.token
            copied = false
            successTick += 1
            await load(app)
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            loadError = APIError.message(error)
            errorTick += 1
        }
    }

    /// 复制高敏 API Token：仅限本机剪贴板（不走通用剪贴板同步到其它设备）且 120 秒后自动过期
    func copyNewToken(_ app: AppModel) {
        UIPasteboard.general.setItems(
            [[UTType.plainText.identifier: newToken]],
            options: [
                .localOnly: true,
                .expirationDate: Date().addingTimeInterval(120),
            ]
        )
        copied = true
        successTick += 1
        app.toast.success("已复制（仅本机有效，2 分钟后自动清除）")
    }

    /// 清掉「仅显示一次」的新 Token 明文（离开页面 / 切后台时调用）：复制状态一并复位，
    /// 下次生成的 Token 重新按「未复制」口径确认
    func clearNewToken() {
        if !newToken.isEmpty {
            newToken = ""
        }
        copied = false
    }

    @MainActor func revoke(_ app: AppModel, _ token: TokenRow) async {
        // 与 generate 互斥：生成进行中不撤销（撤销完成的清理逻辑可能误清刚生成的新 Token）
        guard revokingID == nil, !isGenerating else { return }
        revokingID = token.id
        defer { revokingID = nil }
        do {
            try await app.services.tokens.revoke(id: token.id)
            // 就地移除即可（同通行密钥删除）：不再整表重拉
            tokens.removeAll { $0.id == token.id }
            // 撤销凭证操作发生时顺带清掉「仅显示一次」的新 Token 明文，减少敏感值在内存/界面停留时间。
            // 生成与撤销已互斥：不存在撤销期间又生成了新 Token 被这里误清的情况
            if !newToken.isEmpty {
                newToken = ""
                copied = false
            }
            app.toast.success("已撤销")
            successTick += 1
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            loadError = APIError.message(error)
            errorTick += 1
        }
    }
}

@MainActor
struct TokenManagerView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    @State private var model = TokenManagerModel()
    @State private var showRegenerateConfirm = false
    @State private var revokeTarget: TokenRow?

    var body: some View {
        Section {
            headerRow
            if !model.newToken.isEmpty {
                newTokenArea
            }
            contentRows
        }
        .task {
            await model.load(app)
        }
        // 新 Token 明文只在用户正盯着这个页面时存在：离开页面 / 切后台立即清掉（复制状态一并复位），
        // 复制必须走 copyNewToken（localOnly + 120 秒过期），不提供可长按选择的原文
        .onDisappear {
            model.clearNewToken()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                model.clearNewToken()
            }
        }
        .confirmationDialog("当前 Token 已保存？", isPresented: $showRegenerateConfirm, titleVisibility: .visible) {
            Button("已保存，继续生成") {
                Task { await model.generate(app) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("生成新 Token 后，这里将不再显示当前凭证。请确认已复制或手动保存。")
        }
        .confirmationDialog("撤销此 Token？", isPresented: revokePresented, titleVisibility: .visible) {
            Button("撤销", role: .destructive) {
                if let target = revokeTarget {
                    Task { await model.revoke(app, target) }
                }
                revokeTarget = nil
            }
            Button("取消", role: .cancel) {
                revokeTarget = nil
            }
        } message: {
            Text("使用此 Token 的快捷指令将无法继续记账。")
        }
        .sensoryFeedback(.success, trigger: model.successTick)
        .sensoryFeedback(.error, trigger: model.errorTick)
    }

    // MARK: - 弹层绑定与入口

    private var revokePresented: Binding<Bool> {
        Binding(
            get: { revokeTarget != nil },
            set: { if !$0 { revokeTarget = nil } }
        )
    }

    /// 未复制就再点「生成」→ 先确认已保存（同 Web 端 newToken && !copied）
    private func generateTapped() {
        if !model.newToken.isEmpty && !model.copied {
            showRegenerateConfirm = true
        } else {
            Task { await model.generate(app) }
        }
    }

    // MARK: - 标题行

    private var headerRow: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("API Token")
                    .font(.headline)
                    .foregroundStyle(Theme.textHeading)
                Text("iOS 快捷指令等外部工具的访问凭证")
                    .font(.caption)
                    .foregroundStyle(Theme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Button {
                generateTapped()
            } label: {
                HStack(spacing: 6) {
                    if model.isGenerating {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Image(systemName: "plus")
                    Text(model.isGenerating ? "生成中…" : "生成")
                        .font(.subheadline.weight(.semibold))
                }
            }
            .buttonStyle(.glass)
            .disabled(model.isGenerating || model.isLoading || model.revokingID != nil)
            .accessibilityLabel("生成 Token")
        }
        .padding(.vertical, 4)
    }

    // MARK: - 新 Token（仅显示一次）

    private var newTokenArea: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("请立即复制保存（仅显示一次）：")
                .font(.footnote)
                .foregroundStyle(Theme.textMuted)
            HStack(alignment: .center, spacing: 8) {
                Text(model.newToken)
                    .font(.footnote)
                    .monospaced()
                    .foregroundStyle(Theme.text)
                    .privacyRedacted()
                    // 不开 textSelection：复制必须走右侧按钮（localOnly + 120 秒过期），
                    // 避免长按选择绕过剪贴板过期策略把长期有效的 Token 带进通用剪贴板
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button {
                    model.copyNewToken(app)
                } label: {
                    Image(systemName: model.copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 15, weight: .medium))
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(model.copied ? Theme.primary : Theme.textSecondary)
                .accessibilityLabel("复制 Token")
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Theme.chipRadius)
                    .fill(Theme.insetBackground)
            )
        }
        .padding(.vertical, 2)
    }

    // MARK: - 列表 / 状态

    @ViewBuilder
    private var contentRows: some View {
        if model.isLoading && model.tokens.isEmpty && model.loadError.isEmpty {
            SkeletonListView(rows: 2)
        } else if model.tokens.isEmpty {
            if !model.loadError.isEmpty {
                ErrorBanner(message: model.loadError,
                            actionTitle: "重新加载",
                            action: {
                                Task { await model.load(app) }
                            })
            } else {
                Text("还没有 Token。生成后可在 iPhone 快捷指令中使用，配置方法见使用帮助。")
                    .font(.footnote)
                    .foregroundStyle(Theme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            // 有列表时错误以提示条叠加在列表上方，不再整段替换掉列表
            if !model.loadError.isEmpty {
                ErrorBanner(message: model.loadError)
            }
            ForEach(model.tokens) { token in
                tokenRow(token)
            }
        }
    }

    private func tokenRow(_ token: TokenRow) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(token.tokenPrefix + "…")
                    .font(.footnote.weight(.semibold))
                    .monospaced()
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                Text(tokenMeta(token))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(Theme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button {
                revokeTarget = token
            } label: {
                if model.revokingID == token.id {
                    ProgressView()
                        .controlSize(.small)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                } else {
                    Image(systemName: "trash")
                        .font(.system(size: 14, weight: .medium))
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.danger)
            .disabled(model.revokingID != nil || model.isGenerating)
            .accessibilityLabel("撤销 Token " + token.tokenPrefix)
        }
        .padding(.vertical, 2)
    }

    /// 创建于 {时间} / 最近使用 {时间} 或 未使用（同 Web 端 <br /> 分行）
    private func tokenMeta(_ token: TokenRow) -> String {
        var text = "创建于 " + LedgerDate.timestamp(token.createdAt)
        if let lastUsedAt = token.lastUsedAt {
            text += "\n" + "最近使用 " + LedgerDate.timestamp(lastUsedAt)
        } else {
            text += "\n" + "未使用"
        }
        return text
    }
}
