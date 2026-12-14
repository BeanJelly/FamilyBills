import Foundation
import Testing
@testable import FamilyBills

/// CSV 账单导入解析测试（FamilyBills/Core/Utilities/CSVImportParser.swift）
@Suite("CSV 账单导入解析")
struct CSVImportParserTests {
    @Test("引号内包含换行符与双引号转义不会被错误拆行")
    func parsesQuotedMultilineFields() {
        let csv = #"""
        交易时间,交易类型,交易对方,商品,收/支,金额(元),支付方式,当前状态
        2026-02-05 12:30:00,商户消费,咖啡店,"拿铁
        加一份""浓缩""",支出,¥32.50,零钱,支付成功
        2026-02-06 08:15:00,商户消费,早餐店,豆浆油条,支出,¥12.00,零钱,支付成功
        """#
        let result = CSVImportParser.parse(csv)
        #expect(result.format == .wechat)
        #expect(result.rows.count == 2)
        #expect(result.skipped == 0)
        #expect(result.rows[0].amount == "32.50")
        #expect(result.rows[0].note.contains("拿铁"))
        #expect(result.rows[0].note.contains("浓缩"))
        #expect(result.rows[1].occurredOn == "2026-02-06")
    }

    @Test("非补零斜杠日期自动标准化，非法日历日期被拦截跳过")
    func normalizesSingleDigitDateAndRejectsInvalidCalendarDate() {
        #expect(CSVImportParser.normalizeDate("2026/2/5") == "2026-02-05")
        #expect(CSVImportParser.normalizeDate("2026-9-8") == "2026-09-08")

        let csv = """
        日期,类型,分类,金额,账户,备注
        2026/2/5,支出,餐饮,45.00,招商银行,午饭
        2026-02-31,支出,餐饮,88.00,招商银行,非法二月三十一号
        """
        let result = CSVImportParser.parse(csv)
        #expect(result.format == .generic)
        #expect(result.rows.count == 2)
        #expect(result.rows[0].type == .expense)
        #expect(result.rows[0].occurredOn == "2026-02-05")
        #expect(result.rows[1].isSkipped)
        #expect(result.skipped == 1)
    }

    @Test("中性资金流转自动跳过，稳定 requestId 按内容与出现序号区分")
    func skipsNeutralFlowAndDerivesStableRequestID() {
        let csv = """
        交易时间,交易类型,交易对方,商品,收/支,金额(元),支付方式,当前状态
        2026-03-01 10:00:00,转入零钱通,零钱通,收益,收入,¥100.00,零钱,支付成功
        2026-03-01 12:00:00,商户消费,食堂,午餐,支出,¥20.00,零钱,支付成功
        """
        let result = CSVImportParser.parse(csv)
        #expect(result.rows.count == 2)
        #expect(result.rows[0].isSkipped)
        #expect(result.rows[1].type == .expense)

        let row = result.rows[1]
        let id1 = CSVImportParser.stableRequestID(row: row, familySalt: "9", occurrence: 1)
        let id1Again = CSVImportParser.stableRequestID(row: row, familySalt: "9", occurrence: 1)
        let id2 = CSVImportParser.stableRequestID(row: row, familySalt: "9", occurrence: 2)
        #expect(id1 == id1Again)
        #expect(id1 != id2)
    }
}
