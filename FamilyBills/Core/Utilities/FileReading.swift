import Foundation

/// 把磁盘 I/O 挪出主线程。
/// 这里的函数是非隔离的 async 函数：本工程是 SWIFT_DEFAULT_ACTOR_ISOLATION = nonisolated，
/// 它们会离开调用方（主线程）到后台执行，所以调用处要 await。
enum FileReading {
    /// 整份读进内存。fileImporter 给的 URL 带安全作用域，由调用方持有：读完之前不要 stop。
    static func readInBackground(_ url: URL) async throws -> Data {
        try Data(contentsOf: url)
    }
}
