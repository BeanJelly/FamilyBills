import Foundation

/// 账本日期工具：业务上的「今天 / 本月」一律按 Asia/Shanghai；日期 = "yyyy-MM-dd"，时刻 = "HH:mm[:ss]"
enum LedgerDate {
    static let shanghai: TimeZone = TimeZone(identifier: "Asia/Shanghai") ?? TimeZone(secondsFromGMT: 28_800) ?? .current

    /// calendar.component(.weekday) 周日 = 1 → 下标 (weekday + 5) % 7
    private static let weekdayNames = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]

    /// Calendar 非 Sendable，本枚举不得持有静态实例，一律函数内创建
    private static func calendar(_ timeZone: TimeZone) -> Calendar {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = timeZone
        return gregorian
    }

    private static func two(_ number: Int) -> String {
        number >= 10 ? String(number) : "0" + String(number)
    }

    private static func weekdayName(_ weekday: Int) -> String {
        let index = (weekday + 5) % 7
        return weekdayNames.indices.contains(index) ? weekdayNames[index] : ""
    }

    // MARK: - 当前时刻

    static func today() -> String {
        string(from: Date())
    }

    static func nowTime() -> String {
        let components = calendar(shanghai).dateComponents([.hour, .minute], from: Date())
        return two(components.hour ?? 0) + ":" + two(components.minute ?? 0)
    }

    static func currentMonth() -> String {
        let components = calendar(shanghai).dateComponents([.year, .month], from: Date())
        return String(components.year ?? 0) + "-" + two(components.month ?? 0)
    }

    static func currentYear() -> Int {
        calendar(shanghai).component(.year, from: Date())
    }

    // MARK: - 年月运算

    static func monthRange(_ month: String) -> (start: String, end: String) {
        (month + "-01", month + "-" + two(daysInMonth(month)))
    }

    static func shiftMonth(_ month: String, _ offset: Int) -> String {
        guard let parts = monthParts(month) else { return month }
        let total = parts.year * 12 + (parts.month - 1) + offset
        let year = total / 12
        let number = total % 12 + 1
        return String(year) + "-" + two(number)
    }

    static func shiftDays(_ day: String, _ offset: Int) -> String {
        guard let parsed = parse(day) else { return day }
        let shifted = calendar(shanghai).date(byAdding: .day, value: offset, to: parsed) ?? parsed
        return string(from: shifted)
    }

    static func daysInMonth(_ month: String) -> Int {
        guard let parts = monthParts(month), parts.month >= 1, parts.month <= 12 else { return 0 }
        var components = DateComponents()
        components.year = parts.year
        components.month = parts.month
        components.day = 1
        let shanghaiCalendar = calendar(shanghai)
        guard let first = shanghaiCalendar.date(from: components),
              let range = shanghaiCalendar.range(of: .day, in: .month, for: first) else { return 0 }
        return range.count
    }

    /// "2026-12" → 2026
    static func year(of month: String) -> Int {
        monthParts(month)?.year ?? 0
    }

    /// "2026-12" → 12
    static func monthNumber(of month: String) -> Int {
        monthParts(month)?.month ?? 0
    }

    static func isValidMonth(_ value: String) -> Bool {
        guard value.range(of: "^\\d{4}-(0[1-9]|1[0-2])$", options: .regularExpression) != nil else { return false }
        return year(of: value) >= 1900
    }

    static func isValidDate(_ value: String) -> Bool {
        guard value.range(of: "^\\d{4}-\\d{2}-\\d{2}$", options: .regularExpression) != nil else { return false }
        return parse(value) != nil
    }

    // MARK: - 展示

    /// 今天 → "今天"；否则 "12月10日 周三"（手工拼接，不用 DateFormatter）
    static func dayLabel(_ date: String) -> String {
        if date == today() { return "今天" }
        guard let parsed = parse(date) else { return date }
        let shanghaiCalendar = calendar(shanghai)
        let month = shanghaiCalendar.component(.month, from: parsed)
        let day = shanghaiCalendar.component(.day, from: parsed)
        let weekday = shanghaiCalendar.component(.weekday, from: parsed)
        return "\(month)月\(day)日 " + weekdayName(weekday)
    }

    /// "周一" … "周日"
    static func weekdayLabel(_ date: String) -> String {
        guard let parsed = parse(date) else { return "" }
        let weekday = calendar(shanghai).component(.weekday, from: parsed)
        return weekdayName(weekday)
    }

    /// "2026 年 12 月"
    static func monthLabel(_ month: String) -> String {
        "\(String(year(of: month))) 年 \(String(monthNumber(of: month))) 月"
    }

    /// "HH:mm:ss" → "HH:mm"；nil / 空 → ""
    static func timeLabel(_ value: String?) -> String {
        guard let value, !value.isEmpty else { return "" }
        return String(value.prefix(5))
    }

    /// "HH:mm" → "HH:mm:ss"
    static func normalizeTime(_ value: String) -> String {
        value.count == 5 ? value + ":00" : value
    }

    /// 设备本地时区 "HH:mm"
    static func clockTime(_ date: Date) -> String {
        date.formatted(Date.FormatStyle.dateTime.hour().minute())
    }

    /// 设备本地时区 "2026/11/16 09:12:33"
    static func timestamp(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .standard, locale: Locale(identifier: "zh_CN")))
    }

    /// 录入 / 修改时间的简短展示（上海时区）：今年 → "12-11 14:06"，其它年份 → "2024-05-06 10:22"
    static func shortStamp(_ date: Date) -> String {
        let parts = calendar(shanghai).dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let text = two(parts.month ?? 0) + "-" + two(parts.day ?? 0) + " " + two(parts.hour ?? 0) + ":" + two(parts.minute ?? 0)
        return parts.year == currentYear() ? text : String(parts.year ?? 0) + "-" + text
    }

    // MARK: - 解析与转换

    /// 宽容解析接口时间戳：接受 `2026-11-16T09:12:33.123456+08:00`（小数秒 0–9 位）、`…Z`、
    /// `…±HH:MM`、`2026-11-16T09:12:33`（无时区按上海）、`2026-11-16`（当天 00:00 上海时间）
    static func parse(_ value: String) -> Date? {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let characters = Array(text)
        guard characters.count >= 10 else { return nil }
        guard characters[4] == "-", characters[7] == "-" else { return nil }
        let yearText = String(characters[0..<4])
        let monthText = String(characters[5..<7])
        let dayText = String(characters[8..<10])
        guard let year = Int(yearText), let month = Int(monthText), let day = Int(dayText),
              yearText.count == 4, monthText.count == 2, dayText.count == 2,
              month >= 1, month <= 12, day >= 1, day <= 31 else { return nil }

        var hour = 0
        var minute = 0
        var second = 0
        var millisecond = 0
        var offsetSeconds: Int?
        var cursor = 10

        if cursor < characters.count {
            guard characters[cursor] == "T" || characters[cursor] == "t" || characters[cursor] == " " else { return nil }
            cursor += 1
            guard characters.count >= cursor + 5, characters[cursor + 2] == ":" else { return nil }
            let hourText = String(characters[cursor..<(cursor + 2)])
            let minuteText = String(characters[(cursor + 3)..<(cursor + 5)])
            guard let parsedHour = Int(hourText), let parsedMinute = Int(minuteText),
                  hourText.count == 2, minuteText.count == 2,
                  parsedHour <= 23, parsedMinute <= 59 else { return nil }
            hour = parsedHour
            minute = parsedMinute
            cursor += 5
            if cursor < characters.count, characters[cursor] == ":" {
                guard characters.count >= cursor + 3 else { return nil }
                let secondText = String(characters[(cursor + 1)..<(cursor + 3)])
                guard let parsedSecond = Int(secondText), secondText.count == 2, parsedSecond <= 59 else { return nil }
                second = parsedSecond
                cursor += 3
            }
            if cursor < characters.count, characters[cursor] == "." || characters[cursor] == "," {
                cursor += 1
                var fraction = ""
                while cursor < characters.count, let digit = characters[cursor].wholeNumberValue, digit >= 0, digit <= 9 {
                    if fraction.count < 3 { fraction.append(characters[cursor]) }
                    cursor += 1
                }
                guard !fraction.isEmpty else { return nil }
                while fraction.count < 3 { fraction += "0" }
                millisecond = Int(fraction) ?? 0
            }
            if cursor < characters.count {
                let marker = characters[cursor]
                if marker == "Z" || marker == "z" {
                    offsetSeconds = 0
                    cursor += 1
                } else if marker == "+" || marker == "-" {
                    guard characters.count >= cursor + 6, characters[cursor + 3] == ":" else { return nil }
                    let offsetHourText = String(characters[(cursor + 1)..<(cursor + 3)])
                    let offsetMinuteText = String(characters[(cursor + 4)..<(cursor + 6)])
                    guard let offsetHour = Int(offsetHourText), let offsetMinute = Int(offsetMinuteText),
                          offsetHourText.count == 2, offsetMinuteText.count == 2,
                          offsetHour <= 23, offsetMinute <= 59 else { return nil }
                    let magnitude = offsetHour * 3600 + offsetMinute * 60
                    offsetSeconds = marker == "+" ? magnitude : -magnitude
                    cursor += 6
                } else {
                    return nil
                }
            }
            guard cursor == characters.count else { return nil }
        }

        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = second
        components.nanosecond = millisecond * 1_000_000

        var gregorian = Calendar(identifier: .gregorian)
        if offsetSeconds != nil {
            gregorian.timeZone = TimeZone(secondsFromGMT: 0) ?? shanghai
        } else {
            gregorian.timeZone = shanghai
        }
        guard let wallClock = gregorian.date(from: components) else { return nil }
        // 校验日期真实存在：2026-02-30 会被日历顺延到 3 月，必须原样对得上才接受
        let checked = gregorian.dateComponents([.year, .month, .day], from: wallClock)
        guard checked.year == year, checked.month == month, checked.day == day else { return nil }
        if let offset = offsetSeconds {
            return wallClock.addingTimeInterval(-TimeInterval(offset))
        }
        return wallClock
    }

    /// Date → "yyyy-MM-dd"（按 Asia/Shanghai 的年月日；DatePicker 用）
    static func string(from date: Date) -> String {
        let components = calendar(shanghai).dateComponents([.year, .month, .day], from: date)
        return String(components.year ?? 0) + "-" + two(components.month ?? 0) + "-" + two(components.day ?? 0)
    }

    // MARK: - 内部实现

    /// "yyyy-MM" → (year, month)；格式不对返回 nil
    private static func monthParts(_ month: String) -> (year: Int, month: Int)? {
        let segments = month.split(separator: "-", omittingEmptySubsequences: false)
        guard segments.count == 2, segments[0].count == 4, segments[1].count == 2,
              let year = Int(segments[0]), let number = Int(segments[1]) else { return nil }
        return (year, number)
    }
}
