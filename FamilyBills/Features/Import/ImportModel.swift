import SwiftUI

// 导入账单状态机与字段映射（拆离自 ImportView.swift）：
// 支持连续瞬时错误熔断（3 次网络/5xx 自动暂停）、显式取消导入与「仅重试失败项」。

/// 四步状态机
enum ImportStep: Hashable, Sendable {
    case pick
    case preview
    case importing
    case done
}

/// 导入进度计数（纯数据）
struct ImportProgress: Hashable, Sendable {
    var done = 0
    var ok = 0
    var duplicated = 0
    var failed = 0
    var total = 0
}

/// 导入失败明细的一行
struct ImportFailure: Hashable, Sendable, Identifiable {
    let line: Int
    let note: String
    let reason: String

    var id: Int { line }
}

/// 分类映射结果（matched = false 表示归入了兜底分类）
struct MatchedCategory: Hashable, Sendable {
    let id: Int
    let name: String
    let matched: Bool
}

/// 预览行：原始行 + 一次算好的映射结果（渲染零匹配、零 Decimal 解析）
struct ImportPreviewRow: Identifiable {
    let row: ImportRow
    let amountValue: Decimal
    let isExpense: Bool
    let hasCategory: Bool
    let categoryName: String
    let categoryMatched: Bool
    let accountName: String?
    let accountMatched: Bool

    var id: Int { row.line }
}

/// 导入映射的查找表：精确名 → 分类 / 账户，循环外一次构建
struct ImportMappingIndex {
    let categoryPools: [EntryType: [Category]]
    let exactCategories: [EntryType: [String: Category]]
    let fallbackCategories: [EntryType: Category]
    let exactAccounts: [String: AccountOption]
    let accountList: [AccountOption]

    @MainActor static func build(app: AppModel, accounts: [AccountOption]) -> ImportMappingIndex {
        build(categories: app.session.categories, accounts: accounts)
    }

    static func build(categories: [Category], accounts: [AccountOption]) -> ImportMappingIndex {
        let pools = Dictionary(grouping: categories, by: { $0.type })
        return ImportMappingIndex(
            categoryPools: pools,
            exactCategories: pools.mapValues { pool in
                Dictionary(pool.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
            },
            fallbackCategories: pools.mapValues { pool in
                pool.first { $0.name == "其他" || $0.name == "其它" } ?? pool[0]
            },
            exactAccounts: Dictionary(accounts.map { ($0.name, $0) },
                                      uniquingKeysWith: { first, _ in first }),
            accountList: accounts)
    }

    /// 字段映射：分类（精确 → 包含 → 「其他 / 其它」→ 首个分类）
    func matchCategory(_ row: ImportRow) -> MatchedCategory? {
        guard let type = row.type, let pool = categoryPools[type], !pool.isEmpty else { return nil }
        if let categoryName = row.categoryName,
           let exact = exactCategories[type]?[categoryName] {
            return MatchedCategory(id: exact.id, name: exact.name, matched: true)
        }
        if let categoryName = row.categoryName, !categoryName.isEmpty {
            let contains = pool.first {
                $0.name.contains(categoryName) || categoryName.contains($0.name)
            }
            if let contains {
                return MatchedCategory(id: contains.id, name: contains.name, matched: true)
            }
        }
        if let fallback = fallbackCategories[type] {
            return MatchedCategory(id: fallback.id, name: fallback.name, matched: false)
        }
        return nil
    }

    /// 账户：精确 → 包含 → 不指定（nil）
    func matchAccount(_ row: ImportRow) -> Int? {
        guard let accountName = row.accountName, !accountName.isEmpty else { return nil }
        if let exact = exactAccounts[accountName] {
            return exact.id
        }
        let fuzzy = accountList.first {
            accountName.contains($0.name) || $0.name.contains(accountName)
        }
        return fuzzy?.id
    }
}

@MainActor
@Observable
final class ImportModel {
    static let maxConsecutiveTransientErrors = 3

