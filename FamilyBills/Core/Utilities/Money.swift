import Foundation

/// 金额格式化与校验（口径与 Web 端 lib/format.ts 一致）
enum Money {
    static let maxText = "99999999.99"
    /// 记账金额上限；用字符串构造，避免浮点尾数
    private static let maxAmount = Decimal(string: maxText) ?? 0

    /// "1,234.56"（千分位 + 固定 2 位小数，负数为 "-1,234.56"）
    static func format(_ value: Decimal, digits: Int = 2) -> String {
        let parts = roundedParts(value, digits: digits)
        return (parts.negative ? "-" : "") + group(parts.whole) + fractionTail(parts.fraction)
    }

    /// 负号（U+2212 "−"）置于 ¥ 前："¥1,234.56" / "−¥1,234.56"
    static func signed(_ value: Decimal, digits: Int = 2) -> String {
        minusSign(value) + "¥" + format(value.absolute, digits: digits)
    }

    /// 无千分位、固定 2 位："1234.56"（接口请求与本地存储用）
    static func plain(_ value: Decimal, digits: Int = 2) -> String {
        let parts = roundedParts(value, digits: digits)
        return (parts.negative ? "-" : "") + parts.whole + fractionTail(parts.fraction)
    }

    /// 紧凑展示：整数去掉 ".00"（"1234" / "12.5"）
    static func compact(_ value: Decimal) -> String {
        let text = plain(value)
        if text.hasSuffix(".00") { return String(text.dropLast(3)) }
        if text.hasSuffix("0") { return String(text.dropLast()) }
        return text
    }

    /// 合法记账金额：^\d{1,8}(\.\d{1,2})?$ 且 0 < x ≤ 99,999,999.99
    static func isValidAmount(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.range(of: "^\\d{1,8}(\\.\\d{1,2})?$", options: .regularExpression) != nil else { return false }
        guard let value = parse(trimmed) else { return false }
        return value > 0 && value <= maxAmount
    }

    /// 合法十进制文本（允许 0 与负号，最多两位小数；用于期初余额 / 对账 / 区间筛选）
    static func isDecimalText(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return trimmed.range(of: "^-?\\d{1,8}(\\.\\d{1,2})?$", options: .regularExpression) != nil
    }

    static func parse(_ text: String) -> Decimal? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        return Decimal(string: trimmed, locale: nil)
    }

    /// value < 0 → "−"，否则 ""
    static func minusSign(_ value: Decimal) -> String {
        value < 0 ? "−" : ""
    }

    // MARK: - 内部实现

    /// 舍入到 digits 位后拆出整数与小数部分；不经过 Double，全程 Decimal 精确运算
    private static func roundedParts(_ value: Decimal, digits: Int) -> (negative: Bool, whole: String, fraction: String) {
        let scale = min(max(digits, 0), 20)
        var rounded = Decimal()
        var source = value
        NSDecimalRound(&rounded, &source, scale, .plain)
        // Decimal(-0.004) 舍入成 "-0.00" 后与 0 相等，不会误带负号
        let negative = rounded < 0
        let magnitude = negative ? -rounded : rounded
        // 乘以 10^scale 得到整数值的 Decimal（乘法精确，位数远小于 38 位上限）
        var factor = Decimal(1)
        for _ in 0..<scale { factor *= 10 }
        let scaled = magnitude * factor
        var digitsText = String(describing: scaled)
        if let dot = digitsText.firstIndex(of: ".") {
            digitsText = String(digitsText[..<dot])
        }
        if scale > 0 {
            while digitsText.count <= scale {
                digitsText = "0" + digitsText
            }
            let cut = digitsText.index(digitsText.endIndex, offsetBy: -scale)
            return (negative, String(digitsText[..<cut]), String(digitsText[cut...]))
        }
        return (negative, digitsText, "")
    }

    /// 整数部分每 3 位插一个千分位逗号
    private static func group(_ digitsText: String) -> String {
        let characters = Array(digitsText)
        guard characters.count > 3 else { return digitsText }
        var result = ""
        for (position, character) in characters.enumerated() {
            if position > 0 && (characters.count - position) % 3 == 0 {
                result.append(",")
            }
            result.append(character)
        }
        return result
    }

    private static func fractionTail(_ fraction: String) -> String {
        fraction.isEmpty ? "" : "." + fraction
    }
}

extension Decimal {
    var doubleValue: Double { NSDecimalNumber(decimal: self).doubleValue }
    var intValue: Int { NSDecimalNumber(decimal: self).intValue }

    /// 四舍五入到指定小数位（plain 舍入，同 Web 端展示口径）
    func rounded(toPlaces places: Int = 2) -> Decimal {
        var rounded = Decimal()
        var source = self
        NSDecimalRound(&rounded, &source, max(places, 0), .plain)
        return rounded
    }

    var absolute: Decimal { self < 0 ? -self : self }
}
