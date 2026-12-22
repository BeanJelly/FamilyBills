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
        guard let utc = TimeZone(identifier: "UTC") else {
            Issue.record("无法构造 UTC 时区")
            return
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        guard let date = calendar.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 16, minute: 30)) else {
            Issue.record("无法构造测试日期")
            return
        }
        #expect(LedgerDate.string(from: date) == "2026-12-10")
    }

    @Test("shiftMonth：向早年月翻、四位年份补零、极端 offset 不溢出")
    func shiftMonthEdges() {
        // 跨多年负偏移：1900-01 往前一个月是 1899-12（四位补零由 paddedYear 保证）
        #expect(LedgerDate.shiftMonth("1900-01", -1) == "1899-12")
        // 千位以内年份照常补足四位（字典序比较依赖它）
        #expect(LedgerDate.shiftMonth("0999-01", 1) == "0999-02")
        // 极端 offset 先收敛再计算：不整型溢出，结果收敛到 1…9999 年的边界
        #expect(LedgerDate.shiftMonth("2026-12", Int.max) == "9999-12")
        #expect(LedgerDate.shiftMonth("2026-12", Int.min) == "0001-12")
        // 非法年月原样返回
        #expect(LedgerDate.shiftMonth("bad", 1) == "bad")
    }

    @Test("isValidDate 下限与 monthRange 非法输入")
    func validityAndRangeBounds() {
        #expect(!LedgerDate.isValidDate("1899-12-31"))
        #expect(LedgerDate.isValidDate("1900-01-01"))
        #expect(!LedgerDate.isValidDate("1899-02-29"))
        // 非法年月不产出垃圾边界：起止都是空串
        #expect(LedgerDate.monthRange("bad") == (start: "", end: ""))
        #expect(LedgerDate.monthRange("2026-13") == (start: "", end: ""))
        #expect(LedgerDate.monthRange("1899-12") == (start: "", end: ""))
    }

    @Test("shanghaiClockTime 固定两位 HH:mm（上海时区口径）")
    func shanghaiClockTimeIsStable() {
        guard let utc = TimeZone(identifier: "UTC") else {
            Issue.record("无法构造 UTC 时区")
            return
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        // UTC 16:30 = 上海次日 00:30：两位补零不依赖设备设置
        guard let beforeMidnight = calendar.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 16, minute: 30)),
              let afternoon = calendar.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 6, minute: 5)) else {
            Issue.record("无法构造测试日期")
            return
        }
        #expect(LedgerDate.shanghaiClockTime(beforeMidnight) == "00:30")
        #expect(LedgerDate.shanghaiClockTime(afternoon) == "14:05")
    }

    @Test("timeLabel 按冒号切段：一位时刻不截破，异常输入原样返回")
    func timeLabelSplitsOnColon() {
        #expect(LedgerDate.timeLabel("9:05:00") == "9:05")
        #expect(LedgerDate.timeLabel("09:05") == "09:05")
        #expect(LedgerDate.timeLabel("23:59:59") == "23:59")
        #expect(LedgerDate.timeLabel("") == "")
        #expect(LedgerDate.timeLabel(nil) == "")
        // 没有冒号：原样返回（不猜格式）
        #expect(LedgerDate.timeLabel("9") == "9")
    }

    @Test("clockTime 固定输出 HH:mm 两位数（24 小时制，不足补零）")
    func clockTimeIsAlwaysHourColonMinute() {
        // 与 clockTime 同用当前日历构造，断言不受设备时区 / 12 小时制设置影响
        let calendar = Calendar.current
        var components = calendar.dateComponents([.year, .month, .day], from: Date())
        components.hour = 14
        components.minute = 5
        let afternoon = calendar.date(from: components)
        #expect(afternoon != nil)
        if let afternoon {
            #expect(LedgerDate.clockTime(afternoon) == "14:05")
        }
        components.hour = 0
        components.minute = 30
        let afterMidnight = calendar.date(from: components)
        #expect(afterMidnight != nil)
        if let afterMidnight {
            // 00:30 不能输出成 0:30（依赖系统 12/24 小时制设置就是老 bug）
            #expect(LedgerDate.clockTime(afterMidnight) == "00:30")
        }
        components.hour = 23
        components.minute = 59
        let lastMinute = calendar.date(from: components)
        #expect(lastMinute != nil)
        if let lastMinute {
            #expect(LedgerDate.clockTime(lastMinute) == "23:59")
        }
    }
}

