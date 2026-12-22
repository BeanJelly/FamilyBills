import SwiftUI

// 任务 A4 · 首字头像（docs/02-DESIGN-SYSTEM.md §6.6）

/// 首字头像：圆形 tone.color 底 + 纯白首字（金 / 玫底色配白字更清晰；空名回退 "?"）
@MainActor struct AvatarView: View {
    private let name: String
    private let tone: BeneficiaryTone
    private let size: CGFloat

    init(name: String, tone: BeneficiaryTone = .owner, size: CGFloat = 32) {
        self.name = name
        self.tone = tone
        self.size = size
    }

    var body: some View {
        // 先去空白再取首字：纯空白名（空格 / 换行）直接取 prefix(1) 会渲染出看不见的空白字，
        // 与空名一样回退 "?"；accessibilityLabel 同口径
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let letter = trimmed.isEmpty ? "?" : String(trimmed.prefix(1))
        ZStack {
            Circle()
                .fill(tone.color)
            Text(letter)
                .font(.system(size: max(size * 0.42, 11), weight: .semibold))
                .foregroundColor(Color.white)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .padding(size * 0.15)
        }
        .frame(width: size, height: size)
        .accessibilityLabel(label)
    }

    private var label: String {
        // 与首字同口径用去空白后的名字：纯空白名朗读成「未知成员」，不再读一串空白
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "未知成员" : trimmed
    }
}
