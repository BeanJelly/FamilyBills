import SwiftUI
import UIKit

// 任务 B5 · 年度账单分享长图渲染器（Web 端 lib/reportCard.ts 的 ImageRenderer 等价物）
// ReportCardView 固定宽 375pt，scale = 2 出图（750px，同 Web 端 2x）；PNG 写临时目录供 ShareLink 分享。
// 视图光栅化留在主线程（ImageRenderer 必须主线程），PNG 编码 + 落盘放到 nonisolated 后台函数，
// 分享卡不再卡住主线程。

enum ReportCardRenderer {
    /// 渲染分享卡 PNG 并写入临时目录；任一步失败返回 nil（调用方 toast「当前设备无法生成图片」）
    @MainActor
    static func render(report: ReportData, year: Int) async -> URL? {
        // 固定浅色出图：分享卡是品牌版式，用户切深色模式时配色不跟随，避免深底色带进聊天窗口。
        // Dynamic Type 固定 .large：375pt 定宽卡在特大字号下会被内容撑爆 / 文字截断
        let content = ReportCardView(report: report, year: year)
            .frame(width: 375)
            .environment(\.colorScheme, .light)
            .environment(\.dynamicTypeSize, .large)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        guard let image = renderer.uiImage else { return nil }
        return await writePNGInBackground(image, year: year)
    }

    /// PNG 编码 + 写临时目录（重活不在主线程；比照 ImageCompression.jpegDataInBackground 的模式）。
    /// 文件名带随机后缀：并发 / 连续两次分享不会写同一个文件互相覆盖
    nonisolated static func writePNGInBackground(_ image: UIImage, year: Int) async -> URL? {
        guard let data = image.pngData() else { return nil }
        let suffix = UUID().uuidString.lowercased().prefix(8)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("小家账本_\(String(year))年度账单-\(suffix).png")
        do {
            try data.write(to: url, options: StorageProtection.strictTemporaryWriteOptions)
        } catch {
            return nil
        }
        return url
    }
}