    var step: ImportStep = .pick
    var parseResult: ImportParseResult?
    var fileName = ""
    @ObservationIgnored private var accounts: [AccountOption] = []
    var progress = ImportProgress()
    var failures: [ImportFailure] = []
    /// 失败或未执行完的可重试行（配合 requestId 幂等键安全重跑）
    private(set) var retryableRows: [ImportRow] = []
    /// 暂停/熔断原因提示（非空时在结果页顶部展示）
    private(set) var pauseBanner = ""
    var isParsing = false
    var successTick = 0
    var errorTick = 0
    @ObservationIgnored var aborted = false
    @ObservationIgnored private var importTask: Task<Void, Never>?

    private(set) var importableRows: [ImportRow] = []
    private(set) var previewRows: [ImportPreviewRow] = []
    private(set) var netAmount = Decimal(0)

    var formatLabel: String {
        let format = parseResult?.format ?? .unknown
        switch format {
        case .ledger:
            return "小家账本导出"
        case .wechat:
            return "微信支付账单"
        case .alipay:
            return "支付宝账单"
        case .generic:
            return "随手记 / 钱迹导出"
        case .unknown:
            return "未知格式"
        }
    }

    // MARK: - 选文件与解析

    @MainActor func loadFile(_ url: URL, _ app: AppModel) async {
        let secured = url.startAccessingSecurityScopedResource()
        defer {
            if secured {
                url.stopAccessingSecurityScopedResource()
            }
        }
        isParsing = true
        defer { isParsing = false }
        // 账单 CSV 最大 20MB：分块读取、超过上限立即中断，不把超大文件整个读进内存
        let data: Data
        do {
            data = try await FileReading.readInBackground(url, maxBytes: 20 * 1024 * 1024)
        } catch is FileReadingError {
            app.toast.show("文件超过 20 MB 上限，请拆分或压缩后再导入")
            errorTick += 1
            return
        } catch {
            app.toast.show("文件读取失败，请重新选择")
            errorTick += 1
            return
        }
        let result = await CSVImportParser.parseInBackground(data)
        if result.format == .unknown {
            app.toast.show("无法识别这份 CSV：请确认是微信/支付宝/随手记/钱迹导出，或本应用导出的账单文件")
            errorTick += 1
            return
        }
        if result.rows.isEmpty {
            app.toast.show("文件里没有可导入的记录")
            errorTick += 1
            return
        }
        parseResult = result
        fileName = url.lastPathComponent
        failures = []
        retryableRows = []
        pauseBanner = ""
        progress = ImportProgress()
        // 每换一个文件都重新拉账户：上一份文件期间账户可能已增删 / 归档
        if let options = try? await app.services.accounts.options() {
            accounts = options
        }
        rebuildDerived(app)
        step = .preview
    }

    func reset() {
        parseResult = nil
        fileName = ""
        failures = []
        retryableRows = []
        pauseBanner = ""
        progress = ImportProgress()
        step = .pick
        importableRows = []
        previewRows = []
        netAmount = Decimal(0)
        accounts = []
    }

    /// 主动暂停/取消正在进行的导入循环（立即取消在途 HTTP 请求，避免等待超时）
    func cancelRunning() {
        aborted = true
        importTask?.cancel()
        importTask = nil
        if step == .importing {
            pauseBanner = "已暂停导入，可点击「重试失败/未完成项」继续（已导入的不会重复）。"
        }
    }

    // MARK: - 派生数据重建

    private func rebuildDerived(_ app: AppModel) {
        let rows = (parseResult?.rows ?? []).filter { !$0.isSkipped }
        importableRows = rows
        netAmount = rows.reduce(Decimal(0)) { partial, row in
            guard let amount = Decimal(string: row.amount) else { return partial }
            return row.type == .expense ? partial - amount : partial + amount
        }
        let index = ImportMappingIndex.build(app: app, accounts: accounts)
        previewRows = rows.prefix(50).map { row in
            let matched = index.matchCategory(row)
            return ImportPreviewRow(
                row: row,
                amountValue: Decimal(string: row.amount) ?? 0,
                isExpense: row.type == .expense,
                hasCategory: matched != nil,
                categoryName: matched?.name ?? "",
                categoryMatched: matched?.matched ?? false,
                accountName: row.accountName,
                accountMatched: index.matchAccount(row) != nil)
        }
    }

    // MARK: - 导入执行（串行逐行 POST + 连续瞬时错误熔断 + 仅重试失败项）

