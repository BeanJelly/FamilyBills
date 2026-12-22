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

    /// 后台解码图片，长边超过 maxPixelSize 时先降采样再出位图（默认 2048）。
    /// 整图解码一张 1200 万像素的照片要 ~48 MB 位图，列表里连刷几张就顶满内存配额：
    /// 尺寸超限走 CGImageSourceCreateThumbnailAtIndex 的缩放解码管线（边解码边缩，不再出全尺寸位图）；
    /// 尺寸达标保持原路径——位图解码默认拖到第一次绘制才做，大图会在那一刻卡住主线程，
    /// byPreparingForDisplay() 把这一步提前到后台做掉（27 SDK 起是 async，调用处 await）
    static func decodeInBackground(_ data: Data, maxPixelSize: CGFloat = 2048) async -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let cap = Swift.max(maxPixelSize, 1)
        var needsDownsample = true
        if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as NSDictionary?,
           let pixelWidth = properties[kCGImagePropertyPixelWidth] as? Int,
           let pixelHeight = properties[kCGImagePropertyPixelHeight] as? Int {
            needsDownsample = CGFloat(Swift.max(pixelWidth, pixelHeight)) > cap
        }
        if needsDownsample {
            let options: [CFString: Any] = [
                kCGImageSourceThumbnailMaxPixelSize: Int(cap),
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                return nil
            }
            return UIImage(cgImage: cgImage)
        }
        if let image = UIImage(data: data) {
            return await image.byPreparingForDisplay() ?? image
        }
        return nil
    }

    /// 缩到「显示宽」≤ maxWidth（默认 1080）+ JPEG(0.7)；高（竖长票据）最多 4096 保证 OCR 可读。
    /// 不是 JPEG 且任一边超限/过大时也重编码为 JPEG；已足够小且本来就是 JPEG 时返回 nil（调用方回退原图）
    static func compress(_ data: Data, maxWidth: Int = 1080, quality: CGFloat = 0.7) -> Data? {
        let safeMaxWidth = Swift.max(maxWidth, 1)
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
        let needsResize = displayWidth > safeMaxWidth || max(displayWidth, displayHeight) > heightCap
        let sourceIsJPEG = ((CGImageSourceGetType(source) as String?).flatMap { UTType($0)?.conforms(to: .jpeg) }) ?? false
        // 非 JPEG 但尺寸达标（小动图 / 小贴图不动，避免把 GIF 压成静态图）
        let oversizedNonJPEG = !sourceIsJPEG && (needsResize || data.count > 1_000_000)
        guard needsResize || oversizedNonJPEG else { return nil }
        // 缩略图上限按长边算：普通横图与原来一致（长边 = maxWidth）；
        // 竖长票据（1170×5000）若只压到 1080 高会糊成不可 OCR，放宽到 4096 上限
        let maxPixelSize: Int
        if needsResize {
            let widthScale = Double(safeMaxWidth) / Double(max(displayWidth, 1))
            let desiredLongSide = Int((Double(max(pixelWidth, pixelHeight)) * widthScale).rounded())
            maxPixelSize = min(max(safeMaxWidth, desiredLongSide), heightCap)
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
        // JPEG 不带 alpha：透明背景的 PNG / WebP 直接编码透明区域会变黑，先铺一层白底再编码。
        // 总像素数受限（12 MP：避免超大透明图铺底时位图缓冲爆内存），超限跳过铺底
        let outputImage: CGImage
        if sourceIsJPEG || pixelWidth * pixelHeight > 12_000_000 {
            outputImage = image
        } else {
            outputImage = flattenedOnWhite(image) ?? image
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        let destinationOptions: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality,
        ]
        CGImageDestinationAddImage(destination, outputImage, destinationOptions as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        let result = output as Data
        // 只是转格式（没缩放）的重编码如果反而变大（WebP / 高效 PNG 压得比 JPEG 好）：
        // 放弃重编码，调用方回退原图
        if !needsResize && result.count > data.count { return nil }
        return result
    }

    /// 透明图转 JPEG 前铺白底：JPEG 不带 alpha，透明区域默认编码成黑色
    private static func flattenedOnWhite(_ image: CGImage) -> CGImage? {
        // sRGB 拿不到时退到设备 RGB（CGColorSpaceCreateDeviceRGB 恒成功，返回非可选）；
        // genericRGB 在 iOS 的 Swift 里不可用
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: image.width,
            height: image.height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }

    /// 内容是否为可解码的图片
    static func isImage(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        guard let type = CGImageSourceGetType(source) as String? else { return false }
        return UTType(type)?.conforms(to: .image) ?? false
    }

    /// 按字节签名 + ImageIO 判真实 MIME：压缩失败回传原图时（可能是 PNG / HEIC / WebP 截图）
    /// 不能一律按 image/jpeg 上传。先认字节签名（ImageIO 对截断文件可能失手），
    /// 再问 CGImageSourceGetType → UTType.preferredMIMEType（覆盖 HEIC 变体等），
    /// 都认不出按 image/jpeg 兜底（与旧行为一致，调用方已在 isImage 通过后才用这里的值）
    static func mimeType(of data: Data) -> String {
        if let magic = magicMime(of: data) { return magic }
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           let typeId = CGImageSourceGetType(source) as String?,
           let type = UTType(typeId) {
            return type.preferredMIMEType ?? "image/jpeg"
        }
        return "image/jpeg"
    }

    /// 常见图片格式的字节签名识别
    private static func magicMime(of data: Data) -> String? {
        // PNG：89 50 4E 47 0D 0A 1A 0A
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return "image/png" }
        // JPEG：FF D8 FF
        if data.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        // GIF：GIF87a / GIF89a
        if data.starts(with: Array("GIF8".utf8)) { return "image/gif" }
        // WebP：RIFF .... WEBP
        if data.count >= 12,
           data.starts(with: Array("RIFF".utf8)),
           data[data.index(data.startIndex, offsetBy: 8)] == UInt8(ascii: "W"),
           data[data.index(data.startIndex, offsetBy: 9)] == UInt8(ascii: "E"),
           data[data.index(data.startIndex, offsetBy: 10)] == UInt8(ascii: "B"),
           data[data.index(data.startIndex, offsetBy: 11)] == UInt8(ascii: "P") {
            return "image/webp"
        }
        // BMP："BM"
        if data.starts(with: Array("BM".utf8)) { return "image/bmp" }
        // TIFF：II*\0（小端）或 MM\0*（大端）
        if data.starts(with: [0x49, 0x49, 0x2A, 0x00]) || data.starts(with: [0x4D, 0x4D, 0x00, 0x2A]) {
            return "image/tiff"
        }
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
        return nil
    }

    /// MIME 对应的文件扩展名（上传附件的文件名用）
    static func fileExtension(forMime mime: String) -> String {
        switch mime {
        case "image/png": return "png"
        case "image/gif": return "gif"
        case "image/webp": return "webp"
        case "image/bmp": return "bmp"
        case "image/tiff": return "tiff"
        case "image/heic": return "heic"
        default: return "jpg"
        }
    }
}
