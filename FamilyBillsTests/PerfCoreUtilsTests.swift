import Foundation
import Testing
@testable import FamilyBills

/// W1 性能改造后的核心工具回归：
/// Hashtags 纯 Swift 切分、LedgerDate 的 ASCII / Sakamoto 快路径、Money 纯字节校验、
/// AppSheet.id 轻量确定性摘要（FamilyBillsTests/PerfCoreUtilsTests.swift）
@Suite("性能核心工具回归")
struct PerfCoreUtilsTests {

    // MARK: - Hashtags

    @Test("Hashtags：纯文本备注整段返回，无标签")
    func plainNoteSegments() {
        let note = "今天买了菜，没有标签"
        #expect(Hashtags.segments(note) == [NoteSegment(kind: .text, value: note)])
        #expect(Hashtags.tags(note).isEmpty)
    }

    @Test("Hashtags：# 与全角 ＃ 都识别，标签值不带井号")
    func halfAndFullWidthMarkers() {
        #expect(Hashtags.segments("#装修") == [NoteSegment(kind: .tag, value: "装修")])
        #expect(Hashtags.tags("#装修") == ["装修"])
        #expect(Hashtags.tags("买菜 ＃旅行 记一笔") == ["旅行"])
        // 段带序号（ForEach 身份）：比较整段时要把 index 一起写上
        #expect(Hashtags.segments("买菜 ＃旅行") == [
            NoteSegment(kind: .text, value: "买菜 ", index: 0),
            NoteSegment(kind: .tag, value: "旅行", index: 1),
        ])
    }

    @Test("Hashtags：标签最多 20 个字符，超出部分留在正文")
    func twentyCharacterLimit() {
        let twenty = String(repeating: "好", count: 20)
        let segments = Hashtags.segments("#" + twenty + "后续文字")
        #expect(segments == [
            NoteSegment(kind: .tag, value: twenty, index: 0),
            NoteSegment(kind: .text, value: "后续文字", index: 1),
        ])
        // 21 个连续非空白字符只取前 20 个
        #expect(Hashtags.segments("#" + twenty + "多") == [
            NoteSegment(kind: .tag, value: twenty, index: 0),
            NoteSegment(kind: .text, value: "多", index: 1),
        ])
        #expect(Hashtags.tags("#" + twenty + "多") == [twenty])
    }

    @Test("Hashtags：tags 保持出现顺序并去重")
    func deduplicatesInOrder() {
        #expect(Hashtags.tags("#旅行 #装修 #旅行 #孩子 #装修") == ["旅行", "装修", "孩子"])
    }

    @Test("Hashtags：相邻标签各自成段")
    func adjacentTags() {
        #expect(Hashtags.tags("#装修#旅行") == ["装修", "旅行"])
        #expect(Hashtags.segments("#装修#旅行") == [
            NoteSegment(kind: .tag, value: "装修", index: 0),
            NoteSegment(kind: .tag, value: "旅行", index: 1),
        ])
    }

    @Test("Hashtags：空白结束标签；孤立的井号不成标签")
    func whitespaceAndLoneHash() {
        #expect(Hashtags.tags("#装修 #旅行") == ["装修", "旅行"])
        #expect(Hashtags.segments("#") == [NoteSegment(kind: .text, value: "#")])
        #expect(Hashtags.tags("##装修") == ["装修"])
        #expect(Hashtags.tags("# \n#装修") == ["装修"])
    }

    // MARK: - LedgerDate

    @Test("LedgerDate.dayLabel：闰年与平年的星期都算对")
    func dayLabelWeekdays() {
        #expect(LedgerDate.dayLabel("2024-02-29") == "2月29日 周四")
        #expect(LedgerDate.dayLabel("2024-03-01") == "3月1日 周五")
        #expect(LedgerDate.dayLabel("2023-03-01") == "3月1日 周三")
        #expect(LedgerDate.dayLabel("2025-01-01") == "1月1日 周三")
        // 固定 today 注入：不随测试运行日期漂移（跑到 2026-12-10 当天会返回「今天」）
        #expect(LedgerDate.dayLabel("2026-12-10", today: "2026-12-20") == "12月10日 周四")
        #expect(LedgerDate.dayLabel("2023-12-10") == "12月10日 周日")
    }

    @Test("LedgerDate.dayLabel：今天与非法日期")
    func dayLabelTodayAndInvalid() {
        #expect(LedgerDate.dayLabel(LedgerDate.today()) == "今天")
        #expect(LedgerDate.dayLabel("2026-02-30") == "2026-02-30")
        #expect(LedgerDate.dayLabel("not-a-date") == "not-a-date")
    }

    @Test("LedgerDate.isValidMonth：四位数年份 + 01 到 12 的两位月份")
    func monthValidation() {
        #expect(LedgerDate.isValidMonth("2026-12"))
        #expect(LedgerDate.isValidMonth("1900-01"))
        #expect(!LedgerDate.isValidMonth("2026-13"))
        #expect(!LedgerDate.isValidMonth("2026-00"))
        #expect(!LedgerDate.isValidMonth("1899-12"))
        #expect(!LedgerDate.isValidMonth("2026-1"))
        #expect(!LedgerDate.isValidMonth("2026"))
        #expect(!LedgerDate.isValidMonth("2026-+1"))
    }

    @Test("LedgerDate.isValidDate：真实存在的日期才算合法")
    func dateValidation() {
        #expect(LedgerDate.isValidDate("2024-02-29"))
        #expect(LedgerDate.isValidDate("2026-12-31"))
        #expect(LedgerDate.isValidDate("1900-01-01"))
        #expect(!LedgerDate.isValidDate("2026-02-30"))
        #expect(!LedgerDate.isValidDate("2026-02-29"))
        #expect(!LedgerDate.isValidDate("2026-13-01"))
        #expect(!LedgerDate.isValidDate("2026-12-32"))
        #expect(!LedgerDate.isValidDate("2026-12-3"))
        #expect(!LedgerDate.isValidDate("2026/12/31"))
        #expect(!LedgerDate.isValidDate("2026-12"))
    }

    // MARK: - Money

    @Test("Money.format / plain：千分位、负数、零的输出口径不变")
    func moneyFormatAndPlain() {
        let value = Money.parse("1234.5") ?? Decimal(0)
        #expect(Money.format(value) == "1,234.50")
        #expect(Money.plain(value) == "1234.50")
        let negative = Money.parse("-1234.5") ?? Decimal(0)
        #expect(Money.format(negative) == "-1,234.50")
        #expect(Money.plain(negative) == "-1234.50")
        #expect(Money.format(Decimal(0)) == "0.00")
        #expect(Money.format(Money.parse("99") ?? Decimal(0)) == "99.00")
    }

    @Test("Money.isValidAmount：大于 0、最多 8 位整数 2 位小数")
    func amountValidation() {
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
        #expect(!Money.isValidAmount("12."))
        #expect(!Money.isValidAmount("abc"))
    }

    @Test("Money.isDecimalText：允许 0 与负号，其余口径一致")
    func decimalTextValidation() {
        #expect(Money.isDecimalText("0"))
        #expect(Money.isDecimalText("-12.5"))
        #expect(Money.isDecimalText("1234"))
        #expect(Money.isDecimalText(" -3.25 "))
        #expect(!Money.isDecimalText("-.5"))
        #expect(!Money.isDecimalText("1.234"))
        #expect(!Money.isDecimalText("--1"))
        #expect(!Money.isDecimalText("1,234"))
        #expect(!Money.isDecimalText(""))
    }

    // MARK: - AppSheet.id

    /// 27 个字段的账目测试样例
    private func makeEntry(id: Int) -> Entry {
        Entry(
            id: id,
            type: .expense,
            amount: Decimal(string: "12.34", locale: nil) ?? Decimal(0),
            categoryId: 1,
            categoryName: "餐饮",
            categoryIcon: "fork.knife",
            categoryColor: "#dc8d65",
            memberId: 2,
            memberNickname: "成员",
            beneficiary: nil,
            accountId: nil,
            accountName: nil,
            occurredOn: "2026-12-11",
            occurredTime: "09:30:00",
            note: "#午餐",
            createdBy: 2,
            createdByNickname: "成员",
            updatedBy: 2,
            updatedByNickname: "成员",
            createdAt: Date(timeIntervalSince1970: 0),
            updatedAt: Date(timeIntervalSince1970: 0),
            version: 1,
            businessKind: .normal,
            sourceEntryId: nil,
            discountAmount: nil,
            budgetNotice: nil,
            anomalyNotice: nil
        )
    }

    private func makeTransfer(id: Int) -> Transfer {
        Transfer(
            id: id,
            outAccountId: 1,
            outAccountName: "招行",
            inAccountId: 2,
            inAccountName: "信用卡",
            amount: Decimal(string: "500.00", locale: nil) ?? Decimal(0),
            feeAmount: nil,
            memberId: 2,
            memberNickname: "成员",
            occurredOn: "2026-12-11",
            occurredTime: nil,
            note: nil,
            createdBy: 2,
            createdByNickname: "成员",
            createdAt: Date(timeIntervalSince1970: 0),
            version: 1
        )
    }

    @Test("AppSheet.id：确定性，且不同 Sheet 互不相同")
    func sheetIDsDeterministicAndUnique() {
        let entryA = makeEntry(id: 7)
        let entryB = makeEntry(id: 8)
        let sheets: [AppSheet] = [
            .editor(.newEntry),
            .editor(.editEntry(entryA)),
            .editor(.copyEntry(EntrySeed(type: .expense, amount: "12.5", categoryID: 1, note: "#午饭"))),
            .editor(.newTransfer(nil)),
            .editor(.newTransfer(TransferSeed(inAccountID: 2, note: "还款"))),
            .editor(.editTransfer(makeTransfer(id: 3))),
            .recovery(entryA),
            .receivableEditor(ReceivableEditorContext(mode: .mark(kind: "REIMBURSEMENT"), source: nil, receivable: nil)),
            .receivableEditor(ReceivableEditorContext(mode: .receipt, source: nil, receivable: nil)),
            .receivableEditor(ReceivableEditorContext(mode: .edit,
                                                       source: ReceivableMarkSource(id: 1, version: 2,
                                                                                    amount: Decimal(string: "66.00", locale: nil) ?? Decimal(0),
                                                                                    categoryName: "餐饮",
                                                                                    occurredOn: "2026-12-11"),
                                                       receivable: nil)),
            .entryDetail(entryA),
            .entryDetail(entryB),
            .transfers(month: "2026-12", start: "2026-12-01", end: "2026-12-31"),
            .statement(id: 5),
            .chat,
            .join(token: "abc"),
        ]
        let ids = sheets.map { sheet in sheet.id }
        // 确定性：同一 sheet 两次求值结果一致
        for (sheet, id) in zip(sheets, ids) {
            #expect(sheet.id == id)
        }
        // 互不相同
        #expect(Set(ids).count == ids.count)
        // 同一账目详情保持同一身份；不同账目身份不同
        #expect(AppSheet.entryDetail(entryA).id == AppSheet.entryDetail(entryA).id)
        #expect(AppSheet.entryDetail(entryA).id != AppSheet.entryDetail(entryB).id)
    }
}
