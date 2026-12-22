import SwiftUI

// StatisticsView 分类排行、成员与归属面板及辅助控件（分段控件 / 钱为谁花占比条）

// MARK: - 分类排行面板

@MainActor struct StatisticsRankingPanel: View {
    @Environment(AppModel.self) private var app
    let model: StatisticsModel

    var body: some View {
        PanelCard(title: "钱花在哪里", caption: rankingCaption) {
            rankingContent
        }
    }

    private var rankingCaption: String? {
        guard let current = model.current else { return nil }
        let scopeText = model.consumptionCategories != nil
            ? "净支出（退款报销已抵）/ 占比"
            : "支出金额 / 占比"
        return "\(String(current.categories.count)) 个分类 · " + scopeText
    }

    @ViewBuilder
    private var rankingContent: some View {
        if model.pending {
            SkeletonListView(rows: 4)
        } else if let current = model.current, !current.categories.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(model.visibleCategories.enumerated()), id: \.element.id) { index, category in
                    rankingRow(index, category)
                }
                if model.rankedCategories.count > 5 {
                    toggleCategoriesButton
                }
            }
        } else {
            AsyncStateView(kind: .empty,
                           title: "这段日子还没有支出",
                           message: "记录一笔后，就能看见钱花在哪里。",
                           actionTitle: "记一笔",
                           action: { app.sheets.present(.editor(.newEntry)) })
        }
    }

    private func rankingRow(_ index: Int, _ category: CategoryTotal) -> some View {
        // 派生值各算一次，行内三处使用不再重复计算
        let figure = model.categoryFigure(category)
        let pct = model.categoryPct(category)
        let delta = model.trendDelta(categoryID: category.categoryId)
        let budgetPct = model.categoryBudgetPct(categoryID: category.categoryId)
        return Button {
            if let trend = model.trendByID[category.categoryId] {
                model.trendSelection = trend
            } else {
                // 没有全年走势矩阵时不再静默无效点击，给出提示反馈
                app.toast.show("该分类暂无走势明细")
            }
        } label: {
            HStack(alignment: .center, spacing: 12) {
                CategoryIconView(name: category.icon, color: category.color, size: 17)
                VStack(alignment: .leading, spacing: 7) {
                    // 第一行：序号 + 名称 …… 金额 | 占比。金额和占比是两列右对齐的固定位置，各行对齐
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(String(index + 1))
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(Theme.textMuted)
                        Text(category.name)
                            .font(.subheadline)
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 8)
                        MoneyText(figure, font: .subheadline.weight(.semibold))
                            .lineLimit(1)
                        Text(String(format: "%.1f", pct) + "%")
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(Theme.textMuted)
                            .frame(width: 46, alignment: .trailing)
                            .privacyRedacted()
                    }
                    // 第二行：占满整行的占比条（隐私模式下画成中性无进度，VoiceOver 一并跳过，同 BudgetBar）
                    ProgressBar(
                        progress: app.settings.privacyOn ? 0 : pct / 100,
                        tint: app.settings.privacyOn ? Theme.textMuted : Theme.categoryColor(category.color),
                        height: 6
                    )
                    .accessibilityHidden(app.settings.privacyOn)
                    // 第三行：环比 / 预算进度，有才出现
                    if delta != nil || budgetPct != nil {
                        HStack(spacing: 8) {
                            rankingDelta(delta)
                            rankingBudgetChip(budgetPct)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 12)
            .overlay(alignment: .top) {
                // 非首行加细分隔线，缩进与文字对齐
                if index > 0 {
                    Rectangle()
                        .fill(Theme.borderLight)
                        .frame(height: 1)
                        .padding(.leading, 29)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 环比小字：「较上月 +¥x / −¥x」（消费口径，1 月或无数据不显示）
    @ViewBuilder
    private func rankingDelta(_ delta: TrendDelta?) -> some View {
        if let delta {
            Text("较上月 " + (delta.up ? "+¥" : "−¥") + Money.format(Decimal(delta.delta).absolute))
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(delta.up ? Theme.danger : Theme.income)
                .lineLimit(1)
                .fixedSize()
                .privacyRedacted()
        }
    }

    /// 预算 chip「已用 n%」；≥100% 用危险色
    @ViewBuilder
    private func rankingBudgetChip(_ pct: Double?) -> some View {
        if let pct {
            let rounded = Int(pct.rounded())
            StatusChip(
                "已用 \(String(rounded))%",
                background: rounded >= 100 ? Theme.dangerBackground : Theme.subtleBackground,
                foreground: rounded >= 100 ? Theme.danger : Theme.textMuted
            )
            .privacyRedacted()
        }
    }

    private var toggleCategoriesButton: some View {
        Button {
            withAnimation(.snappy) {
                model.showAllCategories.toggle()
            }
        } label: {
            Text(model.showAllCategories
                    ? "收起分类"
                    : "查看全部 \(String(model.rankedCategories.count)) 个分类")
                .font(.footnote.weight(.medium))
                .foregroundColor(Theme.primary)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 6)
    }
}

// MARK: - 成员与归属面板

@MainActor struct StatisticsMemberPanel: View {
    @Environment(AppModel.self) private var app
    let model: StatisticsModel

    var body: some View {
        PanelCard(title: "谁付的钱", caption: "按收付款人统计") {
            memberPanelContent
        }
    }

    @ViewBuilder
    private var memberPanelContent: some View {
        if model.pending {
            SkeletonListView(rows: 2)
        } else if let current = model.current {
            VStack(alignment: .leading, spacing: 0) {
                if current.members.isEmpty {
                    Text("当前范围没有成员收支记录。")
                        .font(.subheadline)
                        .foregroundColor(Theme.textMuted)
                        .padding(.vertical, 16)
                } else {
                    ForEach(Array(current.members.enumerated()), id: \.element.id) { index, member in
                        memberRow(member, index: index)
                    }
                }
                beneficiarySection
            }
        }
    }

    private func memberRow(_ member: MemberTotal, index: Int) -> some View {
        HStack(alignment: .center, spacing: 12) {
            AvatarView(
                name: member.nickname,
                tone: app.session.memberIndex(id: member.memberId) == 0 ? .owner : .partner,
                size: 34
            )
            VStack(alignment: .leading, spacing: 3) {
                Text(member.nickname)
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(Theme.textHeading)
                    .lineLimit(1)
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text("收入")
                        .font(.caption)
                        .foregroundColor(Theme.textMuted)
                    MoneyText(member.income, font: .caption)
                        .foregroundColor(Theme.textMuted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text("支出")
                    .font(.caption)
                    .foregroundColor(Theme.textMuted)
                MoneyText(member.expense, font: .subheadline.weight(.semibold))
            }
        }
        .padding(.vertical, 13)
        .overlay(alignment: .top) {
            // 行间细分隔线：只在非首行画，末行不再拖一条孤线
            if index > 0 {
                Rectangle()
                    .fill(Theme.borderLight)
                    .frame(height: 1)
            }
        }
    }

    // MARK: - 钱为谁花

    @ViewBuilder
    private var beneficiarySection: some View {
        if !model.beneficiarySegmentList.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    // 成员行与「钱为谁花」之间拉开层级：小标题用次级标题字重
                    Text("钱为谁花")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(Theme.textHeading)
                    Text("点击查看明细")
                        .font(.caption2)
                        .foregroundColor(Theme.textMuted)
                    Spacer(minLength: 0)
                }
                .padding(.top, 16)
                BeneficiaryTrackView(segments: model.beneficiarySegmentList) { segment in
                    model.beneficiarySelection = segment
                }
                // minimum 148：390pt 宽的 iPhone 上图例稳定排成两列（168 会把第二列挤得只剩一条）
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 148), spacing: 6)], spacing: 6) {
                    // 图例按金额降序，先看到大头（数据到达时已排好，渲染不再排序）
                    ForEach(model.beneficiaryLegendList) { segment in
                        beneficiaryLegendItem(segment)
                    }
                }
            }
            .padding(.top, 4)
        }
    }

    /// 图例胶囊分两行：名称一行、金额与占比一行。排成一行时 160pt 宽的胶囊放不下「家庭公共 + 9,256.31 + 90%」，
    /// 金额会在千分位后面折行、名称被截成「家庭…」（2026-12-21 看截图发现的）
    private func beneficiaryLegendItem(_ segment: BeneficiarySegment) -> some View {
        Button {
            model.beneficiarySelection = segment
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(segment.tone.color)
                        .frame(width: 9, height: 9)
                    Text(segment.label)
                        .font(.caption)
                        .foregroundColor(Theme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundColor(Theme.textMuted)
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    MoneyText(segment.amount, font: .caption.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Spacer(minLength: 4)
                    Text("\(String(Int(segment.pct.rounded())))%")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundColor(Theme.textMuted)
                        .frame(minWidth: 30, alignment: .trailing)
                        .privacyRedacted()
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Theme.chipRadius)
                    .fill(Theme.subtleBackground)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // 隐私模式只保留入口语义，金额 / 占比不进读屏
        .accessibilityLabel(legendA11yLabel(segment))
    }

    private func legendA11yLabel(_ segment: BeneficiarySegment) -> String {
        if app.settings.privacyOn {
            return "查看\(segment.label)支出明细"
        }
        return "查看\(segment.label)支出明细，¥\(Money.format(segment.amount))，占 \(String(Int(segment.pct.rounded())))%"
    }
}

// MARK: - 分段控件

/// 统计页分段（周期 / 维度 / 趋势视图）：inset 底 + 选中白底胶囊（同 Web statistics-seg）
@MainActor struct StatSegmentControl: View {
    let items: [String]
    /// true：每一段等分、撑满整行（维度卡）；false：按文字宽度排（趋势卡的「总量 / 结构」）
    var fillsWidth = false
    @Binding var selection: Int
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// 成员多（>3 段）或辅助功能字号时改横向滚动：等分挤压会把昵称截断到不可读
    private var usesScroll: Bool {
        fillsWidth && (items.count > 3 || dynamicTypeSize.isAccessibilitySize)
    }

    var body: some View {
        Group {
            if usesScroll {
                ScrollView(.horizontal, showsIndicators: false) {
                    row(fills: false)
                }
            } else {
                row(fills: fillsWidth)
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: Theme.chipRadius)
                .fill(Theme.insetBackground)
        )
    }

    private func row(fills: Bool) -> some View {
        HStack(spacing: 3) {
            ForEach(items.indices, id: \.self) { index in
                let isSelected = selection == index
                Button {
                    withAnimation(.snappy) {
                        selection = index
                    }
                } label: {
                    Text(items[index])
                        .font(.caption)
                        .fontWeight(isSelected ? .semibold : .regular)
                        .foregroundColor(isSelected ? Theme.textHeading : Theme.textMuted)
                        .lineLimit(1)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        // frame 在 background 之前：白底胶囊撑满整段，而不是只包住文字宽度；
                        // 阴影挂在胶囊上，未选中段不再各自付一次阴影合成
                        .frame(maxWidth: fills ? .infinity : nil, minHeight: 34)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(isSelected ? Theme.panel : Color.clear)
                                .shadow(color: Color.black.opacity(isSelected ? 0.06 : 0), radius: 2, x: 0, y: 1)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: - 钱为谁花占比条（Canvas 自绘 + 命中测试）

@MainActor struct BeneficiaryTrackView: View {
    let segments: [BeneficiarySegment]
    var onSelect: (BeneficiarySegment) -> Void

    /// 渲染时缓存的分段横向区间（命中测试用）
    private final class HitBox {
        var bounds: [(start: CGFloat, end: CGFloat, segment: BeneficiarySegment)] = []
    }

    @State private var hitBox = HitBox()

    var body: some View {
        Canvas { context, size in
            var bounds: [(start: CGFloat, end: CGFloat, segment: BeneficiarySegment)] = []
            let track = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: size.height / 2)
            context.clip(to: track)
            context.fill(track, with: .color(Theme.subtleBackground))
            let visible = segments.filter { $0.pct > 0 }
            let gap: CGFloat = visible.count > 1 ? 2 : 0
            let totalGap = gap * CGFloat(Swift.max(visible.count - 1, 0))
            let usableWidth = Swift.max(size.width - totalGap, 0)
            var x: CGFloat = 0
            for (index, segment) in visible.enumerated() {
                let width = usableWidth * CGFloat(segment.pct) / 100
                if width > 0 {
                    let rect = CGRect(x: x, y: 0, width: width, height: size.height)
                    context.fill(Path(rect), with: .color(segment.tone.color))
                }
                bounds.append((start: x, end: x + width, segment: segment))
                x += width
                if index < visible.count - 1 {
                    let separator = CGRect(x: x, y: 0, width: gap, height: size.height)
                    context.fill(Path(separator), with: .color(Theme.panel))
                    x += gap
                }
            }
            hitBox.bounds = bounds
        }
        .frame(height: 10)
        .frame(maxWidth: .infinity)
        // 上下各扩 17pt 命中余量：整条 44pt 可点（视觉仍是 10pt 细条）
        .padding(.vertical, 17)
        .contentShape(Rectangle())
        .gesture(
            SpatialTapGesture().onEnded { value in
                selectSegment(at: value.location.x)
            }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("钱为谁花占比条")
        .accessibilityHint("双击查看分段明细，也可以直接点下方图例")
        // 读屏没有空间坐标可点：双击激活动作落到第一个分段（接口序），与提示语一致地给出出口
        .accessibilityAction {
            if let first = segments.first {
                onSelect(first)
            }
        }
    }

    /// 命中优先取覆盖 x 的分段；落在 2pt 分隔缝上时取最近分段，避免缝隙点击无响应
    private func selectSegment(at x: CGFloat) {
        if let hit = hitBox.bounds.first(where: { x >= $0.start && x <= $0.end }) {
            onSelect(hit.segment)
            return
        }
        guard let nearest = hitBox.bounds.min(by: { segmentDistance($0, x) < segmentDistance($1, x) })
        else { return }
        onSelect(nearest.segment)
    }

    private func segmentDistance(_ bound: (start: CGFloat, end: CGFloat, segment: BeneficiarySegment),
                                 _ x: CGFloat) -> CGFloat {
        if x < bound.start { return bound.start - x }
        if x > bound.end { return x - bound.end }
        return 0
    }
}
