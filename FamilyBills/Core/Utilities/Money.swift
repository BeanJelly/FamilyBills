import Foundation

/// 金额格式化与校验（口径与 Web 端 lib/format.ts 一致）
enum Money {
    static let maxText = "99999999.99"
    /// 记账金额上限；用字符串构造，避免浮点尾数
    private static let maxAmount = Decimal(string: maxText) ?? 0
    /// U+2212 负号（数学减号，比 ASCII 连字符宽，金额展示用）
    private static let minusPrefix = "−"

    /// 10^0 … 10^20 乘法因子表（Decimal 乘 10 的幂精确；scale 上限 20，见 roundedParts）
    private static let pow10: [Decimal] = {
        var table: [Decimal] = []
        table.reserveCapacity(21)
        var value = Decimal(1)
        for _ in 0...20 {
            table.append(value)
            value *= 10
        }
        return table
    }()

    /// "1,234.56"（千分位 + 固定 2 位小数，负数为 "-1,234.56"）
    static func format(_ value: Decimal, digits: Int = 2) -> String {
        let parts = roundedParts(value, digits: digits)
        return (parts.negative ? "-" : "") + group(parts.whole) + fractionTail(parts.fraction)
    }

    /// 负号（U+2212 "−"）置于 ¥ 前："¥1,234.56" / "−¥1,234.56"。
    /// 正负以「舍入到 digits 位之后」为准：-0.004 舍入成 0.00 后不得再显示成 "−¥0.00"（旧实现看原始值正负）
    static func signed(_ value: Decimal, digits: Int = 2) -> String {
        let parts = roundedParts(value, digits: digits)
        return (parts.negative ? minusPrefix : "") + "¥" + group(parts.whole) + fractionTail(parts.fraction)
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

    /// 千分位紧凑展示：整数去掉 ".00"（"1,234" / "1,234.50"）
    static func compactFormatted(_ value: Decimal) -> String {
        let text = format(value)
        if text.hasSuffix(".00") { return String(text.dropLast(3)) }
        return text
    }

    /// 合法记账金额：^\d{1,8}(\.\d{1,2})?$ 且 0 < x ≤ 99,999,999.99（纯 ASCII 字节校验，不走正则）
    static func isValidAmount(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard matchesAmountPattern(trimmed, allowNegative: false) else { return false }
        guard let value = parse(trimmed) else { return false }
        return value > 0 && value <= maxAmount
    }

    /// 合法十进制文本（允许 0 与负号，最多两位小数；用于期初余额 / 对账 / 区间筛选）
    static func isDecimalText(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return matchesAmountPattern(trimmed, allowNegative: true)
    }

    static func parse(_ text: String) -> Decimal? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        return Decimal(string: trimmed, locale: nil)
    }

    // MARK: - 内部实现

    /// "12" / "12.5" / "12.34"：1–8 位 ASCII 整数 + 可选 1–2 位小数；allowNegative 时允许一个前导 "-"
    private static func matchesAmountPattern(_ trimmed: String, allowNegative: Bool) -> Bool {
        var bytes = Array(trimmed.utf8)
        if allowNegative, let first = bytes.first, first == 45 {
            bytes.removeFirst()
        }
        let count = bytes.count
        guard count >= 1 else { return false }
        var wholeDigits = 0
        var index = 0
        while index < count, bytes[index] != 46 {
            guard isAsciiDigit(bytes[index]) else { return false }
            wholeDigits += 1
            index += 1
        }
        guard wholeDigits >= 1, wholeDigits <= 8 else { return false }
        if index < count {
            // 停在小数点：小数部分必须再跟 1–2 位数字
            let fractionCount = count - index - 1
            guard fractionCount >= 1, fractionCount <= 2 else { return false }
            for position in (index + 1)..<count where !isAsciiDigit(bytes[position]) {
                return false
            }
        }
        return true
    }

    private static func isAsciiDigit(_ byte: UInt8) -> Bool {
        byte >= 48 && byte <= 57
    }

    /// 舍入到 digits 位后拆出整数与小数部分；不经过 Double，全程 Decimal 精确运算。
    /// NaN / 无穷（上游除零、溢出产生）按 0 展示，绝不把 "N.aN" 之类塞进界面；
    /// magnitude × 10^scale 超出 Decimal 38 位有效数字会溢出成 NaN，此时退回按十进制字符串直接拆分。
    private static func roundedParts(_ value: Decimal, digits: Int) -> (negative: Bool, whole: String, fraction: String) {
        let scale = min(max(digits, 0), 20)
        guard !value.isNaN, !value.isInfinite else {
            return (false, "0", String(repeating: "0", count: scale))
        }
        var rounded = Decimal()
        var source = value
        NSDecimalRound(&rounded, &source, scale, .plain)
        // Decimal(-0.004) 舍入成 "-0.00" 后与 0 相等，不会误带负号
        let negative = rounded < 0
        let magnitude = negative ? -rounded : rounded
        // 乘以 10^scale 得到整数值的 Decimal（乘法精确；位数远小于 38 位上限时才走这条路）
        let scaled = magnitude * pow10[scale]
        if scaled.isNaN || scaled.isInfinite {
            return splitMagnitude(magnitude, scale: scale, negative: negative)
        }
        var digitsText = String(describing: scaled)
        if let dot = digitsText.firstIndex(of: ".") {
            digitsText = String(digitsText[..<dot])
        }
        if scale > 0 {
            if digitsText.count <= scale {
                digitsText = String(repeating: "0", count: scale + 1 - digitsText.count) + digitsText
            }
            let cut = digitsText.index(digitsText.endIndex, offsetBy: -scale)
            return (negative, String(digitsText[..<cut]), String(digitsText[cut...]))
        }
        return (negative, digitsText, "")
    }

