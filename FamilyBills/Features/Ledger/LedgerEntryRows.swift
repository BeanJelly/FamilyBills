import SwiftUI

// LedgerView 账单明细行、长按菜单与分页哨兵子视图（从 LedgerView.swift 拆分，行为与布局保持完全一致）

/// 首次无数据时的使用帮助引导行
@MainActor struct LedgerFirstHelpRow: View {
    @Environment(AppModel.self) private var app
    let rowInsets: EdgeInsets

    var body: some View {
        HStack(spacing: 4) {
            Text("第一次用？")
                .font(.footnote)
                .foregroundColor(Theme.textMuted)
            Button {
                app.router.open(.help)
            } label: {
                Text("查看使用帮助")
                    .font(.footnote.weight(.semibold))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundColor(Theme.primary)
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .listRowSeparator(.hidden)
        .listRowInsets(rowInsets)
    }
}

/// 日分组卡片内的一行：listRowBackground 用分段圆角拼成一张实底卡片，
/// 行间细线只在非首行时出现；长按菜单提供查看详情 / 编辑 / 再记一笔。
@MainActor struct LedgerGroupedEntryRow: View {
    let entry: Entry
    let isFirst: Bool
    let isLast: Bool
    let isSelected: Bool
    let isManageMode: Bool
    let ownerMemberID: Int?
    let onTap: () -> Void

    var body: some View {
        Button {
            onTap()
        } label: {
            VStack(spacing: 0) {
                if !isFirst {
                    Rectangle()
                        .fill(Theme.borderLight)
                        .frame(height: 1)
                        .padding(.leading, 56)
                }
                LedgerRow(
                    entry: entry,
                    isSelected: isSelected,
                    isManageMode: isManageMode,
                    ownerMemberID: ownerMemberID
                )
                .padding(.horizontal, 14)
            }
        }
        .buttonStyle(.plain)
        .foregroundColor(Theme.text)
        // 管理模式下长按不弹菜单：点按即切换选中，「查看详情」误触会破坏选中集
        .contextMenu(isManageMode
            ? nil
            : ContextMenu { LedgerEntryContextMenu(entry: entry, onViewDetail: onTap) })
        .listRowBackground(sectionPiece)
        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        .listRowSeparator(.hidden)
    }

    /// 分组卡片的一段背景：首行上圆角、末行下圆角、中间直角（多行拼成一张实底卡片）
    private var sectionPiece: some View {
        UnevenRoundedRectangle(
            topLeadingRadius: isFirst ? Theme.cardRadius : 0,
            bottomLeadingRadius: isLast ? Theme.cardRadius : 0,
            bottomTrailingRadius: isLast ? Theme.cardRadius : 0,
            topTrailingRadius: isFirst ? Theme.cardRadius : 0,
            style: .continuous
        )
        .fill(Theme.panel)
    }
}

/// 金额排序时的平铺单行卡片（在备注行显示日期）
@MainActor struct LedgerFlatEntryRow: View {
    let entry: Entry
    let isSelected: Bool
    let isManageMode: Bool
    let ownerMemberID: Int?
    let showsDate: Bool
    let rowInsets: EdgeInsets
    let onTap: () -> Void

    var body: some View {
        Button {
            onTap()
        } label: {
            LedgerRow(
                entry: entry,
                isSelected: isSelected,
                isManageMode: isManageMode,
                ownerMemberID: ownerMemberID,
                showsDate: showsDate
            )
        }
        .buttonStyle(.plain)
        .foregroundColor(Theme.text)
        .contextMenu(isManageMode
            ? nil
            : ContextMenu { LedgerEntryContextMenu(entry: entry, onViewDetail: onTap) })
        .padding(.horizontal, 14)
        .cardSurface()
        .listRowSeparator(.hidden)
        .listRowInsets(rowInsets)
    }
}

/// 账单行长按上下文菜单：查看详情 / 编辑 / 再记一笔
@MainActor struct LedgerEntryContextMenu: View {
    @Environment(AppModel.self) private var app
    let entry: Entry
    let onViewDetail: () -> Void

    var body: some View {
        Button {
            onViewDetail()
        } label: {
            Label("查看详情", systemImage: "doc.text.magnifyingglass")
        }
        if entry.businessKind == .normal {
            Button {
                app.sheets.present(.editor(.editEntry(entry)))
            } label: {
                Label("编辑", systemImage: "pencil")
            }
            Button {
                app.sheets.present(.editor(.copyEntry(EntrySeed(
                    type: entry.type,
                    amount: Money.plain(entry.amount),
                    categoryID: entry.categoryId,
                    note: entry.noteText))))
            } label: {
                Label("再记一笔", systemImage: "plus.square.on.square")
            }
        }
    }
}

/// 分页哨兵、失败重试入口、渲染上限提示与「日子有迹可循」收尾线
@MainActor struct LedgerPaginationSection: View {
    @Environment(AppModel.self) private var app
    let model: LedgerModel
    let rowInsets: EdgeInsets

    var body: some View {
        if model.reachedRenderCap {
            Text("已加载 \(String(model.items.count)) 笔（为保流畅已到上限），请缩小日期范围或搜索关键词查看更多。")
                .font(.caption)
                .foregroundColor(Theme.textMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .listRowSeparator(.hidden)
                .listRowInsets(rowInsets)
        } else if model.hasNext {
            if model.isLoadingMore {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在加载…")
                        .font(.caption)
                        .foregroundColor(Theme.textMuted)
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 8)
                .listRowSeparator(.hidden)
                .listRowInsets(rowInsets)
            }
            if model.loadError != nil {
                // 下一页加载失败：已加载数没变，哨兵 .task 不会再次触发，需显式重试入口
                Button {
                    Task { await model.load(app, more: true) }
                } label: {
                    Text("加载更多失败，点按重试")
                        .font(.footnote.weight(.semibold))
                        .foregroundColor(Theme.primary)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowSeparator(.hidden)
                .listRowInsets(rowInsets)
            } else {
                // 末尾哨兵行：身份 = 已加载数 + 页码（同一数量的不同页互不误触发）；
                // 任务真正运行前再确认还没到服务端末尾（状态可能在行出现后已变化）
                let sentinelKey = String(model.items.count) + ":" + String(model.current?.page ?? 0)
                Color.clear
                    .frame(height: 1)
                    .task(id: sentinelKey) {
                        guard model.hasNext else { return }
                        await model.load(app, more: true)
                    }
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets())
            }
        } else if model.reachedTotal {
            listEndMarker
        }
    }

    /// 「日子有迹可循」收尾线
    private var listEndMarker: some View {
        HStack(spacing: 10) {
            Rectangle()
                .fill(Theme.borderLight)
                .frame(height: 1)
                .frame(maxWidth: .infinity)
            Text("日子有迹可循")
                .font(.caption2)
                .foregroundColor(Theme.textFaint)
                .lineLimit(1)
            Rectangle()
                .fill(Theme.borderLight)
                .frame(height: 1)
                .frame(maxWidth: .infinity)
        }
        .padding(.vertical, 12)
        .listRowSeparator(.hidden)
        .listRowInsets(rowInsets)
    }
}
