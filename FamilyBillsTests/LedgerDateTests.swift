import Foundation
import Testing
@testable import FamilyBills

/// 日期解析与年月换算（FamilyBills/Core/Utilities/LedgerDate.swift）
/// 接口时间戳是 OffsetDateTime，小数秒位数不固定——解析失败会让整份响应解码失败，所以这里逐种写法都验。
@Suite("日期解析与换算")
struct LedgerDateTests {
    @Test("带时区偏移、带 Z、带任意位数小数秒的时间戳都认，且表示同一时刻")
    func parsesTimestamps() {
        let offset = LedgerDate.parse("2026-11-16T09:12:33.123456+08:00")
        let zulu = LedgerDate.parse("2026-11-16T01:12:33.123Z")
        let noFraction = LedgerDate.parse("2026-11-16T01:12:33Z")
        let nineDigits = LedgerDate.parse("2026-11-16T01:12:33.123456789Z")
        #expect(offset != nil)
        #expect(offset == zulu)
        #expect(zulu == nineDigits)
        #expect(zulu != noFraction)
        if let zulu, let noFraction {
            // Date 的秒数是 Double，只比较到微秒
            #expect(abs(zulu.timeIntervalSince(noFraction) - 0.123) < 0.000001)
        }
    }

    @Test("不带时区的时间戳与纯日期按上海时间理解")
    func parsesShanghaiWallClock() {
        let naive = LedgerDate.parse("2026-11-16T09:12:33")
        let dateOnly = LedgerDate.parse("2026-11-16")
        #expect(naive == LedgerDate.parse("2026-11-16T09:12:33+08:00"))
        #expect(dateOnly == LedgerDate.parse("2026-11-16T00:00:00+08:00"))
    }

    @Test("不存在的日期和坏格式返回 nil")
    func rejectsBadInput() {
        #expect(LedgerDate.parse("2026-02-30") == nil)
        #expect(LedgerDate.parse("2026-13-01") == nil)
        #expect(LedgerDate.parse("2026-11-16T25:00:00Z") == nil)
        #expect(LedgerDate.parse("2026-11-16T09:12:33+08:0") == nil)
        #expect(LedgerDate.parse("not-a-date") == nil)
        #expect(LedgerDate.parse("2026/11/16") == nil)
        #expect(!LedgerDate.isValidDate("2026-02-30"))
        #expect(LedgerDate.isValidDate("2024-02-29"))
        #expect(!LedgerDate.isValidMonth("2026-13"))
        #expect(!LedgerDate.isValidMonth("1899-12"))
        #expect(LedgerDate.isValidMonth("1900-01"))
    }

    @Test("闰年的月范围、跨年翻月、跨年加天")
    func monthAndDayArithmetic() {
        #expect(LedgerDate.monthRange("2024-02").start == "2024-02-01")
        #expect(LedgerDate.monthRange("2024-02").end == "2024-02-29")
        #expect(LedgerDate.monthRange("2026-02").end == "2026-02-28")
        #expect(LedgerDate.shiftMonth("2026-12", 1) == "2027-01")
        #expect(LedgerDate.shiftMonth("2026-01", -1) == "2025-12")
        #expect(LedgerDate.shiftMonth("2026-07", -13) == "2025-06")
        #expect(LedgerDate.shiftDays("2026-12-31", 1) == "2027-01-01")
        #expect(LedgerDate.shiftDays("2024-03-01", -1) == "2024-02-29")
    }

    @Test("Date → yyyy-MM-dd 按上海时区取年月日")
    func stringFromDateTimezone() {
        // 2026-12-10 00:30 上海时间 = 2026-12-09 16:30 UTC：即使设备在别的时区，也要写成 12-10
        let utc = TimeZone(identifier: "UTC")!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        let date = calendar.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 16, minute: 30))!
        #expect(LedgerDate.string(from: date) == "2026-12-10")
    }
}
