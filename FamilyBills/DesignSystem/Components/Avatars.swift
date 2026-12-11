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
        let letter = name.isEmpty ? "?" : String(name.prefix(1))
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
        name.isEmpty ? "未知成员" : name
    }
}