    /// 溢出兜底：不做 10^scale 乘法，直接按舍入后数值的十进制描述串拆出整数与小数部分；
    /// 描述串若带科学计数法（"1.5E+20"），按 10 的幂展开成固定位数再拆
    private static func splitMagnitude(_ magnitude: Decimal, scale: Int, negative: Bool)
        -> (negative: Bool, whole: String, fraction: String) {
        let text = String(describing: magnitude)
        if let eIndex = text.firstIndex(where: { $0 == "E" || $0 == "e" }) {
            return splitScientific(mantissaText: String(text[..<eIndex]),
                                   exponentText: String(text[text.index(after: eIndex)...]),
                                   scale: scale, negative: negative)
        }
        if let dot = text.firstIndex(of: ".") {
            let whole = String(text[..<dot])
            var fraction = String(text[text.index(after: dot)...])
            if fraction.count > scale {
                fraction = String(fraction.prefix(scale))
            }
            while fraction.count < scale {
                fraction += "0"
            }
            return (negative, whole.isEmpty ? "0" : whole, fraction)
        }
        return (negative, text, String(repeating: "0", count: scale))
    }

    /// "1.5E+20" → 尾数 "1.5" + 指数 20：把小数点位置按指数平移后拆出整数与小数（scale 位封顶补零）
    private static func splitScientific(mantissaText: String, exponentText: String,
                                        scale: Int, negative: Bool)
        -> (negative: Bool, whole: String, fraction: String) {
        let zeros = String(repeating: "0", count: scale)
        guard let exponent = Int(exponentText) else { return (false, "0", zeros) }
        var digits = ""
        var digitsBeforeDot = 0
        var sawDot = false
        for character in mantissaText {
            if character == "." {
                sawDot = true
                continue
            }
            guard let digit = character.wholeNumberValue,
                  character >= "0", character <= "9", digit >= 0, digit <= 9 else {
                return (false, "0", zeros)
            }
            if !sawDot { digitsBeforeDot += 1 }
            digits.append(character)
        }
        // 小数点在 digits 里的新位置 = 原位置 + 指数；左移越过首位时整数部分为 0
        let position = digitsBeforeDot + exponent
        guard position >= 0 else {
            var fraction = String(repeating: "0", count: -position) + digits
            if fraction.count > scale { fraction = String(fraction.prefix(scale)) }
            while fraction.count < scale { fraction += "0" }
            return (negative, "0", fraction)
        }
        var padded = digits
        if padded.count < position {
            padded += String(repeating: "0", count: position - padded.count)
        }
        let whole = position == 0 ? "0" : String(padded.prefix(position))
        var fraction = position >= padded.count ? "" : String(padded.dropFirst(position))
        if fraction.count > scale { fraction = String(fraction.prefix(scale)) }
        while fraction.count < scale { fraction += "0" }
        return (negative, whole.isEmpty ? "0" : whole, fraction)
    }

    /// 整数部分每 3 位插一个千分位逗号（单趟 UTF-8 字节拼装）
    private static func group(_ digitsText: String) -> String {
        let count = digitsText.utf8.count
        guard count > 3 else { return digitsText }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(count + (count - 1) / 3)
        var position = 0
        for byte in digitsText.utf8 {
            if position > 0 && (count - position) % 3 == 0 {
                bytes.append(44) // ","
            }
            bytes.append(byte)
            position += 1
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func fractionTail(_ fraction: String) -> String {
        fraction.isEmpty ? "" : "." + fraction
    }
}

extension Decimal {
    var doubleValue: Double { NSDecimalNumber(decimal: self).doubleValue }

    /// Int 换算：NaN / 无穷按 0，超出 Int 表示范围收敛到边界——
    /// NSDecimalNumber.intValue 的越界行为未定义（高位截断出毫无意义的数），先卡边界再转换
    var intValue: Int {
        guard !isNaN, !isInfinite else { return 0 }
        let double = NSDecimalNumber(decimal: self).doubleValue
        if double >= Double(Int.max) { return Int.max }
        if double <= Double(Int.min) { return Int.min }
        return NSDecimalNumber(decimal: self).intValue
    }

    /// 四舍五入到指定小数位（plain 舍入，同 Web 端展示口径）
    func rounded(toPlaces places: Int = 2) -> Decimal {
        var rounded = Decimal()
        var source = self
        NSDecimalRound(&rounded, &source, max(places, 0), .plain)
        return rounded
    }

    var absolute: Decimal { self < 0 ? -self : self }
}
