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

    /// 编码自动识别：严格 UTF-8 优先，失败回退 GB18030（支付宝官方导出是 GBK）；再失败按 UTF-8 宽容解码
    static func decodeText(_ data: Data) -> String {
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
        // 本站导出第一行即列头；微信/支付宝有多行元信息——扫前 20 条记录找列数最多的行作列头
        var headerIndex = 0
        var best = -1
        for index in 0..<min(records.count, 20) {
            let columns = records[index].count
            if columns > best { best = columns; headerIndex = index }
        }
        let header = records[headerIndex]
        let format = detectFormat(header)
        if format == .unknown {
            return ImportParseResult(format: format, rows: [], totalLines: records.count, skipped: 0)
        }
        var rows: [ImportRow] = []
        var skipped = 0
        for index in (headerIndex + 1)..<records.count {
            let cells = records[index]
            if cells.count < 3 { continue }
            let parsed: ParsedRow?
            switch format {
            case .ledger: parsed = parseLedgerRow(cells, header)
            case .wechat: parsed = parseWechatRow(cells, header)
            case .alipay: parsed = parseAlipayRow(cells, header)
            default: parsed = parseGenericRow(cells, header)
            }
            guard let parsed else { continue }
            if parsed.type == nil {
                skipped += 1
                rows.append(row(from: parsed, type: nil, skipReason: parsed.skipReason, line: index + 1))
                continue
            }
            var amountValid = false
            if let amountValue = Decimal(string: parsed.amount), amountValue > 0 {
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

    /// RFC 4180 状态机单遍扫描整份文本：正确处理引号内换行与 `""` 转义，跳过全空白记录
    static func splitCsvRecords(_ text: String) -> [[String]] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var records: [[String]] = []
        var currentRow: [String] = []
        var currentCell = ""
        var quoted = false
        var hasContentInRow = false
        let characters = Array(normalized)
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if quoted {
                if character == "\"" {
                    if index + 1 < characters.count, characters[index + 1] == "\"" {
                        currentCell.append("\"")
                        index += 1
                    } else {
                        quoted = false
                    }
                } else {
                    currentCell.append(character)
                }
            } else if character == "\"" {
                quoted = true
                hasContentInRow = true
            } else if character == "," {
                currentRow.append(currentCell.trimmingCharacters(in: .whitespacesAndNewlines))
                currentCell = ""
                hasContentInRow = true
            } else if character == "\n" {
                let trimmedCell = currentCell.trimmingCharacters(in: .whitespacesAndNewlines)
                if hasContentInRow || !trimmedCell.isEmpty {
                    currentRow.append(trimmedCell)
                    if currentRow.contains(where: { !$0.isEmpty }) {
                        records.append(currentRow)
                    }
                }
                currentRow = []
                currentCell = ""
                hasContentInRow = false
            } else {
                currentCell.append(character)
                if !character.isWhitespace {
                    hasContentInRow = true
                }
            }
            index += 1
        }
        let trailingCell = currentCell.trimmingCharacters(in: .whitespacesAndNewlines)
        if hasContentInRow || !trailingCell.isEmpty {
            currentRow.append(trailingCell)
            if currentRow.contains(where: { !$0.isEmpty }) {
                records.append(currentRow)
            }
        }
        return records
    }

    /// 引号转义的 CSV 单行切分（"a,""b,c"",d" → ["a", "b,c", "d"]）
    static func splitCsvLine(_ line: String) -> [String] {
        var cells: [String] = []
        var current = ""
        var quoted = false
        let characters = Array(line)
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if quoted {
                if character == "\"" {
                    if index + 1 < characters.count, characters[index + 1] == "\"" {
                        current.append("\"")
                        index += 1
                    } else {
                        quoted = false
                    }
                } else {
                    current.append(character)
                }
            } else if character == "\"" {
                quoted = true
            } else if character == "," {
                cells.append(current)
                current = ""
            } else {
                current.append(character)
            }
            index += 1
        }
        cells.append(current)
        return cells.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    // MARK: - 金额清洗

    /// 去 ¥/￥/千分位/空白后校验 ^[+-]?\d+(\.\d{1,2})?$，去掉前导 +
    static func cleanAmount(_ raw: String) -> String? {
        var value = raw
        for symbol in ["¥", "￥", ",", "，"] {
            value = value.replacingOccurrences(of: symbol, with: "")
        }
        value = value.filter { !$0.isWhitespace && !$0.isNewline }
        guard value.range(of: "^[+-]?\\d+(\\.\\d{1,2})?$", options: .regularExpression) != nil else { return nil }
        if value.hasPrefix("+") { value = String(value.dropFirst()) }
        return value
    }

    // MARK: - 格式识别

    static func detectFormat(_ header: [String]) -> ImportFormat {
        let joined = header.joined(separator: ",")
        if joined.contains("账目ID") && joined.contains("发生日期") && joined.contains("录入人") { return .ledger }
        if joined.contains("交易时间") && (joined.contains("交易类型") || joined.contains("当前状态")) { return .wechat }
        if joined.contains("交易创建时间") || (joined.contains("金额") && joined.contains("交易分类")) { return .alipay }
        // 随手记 / 钱迹等记账软件通用导出：日期/类型/分类/金额/账户 列名特征（支付宝已在前序分支拦截）
        if joined.contains("日期") && joined.contains("类型") && joined.contains("分类")
            && joined.contains("金额") && joined.contains("账户") { return .generic }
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

    /// "yyyy/M/d" / "yyyy-M-d" → 标准化补零 "yyyy-MM-dd"（兼容微信/支付宝/Excel 导出）
    static func normalizeDate(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ".", with: "-")
        let parts = trimmed.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0].count == 4,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]),
              year >= 1900, year <= 9999,
              month >= 1, month <= 12,
              day >= 1, day <= 31 else {
            return trimmed
        }
        let monthText = month < 10 ? "0" + String(month) : String(month)
        let dayText = day < 10 ? "0" + String(day) : String(day)
        return String(year) + "-" + monthText + "-" + dayText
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

    private static func parseLedgerRow(_ cells: [String], _ header: [String]) -> ParsedRow? {
        let typeText = cell(cells, findColumn(header, "收支类型"))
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
            amount: cleanAmount(cell(cells, findColumn(header, "金额"))) ?? "0",
            occurredOn: cell(cells, findColumn(header, "发生日期")),
            occurredTime: prefix(cell(cells, findColumn(header, "发生时刻")), 8),
            note: cell(cells, findColumn(header, "备注")),
            categoryName: optionalCell(cells, findColumn(header, "分类")),
            accountName: optionalCell(cells, findColumn(header, "账户")),
            memberName: optionalCell(cells, findColumn(header, "收付款人")),
            skipReason: nil)
    }

    // MARK: - 微信

    private static func parseWechatRow(_ cells: [String], _ header: [String]) -> ParsedRow? {
        let direction = cell(cells, findColumn(header, "收/支")).trimmingCharacters(in: .whitespaces)
        if direction.contains("收入") {
            // 微信「收入」中性转账（零钱通等）跳过
            let neutral = cell(cells, findColumn(header, "交易类型")).trimmingCharacters(in: .whitespaces)
            if neutral.contains("零钱通") || neutral.contains("转入零钱") {
                return skipRow("中性资金流转")
            }
            return wechatBody(cells, header, .income)
        }
        if direction.contains("支出") { return wechatBody(cells, header, .expense) }
        return skipRow("不计收支（\(direction.isEmpty ? "/" : direction)）")
    }

    private static func wechatBody(_ cells: [String], _ header: [String], _ type: EntryType) -> ParsedRow {
        let (date, time) = splitDateTime(cell(cells, findColumn(header, "交易时间")))
        return ParsedRow(
            type: type,
            amount: positiveAmount(cell(cells, findColumn(header, "金额(元)"))),
            occurredOn: slashToDate(date),
            occurredTime: time,
            note: joinNotes(cell(cells, findColumn(header, "交易对方")), cell(cells, findColumn(header, "商品"))),
            categoryName: nil,
            accountName: optionalCell(cells, findColumn(header, "支付方式")),
            memberName: nil,
            skipReason: nil)
    }

    // MARK: - 支付宝

    private static func parseAlipayRow(_ cells: [String], _ header: [String]) -> ParsedRow? {
        let direction = cell(cells, findColumn(header, "收/支")).trimmingCharacters(in: .whitespaces)
        if direction.contains("收入") {
            let neutralType = cell(cells, findColumn(header, "交易分类")) + cell(cells, findColumn(header, "交易类型"))
            if neutralType.contains("余额宝") || neutralType.contains("转账") {
                return skipRow("中性资金流转")
            }
            return alipayBody(cells, header, .income)
        }
        if direction.contains("支出") { return alipayBody(cells, header, .expense) }
        return skipRow("不计收支（\(direction.isEmpty ? "未知" : direction)）")
    }

    private static func alipayBody(_ cells: [String], _ header: [String], _ type: EntryType) -> ParsedRow {
        let (date, time) = splitDateTime(cell(cells, findColumn(header, "交易创建时间", "付款时间")))
        return ParsedRow(
            type: type,
            amount: positiveAmount(cell(cells, findColumn(header, "金额"))),
            occurredOn: slashToDate(date),
            occurredTime: time,
            note: joinNotes(cell(cells, findColumn(header, "交易对方")),
                            cell(cells, findColumn(header, "商品名称", "商品说明"))),
            categoryName: nil,
            accountName: optionalCell(cells, findColumn(header, "收/付款方式")),
            memberName: nil,
            skipReason: nil)
    }

    // MARK: - 随手记 / 钱迹等通用导出

    private static func parseGenericRow(_ cells: [String], _ header: [String]) -> ParsedRow? {
        let kindText = cell(cells, findColumn(header, "类型")).trimmingCharacters(in: .whitespaces)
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
        let rawDate = cell(cells, findColumn(header, "日期"))
        let foundDatetime = cell(cells, findColumn(header, "记账时间", "交易时间"))
        let datetime = foundDatetime.isEmpty ? rawDate : foundDatetime
        let (date, time) = splitDateTime(datetime)
        return ParsedRow(
            type: type,
            amount: positiveAmount(cell(cells, findColumn(header, "金额"))),
            occurredOn: slashToDate(date),
            occurredTime: time,
            note: cell(cells, findColumn(header, "备注")),
            categoryName: optionalCell(cells, findColumn(header, "分类")),
            accountName: optionalCell(cells, findColumn(header, "账户")),
            memberName: optionalCell(cells, findColumn(header, "成员")),
            skipReason: nil)
    }

    // MARK: - 小工具

    private static func prefix(_ value: String, _ count: Int) -> String? {
        guard !value.isEmpty else { return nil }
        return String(value.prefix(count))
    }
}
