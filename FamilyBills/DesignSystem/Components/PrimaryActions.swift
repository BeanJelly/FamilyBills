import SwiftUI

// 导航栏右上角的两个常驻操作：「聊天」和「记一笔」。
// 以前是叠在内容上的两个悬浮圆钮，会挡住金额、图表和日期；挪到导航栏是 iOS 的习惯位置。
// 用法（Tab 首页的 toolbar）：
//     ToolbarItem(placement: .topBarTrailing) {
//         HStack(spacing: 2) { ChatToolbarButton(); AddEntryToolbarButton() }
//     }

/// 「记一笔」：品牌色圆形加号
@MainActor struct AddEntryToolbarButton: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Button {
            app.sheets.present(.editor(.newEntry))
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(Theme.onPrimary)
                .frame(width: 30, height: 30)
                .background(Circle().fill(Theme.primary))
                .frame(minWidth: 36, minHeight: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("记一笔")
    }
}

/// 「聊天」：有未读时右上角显示数字角标
@MainActor struct ChatToolbarButton: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Button {
            app.sheets.present(.chat)
        } label: {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(Theme.text)
                .frame(minWidth: 36, minHeight: 36)
                .overlay(alignment: .topTrailing) {
                    if app.chat.unread > 0 {
                        Text(app.chat.unread > 99 ? "99+" : String(app.chat.unread))
                            .font(.system(size: 10, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Theme.danger))
                            .offset(x: 6, y: -2)
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(app.chat.unread > 0 ? "聊天，\(String(app.chat.unread)) 条未读" : "打开聊天")
    }
}
