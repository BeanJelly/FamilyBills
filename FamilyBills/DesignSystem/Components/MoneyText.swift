import SwiftUI
import Foundation

// 任务 A4 · 金额文本（docs/02-DESIGN-SYSTEM.md §6.4）
// 金额一律走 Money 格式化；自动等宽数字 + 隐私打码。

enum MoneySign: Hashable, Sendable { case none, expense, income }

/// 金额文本：sign 前缀（.expense → "−"、.income → "+"）+（showsCurrency 时 "¥"）+ Money.format
@MainActor struct MoneyText: View {
    private let value: Decimal
    private let sign: MoneySign
    private let showsCurrency: Bool
    private let colorized: Bool
    private let font: Font

    init(_ value: Decimal, sign: MoneySign = .none, showsCurrency: Bool = false,
         colorized: Bool = false, font: Font = .body) {
        self.value = value
        self.sign = sign
        self.showsCurrency = showsCurrency
        self.colorized = colorized
        self.font = font
    }

    var body: some View {
        // 前缀与金额拼成一段文本一次渲染（原来是 HStack 里最多 4 个 Text）
        Text(combinedText)
            .font(font)
            .monospacedDigit()
            .foregroundColor(colorized ? amountColor : Theme.text)
            .privacyRedacted()
    }

    private var combinedText: String {
        switch sign {
        case .none:
            // 负值交给 Money.signed（U+2212 负号放在 ¥ 前），不再出现 "¥-100.00" 这种拼接负号
            return showsCurrency ? Money.signed(value) : Money.format(value)
        case .expense:
            // 显式方向：格式化绝对值，方向只用前缀表达（不产生 "−-100.00"）
            return (showsCurrency ? "−¥" : "−") + Money.format(value.absolute)
        case .income:
            return (showsCurrency ? "+¥" : "+") + Money.format(value.absolute)
        }
    }

    /// Web 端约定（.income-text = 标题色）：账目金额不按收支着色，方向只用 + / − 表达
    private var amountColor: Color {
        Theme.textHeading
    }
}

/// 数字滚动金额（contentTransition(.numericText())）；nil 显示 "—"；自带隐私打码
@MainActor struct AnimatedMoneyText: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 外部传入的金额：供 onChange 监听变化（displayed 是滚动的展示值）
    private let value: Decimal?
    @State private var displayed: Decimal?
    private let font: Font

    init(value: Decimal?, font: Font = .largeTitle) {
        self.value = value
        _displayed = State(initialValue: value)
        self.font = font
    }

    var body: some View {
        Group {
            // 布尔判断代替 if let：本地绑定不使用（文本走 displayText 读属性）会报 unused 警告
            if displayed != nil {
                // 负值用 U+2212「−」（与 Money.signed 同口径），不再出现 ASCII 连字符 "-1,234.56"；
                // 正负以舍入到分为准：-0.004 舍成 0.00 后不带负号
                Text(displayText)
                    .contentTransition(.numericText())
            } else {
                Text("—")
            }
        }
        .font(font)
        .monospacedDigit()
        .privacyRedacted()
        .onChange(of: value) { _, newValue in
            guard newValue != displayed else { return }
            if reduceMotion {
                displayed = newValue
            } else {
                withAnimation(.easeOut(duration: 0.45)) {
                    displayed = newValue
                }
            }
        }
    }

    private var displayText: String {
        guard let displayed else { return "—" }
        if displayed.rounded(toPlaces: 2) < 0 {
            return "−" + Money.format(-displayed)
        }
        return Money.format(displayed)
    }
}
