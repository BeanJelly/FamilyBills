import SwiftUI
import UniformTypeIdentifiers

// 任务 B11 · 导入账单（移植 Web 端 views/settings/ImportView.vue 的流程与 UI；
// 解析已由 A5 实现为 Core/Utilities/CSVImportParser.swift，此处只做流程与映射）。
// pick → preview → importing → done 四步；串行逐行 POST /entries，
// 每行 requestId 由行内容派生（同文件重复导入在服务端命中幂等直接跳过）。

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
    /// DUPLICATE_SUSPECTED 计入「跳过疑似重复」
    var duplicated = 0
    var failed = 0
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
    /// 分类列文案（未匹配到任何分类时显示占位）
    let hasCategory: Bool
    let categoryName: String
    let categoryMatched: Bool
    let accountName: String?
    let accountMatched: Bool

    var id: Int { row.line }
}

/// 导入映射的查找表：精确名 → 分类 / 账户，循环外一次构建；
/// 包含匹配仍线性，但只发生在精确未命中时
struct ImportMappingIndex {
    let categoryPools: [EntryType: [Category]]
    let exactCategories: [EntryType: [String: Category]]
    let fallbackCategories: [EntryType: Category]
    let exactAccounts: [String: AccountOption]
    let accountList: [AccountOption]

    @MainActor static func build(app: AppModel, accounts: [AccountOption]) -> ImportMappingIndex {
        let pools = Dictionary(grouping: app.session.categories, by: { $0.type })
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
    var step: ImportStep = .pick
    var parseResult: ImportParseResult?
    var fileName = ""
    /// 账户选项（预览阶段加载；失败按空）
    var accounts: [AccountOption] = []
    var progress = ImportProgress()
    var failures: [ImportFailure] = []
    /// 文件读取 / 解析进行中（选择按钮禁用 + 解析中提示）
    var isParsing = false
    /// 解析或导入完成 / 失败计数（触觉反馈）
    var successTick = 0
    var errorTick = 0
    /// 页面离开时置 true：导入循环在下一行前停下（同 Web 端 abortImport）
    @ObservationIgnored var aborted = false

    // —— 派生缓存：parseResult / accounts 变化时一次重建，body 渲染零过滤零匹配 ——
    /// 可导入行
    private(set) var importableRows: [ImportRow] = []
    /// 预览前 50 条（映射结果已算好）
    private(set) var previewRows: [ImportPreviewRow] = []
    /// 净额：支出记负、收入记正（同 Web 端 totalAmount）
    private(set) var netAmount = Decimal(0)

    /// 格式名（同 Web 端 formatLabels）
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
        // 文件可能有好几 MB、几千行：读取和解析都放到后台，不占主线程
        isParsing = true
        defer { isParsing = false }
        guard let data = try? await FileReading.readInBackground(url) else {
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
        progress = ImportProgress()
        // 预览阶段就需要账户列表（匹配列展示）：账户拉齐并重建派生数据后再切预览，
        // 避免先落预览态却渲染不出映射列
        if accounts.isEmpty {
            if let options = try? await app.services.accounts.options() {
                accounts = options
            }
        }
        rebuildDerived(app)
        step = .preview
    }

    /// 「换个文件」/「再导一份」：回到第一步
    func reset() {
        parseResult = nil
        fileName = ""
        failures = []
        progress = ImportProgress()
        step = .pick
        importableRows = []
        previewRows = []
        netAmount = Decimal(0)
    }

    // MARK: - 派生数据重建

    /// parseResult / accounts 变化时一次重建全部派生数据（可导入行 / 预览映射 / 净额）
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

    // MARK: - 导入执行（串行逐行 POST：服务端有家庭写锁，串行最稳）

    @MainActor func run(_ app: AppModel) async {
        guard parseResult != nil, step != .importing else { return }
        let rows = importableRows
        guard !rows.isEmpty else { return }
        if app.session.categories.isEmpty {
            await app.session.loadCategories()
        }
        if let options = try? await app.services.accounts.options() {
            accounts = options
        }
        rebuildDerived(app)

        // 查找表与成员索引循环外一次构建：循环里零线性扫描（包含匹配兜底除外）
        let index = ImportMappingIndex.build(app: app, accounts: accounts)
        let memberIDs = Dictionary(app.session.members.map { ($0.nickname, $0.id) },
                                   uniquingKeysWith: { first, _ in first })

        step = .importing
        progress = ImportProgress()
        failures = []
        aborted = false
        let familySalt = String(app.session.family?.id ?? 0)
        let selfId = app.session.user?.id ?? 0
        // 按内容分配出现序号（同内容第几笔）——与行号无关，再次导出范围平移不影响幂等键
        var counter: [String: Int] = [:]

        for row in rows {
            if aborted { break }
            // 类型无法识别的行也计入进度并留下失败明细，不再静默跳过
            guard let type = row.type else {
                progress.failed += 1
                failures.append(ImportFailure(line: row.line,
                                              note: failureNote(row),
                                              reason: "收支类型无法识别"))
                progress.done += 1
                continue
            }
            guard let category = index.matchCategory(row) else {
                progress.failed += 1
                failures.append(ImportFailure(line: row.line,
                                              note: failureNote(row),
                                              reason: "没有可用分类"))
                progress.done += 1
                continue
            }
            let occurrenceKey = (row.type?.rawValue ?? "") + row.amount + row.occurredOn
                + (row.occurredTime ?? "") + row.note + (row.categoryName ?? "")
                + (row.accountName ?? "") + (row.memberName ?? "")
            let occurrence = (counter[occurrenceKey] ?? 0) + 1
            counter[occurrenceKey] = occurrence
            // HH:mm[:ss] 截到秒；空则省略
            let time = row.occurredTime.map { String($0.prefix(8)) } ?? ""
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
                force: true)
            do {
                _ = try await app.services.entries.create(input)
                progress.ok += 1
            } catch {
                if (error as? APIError)?.code == "DUPLICATE_SUSPECTED" {
                    progress.duplicated += 1
                } else {
                    progress.failed += 1
                    failures.append(ImportFailure(line: row.line,
                                                  note: failureNote(row),
                                                  reason: APIError.message(error)))
                }
            }
            progress.done += 1
        }
        step = .done
        if progress.ok > 0 {
            app.usage.track(.csvImport)
        }
        if progress.failed > 0 {
            errorTick += 1
        } else {
            successTick += 1
        }
        app.session.invalidateBudget()
        app.dataChanged()
    }

