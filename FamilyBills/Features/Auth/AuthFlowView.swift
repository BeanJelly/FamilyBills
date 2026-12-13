import SwiftUI

// 任务 A7 · 未登录容器（docs/01c-CONTRACT-APP.md §5）
// 一个 NavigationStack 在 登录 / 注册 / 邀请加入 之间切换；未登录时没有 Tab 页，
// 使用帮助以 Sheet 形式呈现；familybills://join/<token> 深链经 router.pendingJoinToken 直达邀请页。

/// AuthFlow 内部路由（本文件私有）
private enum AuthRoute: Hashable {
    case register
    case join(String)
}

@MainActor struct AuthFlowView: View {
    @Environment(AppModel.self) private var app
    @State private var path: [AuthRoute] = []
    @State private var showHelp = false

    var body: some View {
        NavigationStack(path: $path) {
            LoginView(
                onRegister: {
                    path.append(.register)
                },
                onJoin: { token in
                    path = [AuthRoute.join(token)]
                },
                onHelp: {
                    showHelp = true
                }
            )
            .navigationDestination(for: AuthRoute.self) { route in
                switch route {
                case .register:
                    RegisterView(onBackToLogin: {
                        path = []
                    })
                case .join(let token):
                    JoinView(token: token, embedded: true)
                }
            }
        }
        .task {
            // 公开 features：决定登录页是否展示注册入口
            _ = try? await app.features.get()
        }
        .onChange(of: app.router.pendingJoinToken, initial: true) { _, token in
            guard let token else { return }
            // 消费完立即清掉：避免 Sheet/深链重复投递时再次触发跳转
            app.router.pendingJoinToken = nil
            if path.last != AuthRoute.join(token) {
                path = [AuthRoute.join(token)]
            }
        }
        .sheet(isPresented: $showHelp) {
            NavigationStack {
                HelpView()
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("关闭") {
                                showHelp = false
                            }
                        }
                    }
            }
        }
    }
}