    @MainActor func startRun(_ app: AppModel) {
        guard step != .importing else { return }
        // 同步先进入导入态：executeRows 的分类 / 账户预拉取有 await，
        // 等它进循环再切 step 的话，预取期间再点「开始导入」会并发跑两轮
        step = .importing
        aborted = false
        // 暂停提示只在这里清：executeRows 的预取阶段可能被用户取消，
        // 在那里清会把 cancelRunning 刚写下的「已暂停导入」提示抹掉
        pauseBanner = ""
        importTask?.cancel()
        importTask = Task { [weak self] in
            guard let self else { return }
            await self.run(app)
        }
    }

    @MainActor func startRetryFailed(_ app: AppModel) {
        guard step != .importing, !retryableRows.isEmpty else { return }
        step = .importing
        aborted = false
        pauseBanner = ""
        importTask?.cancel()
        importTask = Task { [weak self] in
            guard let self else { return }
            await self.retryFailed(app)
        }
    }

    @MainActor func run(_ app: AppModel) async {
        await executeRows(importableRows, app: app)
    }

    /// 仅重试上次失败或被暂停/熔断截断的行（沿用整份文件的稳定 occurrence 序号保证幂等）
    @MainActor func retryFailed(_ app: AppModel) async {
        guard !retryableRows.isEmpty else { return }
        await executeRows(retryableRows, app: app)
    }

