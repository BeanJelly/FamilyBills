import Foundation

/// 读取超限错误：备份导入（64 MB）/ CSV 导入（20 MB）/ 聊天附件（20 MB）各按自己的上限调用
enum FileReadingError: LocalizedError, Equatable, Sendable {
    case tooLarge(maxBytes: Int)

    var errorDescription: String? {
        switch self {
        case let .tooLarge(maxBytes):
            return "文件超过 " + String(maxBytes / (1024 * 1024)) + " MB 上限"
        }
    }
}

/// 把磁盘 I/O 挪出主线程。
/// 这里的函数是非隔离的 async 函数：本工程是 SWIFT_DEFAULT_ACTOR_ISOLATION = nonisolated，
/// 它们会离开调用方（主线程）到后台执行，所以调用处要 await。
enum FileReading {
    /// 整份读进内存（契约保留：小文件 / 内部路径仍走这里）。fileImporter 给的 URL 带安全作用域，
    /// 由调用方持有：读完之前不要 stop。
    static func readInBackground(_ url: URL) async throws -> Data {
        try Data(contentsOf: url)
    }

    /// 整份读进内存，超过 maxBytes 立即抛 .tooLarge——分块读、不在超限后继续吞字节，
    /// 杜绝 FileProvider 云端占位文件谎报 size 0 时把超大文件整个读进内存（Jetsam OOM）
    static func readInBackground(_ url: URL, maxBytes: Int) async throws -> Data {
        let fileHandle = try FileHandle(forReadingFrom: url)
        defer { try? fileHandle.close() }
        var data = Data()
        data.reserveCapacity(min(max(maxBytes, 0), 4 * 1024 * 1024))
        let chunkSize = 1_048_576 // 1 MB
        while true {
            let chunk = try fileHandle.read(upToCount: chunkSize) ?? Data()
            if chunk.isEmpty { break }
            if data.count + chunk.count > maxBytes {
                throw FileReadingError.tooLarge(maxBytes: maxBytes)
            }
            data.append(chunk)
        }
        return data
    }
}
