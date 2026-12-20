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

    /// 缩到「显示宽」≤ maxWidth（默认 1080）+ JPEG(0.7)；高（竖长票据）最多 4096 保证 OCR 可读。
    /// 不是 JPEG 且任一边超限/过大时也重编码为 JPEG；已足够小且本来就是 JPEG 时返回 nil（调用方回退原图）
    static func compress(_ data: Data, maxWidth: Int = 1080, quality: CGFloat = 0.7) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as NSDictionary? else { return nil }
        // 图片属性的键是 kCGImageProperty* 一族（Apple 文档：kCGImagePropertyPixelWidth，iOS 4.0 起）；
        // kCGImageSource* 一族只有缩略图选项，没有 PixelWidth
        guard let pixelWidth = properties[kCGImagePropertyPixelWidth] as? Int, pixelWidth > 0 else { return nil }
        let pixelHeight = (properties[kCGImagePropertyPixelHeight] as? Int) ?? pixelWidth
        // EXIF 方向 5–8 的图片存储时横竖互换：按「显示方向」的宽决定要不要缩
        let orientation = (properties[kCGImagePropertyOrientation] as? Int) ?? 1
        let swapDimensions = orientation >= 5 && orientation <= 8
        let displayWidth = swapDimensions ? max(pixelHeight, 1) : pixelWidth
        let displayHeight = swapDimensions ? max(pixelWidth, 1) : pixelHeight
        let heightCap = 4096
        let needsResize = displayWidth > maxWidth || max(displayWidth, displayHeight) > heightCap
        let sourceIsJPEG = ((CGImageSourceGetType(source) as String?).flatMap { UTType($0)?.conforms(to: .jpeg) }) ?? false
        // 非 JPEG 但尺寸达标（小动图 / 小贴图不动，避免把 GIF 压成静态图）
        let oversizedNonJPEG = !sourceIsJPEG && (needsResize || data.count > 1_000_000)
        guard needsResize || oversizedNonJPEG else { return nil }
        // 缩略图上限按长边算：普通横图与原来一致（长边 = maxWidth）；
        // 竖长票据（1170×5000）若只压到 1080 高会糊成不可 OCR，放宽到 4096 上限
        let maxPixelSize: Int
        if needsResize {
            let widthScale = Double(maxWidth) / Double(max(displayWidth, 1))
            let desiredLongSide = Int((Double(max(pixelWidth, pixelHeight)) * widthScale).rounded())
            maxPixelSize = min(max(maxWidth, desiredLongSide), heightCap)
        } else {
            // 只转 JPEG 不缩放：上限取原始长边，避免任何意外的重采样
            maxPixelSize = max(pixelWidth, pixelHeight)
        }
        let options: [CFString: Any] = [
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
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

    /// 按字节签名猜真实 MIME：PNG / HEIC / JPEG（其余按 JPEG 兜底）。
    /// 压缩失败回传原图时（可能是 PNG / HEIC 截图）不能一律按 image/jpeg 上传
    static func mimeType(of data: Data) -> String {
        // PNG：89 50 4E 47 0D 0A 1A 0A
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return "image/png" }
        // JPEG：FF D8
        if data.starts(with: [0xFF, 0xD8]) { return "image/jpeg" }
        // HEIC / HEIF：偏移 4 起是 "ftyp"，偏移 8 起是 brand（heic/heix/heim/heis/hevc/hevx/mif1/msf1）
        if data.count >= 12 {
            let head = [UInt8](data.prefix(12))
            if head[4] == UInt8(ascii: "f"), head[5] == UInt8(ascii: "t"),
               head[6] == UInt8(ascii: "y"), head[7] == UInt8(ascii: "p") {
                let brand = String(bytes: head[8...11], encoding: .ascii) ?? ""
                switch brand {
                case "heic", "heix", "heim", "heis", "hevc", "hevx", "mif1", "msf1":
                    return "image/heic"
                default:
                    break
                }
            }
        }
        return "image/jpeg"
    }

    /// MIME 对应的文件扩展名（上传附件的文件名用）
    static func fileExtension(forMime mime: String) -> String {
        switch mime {
        case "image/png": return "png"
        case "image/heic": return "heic"
        default: return "jpg"
        }
    }
}
