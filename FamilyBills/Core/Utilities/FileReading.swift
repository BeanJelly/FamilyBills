import Foundation

/// 读取超限错误：备份导入（64 MB）/ CSV 导入（20 MB）/ 聊天附件（20 MB）各按自己的上限调用
enum FileReadingError: LocalizedError, Equatable, Sendable {
    case tooLarge(maxBytes: Int)

    var errorDescription: String? {
        switch self {
        case let .tooLarge(maxBytes):
            // 不足 1 MB 的上限显示 KB：整数除法直接算 MB 会把 512 KB 显示成 "0 MB"
            if maxBytes >= 1024 * 1024 {
                return "文件超过 " + String(maxBytes / (1024 * 1024)) + " MB 上限"
            }
            return "文件超过 " + String(max((maxBytes + 1023) / 1024, 1)) + " KB 上限"
        }
    }
}

/// 把磁盘 I/O 挪出主线程。
/// 这里的函数是非隔离的 async 函数：本工程是 SWIFT_DEFAULT_ACTOR_ISOLATION = nonisolated，
/// 它们会离开调用方（主线程）到后台执行，所以调用处要 await。
enum FileReading {
    /// 整份读进内存，超过 maxBytes 立即抛 .tooLarge——分块读、不在超限后继续吞字节，
    /// 杜绝 FileProvider 云端占位文件谎报 size 0 时把超大文件整个读进内存（Jetsam OOM）
    static func readInBackground(_ url: URL, maxBytes: Int) async throws -> Data {
        let fileHandle = try FileHandle(forReadingFrom: url)
        defer { try? fileHandle.close() }
        var data = Data()
        data.reserveCapacity(min(max(maxBytes, 0), 4 * 1024 * 1024))
        let chunkSize = 1_048_576 // 1 MB
        while true {
            // 大文件分块读要几十圈：每圈检查一次任务取消（视图关了 / 换了文件就别再读）
            try Task.checkCancellation()
            let chunk = try fileHandle.read(upToCount: chunkSize) ?? Data()
            if chunk.isEmpty { break }
            // 写成减法：maxBytes - data.count 不会溢出（data.count 不超 maxBytes），
            // data.count + chunk.count 在 maxBytes 贴着 Int 上限时会加法溢出
            if chunk.count > maxBytes - data.count {
                throw FileReadingError.tooLarge(maxBytes: maxBytes)
            }
            data.append(chunk)
        }
        return data
    }
}
