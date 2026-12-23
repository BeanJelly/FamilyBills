import SwiftUI

// 任务 A4 · 分类 / 账户图标（移植 Web 端 components/AppIcon.vue）
// 图标名（Web 端用的 lucide 名，以及后端分类种子里的同名键）→ SF Symbols；找不到的键一律回退 "square.grid.2x2"。

enum CategorySymbols {
    /// 找不到的键回退到的通用图标
    static let fallback = "square.grid.2x2"

    /// 图标名 → SF Symbols 名。键照 Web 端 AppIcon.vue 和后端的分类种子；
    /// 「receipt」「hand-coins」是后端种子分类「报销回款」「代垫收回」用的，以前没有映射（显示成通用方块）
    private static let table: [String: String] = [
        "utensils": "fork.knife",
        "house": "house.fill",
        "carrot": "carrot",
        "shopping-bag": "bag.fill",
        "train": "tram.fill",
        "coffee": "cup.and.saucer.fill",
        "heart-pulse": "cross.case.fill",
        "book-open": "book.fill",
        "gamepad": "gamecontroller",
        "gift": "gift.fill",
        "shapes": "square.grid.2x2",
        "briefcase": "briefcase.fill",
        "award": "rosette",
        "trending-up": "chart.line.uptrend.xyaxis",
        "rotate-ccw": "arrow.uturn.backward",
        "wallet": "wallet.pass.fill",
        "credit-card": "creditcard.fill",
        "banknote": "banknote",
        "smartphone": "iphone",
        "message-circle": "message.fill",
        "piggy-bank": "target",
        "landmark": "building.columns.fill",
        "plane": "airplane",
        "film": "film.fill",
        "paw-print": "pawprint.fill",
        "car": "car.fill",
        "receipt": "receipt",
        "hand-coins": "yensign.circle.fill",
    ]

    static func symbol(for name: String) -> String {
        table[name] ?? fallback
    }

    /// 映射表里出现过的全部 SF Symbol 名（含回退的那个）。SF Symbol 的名字写错不会报编译错，
    /// 只在运行时显示成空白——单元测试（CategorySymbolsTests）拿这份清单核对它们在当前 SDK 里都存在
    static var allSymbols: [String] {
        Array(Set(table.values)).sorted() + [fallback]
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
