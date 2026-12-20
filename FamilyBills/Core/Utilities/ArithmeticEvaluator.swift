import Foundation

/// 金额输入支持简单加减算式（需求文档第一节），如 "10+5"、"12.5-3-0.5"。
/// 只接受数字与 + - 两个运算符、最多两位小数；任何非法输入返回 nil（交由常规校验提示）。
enum ArithmeticEvaluator {
    /// 算式长度上限：合法输入最长也就 8位整数.2位小数 × 若干段，128 字符足够；
    /// 防止超长输入触发正则回溯与逐字符扫描浪费
    static let maxExpressionLength = 128

    /// "10+5" → "15.00"、"12.5-3-0.5" → "9.00"；不是算式或非法 → nil
    static func evaluate(_ input: String) -> String? {
        let trimmed = input.replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)
        guard trimmed.count >= 3, trimmed.count <= maxExpressionLength else { return nil }
        // 第 2 位起须含 +/-（首位是数字，运算符只会出现在中间）
        let tail = trimmed.dropFirst()
        guard tail.contains("+") || tail.contains("-") else { return nil }
        // \d 在 ICU 里匹配全部 Unicode 数字（如全角０-９、阿拉伯-印度数字），Decimal(string:)
        // 却不认它们；这里只放行 ASCII [0-9]，其余交给常规金额校验去提示
        guard trimmed.range(of: "^[0-9]{1,8}(\\.[0-9]{1,2})?([+-][0-9]{1,8}(\\.[0-9]{1,2})?)+$",
                            options: .regularExpression) != nil else { return nil }
        // 按运算符边界切分求和（正则保证首位是数字、运算符都在数字之间）
        var parts: [String] = []
        var current = ""
        for (offset, character) in trimmed.enumerated() {
            if offset > 0, character == "+" || character == "-" {
                parts.append(current)
                current = String(character)
            } else {
                current.append(character)
            }
        }
        parts.append(current)
        var total = Decimal(0)
        for part in parts {
            var body = part
            var negative = false
            if body.hasPrefix("+") {
                body.removeFirst()
            } else if body.hasPrefix("-") {
                negative = true
                body.removeFirst()
            }
            guard let value = Decimal(string: body) else { return nil }
            total += negative ? -value : value
        }
        let limit = Decimal(string: Money.maxText) ?? 0
        if total <= 0 || total > limit { return nil }
        return Money.plain(total)
    }
}
