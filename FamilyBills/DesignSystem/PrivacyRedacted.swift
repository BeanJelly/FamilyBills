import SwiftUI

// 任务 A4 · 隐私打码（docs/01c-CONTRACT-APP.md §6「隐私模式」）
// app.settings.privacyOn 开启时：金额 / 敏感文字替换为占位（redacted .placeholder），并对读屏隐藏。
// 注意：必须用 .placeholder —— .privacy 只对小组件 / 常亮屏生效，普通 App 视图里不产生视觉打码。

private struct PrivacyRedactedModifier: ViewModifier {
    /// 可选读取：ImageRenderer 导出分享图 / Previews 的环境里没有 AppModel 时取 nil，
    /// 而不是非可选注入缺失直接崩溃（无 AppModel 即无隐私开关，按关闭处理）
    @Environment(AppModel.self) private var app: AppModel?

    @ViewBuilder
    func body(content: Content) -> some View {
        if app?.settings.privacyOn == true {
            // 只在隐私模式开启时叠加打码：不覆写同一视图上已有的 .redacted(reason:) 状态
            //（例如加载占位 pending 的 placeholder 不被清掉）
            content
                .redacted(reason: .placeholder)
                .accessibilityHidden(true)
        } else {
            content
        }
    }
}

extension View {
    /// 隐私模式开启时把内容替换为占位（redacted），并对读屏隐藏
    func privacyRedacted() -> some View {
        modifier(PrivacyRedactedModifier())
    }
}
