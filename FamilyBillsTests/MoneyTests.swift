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

    @Test("期初余额 / 对账允许 0 与负数")
    func decimalText() {
        #expect(Money.isDecimalText("0"))
        #expect(Money.isDecimalText("-3.5"))
        #expect(!Money.isDecimalText("1.234"))
        #expect(!Money.isDecimalText(""))
    }
}