    @MainActor private func executeRows(_ targetRows: [ImportRow], app: AppModel) async {
        // 收尾统一放最前面的 defer：提前截停（登录失效 / 熔断 / 取消）与空跑（守卫拦截）
        // 都要落盘重试队列并退出导入态，step 不再卡在 .importing
        var nextRetryable: [ImportRow] = []
        defer {
            retryableRows = nextRetryable
            step = .done
            importTask = nil
        }
        // 进入导入态由 startRun / startRetryFailed 同步完成；这里只拦空跑
        guard parseResult != nil, !targetRows.isEmpty else { return }
        if app.session.categories.isEmpty {
            await app.session.loadCategories()
        }
        do {
            accounts = try await app.services.accounts.options()
        } catch {
            if (error as? APIError)?.isCancelled == true || aborted || Task.isCancelled {
                // 预取阶段就被取消：本轮一行都没跑，全部目标行原样留在重试队列
                nextRetryable = targetRows
                return
            }
            // 账户预取失败要明说：本轮不自动匹配账户（落「不指定」），不再静默沿用旧列表
            app.toast.show("资金账户列表获取失败：本次导入不自动匹配账户", style: .warning, duration: 4)
        }
        rebuildDerived(app)

        let index = ImportMappingIndex.build(app: app, accounts: accounts)
        let memberIDs = Dictionary(app.session.members.map { ($0.nickname, $0.id) },
                                   uniquingKeysWith: { first, _ in first })
        // 预先基于全量 importableRows 算出每一行的稳定 occurrence，确保「仅重试失败项」的 requestId 完全一致
        let occurrenceByLine = Self.computeOccurrenceByLine(importableRows)

        // 重试是同一份文件的延续：成功 / 疑似重复计数累计到上一次的结果上，只重置本轮的进行度
        progress = ImportProgress(
            done: 0,
            ok: progress.ok,
            duplicated: progress.duplicated,
            failed: 0,
            total: targetRows.count)
        failures = []

        let familySalt = String(app.session.family?.id ?? 0)
        let selfId = app.session.user?.id ?? 0
        var consecutiveTransient = 0

        for (position, row) in targetRows.enumerated() {
            if aborted {
                nextRetryable.append(contentsOf: targetRows[position...])
                break
            }
            guard let type = row.type else {
                progress.failed += 1
                failures.append(ImportFailure(line: row.line, note: failureNote(row), reason: "收支类型无法识别"))
                progress.done += 1
                continue
            }
            guard let category = index.matchCategory(row) else {
                progress.failed += 1
                failures.append(ImportFailure(line: row.line, note: failureNote(row), reason: "没有可用分类"))
                nextRetryable.append(row)
                progress.done += 1
                continue
            }
            let occurrence = occurrenceByLine[row.line] ?? 1
            // HH:mm → HH:mm:ss 统一归一（数据库口径与手工记账一致）
            let time = row.occurredTime.map { LedgerDate.normalizeTime($0) } ?? ""
            let input = EntryInput(
                type: type,
                amount: row.amount,
                categoryId: category.id,
                memberId: row.memberName.flatMap { memberIDs[$0] } ?? selfId,
                beneficiary: nil,
                accountId: index.matchAccount(row),
                occurredOn: row.occurredOn,
                occurredTime: time.isEmpty ? nil : time,
                note: String(row.note.prefix(200)),
                discountAmount: nil,
                version: nil,
                requestId: CSVImportParser.stableRequestID(row: row, familySalt: familySalt,
                                                           occurrence: occurrence),
                // 同 Web 端：幂等由 stableRequestID 保证，force: true 避免同日同额的合法多笔交易被误拦截
                force: true)
            do {
                _ = try await app.services.entries.create(input)
                progress.ok += 1
                consecutiveTransient = 0
            } catch {
                let api = error as? APIError
                if api?.isCancelled == true || aborted || Task.isCancelled {
                    nextRetryable.append(contentsOf: targetRows[position...])
                    break
                }
                if api?.status == 401 || api?.status == 403 {
                    // 登录态失效 / 无权限：继续逐行 POST 只会全部失败——当前行记失败，
                    // 剩余行原样进重试队列并立即截停
                    progress.failed += 1
                    failures.append(ImportFailure(line: row.line, note: failureNote(row),
                                                  reason: APIError.message(error)))
                    pauseBanner = "登录已过期或没有导入权限，已停止导入；重新登录后可点「重试失败项」继续。"
                    nextRetryable.append(contentsOf: targetRows[position...])
                    progress.done += 1
                    break
                }
                if api?.code == "DUPLICATE_SUSPECTED" {
                    progress.duplicated += 1
                    consecutiveTransient = 0
                } else {
                    progress.failed += 1
                    failures.append(ImportFailure(line: row.line, note: failureNote(row),
                                                  reason: APIError.message(error)))
                    nextRetryable.append(row)
                    let isTransient = api == nil || api?.isNetworkError == true || (api?.status ?? 0) >= 500 || api?.status == 429
                    if isTransient {
                        consecutiveTransient += 1
                        if consecutiveTransient >= Self.maxConsecutiveTransientErrors {
                            pauseBanner = "连续遇到 \(String(consecutiveTransient)) 次网络或服务异常，已自动暂停导入。网络恢复后可点击「重试失败项」继续。"
                            if position + 1 < targetRows.count {
                                nextRetryable.append(contentsOf: targetRows[(position + 1)...])
                            }
                            progress.done += 1
                            break
                        }
                    } else {
                        consecutiveTransient = 0
                    }
                }
            }
            progress.done += 1
        }
        if progress.ok > 0 {
            app.usage.track(.csvImport)
            app.session.invalidateBudget()
            // 预算刷新放进独立 Task：本导入任务因离开页面被取消时，预算刷新不被连带取消
            Task { @MainActor in
                await app.session.loadBudget(force: true)
            }
            app.dataChanged(domains: .entriesAndAccounts)
        }
        if progress.failed > 0 || !pauseBanner.isEmpty {
            errorTick += 1
        } else if !(aborted || Task.isCancelled) {
            // 用户暂停 / 离开页面（被中断）不报错，也不给「成功」反馈
            successTick += 1
        }
    }

    private static func computeOccurrenceByLine(_ rows: [ImportRow]) -> [Int: Int] {
        var counter: [String: Int] = [:]
        var result: [Int: Int] = [:]
        result.reserveCapacity(rows.count)
        // 字段之间用 \u{01} 分隔：纯拼接时 ("AB","C") 与 ("A","BC") 会撞出同一个 key
        for row in rows {
            let key = (row.type?.rawValue ?? "") + "\u{01}" + row.amount + "\u{01}" + row.occurredOn
                + "\u{01}" + (row.occurredTime ?? "") + "\u{01}" + row.note + "\u{01}" + (row.categoryName ?? "")
                + "\u{01}" + (row.accountName ?? "") + "\u{01}" + (row.memberName ?? "")
            let next = (counter[key] ?? 0) + 1
            counter[key] = next
            result[row.line] = next
        }
        return result
    }

    private func failureNote(_ row: ImportRow) -> String {
        row.note.isEmpty ? row.amount : row.note
    }
}
