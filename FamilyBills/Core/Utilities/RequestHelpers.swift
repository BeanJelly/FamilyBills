import Foundation
import UIKit

/// 异步请求代数守卫：避免快速切换月份/筛选/刷新时，较慢返回的旧请求覆写最新界面状态。
struct GenerationGate: Sendable {
    private(set) var current: Int = 0

    /// 递增并返回本次请求的令牌
    mutating func next() -> Int {
        current += 1
        return current
    }

    /// 令牌是否仍为最新一次请求
    func isCurrent(_ token: Int) -> Bool {
        token == current
    }

    /// 作废此前全部在途请求
    mutating func invalidate() {
        current += 1
    }
}

/// 分页列表按 `id` 去重合并：
/// 保留已有项顺序；若新页包含同 ID 项（列表翻页期间有新增/编辑导致偏移），原地替换为最新对象；
/// 其余新项按顺序追加到末尾。
enum OrderedPageMerger {
    static func merge<Item: Identifiable>(existing: [Item], incoming: [Item]) -> [Item] {
        var result = existing
        var indexByID: [Item.ID: Int] = [:]
        indexByID.reserveCapacity(existing.count + incoming.count)
        for (index, item) in existing.enumerated() {
            indexByID[item.id] = index
        }
        for item in incoming {
            if let existingIndex = indexByID[item.id] {
                result[existingIndex] = item
            } else {
                indexByID[item.id] = result.count
                result.append(item)
            }
        }
        return result
    }
}

/// 财务本地文件存储安全辅助：
/// 1. 敏感缓存/队列写盘统一启用系统文件保护（首次解锁后可读，锁屏重启前受保护）；
/// 2. 离线缓存/会话目录显式排除 iCloud / iTunes 备份；
/// 3. 启动与导出关闭时安全清理 temporaryDirectory 中的导出/分享/备份残留。
enum StorageProtection {
    /// 首次解锁后允许后台访问（兼顾后台刷新与静态加密保护）
    static let protectedWriteOptions: Data.WritingOptions = [
        .atomic,
        .completeFileProtectionUntilFirstUserAuthentication,
    ]

    /// 仅解锁期间可读（用于明文导出的全量备份/临时分享文件）
    static let strictTemporaryWriteOptions: Data.WritingOptions = [
        .atomic,
        .completeFileProtection,
    ]

    /// 确保目录存在并标记不参与 iCloud / iTunes 备份
    static func ensureProtectedDirectory(at directory: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        excludeFromBackup(directory)
    }

    /// 给文件或目录打上不参与系统备份标记
    static func excludeFromBackup(_ url: URL) {
        var target = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? target.setResourceValues(values)
    }

    /// 后台删除指定临时文件（分享页/导出页关闭时调用）。
    /// 两边都解析符号链接（iOS 上 /var ↔ /private/var、临时目录里的符号链接），并要求
    /// 前缀以 "/" 结尾的完整边界——"/tmp/evil" 不能匹配根 "/tmp"，避免误删临时目录外的文件
    static func removeTemporaryFile(_ url: URL?) {
        guard let url else { return }
        let tempRoot = FileManager.default.temporaryDirectory
            .resolvingSymlinksInPath().standardizedFileURL.path
        let targetPath = url.resolvingSymlinksInPath().standardizedFileURL.path
        let rootBoundary = tempRoot.hasSuffix("/") ? tempRoot : tempRoot + "/"
        guard targetPath.hasPrefix(rootBoundary) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// 启动时清理 temporaryDirectory 中可能因闪退/强杀残留的导出、备份与分享临时文件。
    /// 只清超过 1 小时的普通文件：刚生成还没分享完的文件不能启动秒删（分享面板正开着会失效）
    static func cleanupTemporaryArtifactsInBackground() async {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory
        guard let urls = try? fm.contentsOfDirectory(
            at: tempDir,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let cleanableExtensions: Set<String> = ["json", "csv", "xlsx", "png", "jpg", "jpeg", "heic", "pdf", "bin"]
        let oneHourAgo = Date().addingTimeInterval(-3_600)
        for file in urls {
            // 目录 / 符号链接目标异常（isRegularFile 取不到）一律跳过：只删普通文件
            guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]),
                  values.isRegularFile == true else { continue }
            if let modified = values.contentModificationDate, modified > oneHourAgo { continue }
            let ext = file.pathExtension.lowercased()
            let name = file.lastPathComponent.lowercased()
            if cleanableExtensions.contains(ext) || name.hasPrefix("report-") || name.hasPrefix("backup") {
                try? fm.removeItem(at: file)
            }
        }
    }
}

/// 统一收起键盘（替代多处重复的 sendAction(resignFirstResponder)）
@MainActor
enum KeyboardHelper {
    static func dismiss() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}