    /// 失败明细的中间段：备注优先，否则金额（同 Web 端 row.note || row.amount）
    private func failureNote(_ row: ImportRow) -> String {
        row.note.isEmpty ? row.amount : row.note
    }
}

@MainActor
struct ImportView: View {
    @Environment(AppModel.self) private var app
    @State private var model = ImportModel()
    @State private var showPicker = false
    @State private var showConfirm = false

    var body: some View {
        List {
            switch model.step {
            case .pick:
                pickSection
            case .preview:
                fileSection
                previewSection
                previewActions
            case .importing:
                fileSection
                previewSection
                ImportProgressSection(model: model)
            case .done:
                doneSection
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(Route.importCSV.title)
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.success, trigger: model.successTick)
        .sensoryFeedback(.error, trigger: model.errorTick)
        .fileImporter(isPresented: $showPicker,
                      allowedContentTypes: [.commaSeparatedText, .plainText, .data],
                      allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                Task { await model.loadFile(url, app) }
            } else if case .failure(let error) = result {
                // 用户主动取消不打扰；其余失败给出提示
                if let cocoa = error as? CocoaError, cocoa.code == .userCancelled { return }
                app.toast.show("文件选择失败，请重试")
                model.errorTick += 1
            }
        }
        .confirmationDialog("导入 \(String(model.importableRows.count)) 条？", isPresented: $showConfirm,
                            titleVisibility: .visible) {
            Button("开始导入") {
                Task { await model.run(app) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将按预览的映射写入账本（付款人默认你自己，可导入后再编辑）。重复导入同一文件不会产生重复账目。")
        }
        .onDisappear {
            model.aborted = true
        }
    }

    // MARK: - 第一步：选文件

    private var pickSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 14) {
                Text("把微信或支付宝的账单 CSV（微信：我 → 服务 → 钱包 → 账单 → 导出；支付宝：账单页右上角 … → 开具交易流水），或随手记 / 钱迹等记账软件的导出 CSV 选择进来。文件在本机解析，不会上传到别处。")
                    .font(.footnote)
                    .foregroundStyle(Theme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    showPicker = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "square.and.arrow.up")
                        Text("选择 CSV 文件")
                            .font(.body.weight(.semibold))
                    }
                    .foregroundStyle(Theme.onPrimary)
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.glassProminent)
                .tint(Theme.primary)
                .disabled(model.isParsing)
                if model.isParsing {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("正在解析 CSV…")
                            .font(.footnote)
                            .foregroundStyle(Theme.textMuted)
                    }
                }
                Text("说明：中性资金流转（零钱通、余额宝转入等）会自动跳过；分类按名称自动匹配，匹配不到归入「其他」，导入后可再编辑。")
                    .font(.caption)
                    .foregroundStyle(Theme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 4)
        } header: {
            sectionHeader("导入历史账单", caption: "微信 / 支付宝 / 随手记·钱迹 / 本应用导出的 CSV")
        }
    }

    // MARK: - 文件摘要行

    private var fileSection: some View {
        Section {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: "checkmark")
                    .font(.footnote)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.formatLabel + " · " + model.fileName
                         + " · 共 \(String(model.parseResult?.totalLines ?? 0)) 行，可导入 \(String(model.importableRows.count)) 条，"
                         + "跳过 \(String(model.parseResult?.skipped ?? 0)) 条")
                        .font(.footnote)
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                    Text("净额 " + Money.signed(model.netAmount))
                        .font(.footnote)
                        .monospacedDigit()
                        .privacyRedacted()
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .foregroundStyle(Theme.primary)
        }
    }

    // MARK: - 前 50 条预览

    private var previewSection: some View {
        Section {
            ForEach(model.previewRows) { item in
                previewRow(item)
            }
            if model.importableRows.count > 50 {
                Text("… 仅预览前 50 条，其余 \(String(model.importableRows.count - 50)) 条格式相同")
                    .font(.caption)
                    .foregroundStyle(Theme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// 分类列文案：未匹配带「（默认）」，没有分类显示占位
    private func categoryText(_ item: ImportPreviewRow) -> String {
        guard item.hasCategory else { return "—" }
        return item.categoryMatched ? item.categoryName : item.categoryName + "（默认）"
    }

    /// 账户列文案：未匹配带「（未匹配）」，没有账户显示占位
    private func accountText(_ item: ImportPreviewRow) -> String {
        guard let name = item.accountName else { return "—" }
        return item.accountMatched ? name : name + "（未匹配）"
    }

    /// 移动端两行布局：上行分类 + 金额，下行日期 / 类型 / 账户（替代桌面端五列表格）
    private func previewRow(_ item: ImportPreviewRow) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(categoryText(item))
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Spacer(minLength: 8)
                MoneyText(item.amountValue, showsCurrency: true,
                          colorized: item.isExpense, font: .footnote.weight(.semibold))
                    .lineLimit(1)
            }
            Text(item.row.occurredOn + " · " + (item.isExpense ? "支出" : "收入")
                 + " · " + accountText(item))
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(Theme.textMuted)
                .lineLimit(1)
        }
    }

    // MARK: - 预览操作

    private var previewActions: some View {
        Section {
            HStack(alignment: .center, spacing: 12) {
                Button {
                    model.reset()
                } label: {
                    Text("换个文件")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.glass)
                Button {
                    showConfirm = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.down.circle")
                        Text("导入 \(String(model.importableRows.count)) 条")
                            .font(.body.weight(.semibold))
                    }
                    .foregroundStyle(Theme.onPrimary)
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.glassProminent)
                .tint(Theme.primary)
                .disabled(model.importableRows.isEmpty)
            }
        }
    }

    // MARK: - 完成

    private var doneSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                Text(doneTitle)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Theme.textHeading)
                    .fixedSize(horizontal: false, vertical: true)
                if !model.failures.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("失败明细（多为分类缺失或日期非法，可修正源文件后重新导入——已成功的不会重复）：")
                            .font(.caption)
                            .foregroundStyle(Theme.textMuted)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.bottom, 6)
                        ForEach(model.failures.prefix(20)) { failure in
                            failureRow(failure)
                        }
                    }
                }
                HStack(alignment: .center, spacing: 12) {
                    Button {
                        model.reset()
                    } label: {
                        Text("再导一份")
                            .font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.glass)
                    Button {
                        app.router.goLedger()
                        app.router.popToRoot(.settings)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark")
                            Text("去账单看看")
                                .font(.body.weight(.semibold))
                        }
                        .foregroundStyle(Theme.onPrimary)
                        .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(Theme.primary)
                }
            }
            .padding(.vertical, 4)
        }
    }

    /// 同 Web 端：导入完成：成功 N 条，跳过疑似重复 k 条，失败 j 条（有才显示对应段）
    private var doneTitle: String {
        var text = "导入完成：成功 \(String(model.progress.ok)) 条"
        if model.progress.duplicated > 0 {
            text += "，跳过疑似重复 \(String(model.progress.duplicated)) 条"
        }
        if model.progress.failed > 0 {
            text += "，失败 \(String(model.progress.failed)) 条"
        }
        return text
    }

    private func failureRow(_ failure: ImportFailure) -> some View {
        Text("第 \(String(failure.line)) 行 · \(failure.note) —— \(failure.reason)")
            .font(.caption2)
            .foregroundStyle(Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 5)
    }

    // MARK: - 分区标题（标题 + 说明小字）

    private func sectionHeader(_ title: String, caption: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.textSecondary)
            Text(caption)
                .font(.caption)
                .foregroundStyle(Theme.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - 导入进度（独立子视图：只读 progress，逐行更新不重算整个页面）

@MainActor
private struct ImportProgressSection: View {
    let model: ImportModel

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text(progressLine)
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                ProgressBar(progress: progressRatio)
            }
            .padding(.vertical, 2)
        }
    }

    private var progressLine: String {
        var text = "正在导入 \(String(model.progress.done)) / \(String(model.importableRows.count))"
        if model.progress.duplicated > 0 {
            text += " · 已跳过疑似重复 \(String(model.progress.duplicated))"
        }
        return text
    }

    private var progressRatio: Double {
        let total = model.importableRows.count
        guard total > 0 else { return 0 }
        return Double(model.progress.done) / Double(total)
    }
}
