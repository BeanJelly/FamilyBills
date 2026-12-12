import SwiftUI

// 任务 A4 · 隐私打码（docs/01c-CONTRACT-APP.md §6「隐私模式」）
// app.settings.privacyOn 开启时：金额 / 敏感文字替换为占位（redacted .placeholder），并对读屏隐藏。
// 注意：必须用 .placeholder —— .privacy 只对小组件 / 常亮屏生效，普通 App 视图里不产生视觉打码。

private struct PrivacyRedactedModifier: ViewModifier {
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        content
            .redacted(reason: app.settings.privacyOn ? .placeholder : [])
            .accessibilityHidden(app.settings.privacyOn)
    }
}

extension View {
    /// 隐私模式开启时把内容替换为占位（redacted），并对读屏隐藏
    func privacyRedacted() -> some View {
        modifier(PrivacyRedactedModifier())
    }
}
