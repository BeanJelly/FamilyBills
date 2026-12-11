import SwiftUI

// 任务 B1 · 账目行与日分组头（移植 LedgerView.vue 的 .entry-row / .day-header）。
// 管理模式下行首是选择圆圈（点击行为由外层 Button 处理）；金额排序平铺时在副行显示日期。
// UI-05B：备注与时刻分行展示（长备注不再被「 · 时刻」拦腰截断）；日分组装入实底卡片，
// 行上提供长按菜单（查看详情 / 编辑 / 再记一笔）。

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
            CategoryIconView(name: entry.categoryIcon, color: entry.categoryColor, size: 20)
            descriptionSection
            Spacer(minLength: 8)
            trailingSection
        }
        .padding(.vertical, 11)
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

    // MARK: - 中间：分类名（+ 特殊回款标记）→ 备注 → 时刻 三行分层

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
            if entry.noteText.isEmpty {
                // 无备注：副行合并一句话，简洁不占多余行高
                Text((entry.type == .expense ? "日常支出" : "一份收入") + " · " + timePart)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundColor(Theme.textMuted)
                    .lineLimit(1)
            } else {
                // 有备注：备注独立两行以内，时刻另起一行，长备注不再被时间戳截断
                TaggedNoteText(entry.noteText, font: .caption)
                    .lineLimit(2)
                Text(timePart)
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundColor(Theme.textFaint)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 默认排序显示时刻；金额排序平铺时显示「MM-dd 时刻」
    private var timePart: String {
        if showsDate {
            return String(entry.occurredOn.suffix(5)) + " " + entry.timeText
        }
        return entry.timeText
    }

    // MARK: - 右侧：金额（收支语义色）+ 付款人

    private var trailingSection: some View {
        VStack(alignment: .trailing, spacing: 3) {
            Text((entry.type == .expense ? "−" : "+") + Money.format(entry.amount))
                .privacyRedacted()
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundColor(entry.type == .income ? Theme.income : Theme.textHeading)
                .lineLimit(1)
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
        .padding(.vertical, 2)
    }
}

/// 一个日分组：分组头放卡片上方，该日全部账目行装入一张实底卡片；供账单列表按日拼装。
/// 付款人配色读环境 AppModel：成员序号 0 → .owner（金），其余 → .partner（玫）。
/// onEdit / onCopy 非空时提供长按菜单「编辑 / 再记一笔」。
@MainActor struct LedgerDaySection: View {
    @Environment(AppModel.self) private var app
    let group: LedgerDayGroup
    let isManageMode: Bool
    let selectedIDs: Set<Int>
    var showsDate: Bool = false
    let onTap: (Entry) -> Void
    var onEdit: ((Entry) -> Void)? = nil
    var onCopy: ((Entry) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LedgerDayHeader(group: group)
                .padding(.horizontal, 4)
                .padding(.bottom, 6)
            VStack(spacing: 0) {
                ForEach(Array(group.items.enumerated()), id: \.element.id) { index, entry in
                    if index > 0 {
                        Rectangle()
                            .fill(Theme.borderLight)
                            .frame(height: 1)
                            .padding(.leading, 56)
                    }
                    rowButton(entry)
                }
            }
            .cardSurface()
        }
    }

    private func rowButton(_ entry: Entry) -> some View {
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
        .padding(.horizontal, 14)
        .contextMenu {
            Button {
                onTap(entry)
            } label: {
                Label("查看详情", systemImage: "doc.text.magnifyingglass")
            }
            if entry.businessKind == .normal, let onEdit {
                Button {
                    onEdit(entry)
                } label: {
                    Label("编辑", systemImage: "pencil")
                }
            }
            if entry.businessKind == .normal, let onCopy {
                Button {
                    onCopy(entry)
                } label: {
                    Label("再记一笔", systemImage: "plus.square.on.square")
                }
            }
        }
    }

    private func tone(for entry: Entry) -> BeneficiaryTone {
        app.session.memberIndex(id: entry.memberId) == 0 ? .owner : .partner
    }
}
