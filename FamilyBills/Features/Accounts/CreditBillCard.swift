import SwiftUI

// 任务 B6 · 信用卡账单卡（移植 AccountManager.vue 的 credit-bill 区块）。
// 四格：本期应还 / 已还·账单 / 未出账单 / 当前欠款或余额；逾期且有欠款 → 危险描边；
// 「还款」= 预填转账（转入 = 该卡，备注「信用卡还款」，还款不计收支统计）。

@MainActor
struct CreditBillCard: View {
    let bill: CreditBill
    let onRepay: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// 辅助功能大字号 → 金额单列排布，避免挤压截断
    private var amountColumns: [GridItem] {
        if dynamicTypeSize.isAccessibilitySize {
            return [GridItem(.flexible(), spacing: 10)]
        }
        return [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
    }

    /// 逾期且有欠款 → 边框危险色
    private var isOverdue: Bool {
        bill.daysUntilDue < 0 && bill.outstanding > 0
    }

    /// 还款日倒计时文案：已过且有欠款 → 提醒逾期（已还清不说「已过还款日」）；3 天内 → 强调临近
    private var dueLabel: String {
        if bill.daysUntilDue < 0, bill.outstanding > 0 {
            return "已过还款日 " + String(-bill.daysUntilDue) + " 天"
        }
        if bill.daysUntilDue < 0 {
            return "本期已还清"
        }
        if bill.daysUntilDue == 0 {
            return "今天还款日"
        }
        if bill.daysUntilDue <= 3 {
            return "还有 " + String(bill.daysUntilDue) + " 天"
        }
        return String(bill.dueDate.dropFirst(5)).replacingOccurrences(of: "-", with: " 月 ") + " 日还款"
    }

    private var periodFoot: String {
        String(bill.periodStart.dropFirst(5)) + " ~ " + String(bill.statementDate.dropFirst(5))
            + " 账单 · 账单日 " + String(bill.statementDay) + " / 还款日 " + String(bill.dueDay)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(bill.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(dueLabel)
                    .font(.caption.weight(isOverdue ? .semibold : .regular))
                    .monospacedDigit()
                    .foregroundStyle(isOverdue ? Theme.danger : Theme.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            LazyVGrid(columns: amountColumns, spacing: 8) {
                amountCell("本期应还", Money.signed(max(bill.outstanding, 0)), emphasized: true)
                // 已还 / 已出账单按口径不会为负，但为了避免任何 "¥-…" 写死格式：统一走 signed
                amountCell("已还 / 账单", Money.signed(bill.repaid) + " / " + Money.signed(bill.billed), emphasized: false)
                // 未出账单可能为负（退款 / 多还冲抵）：走 signed，负号在 ¥ 前
                amountCell("未出账单", Money.signed(bill.unbilled), emphasized: true)
                amountCell(bill.balance < 0 ? "当前欠款" : "当前余额",
                           "¥" + Money.format(bill.balance.absolute), emphasized: true)
            }
            HStack(alignment: .center, spacing: 8) {
                Text(periodFoot)
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(Theme.textMuted)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button(action: onRepay) {
                    Label("还款", systemImage: "creditcard")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.onPrimary)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.glassProminent)
                .tint(Theme.primary)
                .controlSize(.small)
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: Theme.cardRadius)
                .fill(Theme.panel)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.cardRadius)
                .strokeBorder(isOverdue ? Theme.danger : Theme.borderLight, lineWidth: isOverdue ? 1.2 : 1)
        )
    }

    private func amountCell(_ label: String, _ value: String, emphasized: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(Theme.textMuted)
                .lineLimit(1)
            Text(value)
                .font(emphasized ? .footnote.weight(.semibold) : .caption.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(emphasized ? Theme.textHeading : Theme.textMuted)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .privacyRedacted()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
