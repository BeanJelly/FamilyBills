import Foundation
import Testing
@testable import FamilyBills

/// 金额格式化与校验（FamilyBills/Core/Utilities/Money.swift）
@Suite("金额格式化")
struct MoneyTests {
    private func d(_ text: String) -> Decimal {
        Money.parse(text) ?? 0
    }

    @Test("四舍五入到分： halfway 进位")
    func roundsToCents() {
        #expect(Money.format(d("1.005")) == "1.01")
        #expect(Money.format(d("2.675")) == "2.68")
        #expect(Money.format(d("1.004")) == "1.00")
        #expect(Money.format(d("0")) == "0.00")
    }

    @Test("千分位、负号、负零")
    func groupingAndSigns() {
        #expect(Money.format(d("1234.5")) == "1,234.50")
        #expect(Money.format(d("-1234.5")) == "-1,234.50")
        #expect(Money.format(d("99999999.99")) == "99,999,999.99")
        // -0.004 舍入后是 -0.00：不能显示成 "-0.00"
        #expect(Money.format(d("-0.004")) == "0.00")
        // 负号是 U+2212「−」，放在 ¥ 前
        #expect(Money.signed(d("-12.5")) == "−¥12.50")
        #expect(Money.signed(d("12.5")) == "¥12.50")
    }

    @Test("接口与本地存储用的无千分位文本")
    func plainAndCompact() {
        #expect(Money.plain(d("1234.5")) == "1234.50")
        #expect(Money.plain(d("-0.5")) == "-0.50")
        #expect(Money.compact(d("1234.00")) == "1234")
        #expect(Money.compact(d("12.50")) == "12.5")
        #expect(Money.compact(d("12.34")) == "12.34")
        #expect(Money.compact(d("-0.50")) == "-0.5")
    }

    @Test("合法记账金额：大于 0、最多 8 位整数 2 位小数")
    func validatesAmounts() {
        #expect(Money.isValidAmount("12"))
        #expect(Money.isValidAmount("12.5"))
        #expect(Money.isValidAmount("12.34"))
        #expect(Money.isValidAmount(" 12.5 "))
        #expect(Money.isValidAmount("99999999.99"))
        #expect(!Money.isValidAmount("0"))
        #expect(!Money.isValidAmount("12.345"))
        #expect(!Money.isValidAmount("100000000"))
        #expect(!Money.isValidAmount("-5"))
        #expect(!Money.isValidAmount(".5"))
        #expect(!Money.isValidAmount("abc"))
    }

    @Test("金额解析与设备地区无关：句点永远是小数点")
    func parseIsLocaleIndependent() {
        // Decimal(string:locale: nil) 不看系统地区；逗号当小数点的地区也不能把 "12.34" 读成 1234
        #expect(Money.parse("12.34") == Decimal(string: "12.34", locale: nil))
        #expect(Money.parse(" 12.34 ") == Decimal(string: "12.34", locale: nil))
        #expect(Money.parse("12,34") != Decimal(string: "1234", locale: nil))
    }

    @Test("逗号写法不是合法余额：parseBalanceText 拒绝，绝不静默截断成 12 或 1234")
    func commaDecimalIsNeverValidBalance() {
        // 余额框里输入 "12,34"（欧式小数点 / 手滑千分位）：严格校验必须整体拒绝
        #expect(AccountService.parseBalanceText("12,34") == nil)
        #expect(AccountService.parseBalanceText("1,234.56") == nil)
        #expect(AccountService.parseBalanceText("12,340") == nil)
        // 合法写法不受影响
        #expect(AccountService.parseBalanceText("12.34") == Decimal(string: "12.34", locale: nil))
    }

    @Test("compact 先按分四舍五入再去掉尾零")
    func compactRoundsBeforeTrimming() {
        // 舍入进位：1.005 → 1.01（不是先截断成 1.0）
        #expect(Money.compact(d("1.005")) == "1.01")
        #expect(Money.compact(d("12.30")) == "12.3")
        #expect(Money.compact(d("12.34")) == "12.34")
        // 舍入后是 0.00：输出 "0" 而不是 "-0" / 空串
        #expect(Money.compact(d("0.004")) == "0")
        #expect(Money.compact(d("-0.004")) == "0")
        // 整数与小数各一条回归
        #expect(Money.compact(d("1234.00")) == "1234")
        #expect(Money.compact(d("-0.50")) == "-0.5")
    }

    @Test("期初余额 / 对账允许 0 与负数")
    func decimalText() {
        #expect(Money.isDecimalText("0"))
        #expect(Money.isDecimalText("-3.5"))
        #expect(!Money.isDecimalText("1.234"))
        #expect(!Money.isDecimalText(""))
        // 千分位逗号 / 科学计数法 / 字母（含 "nan"）都不是合法十进制文本：Decimal(string:) 会把它们宽松解析进来
        #expect(!Money.isDecimalText("1,234.56"))
        #expect(!Money.isDecimalText("1e5"))
        #expect(!Money.isDecimalText("100abc"))
        #expect(!Money.isDecimalText("nan"))
    }

    @Test("signed 的正负以舍入结果为准：-0.004 不显示负号")
    func signedUsesRoundedSign() {
        #expect(Money.signed(d("-0.004")) == "¥0.00")
        #expect(Money.signed(d("-0.005")) == "−¥0.01")
        #expect(Money.signed(d("-12.5")) == "−¥12.50")
        #expect(Money.signed(d("12.5")) == "¥12.50")
    }

    @Test("NaN 按 0 展示，绝不输出 N.aN")
    func nanRendersAsZero() {
        let nan = Decimal.nan
        #expect(Money.format(nan) == "0.00")
        #expect(Money.signed(nan) == "¥0.00")
        #expect(Money.plain(nan) == "0.00")
        #expect(Money.compact(nan) == "0")
        #expect(Money.format(nan, digits: 4) == "0.0000")
    }

    @Test("超出 Decimal 乘法上限的大数不输出 N.aN，也不崩")
    func hugeAmountsDoNotOverflowIntoNaN() {
        // greatestFiniteMagnitude × 10^scale 会溢出 Decimal 的 96 位尾数：
        // 旧实现溢出成 NaN 输出 "N.aN"；新实现走字符串拆分兜底（或乘法自动进幂，两条路输出一致）
        let huge = Decimal.greatestFiniteMagnitude
        // Foundation 里它是 (2^128 − 1) × 10^127：39 位尾数 + 127 个 0 的整数，描述串就是完整的十进制写法
        //（不是 96 位尾数的 79,228,162…——断言跟着描述串走，不写死尾数）
        let digits = String(describing: huge)
        #expect(!digits.contains("E") && !digits.contains("."))
        let formatted = Money.format(huge)
        #expect(!formatted.contains("N"))
        #expect(formatted.hasSuffix(".00"))
        // format 只比 plain 多千分位：去掉逗号后与描述串逐位一致
        #expect(Money.plain(huge) == digits + ".00")
        #expect(formatted.replacingOccurrences(of: ",", with: "") == digits + ".00")
    }
}
