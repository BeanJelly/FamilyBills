import CoreGraphics
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// 截图识别前的本地压缩（与 iOS 快捷指令口径一致）：缩到宽 ≤1080 + JPEG 0.7。
/// 压缩失败（非图片或解码失败）返回 nil，由调用方回退原图，服务端大小校验兜底。
///
/// 解码 / 缩放 / 编码一张 1200 万像素的照片要几十到几百毫秒，不能占着主线程。
/// 下面带 Background 后缀的函数是非隔离的 async 函数：本工程是 SWIFT_DEFAULT_ACTOR_ISOLATION = nonisolated，
/// 它们会离开调用方（主线程）到后台执行，所以调用处要 await。
enum ImageCompression {
    /// 后台压缩（同 compress 的规则）
    static func compressInBackground(_ data: Data) async -> Data? {
        compress(data)
    }

    /// 上传票据前的后台处理：是图片就压缩（压缩失败或不需要压缩时用原图），并告知调用方它是不是图片
    static func prepareAttachmentInBackground(_ data: Data) async -> (data: Data, isImage: Bool) {
        guard isImage(data) else { return (data, false) }
        return (compress(data) ?? data, true)
    }

    /// 后台把 UIImage 编码成 JPEG（原图质量）
    static func jpegDataInBackground(_ image: UIImage) async -> Data? {
        image.jpegData(compressionQuality: 1)
    }

    /// 后台解码图片。图片的位图解码默认拖到第一次绘制时才做，大图会在那一刻卡住主线程；
    /// byPreparingForDisplay() 把这一步提前到后台做掉（27 SDK 起是 async，调用处 await）
    static func decodeInBackground(_ data: Data) async -> UIImage? {
        if let image = UIImage(data: data) {
            return await image.byPreparingForDisplay() ?? image
        }
        return nil
    }

    /// 缩到宽 ≤ maxWidth（默认 1080）+ JPEG(0.7)；宽已 ≤ maxWidth 或非图片时返回 nil（调用方回退原图）
    static func compress(_ data: Data, maxWidth: Int = 1080, quality: CGFloat = 0.7) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as NSDictionary? else { return nil }
        // 图片属性的键是 kCGImageProperty* 一族（Apple 文档：kCGImagePropertyPixelWidth，iOS 4.0 起）；
        // kCGImageSource* 一族只有缩略图选项，没有 PixelWidth
        guard let width = properties[kCGImagePropertyPixelWidth] as? Int, width > 0 else { return nil }
        if width <= maxWidth { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceThumbnailMaxPixelSize: maxWidth,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        let destinationOptions: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality,
        ]
        CGImageDestinationAddImage(destination, image, destinationOptions as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    /// dataURI 之外的纯 base64（识别接口 JSON body 用）
    static func base64(_ data: Data) -> String {
        data.base64EncodedString()
    }

    /// 内容是否为可解码的图片
    static func isImage(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        guard let type = CGImageSourceGetType(source) as String? else { return false }
        return UTType(type)?.conforms(to: .image) ?? false
    }
}
