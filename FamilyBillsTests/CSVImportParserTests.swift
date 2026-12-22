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

    @Test("单元格里未转义的引号不会吞掉后续行")
    func unquotedMidCellQuoteDoesNotSwallowRows() {
        // 旧实现把单元格里第一个 " 当引号字段的开端，把后面的行全吞进一个字段
        let csv = """
        日期,类型,分类,金额,账户,备注
        2026-06-01,支出,日用,45.00,招商银行,买了13"笔记本支架
        2026-06-02,支出,餐饮,20.00,招商银行,午饭
        """
        let result = CSVImportParser.parse(csv)
        #expect(result.format == .generic)
        #expect(result.rows.count == 2)
        #expect(result.rows[0].note.contains("笔记本"))
        #expect(result.rows[0].amount == "45.00")
        #expect(result.rows[1].occurredOn == "2026-06-02")
        #expect(result.rows[1].note == "午饭")
    }

    @Test("UTF-16LE BOM 文件解码正确（部分记账 App 的导出编码）")
    func decodesUtf16LittleEndianBom() {
        let text = """
        日期,类型,分类,金额,账户,备注
        2026-06-03,支出,交通,8.00,地铁卡,通勤
        """
        var data = Data([0xFF, 0xFE]) // UTF-16LE BOM
        data.append(contentsOf: text.data(using: .utf16LittleEndian) ?? Data())

        // decodeText 按 LE 解码（BOM 保留为字符，parse 负责剥掉）
        #expect(CSVImportParser.decodeText(data) == "\u{FEFF}" + text)
        let result = CSVImportParser.parse(CSVImportParser.decodeText(data))
        #expect(result.format == .generic)
        #expect(result.rows.count == 1)
        #expect(result.rows[0].type == .expense)
        #expect(result.rows[0].amount == "8.00")
        #expect(result.rows[0].note == "通勤")
    }

    @Test("本站导出（ledger）与支付宝（alipay）表头都能识别并解析")
    func parsesLedgerAndAlipayHeaders() {
        let ledgerCSV = """
        账目ID,发生日期,发生时刻,收支类型,金额,分类,账户,收付款人,备注,录入人
        9001,2026-05-01,09:30:00,支出,45.50,餐饮,招商银行,小爱,午饭,小爱
        9002,2026-05-02,21:05:00,收入,8600.00,工资,微信钱包,老婆,工资,老婆
        """
        let ledger = CSVImportParser.parse(ledgerCSV)
        #expect(ledger.format == .ledger)
        #expect(ledger.rows.count == 2)
        #expect(ledger.rows[0].type == .expense)
        #expect(ledger.rows[0].amount == "45.50")
        #expect(ledger.rows[0].occurredOn == "2026-05-01")
        #expect(ledger.rows[0].occurredTime == "09:30:00")
        #expect(ledger.rows[0].memberName == "小爱")
        #expect(ledger.rows[1].type == .income)
        #expect(ledger.rows[1].occurredTime == "21:05:00")

        let alipayCSV = """
        交易号,交易创建时间,交易对方,商品说明,收/支,金额,收/付款方式,交易分类
        2026050120001201,2026-05-01 12:30:00,咖啡店,拿铁,支出,¥32.50,余额,餐饮消费
        2026050220001202,2026-05-02 08:10:00,张三,转账,收入,¥200.00,余额宝,转账
        """
        let alipay = CSVImportParser.parse(alipayCSV)
        #expect(alipay.format == .alipay)
        #expect(alipay.rows.count == 2)
        // 收入里的「余额宝 / 转账」是中性资金流转：跳过不计收支
        #expect(alipay.rows[0].type == .expense)
        #expect(alipay.rows[0].amount == "32.50")
        #expect(alipay.rows[0].occurredOn == "2026-05-01")
        #expect(alipay.rows[1].isSkipped)
        #expect(alipay.rows[1].skipReason == "中性资金流转")
    }

    @Test("LF / CRLF / 裸 CR 三种换行一遍扫出完全相同的结果")
    func parsesAllLineEndingsInOnePass() {
        let header = "日期,类型,分类,金额,账户,备注"
        let line1 = "2026-06-01,支出,餐饮,45.00,招商银行,午饭"
        let line2 = "2026-06-02,收入,工资,100.00,微信钱包,工资"
        var reference: ImportParseResult?
        for separator in ["\r\n", "\r", "\n"] {
            let result = CSVImportParser.parse(header + separator + line1 + separator + line2)
            // Comment 参数要显式构造：裸 String 变量不能隐式转成 Comment?（Xcode 27 编译错误）；
            // debugDescription 让失败日志打印 "\r\n" / "\r" / "\n" 而不是不可见的控制字符
            #expect(result.format == .generic, Comment(rawValue: separator.debugDescription))
            #expect(result.rows.count == 2, Comment(rawValue: separator.debugDescription))
            #expect(result.skipped == 0, Comment(rawValue: separator.debugDescription))
            #expect(result.rows.map(\.occurredOn) == ["2026-06-01", "2026-06-02"],
                    Comment(rawValue: separator.debugDescription))
            if let reference {
                #expect(result == reference, Comment(rawValue: separator.debugDescription))
            } else {
                reference = result
            }
        }
    }

    @Test("引号未闭合到文件尾：已收集内容按普通单元格收尾，不吞行不崩溃")
    func unclosedQuoteEndsAtEof() {
        // 结尾不带换行：引号一直吃到 EOF，内容按普通单元格收尾
        let csv = "日期,类型,分类,金额,账户,备注\n2026-06-01,支出,餐饮,45.00,招商银行,\"未闭合直到文件结尾"
        let result = CSVImportParser.parse(csv)
        #expect(result.format == .generic)
        #expect(result.rows.count == 1)
        #expect(result.rows[0].type == .expense)
        #expect(result.rows[0].note == "未闭合直到文件结尾")
    }

    @Test("单元格开头允许空白前缀的引号（Excel 写法），内容不 trim")
    func quotedCellWithLeadingSpace() {
        let csv = """
        日期,类型,分类,金额,账户,备注
        2026-06-01,支出,餐饮, 45.00 ,招商银行, "午饭 加班餐"
        """
        let result = CSVImportParser.parse(csv)
        #expect(result.rows.count == 1)
        #expect(result.rows[0].amount == "45.00")
        #expect(result.rows[0].note == "午饭 加班餐")
    }

    @Test("日期 / 金额里的前导加号与非 ASCII 数字一律拒绝进 skipped")
    func rejectsPlusSignAndNonAsciiDigits() {
        // 日期带前导 +：asciiNumber 拒绝，行进 skipped（金额或日期无法识别）
        let plusDate = """
        日期,类型,分类,金额,账户,备注
        +2026-06-01,支出,餐饮,45.00,招商银行,午饭
        """
        let plusResult = CSVImportParser.parse(plusDate)
        #expect(plusResult.rows.count == 1)
        #expect(plusResult.rows[0].isSkipped)
        #expect(plusResult.skipped == 1)

        // 全角数字日期：Int(string:) 会吃掉它们，解析器必须拦下
        let wideDate = """
        日期,类型,分类,金额,账户,备注
        ２０２６-０６-０１,支出,餐饮,45.00,招商银行,午饭
        """
        let wideResult = CSVImportParser.parse(wideDate)
        #expect(wideResult.rows.count == 1)
        #expect(wideResult.rows[0].isSkipped)
        #expect(wideResult.skipped == 1)

        // 全角数字金额：cleanAmount 只认 ASCII [0-9]，同样跳过
        let wideAmount = """
        日期,类型,分类,金额,账户,备注
        2026-06-01,支出,餐饮,４５.００,招商银行,午饭
        """
        let amountResult = CSVImportParser.parse(wideAmount)
        #expect(amountResult.rows.count == 1)
        #expect(amountResult.rows[0].isSkipped)
    }

    @Test("列数不足 3 的行没法找出三要素：计入 skipped，不再静默丢弃")
    func shortRowsCountedAsSkipped() {
        let csv = """
        日期,类型,分类,金额,账户,备注
        2026-06-01,支出,餐饮,45.00,招商银行,午饭
        2026-06-02,支出
        ,,
        """
        let result = CSVImportParser.parse(csv)
        #expect(result.format == .generic)
        // 完整行正常入列；「2026-06-02,支出」只有 2 列，找不出三要素，计一次 skipped
        #expect(result.rows.count == 1)
        #expect(result.rows[0].occurredOn == "2026-06-01")
        // 「,,」三个单元格全空，splitCsvRecords 按「全空白记录」丢弃（文档注释明确此意图）：
        // 不进 rows 也不计 skipped——原断言 rows.count == 2 / skipped == 2 会让 rows[1] 越界崩溃
        #expect(result.skipped == 1)
    }
}