/// 月份选择器的年/月边界、未来月拦截与年份列表排序（MonthPicker.swift 里的 MonthPickerMath）
@Suite("月份选择器逻辑")
struct MonthPickerMathTests {
    @Test("不允许未来月时，未来年份与未来月份一律拦截并收敛到当前月")
    func blocksFutureYearAndMonth() {
        #expect(!MonthPickerMath.isAllowed(year: 2026, monthNumber: 5, allowFuture: false, currentMonth: "2026-04"))
        #expect(!MonthPickerMath.isAllowed(year: 2027, monthNumber: 1, allowFuture: false, currentMonth: "2026-04"))
        #expect(MonthPickerMath.isAllowed(year: 2026, monthNumber: 4, allowFuture: false, currentMonth: "2026-04"))
        #expect(MonthPickerMath.isAllowed(year: 2025, monthNumber: 12, allowFuture: false, currentMonth: "2026-04"))

        #expect(MonthPickerMath.clamp(year: 2026, monthNumber: 12, allowFuture: false, currentMonth: "2026-04") == "2026-04")
        #expect(MonthPickerMath.clamp(year: 2028, monthNumber: 2, allowFuture: false, currentMonth: "2026-04") == "2026-04")
        #expect(MonthPickerMath.step("2026-04", by: 1, allowFuture: false, currentMonth: "2026-04") == "2026-04")
    }

    @Test("允许未来月时可跨年步进且受 1900-01 / 9999-12 上下界约束")
    func allowsFutureAndRespectsBounds() {
        #expect(MonthPickerMath.isAllowed(year: 2027, monthNumber: 6, allowFuture: true, currentMonth: "2026-12"))
        #expect(MonthPickerMath.step("2026-12", by: 1, allowFuture: true, currentMonth: "2026-12") == "2027-01")
        #expect(MonthPickerMath.step("1900-01", by: -1, allowFuture: true, currentMonth: "2026-12") == "1900-01")
        #expect(MonthPickerMath.step("9999-12", by: 1, allowFuture: true, currentMonth: "2026-12") == "9999-12")
    }

    @Test("年份列表降序排列且包含已选年份")
    func yearOptionsDescending() {
        let noFuture = MonthPickerMath.yearOptions(selectedYear: 2026, allowFuture: false, currentYear: 2026)
        #expect(noFuture.first == 2026)
        #expect(noFuture.last == 2016)

        let withFuture = MonthPickerMath.yearOptions(selectedYear: 2026, allowFuture: true, currentYear: 2026)
        #expect(withFuture.first == 2027)
        #expect(withFuture.contains(2026))

        let older = MonthPickerMath.yearOptions(selectedYear: 2010, allowFuture: false, currentYear: 2026)
        #expect(older.last == 2010)
    }
}

/// 预算范围校验（BudgetModel.isValidScope）：空串 = 默认预算，越界年月拦截
@Suite("预算范围校验")
struct BudgetScopeTests {
    @Test("空串代表默认预算；边界年月 1900-01 / 9999-12 合法，越界拦截")
    func validatesScope() {
        #expect(BudgetModel.isValidScope(""))
        #expect(BudgetModel.isValidScope("2026-12"))
        #expect(BudgetModel.isValidScope("1900-01"))
        #expect(BudgetModel.isValidScope("9999-12"))
        #expect(!BudgetModel.isValidScope("1899-12"))
        #expect(!BudgetModel.isValidScope("10000-01"))
        #expect(!BudgetModel.isValidScope("2026-13"))
    }
}

