import SwiftUI
import UIKit

// 任务 A4 · 色彩令牌（docs/02-DESIGN-SYSTEM.md §2）
// 每个令牌都是随深浅色自动切换的动态颜色；所有界面只允许使用这里给出的颜色。

/// 十六进制色解析结果（0–1 分量）
fileprivate struct ParsedHexColor: Equatable, Sendable {
    var red: Double
    var green: Double
    var blue: Double
    var opacity: Double
}

/// "#RRGGBB" / "#RRGGBBAA"（也容忍没有 #，两侧空白忽略）→ 分量。
/// 单趟 UTF-8 字节解析：十六进制数字都是 ASCII，非 ASCII 字节必然非法，
/// 与旧的「先 Character 逐个归一化再解析」结果一致，但只扫一遍、零中间字符串。
fileprivate func parseHexColor(_ raw: String) -> ParsedHexColor? {
    var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.hasPrefix("#") { text.removeFirst() }
    let byteCount = text.utf8.count
    guard byteCount == 6 || byteCount == 8 else { return nil }

    func hexDigit(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 48...57: return byte - 48          // 0-9
        case 65...70: return byte - 65 + 10     // A-F
        case 97...102: return byte - 97 + 10    // a-f
        default: return nil
        }
    }

    var bytes: [UInt8] = []
    bytes.reserveCapacity(byteCount / 2)
    var high: UInt8?
    for byte in text.utf8 {
        guard let digit = hexDigit(byte) else { return nil }
        if let upper = high {
            bytes.append(upper << 4 | digit)
            high = nil
        } else {
            high = digit
        }
    }
    guard high == nil else { return nil }

    func component(_ index: Int) -> Double {
        Double(bytes[index]) / 255
    }
    if bytes.count == 8 {
        return ParsedHexColor(red: component(0), green: component(1), blue: component(2), opacity: component(3))
    }
    return ParsedHexColor(red: component(0), green: component(1), blue: component(2), opacity: 1)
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
    // —— 图表（iOS 健康风底座：主系列品牌绿渐变，辅系列低饱和石板灰蓝，极浅横网格） ——
    static let chartPrimaryTop = dynamicColor(light: 0x128F6E, dark: 0x4EE0AA)
    static let chartPrimaryBottom = dynamicColor(light: 0x0A6B52, dark: 0x2AA87B)
    static let chartSecondaryBar = dynamicColor(light: 0xB8C7CC, dark: 0x3D5158)
    static let chartSecondaryBarSelected = dynamicColor(light: 0x95ACB5, dark: 0x56717B)
    static let chartGrid = dynamicColor(light: 0xECEFED, dark: 0x222C26)
    static let chartSelectionLine = dynamicColor(light: 0x18221E, dark: 0xDCE7E1,
                                                 lightAlpha: 0.22, darkAlpha: 0.28)
    static let chartCapsuleBackground = dynamicColor(light: 0x18221E, dark: 0xDCE7E1)
    static let chartCapsuleForeground = dynamicColor(light: 0xFFFFFF, dark: 0x0C110F)

    /// 分类 / 账户颜色串 → 颜色；nil 或无法解析 → Theme.primary
    /// 解析一次直接构造 sRGB 颜色：不再先归一化再经 UIColor 绕一圈（零堆分配）
    static func categoryColor(_ hex: String?) -> Color {
        guard let hex, let parsed = parseHexColor(hex) else { return primary }
        return Color(.sRGB, red: parsed.red, green: parsed.green, blue: parsed.blue, opacity: parsed.opacity)
    }

    /// 随深浅色切换的动态颜色。两个 UIColor 在闭包外预先构造好：
    /// 闭包只在深浅色切换时挑选现成实例，不再每次绘制都堆分配一个新 UIColor
    private static func dynamicColor(light: UInt32, dark: UInt32,
                                     lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) -> Color {
        let lightColor = UIColor(hexValue: light, alpha: lightAlpha)
        let darkColor = UIColor(hexValue: dark, alpha: darkAlpha)
        return Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? darkColor : lightColor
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
        if let parsed = parseHexColor(hex) {
            self = Color(.sRGB, red: parsed.red, green: parsed.green, blue: parsed.blue, opacity: parsed.opacity)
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
