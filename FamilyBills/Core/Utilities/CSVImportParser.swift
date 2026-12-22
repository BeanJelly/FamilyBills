import CryptoKit
import Foundation

/// 一行导入数据；type == nil 表示跳过
struct ImportRow: Hashable, Sendable, Identifiable {
    let line: Int
    let type: EntryType?
    let amount: String
    let occurredOn: String
    let occurredTime: String?
    let note: String
    let categoryName: String?
    let accountName: String?
    let memberName: String?
    let skipReason: String?
    var id: Int { line }
    var isSkipped: Bool { type == nil }
}

enum ImportFormat: String, Hashable, Sendable { case ledger, wechat, alipay, generic, unknown }

struct ImportParseResult: Hashable, Sendable {
    let format: ImportFormat
    let rows: [ImportRow]
    let totalLines: Int
    let skipped: Int
}

/// 账单 CSV 导入解析（本站导出 / 微信 / 支付宝 / 随手记·钱迹通用导出四种格式）。
/// 文件不离开设备，逐条走 POST /entries（服务端校验/审计/幂等全生效）。
enum CSVImportParser {
    /// 后台解析整份文件（几千行要几十到几百毫秒，不该占着主线程）。
    /// 非隔离的 async 函数：本工程是 SWIFT_DEFAULT_ACTOR_ISOLATION = nonisolated，它会离开调用方到后台执行
    static func parseInBackground(_ data: Data) async -> ImportParseResult {
        parse(decodeText(data))
    }

    // MARK: - 编码识别

