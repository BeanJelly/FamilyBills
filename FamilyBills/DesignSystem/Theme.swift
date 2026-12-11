import SwiftUI
import UIKit

// 任务 A4 · 色彩令牌（docs/02-DESIGN-SYSTEM.md §2）
// 每个令牌都是随深浅色自动切换的动态颜色；所有界面只允许使用这里给出的颜色。

/// 解析后的十六进制色串（无 #、大写、6 或 8 位）；非法输入返回 nil
fileprivate func normalizedHexColor(_ raw: String) -> String? {
    var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.hasPrefix("#") { text.removeFirst() }
    guard text.count == 6 || text.count == 8 else { return nil }
    let upper = text.uppercased()
    let allowed = "0123456789ABCDEF"
    for character in upper where !allowed.contains(character) { return nil }
    return upper
}

fileprivate extension UIColor {
    /// 0xRRGGBB → 不透明颜色
    convenience init(hexValue: UInt32, alpha: CGFloat = 1) {
        self.init(
            red: CGFloat((hexValue >> 16) & 0xFF) / 255,
            green: CGFloat((hexValue >> 8) & 0xFF) / 255,
            blue: CGFloat(hexValue & 0xFF) / 255,
            alpha: alpha
        )
    }

    /// "#RRGGBB" / "#RRGGBBAA"（也容忍没有 #）；无法解析返回 nil
    convenience init?(hexString: String) {
        guard let digits = normalizedHexColor(hexString) else { return nil }
        var value: UInt64 = 0
        for character in digits {
            guard let digit = character.hexDigitValue else { return nil }
            value = value << 4 | UInt64(digit)
        }
        if digits.count == 8 {
            self.init(
                red: CGFloat((value >> 24) & 0xFF) / 255,
                green: CGFloat((value >> 16) & 0xFF) / 255,
                blue: CGFloat((value >> 8) & 0xFF) / 255,
                alpha: CGFloat(value & 0xFF) / 255
            )
        } else {
            self.init(
                red: CGFloat((value >> 16) & 0xFF) / 255,
                green: CGFloat((value >> 8) & 0xFF) / 255,
                blue: CGFloat(value & 0xFF) / 255,
                alpha: 1
            )
        }
    }
}

enum Theme {
    // —— 品牌 ——
    static let primary = dynamicColor(light: 0x0E7A5E, dark: 0x3ECF9A)
    static let primaryDark = dynamicColor(light: 0x0C6B52, dark: 0x35B989)
    static let primarySoft = dynamicColor(light: 0xE3F2EC, dark: 0x173028)
    // —— 文字 ——
    static let text = dynamicColor(light: 0x1C2622, dark: 0xE2EBE6)
    static let textSecondary = dynamicColor(light: 0x5A6960, dark: 0x9DB0A6)
    static let textMuted = dynamicColor(light: 0x647262, dark: 0x7E8F85)
    static let textFaint = dynamicColor(light: 0x8D988F, dark: 0x5D6B61)
    static let textHeading = dynamicColor(light: 0x18221E, dark: 0xDCE7E1)
    static let onPrimary = dynamicColor(light: 0xFFFFFF, dark: 0x0A1F16)
    // —— 语义 ——
    static let income = dynamicColor(light: 0x0E7D8C, dark: 0x4CC3D4)
    static let danger = dynamicColor(light: 0xC2483D, dark: 0xE5735F)
    static let dangerBackground = dynamicColor(light: 0xFCEEEA, dark: 0x33201D)
    static let warning = dynamicColor(light: 0x8F610E, dark: 0xD4A05C)
    // —— 背景 ——
    static let pageBackground = dynamicColor(light: 0xF6F8F7, dark: 0x0C110F)
    static let panel = dynamicColor(light: 0xFFFFFF, dark: 0x141A17)
    static let subtleBackground = dynamicColor(light: 0xEEF3F0, dark: 0x1C2420)
    static let insetBackground = dynamicColor(light: 0xF2F5F0, dark: 0x1A221E)
    static let warmBackground = dynamicColor(light: 0xF8F4EC, dark: 0x2B2620)
    // —— 描边 ——
    static let border = dynamicColor(light: 0xDFE7E2, dark: 0x26302A)
    static let borderLight = dynamicColor(light: 0xE9EFEA, dark: 0x202823)
    static let borderStrong = dynamicColor(light: 0xD3DCD6, dark: 0x313C35)
    // —— 成员 / 标签 ——
    static let memberOwner = dynamicColor(light: 0x8F6B1F, dark: 0xB08A37)
    static let memberPartner = dynamicColor(light: 0xA85D6E, dark: 0xC08A97)
    static let creditTag = dynamicColor(light: 0x5E4D8F, dark: 0xA99BD4)
    static let creditTagBackground = dynamicColor(light: 0x7A6CA8, dark: 0xA99BD4,
                                                  lightAlpha: 0.16, darkAlpha: 0.18)
    static let beneficiaryChild = dynamicColor(light: 0x5F7D8C, dark: 0x8FB0BF)
    // —— 主摘要大卡（SummaryCards）专用：沉稳深浅色渐变（暗黑模式不再荧光刺眼） ——
    static let heroStart = dynamicColor(light: 0x0C6B52, dark: 0x0E4E3C)
    static let heroEnd = dynamicColor(light: 0x0E7A5E, dark: 0x166A52)
    static let onHero = Color.white

    /// 分类 / 账户颜色串 → 颜色；nil 或无法解析 → Theme.primary
    static func categoryColor(_ hex: String?) -> Color {
        guard let hex, normalizedHexColor(hex) != nil else { return primary }
        return Color(hex: hex)
    }

    /// 随深浅色切换的动态颜色
    private static func dynamicColor(light: UInt32, dark: UInt32,
                                     lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) -> Color {
        Color(uiColor: UIColor { traits in
            if traits.userInterfaceStyle == .dark {
                return UIColor(hexValue: dark, alpha: darkAlpha)
            }
            return UIColor(hexValue: light, alpha: lightAlpha)
        })
    }

    // —— 尺寸 ——
    static let spacing: CGFloat = 14
    static let cardRadius: CGFloat = 16
    static let chipRadius: CGFloat = 10
}

extension Color {
    /// "#RRGGBB" 或 "#RRGGBBAA"（也容忍没有 #）；解析失败回退系统青色
    init(hex: String) {
        if let ui = UIColor(hexString: hex) {
            self = Color(uiColor: ui)
        } else {
            self = Color(uiColor: .systemTeal)
        }
    }
}

/// 归属色调 → 品牌色（公共 = 主色、成员 = 金 / 玫、孩子 = 石板蓝）
extension BeneficiaryTone {
    var color: Color {
        switch self {
        case .home: return Theme.primary
        case .child: return Theme.beneficiaryChild
        case .owner: return Theme.memberOwner
        case .partner: return Theme.memberPartner
        }
    }
}
