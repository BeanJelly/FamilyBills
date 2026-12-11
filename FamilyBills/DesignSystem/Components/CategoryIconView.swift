import SwiftUI

// 任务 A4 · 分类 / 账户图标（移植 Web 端 components/AppIcon.vue）
// lucide 图标名 → SF Symbols；找不到的键一律回退 "square.grid.2x2"。

enum CategorySymbols {
    static func symbol(for name: String) -> String {
        switch name {
        case "utensils": return "fork.knife"
        case "house": return "house.fill"
        case "carrot": return "carrot"
        case "shopping-bag": return "bag.fill"
        case "train": return "tram.fill"
        case "coffee": return "cup.and.saucer.fill"
        case "heart-pulse": return "cross.case.fill"
        case "book-open": return "book.fill"
        case "gamepad": return "gamecontroller"
        case "gift": return "gift.fill"
        case "shapes": return "square.grid.2x2"
        case "briefcase": return "briefcase.fill"
        case "award": return "rosette"
        case "trending-up": return "chart.line.uptrend.xyaxis"
        case "rotate-ccw": return "arrow.uturn.backward"
        case "wallet": return "wallet.pass.fill"
        case "credit-card": return "creditcard.fill"
        case "banknote": return "banknote"
        case "smartphone": return "iphone"
        case "message-circle": return "message.fill"
        case "piggy-bank": return "target"
        case "landmark": return "building.columns.fill"
        case "plane": return "airplane"
        case "film": return "film.fill"
        case "paw-print": return "pawprint.fill"
        case "car": return "car.fill"
        default: return "square.grid.2x2"
        }
    }
}

/// 分类 / 账户图标：圆角方底（底边长 = size × 1.7，圆角 = size × 0.32）+ 符号；
/// color 为分类 / 账户的颜色串，nil 时用中性底 + 次级文字色
@MainActor struct CategoryIconView: View {
    private let name: String
    private let color: String?
    private let size: CGFloat

    init(name: String, color: String? = nil, size: CGFloat = 20) {
        self.name = name
        self.color = color
        self.size = size
    }

    var body: some View {
        let side = size * 1.7
        Image(systemName: CategorySymbols.symbol(for: name))
            .font(.system(size: size, weight: .medium))
            .foregroundColor(color == nil ? Theme.textSecondary : Color.white)
            .frame(width: side, height: side)
            .background(
                RoundedRectangle(cornerRadius: size * 0.32, style: .continuous)
                    .fill(color == nil ? Theme.subtleBackground : Theme.categoryColor(color))
            )
            .accessibilityHidden(true)
    }
}
