import SwiftUI

// 任务 B1 · 账目行与日分组头（移植 LedgerView.vue 的 .entry-row / .day-header）。
// 管理模式下行首是选择圆圈（点击行为由外层 Button 处理）；金额排序平铺时在备注行显示日期。

/// 账单明细里的一笔账目
@MainActor struct LedgerRow: View {
    let entry: Entry
    let isSelected: Bool
    let isManageMode: Bool
    /// 付款人配色：成员序号 0 → .owner（金），否则 .partner（玫）
    let tone: BeneficiaryTone
    /// 金额排序平铺时显示日期（默认排序按日分组已有分组头）
    var showsDate: Bool = false

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            if isManageMode {
                selectionCircle
            }
            CategoryIconView(name: entry.categoryIcon, color: entry.categoryColor, size: 19)
            descriptionSection
            Spacer(minLength: 8)
            trailingSection
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }

    // MARK: - 选择圆圈

    private var selectionCircle: some View {
        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
            .font(.system(size: 22, weight: .regular))
            .foregroundColor(isSelected ? Theme.primary : Theme.textFaint)
            .frame(minWidth: 32, minHeight: 32)
            .contentShape(Rectangle())
    }

    // MARK: - 中间：分类名（+ 特殊回款标记）+ 备注 · 时刻

    private var descriptionSection: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .center, spacing: 6) {
                Text(entry.categoryName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(Theme.textHeading)
                    .lineLimit(1)
                if entry.businessKind != .normal {
                    StatusChip(entry.businessKind.label,
                               background: Theme.primarySoft,
                               foreground: Theme.primary)
                }
            }
            noteLine
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var noteLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            if entry.noteText.isEmpty {
                Text(entry.type == .expense ? "日常支出" : "一份收入")
                    .font(.caption)
                    .foregroundColor(Theme.textMuted)
            } else {
                TaggedNoteText(entry.noteText, font: .caption)
            }
            Text(" · " + timePart)
                .font(.caption)
                .foregroundColor(Theme.textMuted)
        }
        .lineLimit(2)
    }

    /// 默认排序显示时刻；金额排序平铺时显示「MM-dd 时刻」
    private var timePart: String {
        if showsDate {
            return String(entry.occurredOn.suffix(5)) + " " + entry.timeText
        }
        return entry.timeText
    }

    // MARK: - 右侧：金额 + 付款人

    private var trailingSection: some View {
        VStack(alignment: .trailing, spacing: 3) {
            MoneyText(entry.amount,
                      sign: entry.type == .expense ? .expense : .income,
                      colorized: true,
                      font: .subheadline.weight(.semibold))
            HStack(alignment: .center, spacing: 5) {
                AvatarView(name: entry.memberNickname, tone: tone, size: 18)
                Text(entry.memberNickname)
                    .font(.caption2)
                    .foregroundColor(Theme.textSecondary)
                    .lineLimit(1)
            }
        }
    }
}

/// 日分组头：日期标签 + 服务端小计（收入 / 支出为 0 时不显示对应项）
@MainActor private struct LedgerDayHeader: View {
    let group: LedgerDayGroup

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(LedgerDate.dayLabel(group.date))
                .font(.footnote.weight(.semibold))
                .foregroundColor(Theme.textSecondary)
            Text(group.date)
                .font(.caption2)
                .monospacedDigit()
                .foregroundColor(Theme.textFaint)
            Spacer(minLength: 12)
            if let income = group.income, income > 0 {
                Text("收入 ¥" + Money.format(income)).privacyRedacted()
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundColor(Theme.income)
            }
            if let expense = group.expense, expense > 0 {
                Text("支出 ¥" + Money.format(expense)).privacyRedacted()
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundColor(Theme.textSecondary)
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 4)
    }
}

/// 一个日分组：分组头（private）+ 该日全部账目行；供账单列表按日拼装。
/// 付款人配色读环境 AppModel：成员序号 0 → .owner（金），其余 → .partner（玫）。
@MainActor struct LedgerDaySection: View {
    @Environment(AppModel.self) private var app
    let group: LedgerDayGroup
    let isManageMode: Bool
    let selectedIDs: Set<Int>
    var showsDate: Bool = false
    let onTap: (Entry) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LedgerDayHeader(group: group)
            ForEach(group.items) { entry in
                Button {
                    onTap(entry)
                } label: {
                    LedgerRow(
                        entry: entry,
                        isSelected: selectedIDs.contains(entry.id),
                        isManageMode: isManageMode,
                        tone: tone(for: entry),
                        showsDate: showsDate
                    )
                }
                .buttonStyle(.plain)
                .foregroundColor(Theme.text)
            }
        }
    }

    private func tone(for entry: Entry) -> BeneficiaryTone {
        app.session.memberIndex(id: entry.memberId) == 0 ? .owner : .partner
    }
}
