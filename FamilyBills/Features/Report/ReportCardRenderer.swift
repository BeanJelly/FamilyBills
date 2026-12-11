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
        let renderer = ImageRenderer(content: ReportCardView(report: report, year: year).frame(width: 375))
        renderer.scale = 2
        guard let image = renderer.uiImage else { return nil }
        return await writePNGInBackground(image, year: year)
    }

    /// PNG 编码 + 写临时目录（重活不在主线程；比照 ImageCompression.jpegDataInBackground 的模式）
    nonisolated static func writePNGInBackground(_ image: UIImage, year: Int) async -> URL? {
        guard let data = image.pngData() else { return nil }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("小家账本_\(String(year))年度账单.png")
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            return nil
        }
        return url
    }
}