/// 财务日历翻月（SubscriptionsModel）：放开未来月 + 1900-01 / 9999-12 边界约束
@Suite("财务日历翻月")
struct FinanceCalendarShiftTests {
    @Test("允许从当月向未来月翻页，且受 1900-01 / 9999-12 约束")
    func canShiftIntoFutureMonths() {
        #expect(SubscriptionsModel.canShiftCalendar("2026-12", by: 1))
        #expect(SubscriptionsModel.canShiftCalendar("2026-12", by: 36))
        #expect(SubscriptionsModel.canShiftCalendar("9999-11", by: 1))
        #expect(!SubscriptionsModel.canShiftCalendar("1900-01", by: -1))
        #expect(!SubscriptionsModel.canShiftCalendar("9999-12", by: 1))
        #expect(!SubscriptionsModel.canShiftCalendar("bad-month", by: 1))
    }

    @Test("MonthPickerMath 以 allowFuture 放开未来方向步进与收敛")
    func mathStepsIntoFuture() {
        #expect(MonthPickerMath.step("2026-12", by: 1, allowFuture: true, currentMonth: "2026-12") == "2027-01")
        #expect(MonthPickerMath.step("2030-06", by: -1, allowFuture: true, currentMonth: "2026-12") == "2030-05")
        #expect(MonthPickerMath.clamp(year: 2030, monthNumber: 6, allowFuture: true, currentMonth: "2026-12") == "2030-06")
        #expect(MonthPickerMath.clamp(year: 1899, monthNumber: 6, allowFuture: true, currentMonth: "2026-12") == "1900-01")
        #expect(MonthPickerMath.isAllowed(year: 2030, monthNumber: 6, allowFuture: true, currentMonth: "2026-12"))
    }

    @Test("clampedCalendarMonth 把越界年月收敛回 1900-01 … 9999-12")
    func clampsCalendarMonth() {
        #expect(SubscriptionsModel.clampedCalendarMonth("1899-12") == "1900-01")
        #expect(SubscriptionsModel.clampedCalendarMonth("10000-01") == "9999-12")
        #expect(SubscriptionsModel.clampedCalendarMonth("2026-08") == "2026-08")
    }
}

/// 周期账单起止日期（RecurringFormModel 的两个纯辅助）
@Suite("周期账单起止日期")
struct RecurringFormDateTests {
    @Test("编辑已过期规则时保留原截止日期作下界，其余一律取今天")
    func endDateLowerBound() {
        #expect(RecurringFormModel.endDateLowerBound(today: "2026-12-13",
                                                     originalEndDate: "2026-01-01") == "2026-01-01")
        #expect(RecurringFormModel.endDateLowerBound(today: "2026-12-13",
                                                     originalEndDate: "2026-12-31") == "2026-12-13")
        #expect(RecurringFormModel.endDateLowerBound(today: "2026-12-13", originalEndDate: nil) == "2026-12-13")
        #expect(RecurringFormModel.endDateLowerBound(today: "2026-12-13",
                                                     originalEndDate: "bad-date") == "2026-12-13")
    }

    @Test("起始日期在未来时默认截止日期取起始日期，不产生 start > end 倒挂")
    func defaultEndDate() {
        #expect(RecurringFormModel.defaultEndDate(today: "2026-12-13",
                                                  startDate: "2027-03-01") == "2027-03-01")
        #expect(RecurringFormModel.defaultEndDate(today: "2026-12-13",
                                                  startDate: "2026-12-01") == "2026-12-13")
        #expect(RecurringFormModel.defaultEndDate(today: "2026-12-13", startDate: nil) == "2026-12-13")
        #expect(RecurringFormModel.defaultEndDate(today: "2026-12-13",
                                                  startDate: "bad-date") == "2026-12-13")
    }
}
