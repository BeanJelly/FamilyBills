import Foundation

/// 账本日期工具：业务上的「今天 / 本月」一律按 Asia/Shanghai；日期 = "yyyy-MM-dd"，时刻 = "HH:mm[:ss]"
enum LedgerDate {
    static let shanghai: TimeZone = TimeZone(identifier: "Asia/Shanghai") ?? TimeZone(secondsFromGMT: 28_800) ?? .current

    /// calendar.component(.weekday) 周日 = 1 → 下标 (weekday + 5) % 7
    private static let weekdayNames = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]

    /// 上海时区的公历日历。Foundation 里 Calendar 已是 Sendable，可静态持有：
    /// 避免每次调用都新建 Calendar（dayLabel / shortStamp 这类每行都会跑的路径开销明显）
    static let shanghaiCalendar: Calendar = {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = shanghai
        return gregorian
    }()

    /// 解析带时区偏移的时间戳时使用的 UTC 日历
    private static let utcCalendar: Calendar = {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = TimeZone(secondsFromGMT: 0) ?? shanghai
        return gregorian
    }()

    /// 设备本地时区的公历日历（clockTime / timestamp 用）：Calendar.current 可能随地区设置
    /// 变成佛历 / 伊斯兰历，年份分量会差几十年，这里显式钉死公历
    private static let localCalendar: Calendar = {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = .current
        return gregorian
    }()

    /// "2026/11/16 09:12:33" 样式（zh_CN 公历），静态持有避免每次调用重建 FormatStyle；
    /// 日历同样钉死公历：设备地区是佛历 / 伊斯兰历时 zh_CN locale 的默认日历也会跟着走
    private static let timestampStyle: Date.FormatStyle = {
        var style = Date.FormatStyle(date: .abbreviated, time: .standard,
                                     locale: Locale(identifier: "zh_CN"))
        style.calendar = localCalendar
        return style
    }()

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
        let components = shanghaiCalendar.dateComponents([.hour, .minute], from: Date())
        return two(components.hour ?? 0) + ":" + two(components.minute ?? 0)
    }

    static func currentMonth() -> String {
        let components = shanghaiCalendar.dateComponents([.year, .month], from: Date())
        return String(components.year ?? 0) + "-" + two(components.month ?? 0)
    }

    static func currentYear() -> Int {
        shanghaiCalendar.component(.year, from: Date())
    }

    // MARK: - 年月运算

    static func monthRange(_ month: String) -> (start: String, end: String) {
        // 非法年月（"bad" / "2026-13"）不产出 "bad-00" 这类垃圾边界：直接返回空串
        guard let parts = monthParts(month), parts.year >= 1900, parts.month >= 1, parts.month <= 12 else {
            return ("", "")
        }
        return (month + "-01", month + "-" + two(daysInMonth(month)))
    }

    static func shiftMonth(_ month: String, _ offset: Int) -> String {
        guard let parts = monthParts(month) else { return month }
        // offset 先收敛到 ±120_000（约一万年的月数）：极端入参（如 Int.max）下
        // year * 12 + offset 不会整型溢出；超出 1…9999 年的部分反正会被下面
        // 的年份钳制收敛，收敛后的结果与未钳制时的数学结果一致
        let safeOffset = min(max(offset, -120_000), 120_000)
        let total = parts.year * 12 + (parts.month - 1) + safeOffset
        // 欧几里得除法：total 为负（1900 年以前）时，截断的 / 与 % 会产出 "0-01" 这类坏年月
        let year = total >= 0 ? total / 12 : (total - 11) / 12
        let number = ((total % 12) + 12) % 12 + 1
        // 年份收敛到 1…9999：翻过 9999 或早于 1 年不再产出 5 位年份字符串（字典序比较会失手）
        let clampedYear = min(max(year, 1), 9999)
        return paddedYear(clampedYear) + "-" + two(number)
    }

    /// 年份补足 4 位（shiftMonth 收敛后的下限年份可能是 1 位数）
    private static func paddedYear(_ year: Int) -> String {
        let text = String(year)
        if text.count >= 4 { return text }
        return String(repeating: "0", count: 4 - text.count) + text
    }

    static func shiftDays(_ day: String, _ offset: Int) -> String {
        guard let parsed = parse(day) else { return day }
        let shifted = shanghaiCalendar.date(byAdding: .day, value: offset, to: parsed) ?? parsed
        return string(from: shifted)
    }

    static func daysInMonth(_ month: String) -> Int {
        guard let parts = monthParts(month), parts.month >= 1, parts.month <= 12 else { return 0 }
        return daysInMonth(year: parts.year, month: parts.month)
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
        guard let parts = monthParts(value) else { return false }
        return parts.year >= 1900 && parts.month >= 1 && parts.month <= 12
    }

    static func isValidDate(_ value: String) -> Bool {
        guard let parts = asciiDateParts(value) else { return false }
        // 年份下限与 isValidMonth / parse 对齐（1900 起）：老于 1900 的日期一律视为非法输入
        guard parts.year >= 1900, parts.month >= 1, parts.month <= 12 else { return false }
        return parts.day >= 1 && parts.day <= daysInMonth(year: parts.year, month: parts.month)
    }

    // MARK: - 展示

    /// 今天 → "今天"；否则 "12月10日 周四"（手工拼接，不用 DateFormatter）。
    /// ASCII "yyyy-MM-dd" 直接走整数 Sakamoto 算法求星期，零 Calendar / Date 分配；
    /// 其余写法（带时刻 / 空白 / 非法日期）回退 parse，行为与旧实现一致。
    static func dayLabel(_ date: String) -> String {
        dayLabel(date, today: today())
    }

    /// 调用方已备好「今天」的重载：分组循环里不再每组各读一次时钟
    static func dayLabel(_ date: String, today todayValue: String) -> String {
        if date == todayValue { return "今天" }
        if let parts = asciiDateParts(date),
           let weekday = gregorianWeekday(year: parts.year, month: parts.month, day: parts.day) {
            let month = parts.month
            let day = parts.day
            return "\(month)月\(day)日 " + weekdayName(weekday)
        }
        guard let parsed = parse(date) else { return date }
        let month = shanghaiCalendar.component(.month, from: parsed)
        let day = shanghaiCalendar.component(.day, from: parsed)
        let weekday = shanghaiCalendar.component(.weekday, from: parsed)
        return "\(month)月\(day)日 " + weekdayName(weekday)
    }

    /// "2026 年 12 月"
    static func monthLabel(_ month: String) -> String {
        "\(String(year(of: month))) 年 \(String(monthNumber(of: month))) 月"
    }

    /// "HH:mm:ss" → "HH:mm"；"9:05:00" → "9:05"（按冒号切段，不盲取前 5 个字符——
    /// 时或分只有一位的写法会被 prefix(5) 带上结尾的冒号）；nil / 空 → ""
    static func timeLabel(_ value: String?) -> String {
        guard let value, !value.isEmpty else { return "" }
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return value }
        return String(parts[0]) + ":" + String(parts[1])
    }

    /// "HH:mm" → "HH:mm:ss"
    static func normalizeTime(_ value: String) -> String {
        value.count == 5 ? value + ":00" : value
    }

    /// 设备本地时区 "HH:mm"（固定 24 小时制两位数字）：FormatStyle 会跟随设备的 12 / 24 小时设置，
    /// 12 小时制设备上会输出 "2:30 PM"，把 TimeField 绑定的 "HH:mm" 值弄坏，所以手工拼两位数字。
    /// 公历显式钉死：Calendar.current 可能随地区设置变成佛历 / 伊斯兰历
    static func clockTime(_ date: Date) -> String {
        let components = localCalendar.dateComponents([.hour, .minute], from: date)
        return two(components.hour ?? 0) + ":" + two(components.minute ?? 0)
    }

    /// 上海时区 "HH:mm"（固定 24 小时制两位数字）：业务口径的时钟时刻。
    /// DatePicker（注入上海日历 / 时区）选出的 Date 要用同一个日历取回时:分，
    /// 否则在非 UTC+8 设备上 ClockTime（设备时区）与注入的上海日历互相拉扯，时刻控件来回跳
    static func shanghaiClockTime(_ date: Date) -> String {
        let components = shanghaiCalendar.dateComponents([.hour, .minute], from: date)
        return two(components.hour ?? 0) + ":" + two(components.minute ?? 0)
    }

    /// 设备本地时区 "2026/11/16 09:12:33"（公历，见 timestampStyle 注释）
    static func timestamp(_ date: Date) -> String {
        date.formatted(timestampStyle)
    }

    /// 录入 / 修改时间的简短展示（上海时区）：今年 → "12-11 14:06"，其它年份 → "2024-05-06 10:22"
    static func shortStamp(_ date: Date) -> String {
        let parts = shanghaiCalendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let text = two(parts.month ?? 0) + "-" + two(parts.day ?? 0) + " " + two(parts.hour ?? 0) + ":" + two(parts.minute ?? 0)
        // 年份比较用同一个 date：中途再读一次 Date() 可能跨年翻转（12-31 23:59:59 → 01-01）
        return parts.year == shanghaiCalendar.component(.year, from: date)
            ? text : String(parts.year ?? 0) + "-" + text
    }

    // MARK: - 解析与转换

    /// 宽容解析接口时间戳：接受 `2026-11-16T09:12:33.123456+08:00`（小数秒 0–9 位）、`…Z`、
    /// `…±HH:MM`、`2026-11-16T09:12:33`（无时区按上海）、`2026-11-16`（当天 00:00 上海时间）。
    /// 所有数字段只接受 ASCII 0–9（全角 / 阿拉伯-印度数字一律拒绝），
    /// 年份下限与 isValidMonth / isValidDate 对齐（1900 起）
    static func parse(_ value: String) -> Date? {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let characters = Array(text)
        guard characters.count >= 10 else { return nil }
        guard characters[4] == "-", characters[7] == "-" else { return nil }
        let yearText = String(characters[0..<4])
        let monthText = String(characters[5..<7])
        let dayText = String(characters[8..<10])
        guard let year = asciiDigits(yearText), let month = asciiDigits(monthText), let day = asciiDigits(dayText),
              yearText.count == 4, monthText.count == 2, dayText.count == 2,
              year >= 1900,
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
            guard let parsedHour = asciiDigits(hourText), let parsedMinute = asciiDigits(minuteText),
                  hourText.count == 2, minuteText.count == 2,
                  parsedHour >= 0, parsedHour <= 23, parsedMinute >= 0, parsedMinute <= 59 else { return nil }
            hour = parsedHour
            minute = parsedMinute
            cursor += 5
            if cursor < characters.count, characters[cursor] == ":" {
                guard characters.count >= cursor + 3 else { return nil }
                let secondText = String(characters[(cursor + 1)..<(cursor + 3)])
                guard let parsedSecond = asciiDigits(secondText), secondText.count == 2,
                      parsedSecond >= 0, parsedSecond <= 59 else { return nil }
                second = parsedSecond
                cursor += 3
            }
            if cursor < characters.count, characters[cursor] == "." || characters[cursor] == "," {
                cursor += 1
                var fraction = ""
                while cursor < characters.count,
                      let digit = characters[cursor].wholeNumberValue,
                      characters[cursor] >= "0", characters[cursor] <= "9", digit >= 0, digit <= 9 {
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
                    guard let offsetHour = asciiDigits(offsetHourText), let offsetMinute = asciiDigits(offsetMinuteText),
                          offsetHourText.count == 2, offsetMinuteText.count == 2,
                          offsetHour >= 0, offsetHour <= 23, offsetMinute >= 0, offsetMinute <= 59 else { return nil }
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

        let gregorian = offsetSeconds != nil ? utcCalendar : shanghaiCalendar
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
        let components = shanghaiCalendar.dateComponents([.year, .month, .day], from: date)
        return String(components.year ?? 0) + "-" + two(components.month ?? 0) + "-" + two(components.day ?? 0)
    }

    // MARK: - 内部实现

    /// 全部字符都是 ASCII 数字（0…9）时返回对应整数；空串 / 全角 / 阿拉伯-印度数字等返回 nil
    private static func asciiDigits(_ text: String) -> Int? {
        var number = 0
        for byte in text.utf8 {
            guard byte >= 48, byte <= 57 else { return nil }
            number = number * 10 + Int(byte - 48)
        }
        return text.isEmpty ? nil : number
    }

    /// "yyyy-MM" → (year, month)；严格 7 字节 ASCII（第 5 字节是 "-"），格式不对返回 nil
    private static func monthParts(_ month: String) -> (year: Int, month: Int)? {
        let bytes = Array(month.utf8)
        guard bytes.count == 7, bytes[4] == 45 else { return nil }

        func digits(_ range: ClosedRange<Int>) -> Int? {
            var number = 0
            for index in range {
                let digit = Int(bytes[index]) - 48
                guard digit >= 0, digit <= 9 else { return nil }
                number = number * 10 + digit
            }
            return number
        }

        guard let year = digits(0...3), let number = digits(5...6) else { return nil }
        return (year, number)
    }

    /// 严格 ASCII "yyyy-MM-dd"（10 字节，横线在第 5 / 8 位）→ 年月日；否则 nil
    private static func asciiDateParts(_ value: String) -> (year: Int, month: Int, day: Int)? {
        let bytes = Array(value.utf8)
        guard bytes.count == 10, bytes[4] == 45, bytes[7] == 45 else { return nil }

        func digits(_ range: ClosedRange<Int>) -> Int? {
            var number = 0
            for index in range {
                let digit = Int(bytes[index]) - 48
                guard digit >= 0, digit <= 9 else { return nil }
                number = number * 10 + digit
            }
            return number
        }

        guard let year = digits(0...3), let month = digits(5...6), let day = digits(8...9) else { return nil }
        return (year, month, day)
    }

    /// 公历该月天数（month 须在 1…12；纯整数运算，不走 Calendar）。
    /// internal：RecurringMath.clampedDay 跨文件复用同一口径
    static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: return 31
        case 4, 6, 9, 11: return 30
        default: return isLeapYear(year) ? 29 : 28
        }
    }

    private static func isLeapYear(_ year: Int) -> Bool {
        (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
    }

    /// Sakamoto 算法：公历日期 → 星期（calendar.component(.weekday) 口径，周日 = 1）。
    /// 只对真实存在的公历日期返回非 nil（2 月 30 日之类回退给 parse / Calendar 处理）。
    private static func gregorianWeekday(year: Int, month: Int, day: Int) -> Int? {
        guard year >= 1, month >= 1, month <= 12, day >= 1,
              day <= daysInMonth(year: year, month: month) else { return nil }
        let offsets = [0, 3, 2, 5, 0, 3, 5, 1, 4, 6, 2, 4]
        let adjustedYear = month < 3 ? year - 1 : year
        let index = (adjustedYear + adjustedYear / 4 - adjustedYear / 100 + adjustedYear / 400
            + offsets[month - 1] + day) % 7
        return index + 1
    }
}
