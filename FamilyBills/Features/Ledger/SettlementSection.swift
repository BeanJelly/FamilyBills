import SwiftUI

// 任务 B3 · 账目详情的结算折叠区（移植 LedgerView.vue 的 .settlement-section）。
// 折叠头「结算 + 摘要」；展开后呈现 原始消费 / 退款合计 / 净支出 / 可再退 四格、
// 报销事项块（登记到账 / 查看待收回）、登记退款 / 关联已有收入 / 标记代垫 / 标记待报销 与候选收入列表。

@MainActor struct SettlementSection: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Bindable var model: EntryDetailModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            toggleHeader
            if model.settlementOpen {
                expandedBody
            }
        }
        .sheet(isPresented: Binding(
            get: { model.receivingEditor != nil },
            set: { if !$0 { model.receivingEditor = nil } }
        )) {
            if let context = model.receivingEditor {
                ReceivableEditorSheet(context: context, onSaved: {
                    Task { await model.onReceivableSaved(app) }
                })
                .presentationDetents([.medium, .large])
            }
        }
    }

    // MARK: - 折叠头

    private var toggleHeader: some View {
        Button {
            model.toggleSettlement(app)
        } label: {
            HStack(alignment: .center, spacing: 8) {
                Text("结算")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(Theme.textHeading)
                if let settlement = model.settlement {
                    Text("退款 ¥" + Money.format(settlement.refundTotal)
                            + " · 净支出 ¥" + Money.format(settlement.netExpense)).privacyRedacted()
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundColor(Theme.textMuted)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundColor(Theme.textFaint)
                    .rotationEffect(.degrees(model.settlementOpen ? 90 : 0))
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("结算")
    }

    // MARK: - 展开内容

    @ViewBuilder
    private var expandedBody: some View {
        if model.settlement == nil {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("正在获取结算信息…")
                    .font(.caption)
                    .foregroundColor(Theme.textMuted)
            }
            .padding(.vertical, 4)
        } else if let settlement = model.settlement {
            VStack(alignment: .leading, spacing: 12) {
                summaryGrid(settlement)
                if let brief = settlement.receivable {
                    receivableBlock(brief)
                }
                actionsGrid(settlement)
                candidatesArea
            }
            .padding(.vertical, 2)
        }
    }

    // MARK: - 四格摘要

    private var gridColumns: [GridItem] {
        dynamicTypeSize.isAccessibilitySize
            ? [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
            : [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6),
               GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)]
    }

    private var threeColumns: [GridItem] {
        dynamicTypeSize.isAccessibilitySize
            ? [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
            : [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6),
               GridItem(.flexible(), spacing: 6)]
    }

    private func summaryGrid(_ settlement: SettlementView) -> some View {
        LazyVGrid(columns: gridColumns, alignment: .leading, spacing: 8) {
            statCell("原始消费", settlement.originalAmount)
            statCell("退款合计", settlement.refundTotal)
            statCell("净支出", settlement.netExpense)
            statCell("可再退", max(settlement.availableRefund, 0))
        }
    }

    private func statCell(_ title: String, _ value: Decimal) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundColor(Theme.textMuted)
            MoneyText(value, showsCurrency: true, font: .footnote.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 报销事项块

    private func receivableBlock(_ brief: ReceivableBrief) -> some View {
        let kindLabel = brief.isAdvance ? "代垫" : "报销"
        let expectedLabel = brief.isAdvance ? "约定代垫" : "约定报销"
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 6) {
                Text(kindLabel + " · " + brief.counterparty)
                    .font(.caption)
                    .foregroundColor(Theme.textSecondary)
                    .lineLimit(1)
                if brief.overdue {
                    StatusChip("已逾期", background: Theme.dangerBackground, foreground: Theme.danger)
                }
            }
            LazyVGrid(columns: threeColumns, alignment: .leading, spacing: 8) {
                statCell(expectedLabel, brief.expectedAmount)
                statCell("已收到账", brief.receivedAmount)
                statCell("待收回", brief.outstandingAmount)
            }
            HStack(spacing: 10) {
                secondaryButton("登记到账", disabled: brief.outstandingAmount <= 0, bordered: true) {
                    model.receivingEditor = model.receiptContext()
                }
                secondaryButton("查看待收回", disabled: false, bordered: true) {
                    model.openReceivables(app)
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: Theme.chipRadius)
                .fill(Theme.subtleBackground)
        )
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 操作区

    @ViewBuilder
    private func actionsGrid(_ settlement: SettlementView) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: 8) {
                actionRows(settlement)
            }
        } else {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                      spacing: 8) {
                actionRows(settlement)
            }
        }
    }

    @ViewBuilder
    private func actionRows(_ settlement: SettlementView) -> some View {
        let refundAvailable = settlement.availableRefund > 0
        secondaryButton("登记退款", disabled: !refundAvailable) {
            model.openRefund(app)
        }
        secondaryButton(
            model.candidatesLoading ? "搜索中…" : "关联已有收入",
            disabled: !refundAvailable || model.candidatesLoading
        ) {
            Task { await model.loadCandidates(app) }
        }
        if settlement.receivable == nil && model.advanceEnabled {
            secondaryButton("标记代垫", disabled: false) {
                model.receivingEditor = model.markContext(kind: APIConstants.receivableAdvance)
            }
        }
        if settlement.receivable == nil && model.reimbursementEnabled {
            secondaryButton("标记待报销", disabled: false) {
                model.receivingEditor = model.markContext(kind: APIConstants.receivableReimbursement)
            }
        }
    }

    /// bordered = true：嵌在 subtleBackground 底（receivableBlock）里的按钮，
    /// 用 panel 实底 + 0.75pt 描边，否则按钮与底色同色完全看不见
    private func secondaryButton(_ title: String, disabled: Bool, bordered: Bool = false,
                                 action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.footnote.weight(.medium))
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(
                    RoundedRectangle(cornerRadius: Theme.chipRadius)
                        .fill(bordered ? Theme.panel : Theme.subtleBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.chipRadius)
                        .strokeBorder(bordered ? Theme.border : Color.clear, lineWidth: 0.75)
                )
                .foregroundColor(Theme.text)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
    }

    // MARK: - 候选收入

    @ViewBuilder
    private var candidatesArea: some View {
        if model.candidatesLoading {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
            }
            .padding(.vertical, 4)
        } else if !model.candidates.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("点选一笔历史收入，关联为本支出的退款：")
                    .font(.caption)
                    .foregroundColor(Theme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(model.candidates) { income in
                    candidateRow(income)
                }
            }
        } else if model.candidatesLoaded {
            Text("没有找到可关联的历史收入。")
                .font(.caption)
                .foregroundColor(Theme.textMuted)
        }
    }

    private func candidateRow(_ income: Entry) -> some View {
        Button {
            Task { await model.linkCandidate(app, income: income) }
        } label: {
            HStack(alignment: .center, spacing: 10) {
                Text(candidateText(income))
                    .font(.caption)
                    .foregroundColor(Theme.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                MoneyText(income.amount, font: .caption.weight(.semibold))
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 44)
            .background(
                RoundedRectangle(cornerRadius: Theme.chipRadius)
                    .fill(Theme.panel)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.chipRadius)
                    .strokeBorder(Theme.borderLight, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.linkingID != nil)
        .opacity(model.linkingID != nil ? 0.5 : 1)
    }

    private func candidateText(_ income: Entry) -> String {
        var text = income.occurredOn + " · " + income.categoryName + " · 收款 " + income.memberNickname
        if !income.noteText.isEmpty {
            text += " · " + income.noteText
        }
        return text
    }
}
