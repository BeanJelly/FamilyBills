import SwiftUI
import PhotosUI

// 任务 B3 · 账目详情的票据凭证区（移植 LedgerView.vue 的 .attachment-section）。
// 缩略图网格（每笔最多 5 张）+ 添加（相册选图，图片压缩由调用方处理）+ 删除确认 + 全屏预览。
// 上传 / 删除的网络调用通过 onAdd / onDelete 回调交给宿主（EntryDetailSheet）。

/// 票据缩略图网格：标题「票据凭证（n/5）」+「添加票据」+ 缩略图单元
@MainActor struct AttachmentGrid: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let entryID: Int
    let attachments: [EntryAttachment]
    let isLoading: Bool
    let busy: Bool
    /// 选中的图片数据（调用方负责压缩与上传）
    let onAdd: (Data) -> Void
    /// 已在确认弹层里确认过删除
    let onDelete: (EntryAttachment) -> Void

    @State private var confirmTarget: EntryAttachment?
    @State private var previewing: EntryAttachment?

    /// 缩略图 5 列；大字号下 3 列（设计系统 §3）
    private var columns: [GridItem] {
        let count = dynamicTypeSize.isAccessibilitySize ? 3 : 5
        return Array(repeating: GridItem(.flexible(), spacing: 8), count: count)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if isLoading {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在加载票据…")
                        .font(.caption)
                        .foregroundColor(Theme.textMuted)
                }
            } else if attachments.isEmpty {
                Text("还没有票据。拍照或选一张小票挂在这笔账目上，报销时不用翻聊天记录。")
                    .font(.caption)
                    .foregroundColor(Theme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(attachments) { attachment in
                        cell(attachment)
                    }
                }
            }
        }
        .confirmationDialog(
            "删除这张票据？",
            isPresented: Binding(
                get: { confirmTarget != nil },
                set: { if !$0 { confirmTarget = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                if let target = confirmTarget {
                    onDelete(target)
                }
                confirmTarget = nil
            }
            Button("取消", role: .cancel) {
                confirmTarget = nil
            }
        } message: {
            Text(confirmTarget?.fileName ?? "")
        }
        .sheet(item: $previewing) { attachment in
            AttachmentPreviewSheet(attachment: attachment)
        }
    }

    // MARK: - 头部：标题 + 添加票据

    private var header: some View {
        HStack(alignment: .center, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text("票据凭证")
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(Theme.textHeading)
                if !attachments.isEmpty {
                    Text("（" + String(attachments.count) + "/5）")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundColor(Theme.textMuted)
                }
            }
            Spacer(minLength: 12)
            PhotoPickerButton(
                label: busy ? "上传中…" : "添加票据",
                systemImage: "photo.badge.plus",
                // 初始附件列表还在加载时同样禁用：先选图上传会跟 loadAttachments 竞态
                disabled: busy || isLoading || attachments.count >= 5,
                onImage: { data in
                    onAdd(data)
                },
                onUnavailable: {
                    app.toast.show("图片读取失败，请重试")
                }
            )
        }
    }

    // MARK: - 单元：缩略图 / 文件名 + 删除角标 + 上传者

    private func cell(_ attachment: EntryAttachment) -> some View {
        VStack(spacing: 3) {
            thumb(attachment)
            Text(attachment.uploadedByNickname)
                .font(.caption2)
                .foregroundColor(Theme.textMuted)
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private func thumb(_ attachment: EntryAttachment) -> some View {
        // 常规 5 列网格的缩略图很小：删除钮命中区收窄，别盖住大半张预览图；大字号 3 列保持 44pt
        let compact = !dynamicTypeSize.isAccessibilitySize
        if attachment.image {
            Button {
                previewing = attachment
            } label: {
                AuthenticatedImage(attachmentID: attachment.id, thumb: true)
                    .aspectRatio(1, contentMode: .fill)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.chipRadius))
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.chipRadius)
                            .strokeBorder(Theme.borderLight, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("预览" + attachment.fileName)
            .overlay(alignment: .topTrailing) {
                removeButton(attachment, compact: compact)
            }
        } else {
            Button {
                app.toast.show("该附件为文件，不支持预览")
            } label: {
                Text(attachment.fileName)
                    .font(.caption2)
                    .foregroundColor(Theme.textSecondary)
                    .lineLimit(3)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 56)
                    .padding(4)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.chipRadius)
                            .fill(Theme.subtleBackground)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: Theme.chipRadius))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("附件" + attachment.fileName)
            .overlay(alignment: .topTrailing) {
                removeButton(attachment, compact: compact)
            }
        }
    }

    private func removeButton(_ attachment: EntryAttachment, compact: Bool) -> some View {
        // 紧凑 5 列时命中区 30×30：44×44 会盖住约七成缩略图，预览几乎点不开
        let hit: CGFloat = compact ? 30 : 44
        return Button {
            confirmTarget = attachment
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(Theme.textSecondary)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Theme.panel))
                .overlay(Circle().strokeBorder(Theme.border, lineWidth: 1))
                .frame(width: hit, height: hit)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .offset(x: compact ? 3 : 5, y: compact ? -3 : -5)
        .accessibilityLabel("删除票据" + attachment.fileName)
    }
}

/// 全屏票据预览：原图 + 双指缩放 + 放大后拖拽平移 + 双击复位
@MainActor struct AttachmentPreviewSheet: View {
    let attachment: EntryAttachment
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1
    @State private var panOffset: CGSize = .zero
    @State private var panBase: CGSize = .zero

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Theme.pageBackground
                .ignoresSafeArea()
            VStack(spacing: 12) {
                image
                Text(attachment.fileName)
                    .font(.caption)
                    .foregroundColor(Theme.textSecondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            closeButton
        }
        .presentationDetents([.large])
    }

    private var image: some View {
        AuthenticatedImage(attachmentID: attachment.id, thumb: false, contentMode: .fit)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .scaleEffect(scale * pinch)
            .offset(panOffset)
            // 放大后拖拽查看边角：内容裁在容器内，不再溢出盖住文件名与关闭按钮
            .clipped()
            .gesture(
                MagnifyGesture()
                    .updating($pinch) { value, state, _ in
                        state = value.magnification
                    }
                    .onEnded { value in
                        let next = scale * value.magnification
                        scale = min(max(next, 1), 6)
                        // 缩回原尺寸时残留的平移要一并清掉：否则 1:1 状态下图片停在偏移位置
                        if scale <= 1.01 {
                            panOffset = .zero
                            panBase = .zero
                        }
                    }
            )
            .simultaneousGesture(
                DragGesture()
                    .onChanged { value in
                        // 未放大时不吞列表外的手势（这里无列表，仅保持 1:1 不漂移）
                        guard scale > 1 else { return }
                        panOffset = CGSize(
                            width: panBase.width + value.translation.width,
                            height: panBase.height + value.translation.height)
                    }
                    .onEnded { _ in
                        panBase = panOffset
                    }
            )
            .onTapGesture(count: 2) {
                withAnimation(.snappy) {
                    if scale > 1 {
                        scale = 1
                        panOffset = .zero
                        panBase = .zero
                    } else {
                        scale = 2.5
                    }
                }
            }
    }

    private var closeButton: some View {
        Button {
            dismiss()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(Theme.text)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        // 液态玻璃圆底：压在深色 / 花哨的票据照片上仍清晰可辨
        .glassEffect(.regular, in: .circle)
        .padding(.trailing, 8)
        .padding(.top, 8)
        .accessibilityLabel("关闭预览")
    }
}