    /// 编码自动识别：UTF-16 BOM 优先（FF FE = LE / FE FF = BE），其次严格 UTF-8，
    /// 失败回退 GB18030（支付宝官方导出是 GBK）；再失败按 UTF-8 宽容解码。
    /// BOM 必须先于 UTF-8/GB18030 判断：纯中文的 UTF-16 内容按 GB18030 常常也能「成功」解码成一串乱码
    static func decodeText(_ data: Data) -> String {
        if data.count >= 2 {
            let first = data[data.startIndex]
            let second = data[data.index(after: data.startIndex)]
            if first == 0xFF, second == 0xFE, let text = String(data: data, encoding: .utf16LittleEndian) {
                return text
            }
            if first == 0xFE, second == 0xFF, let text = String(data: data, encoding: .utf16BigEndian) {
                return text
            }
        }
        if let text = String(data: data, encoding: .utf8) { return text }
        let gbEncoding = String.Encoding(rawValue:
            CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        if let text = String(data: data, encoding: gbEncoding) { return text }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - 稳定 UUID

    /// 稳定 UUID：内容哈希 + 该内容在文件内的出现序号派生——
    /// 同文件重导全跳过（内容+序号不变）；同日同额同备注的两笔独立交易靠序号区分；
    /// 再次导出范围变化导致行号整体平移也不再派生新键
    static func stableRequestID(row: ImportRow, familySalt: String, occurrence: Int) -> String {
        let raw = [familySalt, String(occurrence), row.type?.rawValue ?? "", row.amount, row.occurredOn,
                   row.occurredTime ?? "", row.note, row.categoryName ?? "", row.accountName ?? "",
                   row.memberName ?? ""].joined(separator: "\u{01}")
        let digest = SHA256.hash(data: Data(raw.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        let characters = Array(hex)
        func part(_ start: Int, _ end: Int) -> String {
            guard start < characters.count else { return "" }
            let upper = min(end, characters.count)
            return String(characters[start..<upper])
        }
        return part(0, 8) + "-" + part(8, 12) + "-4" + part(13, 16) + "-8" + part(17, 20) + "-" + part(20, 32)
    }

    // MARK: - 解析

    /// 解析整份 CSV 文本；支持引号内换行与转义，微信/支付宝前 16 行表头区自动跳到列头行
    static func parse(_ text: String) -> ImportParseResult {
        var clean = text
        if clean.hasPrefix("\u{FEFF}") { clean = String(clean.dropFirst()) }
        let records = splitCsvRecords(clean)
        if records.isEmpty {
            return ImportParseResult(format: .unknown, rows: [], totalLines: 0, skipped: 0)
        }
        // 列头行识别：扫前 25 条记录，第一条能被格式特征识别的行即列头。
        // 微信 / 支付宝的元信息行可能比列头还宽，按「列数最多」找会错把元信息行当列头
        var headerIndex = 0
        for index in 0..<min(records.count, 25) {
            if detectFormat(records[index]) != .unknown {
                headerIndex = index
                break
            }
        }
        let header = records[headerIndex]
        let format = detectFormat(header)
        if format == .unknown {
            return ImportParseResult(format: format, rows: [], totalLines: records.count, skipped: 0)
        }
        // 列号每份文件只解析一次（旧实现每行重复调 findColumn 8–11 次，几千行文件白扫表头上万次）
        let columns = HeaderColumns.resolve(header, format: format)
        var rows: [ImportRow] = []
        var skipped = 0
        for index in (headerIndex + 1)..<records.count {
            let cells = records[index]
            // 列数不足（< 3）的行没法找出「方向 / 金额 / 日期」三要素：计入 skipped，
            // 不再静默丢掉（导入确认页的「跳过 N 行」要与实际一致）
            if cells.count < 3 {
                skipped += 1
                continue
            }
            let parsed: ParsedRow?
            switch format {
            case .ledger: parsed = parseLedgerRow(cells, columns)
            case .wechat: parsed = parseWechatRow(cells, columns)
            case .alipay: parsed = parseAlipayRow(cells, columns)
            default: parsed = parseGenericRow(cells, columns)
            }
            guard let parsed else { continue }
            if parsed.type == nil {
                skipped += 1
                rows.append(row(from: parsed, type: nil, skipReason: parsed.skipReason, line: index + 1))
                continue
            }
            var amountValid = false
            if let amountValue = Decimal(string: parsed.amount), amountValue > 0,
               Money.isValidAmount(parsed.amount) {
                amountValid = true
            }
            let normalizedDate = normalizeDate(parsed.occurredOn)
            let dateValid = LedgerDate.isValidDate(normalizedDate)
            if parsed.amount.isEmpty || !amountValid || !dateValid {
                skipped += 1
                rows.append(row(from: parsed, type: nil, skipReason: "金额或日期无法识别", line: index + 1))
                continue
            }
            let normalizedRow = ParsedRow(
                type: parsed.type,
                amount: parsed.amount,
                occurredOn: normalizedDate,
                occurredTime: parsed.occurredTime,
                note: parsed.note,
                categoryName: parsed.categoryName,
                accountName: parsed.accountName,
                memberName: parsed.memberName,
                skipReason: nil)
            rows.append(row(from: normalizedRow, type: parsed.type, skipReason: nil, line: index + 1))
        }
        return ImportParseResult(format: format, rows: rows,
                                 totalLines: records.count - headerIndex - 1, skipped: skipped)
    }

    // MARK: - CSV 单元格切分

    /// RFC 4180 状态机单遍扫描整份文本：直接在 unicodeScalars 上走（20 MB 文件不再整份复制成
    /// 字符数组，也不做两次全串替换，峰值内存省掉 ~300 MB），行内就地处理 \r\n / \r / \n 三种换行，
    /// 正确处理引号内换行与 `""` 转义，跳过全空白记录。
    /// 引号只认「单元格开头（可含水平空白前缀）」的：Excel 写法 `a, "b"` 的空格前缀剥掉进入引号模式，
    /// 13"笔记本 这种未配对引号按普通字符处理；引号字段的内容不做 trim（保留原始空白）；
    /// 引号未闭合到 EOF 也不会崩：已收集内容按普通单元格收尾
    static func splitCsvRecords(_ text: String) -> [[String]] {
        var records: [[String]] = []
        var currentRow: [String] = []
        var currentCell = ""
        /// 本单元格来自引号字段：内容原样保留，不 trim
        var cellWasQuoted = false
        var quoted = false
        var hasContentInRow = false

        func appendCell() {
            if cellWasQuoted {
                currentRow.append(currentCell)
            } else {
                currentRow.append(currentCell.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            currentCell = ""
            cellWasQuoted = false
        }

        func endRow() {
            if hasContentInRow || !currentCell.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                appendCell()
                if currentRow.contains(where: { !$0.isEmpty }) {
                    records.append(currentRow)
                }
            }
            currentRow = []
            currentCell = ""
            cellWasQuoted = false
            hasContentInRow = false
        }

        let scalars = text.unicodeScalars
        let endIndex = scalars.endIndex
        var index = scalars.startIndex
        while index < endIndex {
            let scalar = scalars[index]
            let next = scalars.index(after: index)
            if quoted {
                if scalar == "\"" {
                    if next < endIndex, scalars[next] == "\"" {
                        // "" 转义出一个引号
                        currentCell.unicodeScalars.append("\"")
                        hasContentInRow = true
                        index = scalars.index(after: next)
                    } else {
                        quoted = false
                        index = next
                    }
                } else {
                    currentCell.unicodeScalars.append(scalar)
                    hasContentInRow = true
                    index = next
                }
                continue
            }
            switch scalar {
            case "\"":
                // 单元格开头（仅空白前缀）的引号才算引用开始
                if currentCell.allSatisfy({ $0 == " " || $0 == "\t" }) {
                    currentCell = ""
                    quoted = true
                    cellWasQuoted = true
                    hasContentInRow = true
                } else {
                    currentCell.unicodeScalars.append(scalar)
                    hasContentInRow = true
                }
                index = next
            case ",":
                appendCell()
                hasContentInRow = true
                index = next
            case "\r":
                endRow()
                // \r\n 归并为一次换行：紧跟的 \n 不再触发第二次 endRow
                if next < endIndex, scalars[next] == "\n" {
                    index = scalars.index(after: next)
                } else {
                    index = next
                }
            case "\n":
                endRow()
                index = next
            default:
                currentCell.unicodeScalars.append(scalar)
                if !scalar.properties.isWhitespace {
                    hasContentInRow = true
                }
                index = next
            }
        }
        // EOF（含引号未闭合）：已收集内容按普通单元格收尾
        endRow()
        return records
    }

    // MARK: - 金额清洗

    /// 去 ¥/￥/千分位/空白后校验 ^[+-]?[0-9]+(\.[0-9]{1,2})?$，去掉前导 +
    /// （只用 [0-9]：\d 在 ICU 里匹配全角数字，Decimal(string:) 却不认它们）
    static func cleanAmount(_ raw: String) -> String? {
        var value = raw
        for symbol in ["¥", "￥", ",", "，"] {
            value = value.replacingOccurrences(of: symbol, with: "")
        }
        value = value.filter { !$0.isWhitespace && !$0.isNewline }
        guard value.range(of: "^[+-]?[0-9]+(\\.[0-9]{1,2})?$", options: .regularExpression) != nil else { return nil }
        if value.hasPrefix("+") { value = String(value.dropFirst()) }
        return value
    }

    // MARK: - 格式识别

    /// 按归一化后的列名精确匹配（findColumn 会剥「（元）」后缀、忽略空白）：
    /// 不再用 joined.contains 做子串匹配——「退款金额」「记账日期」这类含关键词的列会被误判成别家格式
    static func detectFormat(_ header: [String]) -> ImportFormat {
        if findColumn(header, "账目ID") >= 0, findColumn(header, "发生日期") >= 0,
           findColumn(header, "录入人") >= 0 { return .ledger }
        if findColumn(header, "交易时间") >= 0,
           findColumn(header, "交易类型") >= 0 || findColumn(header, "当前状态") >= 0 { return .wechat }
        if findColumn(header, "交易创建时间") >= 0
            || (findColumn(header, "金额") >= 0 && findColumn(header, "交易分类") >= 0) { return .alipay }
        // 随手记 / 钱迹等记账软件通用导出：日期/类型/分类/金额/账户 列名特征（支付宝已在前序分支拦截）
        if findColumn(header, "日期") >= 0, findColumn(header, "类型") >= 0, findColumn(header, "分类") >= 0,
           findColumn(header, "金额") >= 0, findColumn(header, "账户") >= 0 { return .generic }
        return .unknown
    }

    // MARK: - 列查找

    /// 真实微信/支付宝导出带括号后缀（金额(元) 半角 / 金额（元） 全角）——匹配时剥掉括号后缀再比较
    static func findColumn(_ header: [String], _ names: String...) -> Int {
        func normalize(_ cell: String) -> String {
            var value = cell.filter { !$0.isWhitespace }
            if value.hasSuffix("（元）") { value = String(value.dropLast(3)) }
            if value.hasSuffix("(元)") { value = String(value.dropLast(3)) }
            return value
        }
        for raw in names {
            let name = normalize(raw)
            if let index = header.firstIndex(where: { normalize($0) == name }) {
                return index
            }
        }
        return -1
    }

    /// 每份文件解析一次的列号快照（-1 = 该列不存在）：行解析只查表不再重复扫描列头
    private struct HeaderColumns {
        // 类型方向列：收支类型 / 类型 / 收/支
        let typeText: Int
        // 微信/支付宝的「交易类型」（中性资金流转识别用）
        let entryType: Int
        let amount: Int
        // 发生日期 / 日期（ledger / generic 直取日期列）
        let occurredOn: Int
        // 发生时刻（仅 ledger）
        let occurredTime: Int
        // 交易时间 / 交易创建时间·付款时间 / 记账时间·交易时间
        let datetime: Int
        // 备注（ledger / generic）
        let note: Int
        // 微信/支付宝备注来源：交易对方
        let counterpart: Int
        // 微信/支付宝备注来源：商品 / 商品名称·商品说明
        let goods: Int
        // 分类 / 交易分类
        let category: Int
        // 账户 / 支付方式 / 收/付款方式
        let account: Int
        // 收付款人 / 成员
        let member: Int

        static func resolve(_ header: [String], format: ImportFormat) -> HeaderColumns {
            switch format {
            case .ledger:
                return HeaderColumns(
                    typeText: findColumn(header, "收支类型"), entryType: -1,
                    amount: findColumn(header, "金额"),
                    occurredOn: findColumn(header, "发生日期"),
                    occurredTime: findColumn(header, "发生时刻"),
                    datetime: -1, note: findColumn(header, "备注"),
                    counterpart: -1, goods: -1,
                    category: findColumn(header, "分类"), account: findColumn(header, "账户"),
                    member: findColumn(header, "收付款人"))
            case .wechat:
                return HeaderColumns(
                    typeText: findColumn(header, "收/支"), entryType: findColumn(header, "交易类型"),
                    amount: findColumn(header, "金额(元)"),
                    occurredOn: -1, occurredTime: -1,
                    datetime: findColumn(header, "交易时间"), note: -1,
                    counterpart: findColumn(header, "交易对方"), goods: findColumn(header, "商品"),
                    category: -1, account: findColumn(header, "支付方式"),
                    member: -1)
            case .alipay:
                return HeaderColumns(
                    typeText: findColumn(header, "收/支"), entryType: findColumn(header, "交易类型"),
                    amount: findColumn(header, "金额"),
                    occurredOn: -1, occurredTime: -1,
                    datetime: findColumn(header, "交易创建时间", "付款时间"), note: -1,
                    counterpart: findColumn(header, "交易对方"), goods: findColumn(header, "商品名称", "商品说明"),
                    category: findColumn(header, "交易分类"), account: findColumn(header, "收/付款方式"),
                    member: -1)
            default:
                return HeaderColumns(
                    typeText: findColumn(header, "类型"), entryType: -1,
                    amount: findColumn(header, "金额"),
                    occurredOn: findColumn(header, "日期"), occurredTime: -1,
                    datetime: findColumn(header, "记账时间", "交易时间"), note: findColumn(header, "备注"),
                    counterpart: -1, goods: -1,
                    category: findColumn(header, "分类"), account: findColumn(header, "账户"),
                    member: findColumn(header, "成员"))
            }
        }
    }

    // MARK: - 内部行结构

    private struct ParsedRow {
        let type: EntryType?
        let amount: String
        let occurredOn: String
        let occurredTime: String?
        let note: String
        let categoryName: String?
        let accountName: String?
        let memberName: String?
        let skipReason: String?
    }

    private static func row(from parsed: ParsedRow, type: EntryType?, skipReason: String?, line: Int) -> ImportRow {
        ImportRow(line: line, type: type, amount: parsed.amount, occurredOn: parsed.occurredOn,
                  occurredTime: parsed.occurredTime, note: parsed.note, categoryName: parsed.categoryName,
                  accountName: parsed.accountName, memberName: parsed.memberName,
                  skipReason: type == nil ? (skipReason ?? parsed.skipReason) : nil)
    }

    private static func skipRow(_ reason: String) -> ParsedRow {
        ParsedRow(type: nil, amount: "", occurredOn: "", occurredTime: nil, note: "",
                  categoryName: nil, accountName: nil, memberName: nil, skipReason: reason)
    }

    /// 越界安全取单元格（列缺失时与 JS `cells[i] ?? ""` 同为空串）
    private static func cell(_ cells: [String], _ index: Int) -> String {
        index >= 0 && index < cells.count ? cells[index] : ""
    }

    /// `cells[i] || undefined`：空串 → nil
    private static func optionalCell(_ cells: [String], _ index: Int) -> String? {
        let value = cell(cells, index)
        return value.isEmpty ? nil : value
    }

    /// 全部字符是 ASCII 数字（0…9）时返回对应整数；空串 / "+12" / 全角数字等返回 nil
    ///（Int(string:) 会吃掉前导 + 与全角数字，CSV 的日期 / 时刻列都是异常输入，必须拦下）
    private static func asciiNumber(_ text: String) -> Int? {
        guard !text.isEmpty else { return nil }
        var number = 0
        for byte in text.utf8 {
            guard byte >= 48, byte <= 57 else { return nil }
            number = number * 10 + Int(byte - 48)
        }
        return number
    }

    private static func twoDigits(_ number: Int) -> String {
        number >= 10 ? String(number) : "0" + String(number)
    }

    /// "HH:mm[:ss]" 校验并标准化（ASCII 数字，时分秒范围合法，不足两位补零）；非法写法返回 nil
    static func normalizeTime(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3,
              let hour = asciiNumber(String(parts[0])), hour >= 0, hour <= 23,
              let minute = asciiNumber(String(parts[1])), minute >= 0, minute <= 59 else { return nil }
        if parts.count == 3 {
            guard let second = asciiNumber(String(parts[2])), second >= 0, second <= 59 else { return nil }
            return twoDigits(hour) + ":" + twoDigits(minute) + ":" + twoDigits(second)
        }
        return twoDigits(hour) + ":" + twoDigits(minute)
    }

    /// "yyyy/M/d" / "yyyy-M-d" → 标准化补零 "yyyy-MM-dd"（兼容微信/支付宝/Excel 导出）
    static func normalizeDate(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ".", with: "-")
        let parts = trimmed.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0].count == 4,
              let year = asciiNumber(String(parts[0])),
              let month = asciiNumber(String(parts[1])),
              let day = asciiNumber(String(parts[2])),
              year >= 1900, year <= 9999,
              month >= 1, month <= 12,
              day >= 1, day <= 31 else {
            return trimmed
        }
        return String(year) + "-" + twoDigits(month) + "-" + twoDigits(day)
    }

    /// "yyyy/M/d HH:mm" → 日期部分标准化补零（微信/支付宝用 / 分隔）
    private static func slashToDate(_ date: String) -> String {
        normalizeDate(date)
    }

    /// 交易时间拆日期与时刻（按空白切段；无时刻 → nil）
    private static func splitDateTime(_ datetime: String) -> (date: String, time: String?) {
        let parts = datetime.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let date = parts.first ?? ""
        let time = parts.count > 1 ? parts[1] : nil
        return (date, time)
    }

    /// [交易对方, 商品] 等非空段用 " · " 拼接
    private static func joinNotes(_ parts: String...) -> String {
        parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// 金额清洗后去掉负号（收/支方向已由列决定，金额可能带 -）
    private static func positiveAmount(_ raw: String) -> String {
        let value = cleanAmount(raw) ?? "0"
        return value.hasPrefix("-") ? String(value.dropFirst()) : value
    }

    // MARK: - 本站导出

    private static func parseLedgerRow(_ cells: [String], _ columns: HeaderColumns) -> ParsedRow? {
        let typeText = cell(cells, columns.typeText)
        let type: EntryType?
        if typeText.contains("支出") {
            type = .expense
        } else if typeText.contains("收入") {
            type = .income
        } else {
            type = nil
        }
        if type == nil { return skipRow("非收支类型") }
        return ParsedRow(
            type: type,
            amount: cleanAmount(cell(cells, columns.amount)) ?? "0",
            occurredOn: cell(cells, columns.occurredOn),
            occurredTime: normalizeTime(cell(cells, columns.occurredTime)),
            note: cell(cells, columns.note),
            categoryName: optionalCell(cells, columns.category),
            accountName: optionalCell(cells, columns.account),
            memberName: optionalCell(cells, columns.member),
            skipReason: nil)
    }

    // MARK: - 微信

    private static func parseWechatRow(_ cells: [String], _ columns: HeaderColumns) -> ParsedRow? {
        let direction = cell(cells, columns.typeText).trimmingCharacters(in: .whitespaces)
        if direction.contains("收入") {
            // 微信「收入」中性转账（零钱通等）跳过
            let neutral = cell(cells, columns.entryType).trimmingCharacters(in: .whitespaces)
            if neutral.contains("零钱通") || neutral.contains("转入零钱") {
                return skipRow("中性资金流转")
            }
            return wechatBody(cells, columns, .income)
        }
        if direction.contains("支出") { return wechatBody(cells, columns, .expense) }
        return skipRow("不计收支（\(direction.isEmpty ? "/" : direction)）")
    }

    private static func wechatBody(_ cells: [String], _ columns: HeaderColumns, _ type: EntryType) -> ParsedRow {
        let (date, time) = splitDateTime(cell(cells, columns.datetime))
        return ParsedRow(
            type: type,
            amount: positiveAmount(cell(cells, columns.amount)),
            occurredOn: slashToDate(date),
            occurredTime: time.flatMap { normalizeTime($0) },
            note: joinNotes(cell(cells, columns.counterpart), cell(cells, columns.goods)),
            categoryName: nil,
            accountName: optionalCell(cells, columns.account),
            memberName: nil,
            skipReason: nil)
    }

    // MARK: - 支付宝

    private static func parseAlipayRow(_ cells: [String], _ columns: HeaderColumns) -> ParsedRow? {
        let direction = cell(cells, columns.typeText).trimmingCharacters(in: .whitespaces)
        if direction.contains("收入") {
            let neutralType = cell(cells, columns.category) + cell(cells, columns.entryType)
            if neutralType.contains("余额宝") || neutralType.contains("转账") {
                return skipRow("中性资金流转")
            }
            return alipayBody(cells, columns, .income)
        }
        if direction.contains("支出") { return alipayBody(cells, columns, .expense) }
        return skipRow("不计收支（\(direction.isEmpty ? "未知" : direction)）")
    }

    private static func alipayBody(_ cells: [String], _ columns: HeaderColumns, _ type: EntryType) -> ParsedRow {
        let (date, time) = splitDateTime(cell(cells, columns.datetime))
        return ParsedRow(
            type: type,
            amount: positiveAmount(cell(cells, columns.amount)),
            occurredOn: slashToDate(date),
            occurredTime: time.flatMap { normalizeTime($0) },
            note: joinNotes(cell(cells, columns.counterpart), cell(cells, columns.goods)),
            categoryName: nil,
            accountName: optionalCell(cells, columns.account),
            memberName: nil,
            skipReason: nil)
    }

    // MARK: - 随手记 / 钱迹等通用导出

    private static func parseGenericRow(_ cells: [String], _ columns: HeaderColumns) -> ParsedRow? {
        let kindText = cell(cells, columns.typeText).trimmingCharacters(in: .whitespaces)
        if kindText.contains("转账") || kindText.contains("不计收支") {
            return skipRow("账户间流转（\(kindText)）")
        }
        let type: EntryType?
        if kindText.contains("支出") {
            type = .expense
        } else if kindText.contains("收入") {
            type = .income
        } else {
            type = nil
        }
        guard let type else { return skipRow("未知类型（\(kindText.isEmpty ? "空" : kindText)）") }
        let rawDate = cell(cells, columns.occurredOn)
        let foundDatetime = cell(cells, columns.datetime)
        let datetime = foundDatetime.isEmpty ? rawDate : foundDatetime
        let (date, time) = splitDateTime(datetime)
        return ParsedRow(
            type: type,
            amount: positiveAmount(cell(cells, columns.amount)),
            occurredOn: slashToDate(date),
            occurredTime: time.flatMap { normalizeTime($0) },
            note: cell(cells, columns.note),
            categoryName: optionalCell(cells, columns.category),
            accountName: optionalCell(cells, columns.account),
            memberName: optionalCell(cells, columns.member),
            skipReason: nil)
    }

    // MARK: - 小工具
}
