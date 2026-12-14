import SwiftUI
import UniformTypeIdentifiers

// 任务 B11 · 导入账单视图（Model 与字段映射已拆出至 ImportModel.swift）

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
                if !model.pauseBanner.isEmpty {
                    ErrorBanner(message: model.pauseBanner)
                }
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
                        if model.failures.count > 20 {
                            Text("仅显示前 20 条，共 \(String(model.failures.count)) 条失败")
                                .font(.caption2)
                                .foregroundStyle(Theme.textMuted)
                                .padding(.top, 4)
                        }
                    }
                }
                if !model.retryableRows.isEmpty {
                    AsyncActionButton(
                        title: "仅重试失败/未完成项（\(String(model.retryableRows.count)) 条）",
                        systemImage: "arrow.clockwise",
                        style: .secondary
                    ) {
                        Task { await model.retryFailed(app) }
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

    // MARK: - 分区标题（复用 DesignSystem SectionHeader）

    private func sectionHeader(_ title: String, caption: String) -> some View {
        SectionHeader(title: title, caption: caption)
    }
}

// MARK: - 导入进度（独立子视图：只读 progress，支持主动暂停/取消）

@MainActor
private struct ImportProgressSection: View {
    let model: ImportModel

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Text(progressLine)
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                ProgressBar(progress: progressRatio, animated: true)
                Button {
                    model.cancelRunning()
                } label: {
                    Text("暂停导入")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.danger)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(
                            RoundedRectangle(cornerRadius: Theme.chipRadius, style: .continuous)
                                .fill(Theme.dangerBackground)
                        )
                }
                .buttonStyle(.plain)
            }
            .padding(.vertical, 2)
        }
    }

    private var progressLine: String {
        let total = model.progress.total > 0 ? model.progress.total : model.importableRows.count
        var text = "正在导入 \(String(model.progress.done)) / \(String(total))"
        if model.progress.duplicated > 0 {
            text += " · 已跳过疑似重复 \(String(model.progress.duplicated))"
        }
        if model.progress.failed > 0 {
            text += " · 失败 \(String(model.progress.failed))"
        }
        return text
    }

    private var progressRatio: Double {
        let total = model.progress.total > 0 ? model.progress.total : model.importableRows.count
        guard total > 0 else { return 0 }
        return Double(model.progress.done) / Double(total)
    }
}
