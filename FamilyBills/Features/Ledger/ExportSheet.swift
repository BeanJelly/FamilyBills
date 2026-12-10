import SwiftUI

// 任务 B1 · 导出结果 Sheet（移植 LedgerView.vue 的 .export-status 导出就绪条）。
// 文件下载完成 → 临时目录 URL → 系统分享（存储到「文件」、AirDrop、微信…）。

@MainActor struct ExportSheet: View {
    let file: ExportedFileItem
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "square.and.arrow.down")
                    .foregroundColor(Theme.primary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("文件已就绪")
                        .font(.headline)
                        .foregroundColor(Theme.textHeading)
                    Text(file.fileName)
                        .font(.footnote)
                        .monospacedDigit()
                        .foregroundColor(Theme.textSecondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .medium))
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundColor(Theme.textSecondary)
                .accessibilityLabel("关闭导出文件")
            }
            ShareLink(item: file.url) {
                Text("分享 / 存储到「文件」")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
        }
        .padding(18)
        .presentationDetents([.medium])
    }
}
